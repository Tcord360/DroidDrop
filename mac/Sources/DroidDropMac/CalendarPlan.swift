// What it takes to show the Mac's and the phone's events on both, worked out from what's in the two
// calendars now and what was there last time. Nothing here touches a calendar; CalendarMerger does.
//
// The rules:
// - Nothing is deleted. An event that was deleted on one side stays on the other, and doesn't come back.
// - An event that was changed on one side changes on the other. Changed on both: the person picks.
// - Events with other people in them are copied without those people, and never written to afterwards,
//   so nobody gets an invitation, an update or an answer because of this.
// - Something that looks like a duplicate is for the person to decide.

import Foundation

enum CalSide: String, Codable, CaseIterable {
    case mac, phone
    var other: CalSide { self == .mac ? .phone : .mac }
}

struct CalInfo: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var account: String
    /// "#RRGGBB"
    var color = ""
    var writable = true
    /// Whether it's the person's own, rather than someone else's, holidays or birthdays.
    var own = true
    /// Only on that device, not in an online account.
    var local = false
}

extension CalInfo {
    /// Fields that a phone leaves out have their standard value.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ standard: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? standard }
        self.init(id: try c.decode(String.self, forKey: .id), name: try get(.name, ""), account: try get(.account, ""), color: try get(.color, ""),
                  writable: try get(.writable, true), own: try get(.own, true), local: try get(.local, false))
    }
}

struct CalEvent: Codable, Equatable, Identifiable {
    var id: String
    /// The same everywhere for one event in one online account; empty when unknown.
    var uid = ""
    var cal: String
    var title: String
    var place = ""
    var notes = ""
    var allDay = false
    /// See CalTime. The end isn't part of the event.
    var start: Int64
    var end: Int64
    var zone = "UTC"
    /// RRULE, empty when it doesn't repeat, "?" when it repeats in a way that can't be copied.
    var rule = ""
    /// When it repeats: each start within the window that was read.
    var dates: [Int64] = []
    /// When it repeats: the starts of times that were moved or changed on their own. Those are events by themselves here.
    var moved: [Int64] = []
    /// Alerts, in minutes before the start. Only used for new copies.
    var alerts: [Int] = []
    /// Other people are invited.
    var people = false
    /// Cancelled, or an invitation the person declined.
    var off = false

    var repeats: Bool { !rule.isEmpty }
}

extension CalEvent {
    /// Fields that a phone leaves out have their standard value.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ standard: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? standard }
        self.init(id: try c.decode(String.self, forKey: .id), uid: try get(.uid, ""), cal: try c.decode(String.self, forKey: .cal),
                  title: try get(.title, ""), place: try get(.place, ""), notes: try get(.notes, ""), allDay: try get(.allDay, false),
                  start: try c.decode(Int64.self, forKey: .start), end: try c.decode(Int64.self, forKey: .end), zone: try get(.zone, "UTC"),
                  rule: try get(.rule, ""), dates: try get(.dates, []), moved: try get(.moved, []), alerts: try get(.alerts, []),
                  people: try get(.people, false), off: try get(.off, false))
    }
}

/// The parts that are kept the same on both sides.
enum CalField: String, Codable, CaseIterable {
    case title, place, notes, when

    func same(_ a: CalEvent, _ b: CalEvent) -> Bool {
        switch self {
        case .title: return CalText.plain(a.title) == CalText.plain(b.title)
        case .place: return CalText.plain(a.place) == CalText.plain(b.place)
        case .notes: return CalText.plain(CalText.withoutHTML(a.notes)) == CalText.plain(CalText.withoutHTML(b.notes))
        case .when:
            guard a.allDay == b.allDay, a.start == b.start, a.end == b.end, a.repeats == b.repeats else { return false }
            guard a.repeats, let x = RepeatRule(a.rule), let y = RepeatRule(b.rule) else { return a.rule == b.rule }
            return x.canonical(start: a.start, zone: a.zone, allDay: a.allDay) == y.canonical(start: b.start, zone: b.zone, allDay: b.allDay)
                && x.endsLike(y)
        }
    }

    func copy(from a: CalEvent, to b: inout CalEvent) {
        switch self {
        case .title: b.title = a.title
        case .place: b.place = a.place
        case .notes: b.notes = a.notes
        case .when: b.allDay = a.allDay; b.start = a.start; b.end = a.end; b.zone = a.zone; b.rule = a.rule
        }
    }
}

enum CalText {
    static func plain(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Google puts HTML in notes when they have links or bold text.
    static func withoutHTML(_ text: String) -> String {
        guard text.contains("<") || text.contains("&") else { return text }
        var t = text.replacingOccurrences(of: "<br[^>]*>|</p>|</li>|</div>", with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "</?[a-zA-Z][^>]*>", with: "", options: .regularExpression)
        for (code, sign) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: code, with: sign)
        }
        return t
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    /// Whether two titles could be the same thing: "Dentist" and "Dentist appointment".
    static func alike(_ a: String, _ b: String) -> Bool {
        let x = words(a), y = words(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        let shared = x.intersection(y).count
        return shared == min(x.count, y.count) || shared * 2 >= x.union(y).count
    }
}

/// Two events that belong together, and how each looked when they were last made equal.
struct CalLink: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var mac: CalEvent
    var phone: CalEvent
    /// The side it was deleted on. It stays on the other.
    var gone: CalSide?
    /// When this app changed one of them, in ms, to notice when two apps keep undoing each other.
    var writes: [Int64] = []

    subscript(side: CalSide) -> CalEvent {
        get { side == .mac ? mac : phone }
        set { if side == .mac { mac = newValue } else { phone = newValue } }
    }
}

/// What the person chose.
struct CalChoice: Codable, Equatable {
    var mac: Set<String> = []
    var phone: Set<String> = []
    /// Where copies go; nil for a new calendar.
    var macTarget: String?
    var phoneTarget: String?
    /// They looked at what the merge will do and agreed. Asked again after another choice.
    var approved = false

    func calendars(_ side: CalSide) -> Set<String> { side == .mac ? mac : phone }
    func target(_ side: CalSide) -> String? { side == .mac ? macTarget : phoneTarget }
    func takesPart(_ event: CalEvent, on side: CalSide) -> Bool { calendars(side).contains(event.cal) || target(side) == event.cal }
}

/// What this app remembers about one phone.
struct CalMemory: Codable, Equatable {
    var choice: CalChoice?
    var links: [CalLink] = []
    /// Answers: pairs that aren't the same event, and duplicates to keep (CalReview.id).
    var settled: Set<String> = []
}

/// Something only the person can decide.
struct CalReview: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Twice on one side.
        case duplicate(CalSide)
        /// One on each side, not quite equal.
        case maybeSame
        /// The same field changed on both sides. The link's id.
        case clash(String, [CalField])
    }
    let id: String
    let kind: Kind
    /// For one on each side: the Mac's, then the phone's.
    let events: [CalEvent]
}

struct CalPlan {
    struct Change {
        let link: String
        let side: CalSide
        let fields: [CalField]
        /// How it should become.
        let event: CalEvent
        /// Times to take out, because they were moved and are events by themselves now.
        var without: [Int64] = []
        /// Events on the other side that take the place of what this takes out. They have to be on this side first.
        var needs: [String] = []
    }
    /// To add to the Mac, and to the phone.
    var copies: [CalSide: [CalEvent]] = [.mac: [], .phone: []]
    var changes: [Change] = []
    var reviews: [CalReview] = []
    var links: [CalLink] = []
    /// On both already.
    var shared = 0
    /// Deleted on one side, still on the other.
    var kept = 0
    /// Repeat in a way that can't be copied.
    var impossible: [CalEvent] = []
    /// Links that were changed so often that something else must be changing them back.
    var restless = 0

    var isEmpty: Bool { copies.values.allSatisfy(\.isEmpty) && changes.isEmpty }
}

/// Which of the Mac's calendars are the same online calendar as one on the phone, because the Mac has that account too.
enum CalMirrors {
    static func find(mac: [CalEvent], phone: [CalEvent]) -> [String: String] {
        let there = Dictionary(phone.filter { !$0.uid.isEmpty }.map { ($0.uid, $0.cal) }, uniquingKeysWith: { a, _ in a })
        var found: [String: String] = [:]
        for e in mac where !e.uid.isEmpty { if let cal = there[e.uid] { found[e.cal] = cal } }
        return found
    }
}

struct CalPlanner {
    var mac: [CalEvent]
    var phone: [CalEvent]
    var memory: CalMemory
    /// Calendars that can be changed.
    var writable: [CalSide: Set<String>]
    var now = Int64(Date().timeIntervalSince1970 * 1000)

    static func key(_ e: CalEvent) -> String {
        let rule = e.repeats ? RepeatRule(e.rule)?.canonical(start: e.start, zone: e.zone, allDay: e.allDay) ?? "?" : ""
        return "\(CalText.plain(e.title).lowercased())|\(e.allDay)|\(e.start)|\(e.end)|\(rule)"
    }

    static func isRestless(_ link: CalLink, now: Int64) -> Bool { link.writes.filter { now - $0 < CalTime.dayMs }.count >= 8 }

    func plan() -> CalPlan {
        var plan = CalPlan()
        guard let choice = memory.choice else { return plan }
        let all: [CalSide: [CalEvent]] = [.mac: mac, .phone: phone]
        let byID = all.mapValues { Dictionary($0.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        let byUID = all.mapValues { Dictionary($0.filter { !$0.uid.isEmpty }.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a }) }

        // Pairs from before. An event can get another id, for example when an account is added again.
        var used: [CalSide: Set<String>] = [.mac: [], .phone: []]
        var links: [CalLink] = [], found: [String: [CalSide: CalEvent]] = [:]
        for var link in memory.links {
            var here: [CalSide: CalEvent] = [:]
            for side in CalSide.allCases {
                let old = link[side]
                guard let e = byID[side]![old.id] ?? (old.uid.isEmpty ? nil : byUID[side]![old.uid]), !used[side]!.contains(e.id) else { continue }
                here[side] = e
                link[side].id = e.id; link[side].uid = e.uid; link[side].cal = e.cal
            }
            guard !here.isEmpty else { continue }
            for (side, e) in here { used[side]!.insert(e.id) }
            link.gone = here.count == 2 ? nil : here[.mac] == nil ? .mac : .phone
            found[link.id] = here
            links.append(link)
        }

        // The same online calendar on both: its events are there already, and the account keeps them equal.
        var mirrored: [CalSide: Set<String>] = [.mac: [], .phone: []]
        for m in mac where !m.uid.isEmpty {
            guard let p = byUID[.phone]![m.uid] else { continue }
            mirrored[.mac]!.insert(m.id); mirrored[.phone]!.insert(p.id)
        }

        func free(_ side: CalSide) -> [CalEvent] {
            all[side]!.filter { choice.calendars(side).contains($0.cal) && !$0.off && !used[side]!.contains($0.id) && !mirrored[side]!.contains($0.id) }
        }

        // Equal events that were on both all along belong together.
        // So does one whose other half was deleted and came back, or moved to another calendar.
        var waiting: [CalSide: [String: [CalEvent]]] = [:]
        for side in CalSide.allCases { waiting[side] = Dictionary(grouping: free(side), by: Self.key) }
        for (i, link) in links.enumerated() {
            guard let gone = link.gone, let left = found[link.id]?[gone.other], let back = waiting[gone]![Self.key(left)]?.first else { continue }
            waiting[gone]![Self.key(left)]!.removeFirst()
            links[i][gone] = back; links[i][gone.other] = left; links[i].gone = nil
            found[link.id]![gone] = back
            used[gone]!.insert(back.id)
        }
        for m in free(.mac) {
            let key = Self.key(m)
            guard let p = waiting[.phone]![key]?.first(where: { CalField.when.same(m, $0) && !used[.phone]!.contains($0.id) }) else { continue }
            waiting[.phone]![key]!.removeAll { $0.id == p.id }
            let link = CalLink(mac: m, phone: p)
            links.append(link)
            found[link.id] = [.mac: m, .phone: p]
            used[.mac]!.insert(m.id); used[.phone]!.insert(p.id)
        }

        // Twice on one side.
        for side in CalSide.allCases {
            let shown = all[side]!.filter { choice.takesPart($0, on: side) && !$0.off }
            for (key, group) in Dictionary(grouping: shown, by: Self.key).sorted(by: { $0.value[0].start < $1.value[0].start })
            where group.count > 1 && group.contains(where: { mayWrite($0, side) }) {
                let id = "twice|\(side.rawValue)|\(key)|\(group.count)"
                if !memory.settled.contains(id) { plan.reviews.append(CalReview(id: id, kind: .duplicate(side), events: group)) }
            }
        }

        // What's left is on one side only, unless something equal is on the other after all.
        let keys = all.mapValues { Set($0.filter { !$0.off }.map(Self.key)) }
        var fresh: [CalSide: [CalEvent]] = [:]
        for side in CalSide.allCases {
            var taken = keys[side.other]!.union(all[side]!.filter { used[side]!.contains($0.id) }.map(Self.key))
            fresh[side] = free(side).filter { taken.insert(Self.key($0)).inserted }
        }
        let starts = Dictionary(grouping: fresh[.phone]!, by: \.start)
        var held: [CalSide: Set<String>] = [.mac: [], .phone: []]
        for m in fresh[.mac]! {
            for p in starts[m.start] ?? [] where m.allDay == p.allDay && CalText.alike(m.title, p.title) && !held[.phone]!.contains(p.id) {
                let id = "same|\(Self.key(m))|\(Self.key(p))"
                if memory.settled.contains(id) { continue }
                held[.mac]!.insert(m.id); held[.phone]!.insert(p.id)
                plan.reviews.append(CalReview(id: id, kind: .maybeSame, events: [m, p]))
                break
            }
        }
        for side in CalSide.allCases {
            for e in fresh[side]! where !held[side]!.contains(e.id) {
                if e.repeats && RepeatRule(e.rule) == nil { plan.impossible.append(e) } else { plan.copies[side.other]!.append(e) }
            }
        }

        // Changes since last time.
        for i in links.indices {
            let link = links[i]
            guard let m = found[link.id]?[.mac], let p = found[link.id]?[.phone] else { plan.kept += 1; continue }
            plan.shared += 1
            let now = [CalSide.mac: m, .phone: p]
            guard choice.takesPart(m, on: .mac), choice.takesPart(p, on: .phone) else { continue }
            if Self.isRestless(link, now: self.now) { plan.restless += 1; continue }
            var clash: [CalField] = []
            var fields: [CalSide: [CalField]] = [.mac: [], .phone: []]
            var follows: [CalSide: [String]] = [.mac: [], .phone: []]
            for field in CalField.allCases {
                let changed = CalSide.allCases.filter { !field.same(now[$0]!, link[$0]) }
                if changed.isEmpty { continue }
                if field.same(m, p) {
                    field.copy(from: m, to: &links[i].mac); field.copy(from: p, to: &links[i].phone)
                } else if changed.count == 2 {
                    clash.append(field)
                } else if field == .when, isShorter(now[changed[0]]!, than: link[changed[0]]) {
                    // "This and all future events" ends the old one early, and a new one goes on from there.
                    let next = continuations(of: now[changed[0]]!, before: link[changed[0]], in: fresh[changed[0]]!)
                    if next.isEmpty {
                        // The last days were deleted: they stay on the other side.
                        field.copy(from: now[changed[0]]!, to: &links[i][changed[0]])
                    } else {
                        fields[changed[0].other]!.append(field)
                        follows[changed[0].other]! += next
                    }
                } else {
                    fields[changed[0].other]!.append(field)
                }
            }
            if !clash.isEmpty, mayWrite(m, .mac) || mayWrite(p, .phone) {
                plan.reviews.append(CalReview(id: "clash|\(link.id)", kind: .clash(link.id, clash), events: [m, p]))
            }
            for side in CalSide.allCases where mayWrite(now[side]!, side) {
                let from = now[side.other]!, target = now[side]!
                var event = target
                for field in fields[side]! { field.copy(from: from, to: &event) }
                let moved = Set(from.moved).subtracting(link[side.other].moved).intersection(target.dates)
                // Only once the moved ones are events on this side too.
                let singles = moved.isEmpty ? [] : all[side.other]!.filter { !$0.repeats && $0.id.hasPrefix(from.id + "/") }
                if fields[side]!.isEmpty && moved.isEmpty { continue }
                plan.changes.append(.init(link: link.id, side: side, fields: fields[side]!, event: event, without: moved.sorted(), needs: singles.map(\.id) + follows[side]!))
            }
        }
        plan.links = links
        return plan
    }

    /// Writing to an event with other people in it could send them mail.
    func mayWrite(_ e: CalEvent, _ side: CalSide) -> Bool { !e.people && !e.off && writable[side]!.contains(e.cal) }

    private func isShorter(_ e: CalEvent, than before: CalEvent) -> Bool {
        guard before.repeats else { return false }
        guard let now = RepeatRule(e.rule), let then = RepeatRule(before.rule) else { return !e.repeats }
        return now.isShorter(than: then)
    }

    private func continuations(of e: CalEvent, before: CalEvent, in fresh: [CalEvent]) -> [String] {
        guard let end = RepeatRule(e.rule)?.until ?? e.dates.last ?? (e.repeats ? nil : e.start) else { return [] }
        return fresh.filter {
            $0.cal == e.cal && $0.start > end - CalTime.dayMs && $0.start <= end + 370 * CalTime.dayMs
                && (CalText.alike($0.title, before.title) || ($0.end - $0.start == before.end - before.start && $0.repeats))
        }.map(\.id)
    }
}
