import AppKit
import CryptoKit
import QuickLookThumbnailing

/// Lets the paired phone open this Mac's files. The phone's side is link/MacFiles.kt; README.md lists the messages.
/// This is the switch; `MacFolders` decides what the phone can reach, `MacFileSession` answers it.
@MainActor
final class MacFiles: ObservableObject {
    /// The person's choice. Until they made one, the first phone that wants in makes this Mac ask.
    @Published var isOn: Bool {
        didSet {
            guard !isPreview, !choosing else { return }
            decide(isOn)
        }
    }

    /// Tells phones that the choice changed.
    var onChange: (() -> Void)?
    /// Asks the person at this Mac; the answer goes to `decide`. Tests answer by themselves.
    var ask: ((LinkedPhone) -> Void)?

    private let isPreview: Bool
    private let gate = Gate()
    private var choosing = false

    init(preview: Bool) {
        isPreview = preview
        let choice = preview ? true : AppDefaults.store.object(forKey: "phoneOpensFiles") as? Bool
        isOn = choice ?? false
        gate.set(choice)
    }

    /// "on", "off", or "ask" when nobody chose yet.
    var state: String { gate.choice.map { $0 ? "on" : "off" } ?? "ask" }

    func decide(_ on: Bool) {
        choosing = true
        isOn = on
        choosing = false
        AppDefaults.store.set(on, forKey: "phoneOpensFiles")
        gate.set(on)
        onChange?()
    }

    /// The phone's person opened the Mac's files while nobody chose yet.
    func phoneAsks(_ phone: LinkedPhone) {
        if gate.choice == nil { ask?(phone) } else { onChange?() }
    }

    /// For a connection the phone opened. Safe to call from any thread.
    nonisolated func session() -> LinkStream { MacFileSession(gate: gate) }

    /// The choice, readable from every connection's own queue. Turning it off hangs up.
    final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var _choice: Bool?
        private var closers: [ObjectIdentifier: () -> Void] = [:]

        var choice: Bool? { lock.lock(); defer { lock.unlock() }; return _choice }

        func set(_ on: Bool?) {
            lock.lock()
            _choice = on
            let hangUp = on == true ? [] : Array(closers.values)
            lock.unlock()
            hangUp.forEach { $0() }
        }

        func add(_ session: AnyObject, close: @escaping () -> Void) {
            lock.lock(); closers[ObjectIdentifier(session)] = close; lock.unlock()
        }

        func remove(_ session: AnyObject) {
            lock.lock(); closers[ObjectIdentifier(session)] = nil; lock.unlock()
        }
    }
}

struct MacFileError: Error {
    let code: String
    let text: String

    static let notFound = MacFileError(code: "gone", text: "It isn't on the Mac any more")
    static let refused = MacFileError(code: "refused", text: "The phone can't open this")
    static let changed = MacFileError(code: "changed", text: "It changed on the Mac in the meantime")

    /// In words for the phone.
    static func from(_ error: Error) -> MacFileError {
        if let e = error as? MacFileError { return e }
        let e = error as NSError
        let posix = e.domain == NSPOSIXErrorDomain ? e : e.userInfo[NSUnderlyingErrorKey] as? NSError
        if e.domain == NSCocoaErrorDomain, [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(e.code) { return .notFound }
        if let posix, posix.domain == NSPOSIXErrorDomain {
            switch Int32(posix.code) {
            case ENOENT: return .notFound
            // EPERM is macOS's privacy protection, EACCES the file's own permissions.
            case EPERM: return MacFileError(code: "not-allowed", text: "macOS doesn't allow it. On the Mac, open System Settings › Privacy & Security › Files & Folders")
            case ENOSPC: return MacFileError(code: "full", text: "The Mac's disk is full")
            default: break
            }
        }
        return MacFileError(code: "failed", text: e.localizedDescription)
    }
}

/// The part of this Mac that phones can reach: the home folder, iCloud Drive and other disks. Never hidden files,
/// the Library folder (settings and keys are there) or the inside of apps and photo libraries. Paths look like
/// "home/Documents/a.txt"; the first part is one of `roots`.
struct MacFolders {
    struct Root {
        let id: String
        let name: String
        let url: URL
    }

    let roots: [Root]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, disks: Bool = true) {
        var all = [Root(id: "home", name: home.lastPathComponent, url: home)]
        let cloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        if FileManager.default.fileExists(atPath: cloud.path) { all.append(Root(id: "icloud", name: "iCloud Drive", url: cloud)) }
        let keys: [URLResourceKey] = [.volumeUUIDStringKey, .volumeNameKey, .volumeIsLocalKey]
        // Only what macOS itself puts in Volumes: phones' own storage is mounted elsewhere.
        for url in disks ? FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? [] : []
        where url.path.hasPrefix("/Volumes/") {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.volumeIsLocal == true else { continue }
            let name = v.volumeName ?? url.lastPathComponent
            all.append(Root(id: "disk-" + (v.volumeUUIDString ?? name.replacingOccurrences(of: "/", with: ":")), name: name, url: url))
        }
        roots = all
    }

    /// Where a path from the phone really is, after following links. Throws for everything the phone can't have.
    func locate(_ path: String) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let first = parts.first, let root = roots.first(where: { $0.id == first }) else { throw MacFileError.notFound }
        let names = parts.dropFirst()
        guard names.allSatisfy(Self.isPlain) else { throw MacFileError.refused }
        let url = names.reduce(root.url) { $0.appendingPathComponent($1) }
        guard let real = Self.realPath(url.path) else { throw MacFileError.from(NSError(domain: NSPOSIXErrorDomain, code: Int(errno))) }
        try check(real)
        return URL(fileURLWithPath: real)
    }

    /// For something new in a folder.
    func locate(_ name: String, in folder: String) throws -> URL {
        guard Self.isPlain(name), name.utf8.count <= 255 else { throw MacFileError(code: "name", text: "That name can't be used on a Mac") }
        let parent = try locate(folder)
        guard try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw MacFileError.refused }
        let url = parent.appendingPathComponent(name)
        try check(url.path)
        return url
    }

    /// Roots themselves can't be renamed, moved or thrown away.
    func isRoot(_ url: URL) -> Bool { roots.contains { Self.realPath($0.url.path) == url.path } }

    /// macOS's disks usually don't tell capitals apart, so neither does this.
    private func check(_ real: String) throws {
        for root in roots {
            guard let base = Self.realPath(root.url.path), real == base || real.hasPrefix(base + "/") else { continue }
            let names = real.dropFirst(base.count).split(separator: "/").map(String.init)
            guard names.allSatisfy(Self.isPlain) else { continue }
            if root.id == "home", names.first?.caseInsensitiveCompare("Library") == .orderedSame { continue }
            var url = URL(fileURLWithPath: base)
            var fine = true
            for (i, name) in names.enumerated() {
                url.appendPathComponent(name)
                let v = try? url.resourceValues(forKeys: [.isHiddenKey, .isPackageKey])
                if v?.isHidden == true || (v?.isPackage == true && i < names.count - 1) { fine = false }
            }
            if fine { return }
        }
        throw MacFileError.refused
    }

    private static func isPlain(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
    }

    private static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }
}

/// Answers one connection from the phone, one request after the other. Disks can be slow, so it has a queue of its own.
final class MacFileSession: LinkStream, @unchecked Sendable {
    private static let maxRead = 512 * 1024
    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey, .isWritableKey]

    private let gate: MacFiles.Gate
    private let queue = DispatchQueue(label: "dropdroid.files", qos: .userInitiated)
    private var send: ((LinkMessage, (() -> Void)?) -> Void)?
    /// The file being read stays open between pieces.
    private var reading: (path: String, handle: FileHandle)?
    private var upload: Upload?
    /// Looking for disks takes a moment, too long to do it for every piece of a file.
    private var known: (folders: MacFolders, at: Date)?

    /// A file on its way from the phone. It's written next to nothing: only once all of it is here and
    /// proves to be right does it take the place of the original, in one step.
    private struct Upload {
        let folder: URL
        let part: URL
        let handle: FileHandle
        var hash = SHA256()
        var size: Int64 = 0
    }

    init(gate: MacFiles.Gate) { self.gate = gate }

    func opened(send: @escaping (LinkMessage, (() -> Void)?) -> Void, close: @escaping () -> Void) {
        gate.add(self, close: close)
        queue.async { self.send = send }
    }

    func received(_ message: LinkMessage) {
        queue.async { self.answer(message) }
    }

    func closed() {
        gate.remove(self)
        queue.async {
            self.send = nil
            try? self.reading?.handle.close()
            self.reading = nil
            self.dropUpload()
        }
    }

    private func answer(_ m: LinkMessage) {
        guard send != nil else { return }
        do {
            guard gate.choice == true else {
                throw gate.choice == nil ? MacFileError(code: "ask", text: "Allow it on your Mac first")
                    : MacFileError(code: "off", text: "Opening files from the phone is turned off on your Mac")
            }
            let (header, payload) = try handle(m, folders(fresh: m.type == "roots"))
            send?(LinkMessage(header.merging(["t": "ok"]) { a, _ in a }, payload: payload), nil)
        } catch {
            let e = MacFileError.from(error)
            send?(LinkMessage(["t": "error", "code": e.code, "error": e.text]), nil)
        }
    }

    private func folders(fresh: Bool) -> MacFolders {
        if !fresh, let known, Date().timeIntervalSince(known.at) < 5 { return known.folders }
        let found = MacFolders()
        known = (found, Date())
        return found
    }

    private func handle(_ m: LinkMessage, _ folders: MacFolders) throws -> ([String: Any], Data) {
        let fm = FileManager.default
        func text(_ key: String) -> String { m.header[key] as? String ?? "" }
        func number(_ key: String) -> Int64? { (m.header[key] as? NSNumber)?.int64Value }
        let path = text("path")

        switch m.type {
        case "roots":
            return (["roots": folders.roots.map { root -> [String: Any] in
                let v = try? root.url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeIsReadOnlyKey])
                return ["path": root.id, "name": root.name, "free": Int64(v?.volumeAvailableCapacity ?? 0), "write": v?.volumeIsReadOnly != true]
            }], Data())

        case "list":
            let folder = try folders.locate(path)
            guard try folder.resourceValues(forKeys: [.isPackageKey]).isPackage != true else { throw MacFileError.refused }
            let all = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(Self.keys), options: .skipsHiddenFiles)
            let library = path == "home" ? "Library" : nil
            let items = all.prefix(20_000).compactMap { url -> [String: Any]? in
                let name = url.lastPathComponent
                guard name != library else { return nil }
                return try? describe(url, name: name, path: path + "/" + name, folders)
            }
            return (["count": items.count], try JSONSerialization.data(withJSONObject: items))

        case "stat":
            return (["item": try describe(try folders.locate(path), name: (path as NSString).lastPathComponent, path: path, folders)], Data())

        case "read":
            let rev = m.header["rev"] as? String
            // One that's replaced meanwhile keeps its old contents while it's open, so a copy is never half and half.
            if reading?.path != path || rev == nil || (try? Self.status(reading!.handle)).map(Self.revision) != rev {
                try? reading?.handle.close()
                reading = nil
                let url = try folders.locate(path)
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw MacFileError.refused }
                reading = (path, try FileHandle(forReadingFrom: url))
            }
            let file = reading!.handle
            let s = try Self.status(file)
            if let rev, rev != Self.revision(s) { throw MacFileError.changed }
            try file.seek(toOffset: UInt64(max(0, number("at") ?? 0)))
            let data = try file.read(upToCount: Int(min(max(1, number("n") ?? 0), Int64(Self.maxRead)))) ?? Data()
            return (["rev": Self.revision(s), "size": Int64(s.st_size)], data)

        case "thumb":
            return ([:], try thumbnail(try folders.locate(path), min(1024, max(32, number("px") ?? 256))))

        case "write-begin":
            dropUpload()
            // Refused now rather than after everything was sent.
            let near = try text("name").isEmpty ? existingOrNew(path, folders) : folders.locate(text("name"), in: path)
            guard fm.isWritableFile(atPath: near.deletingLastPathComponent().path) else { throw MacFileError(code: "read-only", text: "The Mac can't save in this folder") }
            // On the same disk as where it's going, so taking its place is one step.
            let folder = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: near, create: true)
            let part = folder.appendingPathComponent("part")
            guard fm.createFile(atPath: part.path, contents: nil) else { throw MacFileError(code: "failed", text: "The Mac can't write to its disk") }
            upload = Upload(folder: folder, part: part, handle: try FileHandle(forWritingTo: part))
            return ([:], Data())

        case "write":
            guard upload != nil else { throw MacFileError(code: "failed", text: "Nothing was started") }
            do { try upload!.handle.write(contentsOf: m.payload) } catch { dropUpload(); throw error }
            upload!.hash.update(data: m.payload)
            upload!.size += Int64(m.payload.count)
            return ([:], Data())

        case "write-end":
            guard let done = upload else { throw MacFileError(code: "failed", text: "Nothing was sent") }
            defer { dropUpload() }
            let sum = done.hash.finalize().map { String(format: "%02x", $0) }.joined()
            guard done.size == number("size"), sum == text("sha") else { throw MacFileError(code: "incomplete", text: "The file arrived incomplete") }
            try done.handle.synchronize()
            try done.handle.close()
            let (saved, conflict) = text("name").isEmpty
                ? try replace(path, with: done.part, expected: m.header["rev"] as? String, folders)
                : (try add(done.part, at: folders.locate(text("name"), in: path)), false)
            let parent = text("name").isEmpty ? (path as NSString).deletingLastPathComponent : path
            let name = saved.lastPathComponent
            return (["item": try describe(saved, name: name, path: parent + "/" + name, folders), "conflict": conflict], Data())

        case "mkdir":
            let url = SyncService.uniqueURL(in: try folders.locate(path), name: try folders.locate(text("name"), in: path).lastPathComponent)
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            return (["item": try describe(url, name: url.lastPathComponent, path: path + "/" + url.lastPathComponent, folders)], Data())

        case "move":
            // A new name, another folder, or both.
            let url = try folders.locate(path)
            guard !folders.isRoot(url) else { throw MacFileError.refused }
            let parent = text("to").isEmpty ? (path as NSString).deletingLastPathComponent : text("to")
            let target = try folders.locate(text("name").isEmpty ? url.lastPathComponent : text("name"), in: parent)
            // Other capitals are the same file to most disks, and fine.
            let same = target.path.compare(url.path, options: .caseInsensitive) == .orderedSame
            guard same || !fm.fileExists(atPath: target.path) else { throw MacFileError(code: "exists", text: "There's already something with that name") }
            try fm.moveItem(at: url, to: target)
            return (["item": try describe(target, name: target.lastPathComponent, path: parent + "/" + target.lastPathComponent, folders)], Data())

        case "trash":
            let url = try folders.locate(path)
            guard !folders.isRoot(url) else { throw MacFileError.refused }
            do { try fm.trashItem(at: url, resultingItemURL: nil) } catch {
                let e = MacFileError.from(error)
                // Some disks have no Trash. Nothing is deleted for good from here.
                throw e.code == "failed" ? MacFileError(code: "no-trash", text: "The Mac couldn't move it to the Trash") : e
            }
            return ([:], Data())

        default: throw MacFileError(code: "unknown", text: "Update DroidDrop on your Mac first")
        }
    }

    // MARK: Saving

    /// A file that was edited but isn't there any more is simply made again.
    private func existingOrNew(_ path: String, _ folders: MacFolders) throws -> URL {
        do { return try folders.locate(path) } catch let e as MacFileError where e.code == "gone" {
            return try folders.locate((path as NSString).lastPathComponent, in: (path as NSString).deletingLastPathComponent)
        }
    }

    /// Puts an edited file in the place of the original. If that changed since the phone read it, both are kept.
    private func replace(_ path: String, with part: URL, expected: String?, _ folders: MacFolders) throws -> (URL, conflict: Bool) {
        let target = try existingOrNew(path, folders)
        guard FileManager.default.fileExists(atPath: target.path) else { return (try place(part, at: target), false) }
        guard try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw MacFileError.refused }
        guard FileManager.default.isWritableFile(atPath: target.path) else { throw MacFileError(code: "read-only", text: "This file can't be changed") }
        var result: Result<(URL, Bool), Error> = .failure(MacFileError(code: "failed", text: "The Mac couldn't save it"))
        var failure: NSError?
        // Tells apps that have it open, and iCloud, that it's being replaced.
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &failure) { url in
            result = Result {
                guard let expected, Self.revision(at: url) == expected else {
                    // The phone may have missed the answer the first time.
                    if FileManager.default.contentsEqual(atPath: url.path, andPath: part.path) { return (url, false) }
                    let name = url.deletingPathExtension().lastPathComponent + " (from phone)"
                    let ext = url.pathExtension
                    return (try place(part, at: url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? name : name + "." + ext)), true)
                }
                // What it was stays under File › Revert To in Mac apps. Not every disk can do that.
                _ = try? NSFileVersion.addOfItem(at: url, withContentsOf: url)
                // Keeps the original's date of creation, tags and permissions.
                return (try FileManager.default.replaceItemAt(url, withItemAt: part) ?? url, false)
            }
        }
        if let failure { throw failure }
        return try result.get()
    }

    /// A new file from the phone. If it's there already, the phone missed the answer the first time.
    private func add(_ part: URL, at url: URL) throws -> URL {
        FileManager.default.contentsEqual(atPath: url.path, andPath: part.path) ? url : try place(part, at: url)
    }

    /// Never over something else: "Photo.jpg" becomes "Photo (2).jpg" when it's taken.
    private func place(_ part: URL, at url: URL) throws -> URL {
        let target = SyncService.uniqueURL(in: url.deletingLastPathComponent(), name: url.lastPathComponent)
        try FileManager.default.moveItem(at: part, to: target)
        return target
    }

    private func dropUpload() {
        guard let u = upload else { return }
        upload = nil
        try? u.handle.close()
        try? FileManager.default.removeItem(at: u.folder)
    }

    // MARK: Describing

    private func describe(_ url: URL, name: String, path: String, _ folders: MacFolders) throws -> [String: Any] {
        let isLink = (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
        // A link is shown as what it leads to, and not at all when that's off limits.
        var real = isLink ? try folders.locate(path) : url
        real.removeAllCachedResourceValues()
        let v = try real.resourceValues(forKeys: Self.keys)
        if v.isHidden == true, !folders.isRoot(real) { throw MacFileError.refused }
        var item: [String: Any] = ["name": name, "path": path, "modified": Int64((v.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000),
                                   "write": v.isWritable == true]
        if v.isPackage == true { item["kind"] = "package" } else if v.isDirectory == true { item["kind"] = "folder" } else {
            item["kind"] = "file"
            item["size"] = Int64(v.fileSize ?? 0)
            item["rev"] = Self.revision(at: real)
        }
        return item
    }

    /// Changes whenever the file does.
    private static func revision(_ s: stat) -> String { "\(s.st_ino)-\(s.st_size)-\(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)" }

    private static func status(_ file: FileHandle) throws -> stat {
        var s = Darwin.stat()
        guard fstat(file.fileDescriptor, &s) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return s
    }

    private static func revision(at url: URL) -> String? {
        var s = Darwin.stat()
        return lstat(url.path, &s) == 0 ? revision(s) : nil // links were followed already
    }

    /// The picture Finder shows for it, as JPEG.
    private func thumbnail(_ url: URL, _ px: Int64) throws -> Data {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: Double(px), height: Double(px)), scale: 1, representationTypes: .thumbnail)
        let done = DispatchSemaphore(value: 0)
        var image: CGImage?
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { picture, _ in image = picture?.cgImage; done.signal() }
        guard done.wait(timeout: .now() + 15) == .success else {
            QLThumbnailGenerator.shared.cancel(request)
            throw MacFileError(code: "no-picture", text: "No picture")
        }
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
        else { throw MacFileError(code: "no-picture", text: "No picture") }
        return data
    }
}
