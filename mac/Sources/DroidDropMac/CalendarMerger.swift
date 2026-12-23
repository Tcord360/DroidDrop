// Carries out a CalPlan on two calendar stores: the Mac's (MacCalendars) and the phone's
// (PhoneCalendars.kt, over the connection). The tests put made-up calendars in their place.

import Foundation

struct CalWindow: Equatable {
    var from: Int64
    var to: Int64

    /// A year back and two years ahead. Events outside it stay where they are.
    static func around(_ now: Date = Date()) -> CalWindow {
        let today = CalTime.day(of: now)
        return CalWindow(from: today - 365 * CalTime.dayMs, to: today + 730 * CalTime.dayMs)
    }
}

struct CalError: LocalizedError {
    let text: String
    /// Nothing else will work now either.
    var isLost = false
    var errorDescription: String? { text }
}

protocol CalStore {
    func calendars() async throws -> [CalInfo]
    /// Everything in all calendars within the window, and the events with these ids wherever they are.
    func events(in window: CalWindow, ids: [String]) async throws -> [CalEvent]
    /// Adds a copy. When it repeats, only on the days in `dates`. Returns it as it's kept there.
    func add(_ event: CalEvent, to calendar: String, window: CalWindow) async throws -> CalEvent
    /// Changes these fields, and takes the event out at the times in `without`.
    func change(_ event: CalEvent, fields: [CalField], without: [Int64], window: CalWindow) async throws -> CalEvent
    /// Only when it still is this event.
    func remove(_ event: CalEvent) async throws
    func makeCalendar(named name: String) async throws -> CalInfo
}

struct CalSnapshot {
    var window: CalWindow
    var calendars: [CalSide: [CalInfo]]
    var events: [CalSide: [CalEvent]]
}

struct CalResult: Equatable {
    var added: [CalSide: Int] = [.mac: 0, .phone: 0]
    var changed = 0
    var problems: [String] = []
}

@MainActor
final class CalMerger {
    /// More than this at once, after the first merge, is asked first.
    static let many = 40

    let mac: CalStore
    let phone: CalStore
    private(set) var memory: CalMemory
    /// Called while it works too, so little is forgotten when the app stops halfway.
    private let save: (CalMemory) -> Void

    init(mac: CalStore, phone: CalStore, memory: CalMemory, save: @escaping (CalMemory) -> Void) {
        self.mac = mac
        self.phone = phone
        self.memory = memory
        self.save = save
    }

    func store(_ side: CalSide) -> CalStore { side == .mac ? mac : phone }

    func update(_ change: (inout CalMemory) -> Void) {
        change(&memory)
        // A first merge has many steps, and what's lost of them is found again by comparing.
        if isBusy, Date().timeIntervalSince(saved) < 2 { return }
        saved = Date()
        save(memory)
    }
    private var isBusy = false
    private var saved = Date.distantPast

    func read(_ window: CalWindow = .around()) async throws -> CalSnapshot {
        var calendars: [CalSide: [CalInfo]] = [:], events: [CalSide: [CalEvent]] = [:]
        for side in CalSide.allCases {
            calendars[side] = try await store(side).calendars()
            let known = Set(calendars[side]!.map(\.id))
            events[side] = try await store(side).events(in: window, ids: memory.links.map { $0[side].id }).filter { known.contains($0.cal) }
        }
        return CalSnapshot(window: window, calendars: calendars, events: events)
    }

    func plan(_ now: CalSnapshot) -> CalPlan {
        planner(now).plan()
    }

    private func planner(_ now: CalSnapshot) -> CalPlanner {
        CalPlanner(mac: now.events[.mac]!, phone: now.events[.phone]!, memory: memory,
                   writable: now.calendars.mapValues { Set($0.filter(\.writable).map(\.id)) })
    }

    /// The calendar for copies on this side, made if the person asked for a new one.
    private func target(_ side: CalSide, _ now: CalSnapshot, named name: String) async throws -> String {
        if let id = memory.choice?.target(side) {
            guard now.calendars[side]!.contains(where: { $0.id == id && $0.writable }) else {
                throw CalError(text: "The calendar for copies on the \(side == .mac ? "Mac" : "phone") is gone. Choose another one.")
            }
            return id
        }
        let made = try await store(side).makeCalendar(named: name)
        update {
            if side == .mac { $0.choice?.macTarget = made.id; $0.choice?.mac.insert(made.id) }
            else { $0.choice?.phoneTarget = made.id; $0.choice?.phone.insert(made.id) }
        }
        return made.id
    }

    /// `names` are for calendars that have to be made.
    func carryOut(_ plan: CalPlan, _ now: CalSnapshot, names: [CalSide: String]) async throws -> CalResult {
        var result = CalResult()
        isBusy = true
        defer { isBusy = false; save(memory) }
        update { $0.links = plan.links }
        for side in CalSide.allCases where !plan.copies[side]!.isEmpty {
            let calendar = try await target(side, now, named: names[side] ?? "DroidDrop")
            for event in plan.copies[side]! {
                try Task.checkCancellation()
                do {
                    let copy = try await store(side).add(event, to: calendar, window: now.window)
                    update { $0.links.append(side == .mac ? CalLink(mac: copy, phone: event) : CalLink(mac: event, phone: copy)) }
                    result.added[side]! += 1
                } catch { try note(error, about: event, &result) }
            }
        }
        for change in plan.changes {
            try Task.checkCancellation()
            guard let link = memory.links.first(where: { $0.id == change.link }) else { continue }
            let from = change.side.other
            let there = Set(memory.links.filter { $0.gone == nil }.map { $0[from].id })
            var fields = change.fields, without = change.without
            if !change.needs.allSatisfy(there.contains) { fields.removeAll { $0 == .when }; without = [] }
            if fields.isEmpty && without.isEmpty { continue }
            do {
                let written = try await store(change.side).change(change.event, fields: fields, without: without, window: now.window)
                let source = now.events[from]!.first { $0.id == link[from].id } ?? link[from]
                update { m in
                    guard let i = m.links.firstIndex(where: { $0.id == change.link }) else { return }
                    for field in fields {
                        field.copy(from: source, to: &m.links[i][from])
                        field.copy(from: written, to: &m.links[i][change.side])
                    }
                    if !without.isEmpty || change.without.isEmpty { m.links[i][from].moved = source.moved }
                    let time = Int64(Date().timeIntervalSince1970 * 1000)
                    m.links[i].writes = m.links[i].writes.filter { time - $0 < CalTime.dayMs } + [time]
                }
                result.changed += 1
            } catch { try note(error, about: change.event, &result) }
        }
        return result
    }

    private func note(_ error: Error, about event: CalEvent, _ result: inout CalResult) throws {
        if error is CancellationError || (error as? CalError)?.isLost == true { throw error }
        result.problems.append("\(event.title.isEmpty ? "An event without a title" : event.title): \(error.localizedDescription)")
    }

    // MARK: Answers

    /// It isn't the same event, or both may stay.
    func settle(_ review: CalReview) { update { $0.settled.insert(review.id) } }

    /// They're the same event: from now on they're kept equal. What's different now stays.
    func join(_ review: CalReview) {
        guard review.kind == .maybeSame, review.events.count == 2 else { return }
        update { $0.links.append(CalLink(mac: review.events[0], phone: review.events[1])) }
    }

    /// Deletes one of a pair of duplicates, the only thing that ever deletes an event. It looks again first.
    func delete(_ event: CalEvent, of review: CalReview) async throws {
        guard case .duplicate(let side) = review.kind else { return }
        let now = try await read()
        let planner = planner(now)
        let twins = now.events[side]!.filter { CalPlanner.key($0) == CalPlanner.key(event) && memory.choice?.takesPart($0, on: side) == true && !$0.off }
        guard let current = twins.first(where: { $0.id == event.id }), twins.count > 1 else {
            throw CalError(text: "This changed in the meantime, so nothing was deleted.")
        }
        guard planner.mayWrite(current, side) else { throw CalError(text: "Other people are in this event, or its calendar can't be changed.") }
        try await store(side).remove(current)
        update { m in
            guard let i = m.links.firstIndex(where: { $0[side].id == event.id }) else { return }
            // Its other half belongs to the one that's left.
            let linked = Set(m.links.map { $0[side].id })
            if let left = twins.first(where: { $0.id != event.id && !linked.contains($0.id) }) { m.links[i][side] = left }
        }
    }

    /// Changed on both sides: `side` is right.
    func choose(_ side: CalSide, for review: CalReview) async throws {
        guard case .clash(let id, let fields) = review.kind, let link = memory.links.first(where: { $0.id == id }) else { return }
        let now = try await read()
        guard let right = now.events[side]!.first(where: { $0.id == link[side].id }),
              let wrong = now.events[side.other]!.first(where: { $0.id == link[side.other].id }) else {
            throw CalError(text: "One of them is gone, so nothing was changed.")
        }
        guard planner(now).mayWrite(wrong, side.other) else { throw CalError(text: "Other people are in this event, or its calendar can't be changed.") }
        var event = wrong
        for field in fields { field.copy(from: right, to: &event) }
        let written = try await store(side.other).change(event, fields: fields, without: [], window: now.window)
        update { m in
            guard let i = m.links.firstIndex(where: { $0.id == id }) else { return }
            for field in fields {
                field.copy(from: right, to: &m.links[i][side])
                field.copy(from: written, to: &m.links[i][side.other])
            }
        }
    }
}

extension CalMirrors {
    /// Also calendars without events to compare: Google calls someone's own calendar after their address.
    static func find(in now: CalSnapshot) -> [String: String] {
        var found = find(mac: now.events[.mac]!, phone: now.events[.phone]!)
        for m in now.calendars[.mac]! where found[m.id] == nil && m.name.contains("@") {
            if let p = now.calendars[.phone]!.first(where: { $0.name == m.name }) { found[m.id] = p.id }
        }
        return found
    }
}

extension CalChoice {
    /// What makes sense to begin with: the person's own calendars. Copies on the Mac get a calendar of their own; on the
    /// phone they go to the Google calendar, unless this Mac shows that one too: then every copy would come back here.
    static func suggested(for now: CalSnapshot) -> CalChoice {
        let mirrors = CalMirrors.find(in: now), shown = Set(mirrors.values)
        let phone = now.calendars[.phone]!.filter(\.own)
        var choice = CalChoice(mac: Set(now.calendars[.mac]!.filter { $0.own && mirrors[$0.id] == nil }.map(\.id)), phone: Set(phone.map(\.id)))
        let candidates = phone.filter { $0.writable && !$0.local && !shown.contains($0.id) }
        choice.phoneTarget = (candidates.first { $0.name == $0.account } ?? candidates.first)?.id
        return choice
    }
}
