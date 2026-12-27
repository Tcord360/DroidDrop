// Merging the calendars: when it happens, what the person chose, and the phone's calendars over the connection.
// CalendarPlan has the rules.

import AppKit
import EventKit
import Foundation

/// The phone's calendars. The phone answers each question by its id; README.md lists the messages.
@MainActor
final class PhoneCalendarStore: CalStore {
    private let send: ([String: Any]) -> Void
    private var waiting: [String: (parts: Data, done: CheckedContinuation<Data, Error>)] = [:]
    static let timeout: TimeInterval = 60

    init(send: @escaping ([String: Any]) -> Void) { self.send = send }

    private func ask(_ type: String, _ fields: [String: Any] = [:]) async throws -> Data {
        let id = UUID().uuidString
        return try await withCheckedThrowingContinuation { done in
            waiting[id] = (Data(), done)
            send(fields.merging(["t": type, "id": id]) { a, _ in a })
            giveUp(id, after: Self.timeout)
        }
    }

    private func giveUp(_ id: String, after seconds: TimeInterval, last: Int = -1) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let w = self.waiting[id] else { return }
                // A long list is still coming in.
                if w.parts.count > max(last, 0) { return self.giveUp(id, after: seconds, last: w.parts.count) }
                self.waiting[id] = nil
                w.done.resume(throwing: CalError(text: "The phone didn't answer", isLost: true))
            }
        }
    }

    func heard(_ m: LinkMessage) {
        guard let id = m.header["id"] as? String, waiting[id] != nil else { return }
        if let error = m.header["error"] as? String {
            waiting.removeValue(forKey: id)?.done.resume(throwing: CalError(text: error, isLost: m.header["lost"] as? Bool ?? false))
            return
        }
        waiting[id]!.parts += m.payload
        if m.header["more"] as? Bool == true { return }
        let w = waiting.removeValue(forKey: id)!
        w.done.resume(returning: w.parts)
    }

    func lost() {
        let all = waiting.values
        waiting = [:]
        for w in all { w.done.resume(throwing: CalError(text: "The connection with the phone was lost", isLost: true)) }
    }

    private nonisolated func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw CalError(text: "The phone's answer doesn't make sense", isLost: true) }
    }

    private func json(_ event: CalEvent) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) }

    func calendars() async throws -> [CalInfo] { try decode([CalInfo].self, await ask("cal-list")) }

    /// Comes as one JSON object per line, in pieces.
    func events(in window: CalWindow, ids: [String]) async throws -> [CalEvent] {
        let lines = try await ask("cal-read", ["from": window.from, "to": window.to, "ids": ids])
        return try await Task.detached { [self] in try lines.split(separator: 10).map { try decode(CalEvent.self, Data($0)) } }.value
    }

    func add(_ event: CalEvent, to calendar: String, window: CalWindow) async throws -> CalEvent {
        try decode(CalEvent.self, await ask("cal-add", ["event": json(event), "cal": calendar, "from": window.from, "to": window.to]))
    }

    func change(_ event: CalEvent, fields: [CalField], without: [Int64], window: CalWindow) async throws -> CalEvent {
        try decode(CalEvent.self, await ask("cal-change", ["event": json(event), "fields": fields.map(\.rawValue), "without": without,
                                                            "from": window.from, "to": window.to]))
    }

    func remove(_ event: CalEvent) async throws { _ = try await ask("cal-remove", ["event": json(event)]) }

    func makeCalendar(named name: String) async throws -> CalInfo { try decode(CalInfo.self, await ask("cal-new", ["name": name])) }
}

@MainActor
final class CalendarSync: ObservableObject {
    enum State: Equatable {
        case off
        /// macOS doesn't allow it.
        case needsMac(MacCalendarAccess.State)
        case noPhone
        /// Not turned on there, or Android doesn't allow it.
        case needsPhone
        case looking
        /// The person has to look at the plan first.
        case ready
        case merging
        case upToDate(Date)
        case failed(String)
    }

    @Published private(set) var state = State.off
    @Published private(set) var plan = CalPlan()
    @Published private(set) var calendars: [CalSide: [CalInfo]] = [:]
    @Published private(set) var choice: CalChoice?
    /// Calendars on the phone that this Mac shows by itself, and the Mac's side of those.
    @Published private(set) var mirrors: [String: String] = [:]
    @Published private(set) var phone: LinkedPhone?
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, isOn != oldValue else { return }
            AppDefaults.store.set(isOn, forKey: "mergeCalendars")
            if isOn { begin() } else { task?.cancel(); state = .off }
        }
    }

    /// How often to compare anyway, in seconds. Changes, waking up and the phone connecting are noticed without it.
    @Published var every: TimeInterval {
        didSet {
            guard !isPreview, every != oldValue else { return }
            AppDefaults.store.set(every, forKey: "mergeCalendarsEvery")
            schedule()
        }
    }

    var onLog: ((_ text: String, _ symbol: String, _ isError: Bool) -> Void)?

    private let isPreview: Bool
    private let folder: URL
    private let send: ([String: Any], String) -> Void
    /// Phones that said whether they take part.
    private var said: [String: Bool] = [:]
    private var merger: CalMerger?
    private var phoneStore: PhoneCalendarStore?
    private let mac: CalStore
    private var access: () -> MacCalendarAccess.State
    private var task: Task<Void, Never>?
    private var again = false
    private var wait: DispatchWorkItem?
    private var observer: NSObjectProtocol?
    private var timer: Timer?
    private var woke: NSObjectProtocol?

    init(preview: Bool, folder: URL, mac: CalStore = MacCalendars(), access: @escaping () -> MacCalendarAccess.State = { MacCalendarAccess.state },
         send: @escaping ([String: Any], String) -> Void) {
        isPreview = preview
        self.folder = folder
        self.mac = mac
        self.access = access
        self.send = send
        isOn = !preview && AppDefaults.store.bool(forKey: "mergeCalendars")
        let saved = preview ? 0 : AppDefaults.store.double(forKey: "mergeCalendarsEvery")
        every = saved > 0 ? saved : 1800
        guard !preview else { return }
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.soon() }
        }
        // A moment later, so a connection that didn't survive the sleep is noticed first. A new one merges by itself.
        woke = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.soon(after: 10) }
        }
        schedule()
        if isOn { state = access() == .allowed ? .noPhone : .needsMac(access()) }
    }

    private func schedule() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.soon() } }
    }

    // MARK: The phone

    func onlineChanged(_ online: Set<String>, phones: [LinkedPhone]) {
        for id in said.keys where !online.contains(id) { said[id] = nil }
        if let p = phone, !online.contains(p.id) { letGo() }
        if phone == nil, isOn, access() == .allowed { state = online.isEmpty ? .noPhone : .needsPhone }
    }

    func heard(_ m: LinkMessage, from: LinkedPhone) {
        switch m.type {
        case "cal-state":
            let on = m.header["on"] as? Bool == true
            said[from.id] = on
            if on, phone == nil { take(from) } else if !on, phone?.id == from.id { letGo(); if isOn { state = .needsPhone } }
        case "cal-changed": if from.id == phone?.id { soon() }
        case "cal-answer": if from.id == phone?.id { phoneStore?.heard(m) }
        default: break
        }
    }

    private func take(_ p: LinkedPhone) {
        phone = p
        let store = PhoneCalendarStore { [weak self] in self?.send($0, p.id) }
        phoneStore = store
        var memory = CalMemory()
        if let data = try? Data(contentsOf: file(p.id)) {
            guard let saved = try? JSONDecoder().decode(CalMemory.self, from: data) else {
                // Better to stop than to start over with what may be a newer version's file.
                state = .failed("What DroidDrop knew about the merge can't be read")
                return
            }
            memory = saved
        }
        merger = CalMerger(mac: mac, phone: store, memory: memory) { [weak self] in self?.keep($0, for: p.id) }
        choice = memory.choice
        if isOn { soon(after: 1) }
    }

    private func letGo() {
        phoneStore?.lost()
        task?.cancel()
        phone = nil; phoneStore = nil; merger = nil
        if isOn { state = .noPhone }
    }

    /// Unpaired: what was copied stays where it is.
    func forget(_ phoneID: String) {
        if phone?.id == phoneID { letGo() }
        try? FileManager.default.removeItem(at: file(phoneID))
    }

    private func file(_ phoneID: String) -> URL { folder.appendingPathComponent("calendars-\(SyncService.safeName(phoneID, fallback: "phone")).json") }

    private func keep(_ memory: CalMemory, for phoneID: String) {
        guard let data = try? JSONEncoder().encode(memory) else { return }
        try? data.write(to: file(phoneID), options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file(phoneID).path)
    }

    // MARK: Merging

    /// Turned on, or the person came back from System Settings.
    func begin() {
        guard isOn else { return }
        Task {
            if access() == .notAsked { state = .needsMac(.notAsked); _ = await MacCalendarAccess.ask() }
            guard isOn else { return }
            guard access() == .allowed else { state = .needsMac(access()); return }
            guard phone != nil else { state = said.isEmpty ? .noPhone : .needsPhone; return }
            soon(after: 0)
        }
    }

    /// Shows the phone's own question about its calendars.
    func askPhone(_ phones: [LinkedPhone]) { for p in phones { send(["t": "cal-ask"], p.id) } }

    /// After a while without more changes.
    func soon(after seconds: TimeInterval = 5) {
        guard isOn, merger != nil else { return }
        wait?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.look() } }
        wait = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Compares the calendars, and merges if the person agreed to that.
    private func look(agreed: Bool = false) {
        guard isOn, let merger else { return }
        guard access() == .allowed else { state = .needsMac(access()); return }
        guard task == nil else { again = true; return }
        let before = state
        if case .upToDate = before {} else if before != .ready { state = .looking }
        task = Task {
            do { try await run(merger, agreed: agreed) } catch {
                if self.merger === merger, isOn, !(error is CancellationError) { state = .failed(error.localizedDescription) }
            }
            task = nil
            if again { again = false; soon() }
        }
    }

    private func run(_ merger: CalMerger, agreed: Bool) async throws {
        let now = try await merger.read()
        guard self.merger === merger, isOn else { return }
        calendars = now.calendars
        mirrors = CalMirrors.find(in: now)
        if merger.memory.choice == nil { merger.update { $0.choice = .suggested(for: now) } }
        choice = merger.memory.choice
        plan = merger.plan(now)
        if agreed { merger.update { $0.choice?.approved = true } }
        // The first time, after another choice, and when it's suddenly a lot.
        let many = plan.copies.values.contains { $0.count > CalMerger.many } || plan.changes.count > CalMerger.many
        guard agreed || (merger.memory.choice?.approved == true && !many) else { state = .ready; return }
        let questions = plan.reviews.count
        if !plan.isEmpty {
            state = .merging
            let result = try await merger.carryOut(plan, now, names: [.mac: "From Phone", .phone: "From Mac"])
            report(result)
            let after = try await merger.read()
            guard self.merger === merger, isOn else { return }
            calendars = after.calendars
            plan = merger.plan(after)
            choice = merger.memory.choice
            if let first = result.problems.first {
                state = .failed(result.problems.count == 1 ? first : "\(first), and \(result.problems.count - 1) more")
                return
            }
        } else {
            merger.update { $0.links = plan.links }
        }
        if plan.reviews.count > max(questions, asked) { onLog?("Calendars: \(plan.reviews.count) to review in Settings", "calendar.badge.exclamationmark", false) }
        asked = plan.reviews.count
        state = .upToDate(Date())
    }
    private var asked = 0

    private func report(_ r: CalResult) {
        var parts: [String] = []
        if r.added[.mac]! > 0 { parts.append("\(r.added[.mac]!) added to your Mac") }
        if r.added[.phone]! > 0 { parts.append("\(r.added[.phone]!) added to your phone") }
        if r.changed > 0 { parts.append("\(r.changed) changed") }
        if !parts.isEmpty { onLog?("Calendars: " + parts.joined(separator: ", "), "calendar", false) }
        for p in r.problems.prefix(3) { onLog?(p, "calendar.badge.exclamationmark", true) }
    }

    // MARK: The person's answers

    /// Another choice: look at the plan again before anything happens.
    func choose(_ new: CalChoice) {
        guard new != choice, let merger else { return }
        var new = new
        new.approved = false
        choice = new
        merger.update { $0.choice = new }
        state = .ready
        soon(after: 0)
    }

    func merge() { look(agreed: true) }
    func check() { look() }

    func settle(_ r: CalReview) { answered(r) { $0.settle(r) } }
    func join(_ r: CalReview) { answered(r) { $0.join(r) } }
    func delete(_ e: CalEvent, of r: CalReview) { answered(r) { try await $0.delete(e, of: r) } }
    func pick(_ side: CalSide, for r: CalReview) { answered(r) { try await $0.choose(side, for: r) } }

    private func answered(_ review: CalReview, _ act: @escaping (CalMerger) async throws -> Void) {
        guard let merger, task == nil else { return }
        plan.reviews.removeAll { $0.id == review.id }
        task = Task {
            do { try await act(merger) } catch { onLog?(error.localizedDescription, "calendar.badge.exclamationmark", true) }
            task = nil
            soon(after: again ? 0 : 1)
            again = false
        }
    }

    // MARK: Sample data for screenshots

    func loadPreviewData(ready: Bool) {
        isOn = true
        phone = LinkedPhone(id: "p", name: "Samsung SM-S721B", key: Data(), pairedAt: Date(), deviceID: "1")
        calendars = [.mac: [CalInfo(id: "a", name: "Home", account: "iCloud", color: "#1BADF8"), CalInfo(id: "b", name: "Family", account: "iCloud", color: "#CC73E1"),
                            CalInfo(id: "c", name: "Birthdays", account: "Other", color: "#8E8E93", writable: false, own: false)],
                     .phone: [CalInfo(id: "g", name: "anna@example.com", account: "anna@example.com", color: "#4285F4"),
                              CalInfo(id: "h", name: "Holidays", account: "anna@example.com", color: "#0B8043", writable: false, own: false)]]
        choice = CalChoice(mac: ["a", "b"], phone: ["g"], macTarget: nil, phoneTarget: "g", approved: !ready)
        let noon = CalTime.day(2026, 12, 24) + 11 * 3_600_000
        func event(_ id: String, _ title: String, _ hours: Int64, _ cal: String) -> CalEvent {
            CalEvent(id: id, cal: cal, title: title, start: noon + hours * 3_600_000, end: noon + (hours + 1) * 3_600_000)
        }
        plan.shared = 126
        plan.copies = [.mac: [event("1", "Dinner with Bob", 7, "g"), event("2", "Train to Utrecht", 24, "g")], .phone: [event("3", "Dentist", 72, "a")]]
        plan.reviews = [CalReview(id: "1", kind: .duplicate(.mac), events: [event("4", "Swimming", 48, "a"), event("5", "Swimming", 48, "b")]),
                        CalReview(id: "2", kind: .maybeSame, events: [event("6", "Haircut", 96, "a"), event("7", "Haircut at Anna's", 96, "g")]),
                        CalReview(id: "3", kind: .clash("x", [.title]), events: [event("8", "Call Bob", 120, "a"), event("9", "Call Ann", 120, "g")])]
        state = ready ? .ready : .upToDate(Date())
    }
}
