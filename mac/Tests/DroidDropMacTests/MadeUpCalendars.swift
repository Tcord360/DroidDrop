import Foundation
#if !PROGRAM // the test programs have the app's sources in them
@testable import DroidDropMac
#endif

/// Calendars that only exist here. Weekly and daily events repeat like in a real one.
final class MadeUpCalendars: CalStore {
    let side: String
    var list: [CalInfo]
    var events: [String: CalEvent] = [:]
    /// Times taken out of a repeating event.
    var cut: [String: Set<Int64>] = [:]
    var removed: [String] = []
    var writes = 0
    /// The connection is lost after this many writes, before the answer comes.
    var dropsAfter: Int?
    /// Rewrites what's saved, like an online account does.
    var tidy: (inout CalEvent) -> Void = { _ in }
    private var next = 1

    init(_ side: String, _ calendars: [CalInfo]) { self.side = side; list = calendars }

    @discardableResult
    func put(_ title: String, _ start: Int64, minutes: Int64 = 60, cal: String? = nil, change: (inout CalEvent) -> Void = { _ in }) -> String {
        var e = CalEvent(id: "\(side)\(next)", cal: cal ?? list[0].id, title: title, start: start, end: start + minutes * 60_000)
        next += 1
        change(&e)
        events[e.id] = e
        return e.id
    }

    private func expanded(_ e: CalEvent, _ window: CalWindow) -> CalEvent {
        var e = e
        guard let rule = RepeatRule(e.rule) else { return e }
        let step = CalTime.dayMs * (rule.parts["FREQ"] == "DAILY" ? 1 : 7)
        var at = e.start, n = 0
        e.dates = []
        while at < window.to, at <= rule.until ?? .max, n < rule.parts["COUNT"].flatMap({ Int($0) }) ?? .max {
            if at >= window.from, cut[e.id]?.contains(at) != true { e.dates.append(at) }
            at += step; n += 1
        }
        return e
    }

    func calendars() async throws -> [CalInfo] { list }
    func events(in window: CalWindow, ids: [String]) async throws -> [CalEvent] {
        events.values.map { expanded($0, window) }.filter { $0.repeats || ids.contains($0.id) || ($0.start < window.to && $0.end > window.from) }.sorted { $0.id < $1.id }
    }
    private func wrote() throws {
        writes += 1
        if let limit = dropsAfter, writes > limit { throw CalError(text: "lost", isLost: true) }
    }
    func add(_ event: CalEvent, to calendar: String, window: CalWindow) async throws -> CalEvent {
        var e = event
        e.id = "\(side)\(next)"; next += 1
        e.cal = calendar; e.uid = ""; e.people = false; e.moved = []
        tidy(&e)
        events[e.id] = e
        if e.repeats { cut[e.id] = Set(expanded(e, window).dates).subtracting(event.dates) }
        try wrote()
        return expanded(e, window)
    }
    func change(_ event: CalEvent, fields: [CalField], without: [Int64], window: CalWindow) async throws -> CalEvent {
        guard var e = events[event.id] else { throw CalError(text: "gone") }
        precondition(!e.people, "wrote to an event with other people in it")
        for f in fields { f.copy(from: event, to: &e) }
        tidy(&e)
        events[e.id] = e
        cut[e.id, default: []].formUnion(without)
        try wrote()
        return expanded(e, window)
    }
    func remove(_ event: CalEvent) async throws {
        precondition(!events[event.id]!.people)
        events[event.id] = nil; removed.append(event.id)
    }
    func makeCalendar(named name: String) async throws -> CalInfo {
        list.append(CalInfo(id: "\(side)-new", name: name, account: side)); return list.last!
    }
    var titles: [String] { events.values.map(\.title).sorted() }
}
