import AppKit
import SQLite3

/// One notification that this Mac has, from any app.
struct MacNote: Equatable {
    var id: String      // macOS's own id of it
    var app: String     // bundle identifier
    var title: String
    var subtitle: String
    var text: String
    var date: Date

    /// The same notification with other words is news again.
    var version: String { id + "\u{1}" + title + "\u{1}" + subtitle + "\u{1}" + text }
}

/// Which of this Mac's apps go to the phone: `standard` for all of them, also new ones, except `exceptions`.
struct MacNoteChoice: Codable, Equatable {
    var standard = true
    var exceptions: Set<String> = []

    func sends(_ app: String) -> Bool { standard != exceptions.contains(app) }

    mutating func set(_ app: String, _ on: Bool) {
        if on == standard { exceptions.remove(app) } else { exceptions.insert(app) }
    }
}

/// An app on this Mac that has sent notifications.
struct MacNoteApp: Identifiable, Equatable {
    var id: String
    var name: String
    var on: Bool
}

/// Notification Center's own database. Apple doesn't document it, and reading it takes Full Disk Access.
enum MacNoteStore {
    struct Contents {
        var notes: [MacNote]
        var apps: [String]
    }

    static var file: URL {
        // For the tests, which make one of their own.
        if let path = ProcessInfo.processInfo.environment["DROIDDROP_NOTIFICATIONS_DB"] { return URL(fileURLWithPath: path) }
        if #available(macOS 15, *) {
            return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2/db")
        }
        var folder = [CChar](repeating: 0, count: Int(PATH_MAX))
        confstr(_CS_DARWIN_USER_DIR, &folder, folder.count)
        return URL(fileURLWithPath: String(cString: folder)).appendingPathComponent("com.apple.notificationcenter/db2/db")
    }

    /// Changes when anything in the database does.
    static func stamp(_ file: URL) -> String {
        [file.path, file.path + "-wal"].map { path in
            let a = try? FileManager.default.attributesOfItem(atPath: path)
            return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) \(a?[.size] as? Int ?? 0)"
        }.joined(separator: " ")
    }

    /// Nil when it can't be read, which mostly means that macOS doesn't allow it.
    static func read(_ file: URL) -> Contents? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 200) // macOS writes to it all the time

        func rows(_ sql: String, _ row: (OpaquePointer) -> Void) -> Bool {
            var query: OpaquePointer?
            defer { sqlite3_finalize(query) }
            guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { return false }
            while true {
                switch sqlite3_step(query) {
                case SQLITE_ROW: row(query)
                case SQLITE_DONE: return true
                default: return false
                }
            }
        }
        func blob(_ q: OpaquePointer, _ column: Int32) -> Data {
            sqlite3_column_blob(q, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(q, column))) } ?? Data()
        }
        func string(_ q: OpaquePointer, _ column: Int32) -> String {
            sqlite3_column_text(q, column).map { String(cString: $0) } ?? ""
        }

        var contents = Contents(notes: [], apps: [])
        guard rows("SELECT identifier FROM app", { contents.apps.append(string($0, 0)) }),
              rows("SELECT a.identifier, r.uuid, r.data, r.delivered_date FROM record r JOIN app a ON a.app_id = r.app_id ORDER BY r.delivered_date", { q in
                  let when = sqlite3_column_type(q, 3) == SQLITE_NULL ? nil : sqlite3_column_double(q, 3)
                  if let note = note(app: string(q, 0), uuid: blob(q, 1), data: blob(q, 2), delivered: when) { contents.notes.append(note) }
              }) else { return nil }
        return contents
    }

    /// `data` is a property list with the request in `req`: `titl`, `subt` and `body`.
    static func note(app: String, uuid: Data, data: Data, delivered: Double?) -> MacNote? {
        guard !app.isEmpty, !uuid.isEmpty,
              let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let request = list["req"] as? [String: Any],
              // One for later, like a reminder, isn't news until then.
              let when = delivered ?? list["date"] as? Double, when < Date().timeIntervalSinceReferenceDate + 60 else { return nil }
        let text = { (key: String) in String((request[key] as? String ?? "").prefix(2000)) }
        let note = MacNote(id: uuid.map { String(format: "%02x", $0) }.joined(), app: app, title: text("titl"), subtitle: text("subt"),
                           text: text("body"), date: Date(timeIntervalSinceReferenceDate: when))
        return note.title.isEmpty && note.subtitle.isEmpty && note.text.isEmpty ? nil : note
    }
}

/// Sends this Mac's notifications to the phones, from the apps the person chose.
@MainActor
final class MacNotes: ObservableObject {
    /// Off until the person turns it on, here or on the phone.
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "macNotes")
            forget()
            run()
            // Also without a phone here, so Settings can say what's missing.
            if isOn && online.isEmpty { denied = MacNoteStore.read(MacNoteStore.file) == nil }
            onChange?()
        }
    }
    /// macOS doesn't let DroidDrop read them.
    @Published private(set) var denied = false
    @Published private(set) var choice = MacNoteChoice()
    @Published private(set) var apps: [MacNoteApp] = []

    var send: (LinkMessage, String) -> Void = { _, _ in }
    /// `state` changed.
    var onChange: (() -> Void)?
    /// What the phone is told: "on", "off" or "denied".
    var state: String { !isOn ? "off" : denied ? "denied" : "on" }

    private let isPreview: Bool
    private var online: Set<String> = []
    private var timer: Timer?
    private var stamp = ""
    /// What was there already, so only news is sent. Nil until the first look.
    private var seen: Set<String>?
    /// When that first look was. macOS can write one down seconds after showing it, so it wasn't there then.
    private var since = Date.distantPast
    /// What a phone got and this Mac still has, to clear it there when it's cleared here.
    private var sent: Set<String> = []
    private var known: [String] = []
    private var senders: Set<String> = []
    private var icons: [String: Data] = [:]
    /// One that waited longer than this for a phone isn't news anymore.
    private static let patience: TimeInterval = 600

    init(preview: Bool) {
        isPreview = preview
        isOn = preview ? true : AppDefaults.store.bool(forKey: "macNotes")
        if preview {
            apps = [("Calendar", true), ("Mail", true), ("Messages", true), ("Reminders", false), ("WhatsApp", false)]
                .map { MacNoteApp(id: $0.0, name: $0.0, on: $0.1) }
            return
        }
        senders = Set(AppDefaults.store.stringArray(forKey: "macNoteSenders") ?? [])
        if let data = AppDefaults.store.data(forKey: "macNoteChoice"), let saved = try? JSONDecoder().decode(MacNoteChoice.self, from: data) { choice = saved }
    }

    func onlineChanged(_ ids: Set<String>) {
        online = ids
        run()
    }

    func handle(_ m: LinkMessage, from phoneID: String) {
        switch m.type {
        case "mac-notes-set":
            guard let on = m.header["on"] as? Bool else { return }
            isOn = on
        case "mac-apps-ask":
            refreshApps()
            tellApps(phoneID)
        case "mac-apps-set":
            guard let on = m.header["on"] as? Bool else { return }
            if let id = m.header["id"] as? String { set(id, on) } else { setAll(on) }
            tellApps(phoneID)
        default: break
        }
    }

    func set(_ id: String, _ on: Bool) {
        choice.set(id, on)
        saveChoice()
    }

    /// Also for apps that send their first one later.
    func setAll(_ on: Bool) {
        choice = MacNoteChoice(standard: on)
        saveChoice()
    }

    private func saveChoice() {
        apps = apps.map { MacNoteApp(id: $0.id, name: $0.name, on: choice.sends($0.id)) }
        if !isPreview { AppDefaults.store.set(try? JSONEncoder().encode(choice), forKey: "macNoteChoice") }
    }

    /// The apps to choose from. macOS also lists dozens of its own parts, so only real apps, and any that sent something.
    func refreshApps() {
        guard !isPreview else { return }
        if let contents = MacNoteStore.read(MacNoteStore.file) {
            known = contents.apps
            sentSomething(contents.notes)
        }
        apps = Set(known).union(senders).filter { !Self.isOurs($0) && (senders.contains($0) || Self.isApp($0)) }
            .map { MacNoteApp(id: $0, name: Self.name(of: $0), on: choice.sends($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Remembered, because clearing a notification removes it from Notification Center.
    private func sentSomething(_ notes: [MacNote]) {
        let now = senders.union(notes.map(\.app))
        guard now != senders else { return }
        senders = now
        AppDefaults.store.set(Array(now), forKey: "macNoteSenders")
    }

    /// An app a person knows: not a part of macOS that works in the background.
    private static func isApp(_ app: String) -> Bool {
        guard !app.hasPrefix("_"), let url = url(of: app), url.pathExtension == "app", !url.path.hasPrefix("/System/Library/"),
              let info = Bundle(url: url)?.infoDictionary else { return false }
        return !["LSUIElement", "LSBackgroundOnly"].contains { (info[$0] as? NSNumber)?.boolValue ?? (info[$0] as? NSString)?.boolValue ?? false }
    }

    private func tellApps(_ phoneID: String) {
        send(LinkMessage(["t": "mac-apps", "apps": apps.map { ["id": $0.id, "name": $0.name, "on": $0.on] as [String: Any] }]), phoneID)
    }

    private func forget() {
        seen = nil
        sent = []
        stamp = ""
        if denied { denied = false }
    }

    private func run() {
        guard !isPreview else { return }
        guard isOn, !online.isEmpty else {
            timer?.invalidate()
            timer = nil
            return
        }
        look()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }

    private func look() {
        let file = MacNoteStore.file
        let now = MacNoteStore.stamp(file)
        // Without permission the file doesn't change for us, so then it's tried every time.
        guard denied || now != stamp else { return }
        guard let contents = MacNoteStore.read(file) else {
            if !denied { denied = true; onChange?() }
            return
        }
        stamp = now
        if denied { denied = false; onChange?() }
        known = contents.apps
        sentSomething(contents.notes)
        let before = seen
        seen = Set(contents.notes.map(\.version))
        guard let before else { return since = Date() }
        for note in contents.notes where !before.contains(note.version) && -note.date.timeIntervalSinceNow < Self.patience && note.date > since
            && !Self.isOurs(note.app) && choice.sends(note.app) {
            sent.insert(note.id)
            let message = LinkMessage(["t": "mac-note", "key": note.id, "id": note.app, "app": Self.name(of: note.app), "title": note.title,
                                       "sub": note.subtitle, "text": note.text, "when": Int64(note.date.timeIntervalSince1970 * 1000)],
                                      payload: icon(of: note.app))
            for phone in online { send(message, phone) }
        }
        let gone = sent.subtracting(contents.notes.map(\.id))
        for id in gone {
            for phone in online { send(LinkMessage(["t": "mac-note-gone", "key": id]), phone) }
        }
        sent.subtract(gone)
    }

    /// DroidDrop's own, most of which came from the phone, mustn't go back to it.
    static func isOurs(_ app: String) -> Bool {
        let app = app.lowercased()
        return app.hasPrefix("com.photosync.") || app == "com.tcord360.macmods" || app == Bundle.main.bundleIdentifier?.lowercased()
    }

    private static func url(of app: String) -> URL? {
        // Some of macOS's own are listed as "_system_center_:com.apple.…".
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: String(app.split(separator: ":").last ?? ""))
    }

    static func name(of app: String) -> String {
        if let url = url(of: app) {
            let name = FileManager.default.displayName(atPath: url.path)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        // "com.example.thing.notifications" is Thing.
        let parts = app.split(separator: ":").last?.split(separator: ".").map(String.init) ?? []
        let last = parts.last { !["notifications", "usernotifications", "usernotification"].contains($0.lowercased()) } ?? app
        return last.prefix(1).uppercased() + last.dropFirst()
    }

    /// Small, so it also goes over Bluetooth. Empty when there's no such app.
    private func icon(of app: String) -> Data {
        if let made = icons[app] { return made }
        var png = Data()
        if let url = Self.url(of: app), let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 96, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSWorkspace.shared.icon(forFile: url.path).draw(in: NSRect(x: 0, y: 0, width: 96, height: 96))
            NSGraphicsContext.restoreGraphicsState()
            png = bitmap.representation(using: .png, properties: [:]) ?? Data()
        }
        icons[app] = png
        return png
    }
}
