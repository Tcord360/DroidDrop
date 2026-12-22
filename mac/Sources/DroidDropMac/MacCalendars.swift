// The Mac's calendars, through EventKit: whatever is in the Calendar app.

import EventKit
import Foundation

enum MacCalendarAccess {
    enum State { case allowed, notAsked, denied
        /// MacMod's is too old: macOS only asks for an app that says why it wants the calendars.
        case hostTooOld }

    static var state: State {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .notDetermined:
            let key = if #available(macOS 14, *) { "NSCalendarsFullAccessUsageDescription" } else { "NSCalendarsUsageDescription" }
            return Bundle.main.object(forInfoDictionaryKey: key) == nil ? .hostTooOld : .notAsked
        case .restricted, .denied, .writeOnly: return .denied
        default: return .allowed // .fullAccess, which older systems call .authorized
        }
    }

    static func ask() async -> Bool {
        guard state == .notAsked else { return state == .allowed }
        let store = EKEventStore()
        if #available(macOS 14, *) { return (try? await store.requestFullAccessToEvents()) ?? false }
        return await withCheckedContinuation { done in store.requestAccess(to: .event) { ok, _ in done.resume(returning: ok) } }
    }
}

/// An actor, because reading a few years of events takes a moment.
actor MacCalendars: CalStore {
    private let store = EKEventStore()
    /// The events of the last reading, by the ids CalEvent has. A repeating event is there as its first time.
    private var known: [String: EKEvent] = [:]
    /// The tests only see their own calendars, whatever else is on that Mac.
    private let only: (@Sendable (String) -> Bool)?

    init(only: (@Sendable (String) -> Bool)? = nil) { self.only = only }

    func calendars() throws -> [CalInfo] {
        guard MacCalendarAccess.state == .allowed else { throw CalError(text: "macOS doesn't allow access to your calendars", isLost: true) }
        store.reset() // so changes from other apps and iCloud are in
        known = [:]
        return own().map(Self.info)
    }

    private func own() -> [EKCalendar] {
        store.calendars(for: .event).filter { only?($0.title) ?? true }
    }

    private static func info(_ c: EKCalendar) -> CalInfo {
        var color = ""
        if let rgb = c.cgColor?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, rgb.count >= 3 {
            color = String(format: "#%02X%02X%02X", Int(rgb[0] * 255), Int(rgb[1] * 255), Int(rgb[2] * 255))
        }
        return CalInfo(id: c.calendarIdentifier, name: c.title, account: c.source?.title ?? "", color: color,
                       writable: c.allowsContentModifications, own: c.type != .subscription && c.type != .birthday && c.allowsContentModifications,
                       local: c.type == .local)
    }

    func events(in window: CalWindow, ids: [String]) throws -> [CalEvent] {
        let calendars = own()
        guard !calendars.isEmpty else { return [] }
        let found = store.events(matching: store.predicateForEvents(withStart: date(window.from), end: date(window.to), calendars: calendars))
        var singles: [EKEvent] = [], series: [String: [EKEvent]] = [:], moved: [String: [Int64]] = [:], keys: [String: String] = [:]
        for e in found where e.hasRecurrenceRules && !e.isDetached {
            series[e.calendarItemIdentifier, default: []].append(e)
            for name in sharedNames(e) { keys[name] = e.calendarItemIdentifier }
        }
        var result: [CalEvent] = []
        for e in found {
            if e.isDetached, let was = e.occurrenceDate {
                let key = sharedNames(e).lazy.compactMap { keys[$0] }.first ?? e.calendarItemIdentifier
                moved[key, default: []].append(e.isAllDay ? CalTime.day(of: was) : ms(was))
                result.append(read(e, id: "\(key)/\(ms(was))"))
            } else if e.isDetached || !e.hasRecurrenceRules { singles.append(e) }
        }
        result += singles.map { read($0, id: $0.calendarItemIdentifier) }
        for (key, times) in series {
            guard let first = first(key) ?? times.min(by: { $0.startDate < $1.startDate }) else { continue }
            var e = read(first, id: key)
            e.dates = times.map { $0.isAllDay ? CalTime.day(of: $0.startDate) : ms($0.startDate) }.sorted()
            e.moved = (moved[key] ?? []).sorted()
            result.append(e)
        }
        // Linked before, but outside the window now.
        let there = Set(result.map(\.id)), names = Set(calendars.map(\.calendarIdentifier))
        for key in ids where !there.contains(key) && !key.contains("/") {
            guard let e = first(key), let calendar = e.calendar, names.contains(calendar.calendarIdentifier) else { continue }
            result.append(read(e, id: key))
        }
        return result
    }

    /// The event itself; for a repeating one its first time.
    private func first(_ key: String) -> EKEvent? { store.calendarItem(withIdentifier: key) as? EKEvent }

    /// What a repeating event has in common with a time of it that was moved. That has an identifier of its own,
    /// but its other names are those of the repeating event with "/RID=" and a number after it.
    private func sharedNames(_ e: EKEvent) -> [String] {
        [e.calendarItemExternalIdentifier, e.eventIdentifier].compactMap { $0?.components(separatedBy: "/RID=").first }
            .filter { !$0.isEmpty }.map { "\(e.calendar?.calendarIdentifier ?? "") \($0)" }
    }

    private func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }
    private func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    private func read(_ e: EKEvent, id: String) -> CalEvent {
        known[id] = e
        let others = (e.attendees ?? []).filter { !$0.isCurrentUser }
        let me = (e.attendees ?? []).first(where: \.isCurrentUser)
        var event = CalEvent(id: id, uid: e.isDetached ? "" : e.calendarItemExternalIdentifier ?? "", cal: e.calendar?.calendarIdentifier ?? "",
                             title: e.title ?? "", place: e.location ?? "", notes: e.notes ?? "", allDay: e.isAllDay,
                             start: ms(e.startDate), end: ms(e.endDate), zone: (e.timeZone ?? .current).identifier)
        if e.isAllDay {
            event.start = CalTime.day(of: e.startDate)
            // It ends in the last second of its last day, or right at midnight.
            event.end = max(event.start, CalTime.day(of: e.endDate.addingTimeInterval(-1))) + CalTime.dayMs
            event.zone = "UTC"
        }
        if !e.isDetached, let rules = e.recurrenceRules, !rules.isEmpty { event.rule = rules.count == 1 ? Self.text(rules[0]) : "?" }
        event.alerts = (e.alarms ?? []).filter { $0.absoluteDate == nil && $0.structuredLocation == nil && $0.relativeOffset <= 0 }
            .map { Int(-$0.relativeOffset / 60) }
        event.people = !others.isEmpty || (e.organizer.map { !$0.isCurrentUser } ?? false)
        event.off = e.status == .canceled || me?.participantStatus == .declined
        return event
    }

    // MARK: Writing

    private func fill(_ e: EKEvent, from event: CalEvent, _ fields: [CalField]) throws {
        for field in fields {
            switch field {
            case .title: e.title = event.title
            case .place: e.location = event.place.isEmpty ? nil : event.place
            case .notes: e.notes = event.notes.isEmpty ? nil : CalText.withoutHTML(event.notes)
            case .when:
                e.isAllDay = event.allDay
                if event.allDay {
                    e.timeZone = nil
                    e.startDate = CalTime.midnight(event.start)
                    e.endDate = CalTime.midnight(event.end - CalTime.dayMs)
                } else {
                    e.timeZone = TimeZone(identifier: event.zone) ?? .current
                    e.startDate = date(event.start)
                    e.endDate = date(event.end)
                }
                if event.repeats {
                    guard let rule = RepeatRule(event.rule).flatMap(Self.rule) else { throw CalError(text: "It repeats in a way the Calendar app doesn't have") }
                    e.recurrenceRules = [rule]
                } else if e.hasRecurrenceRules { e.recurrenceRules = nil }
            }
        }
    }

    func add(_ event: CalEvent, to calendar: String, window: CalWindow) throws -> CalEvent {
        guard let calendar = store.calendar(withIdentifier: calendar) else { throw CalError(text: "The calendar is gone") }
        let e = EKEvent(eventStore: store)
        e.calendar = calendar
        try fill(e, from: event, CalField.allCases)
        e.alarms = event.alerts.map { EKAlarm(relativeOffset: Double(-$0 * 60)) }
        try store.save(e, span: event.repeats ? .futureEvents : .thisEvent, commit: true)
        let key = e.calendarItemIdentifier
        if event.repeats, !event.dates.isEmpty {
            let wanted = Set(event.dates)
            // Not at the very edges: which days still count there depends on the time zone.
            let edge = CalTime.dayMs * 2
            try takeOut(key, window) { !wanted.contains($0) && $0 >= window.from + edge && $0 < window.to - edge }
        }
        return try again(key, window)
    }

    func change(_ event: CalEvent, fields: [CalField], without: [Int64], window: CalWindow) throws -> CalEvent {
        guard let e = known[event.id], !read(e, id: event.id).people else { throw CalError(text: "It changed in the meantime") }
        if !fields.isEmpty {
            try fill(e, from: event, fields)
            try store.save(e, span: e.hasRecurrenceRules && !e.isDetached ? .futureEvents : .thisEvent, commit: true)
        }
        if e.isDetached { return read(e, id: event.id) }
        if !without.isEmpty {
            let times = Set(without)
            try takeOut(event.id, window, times.contains)
        }
        return try again(event.id, window)
    }

    /// Takes single times out of a repeating event. Only for times that weren't in the original, or moved there.
    private func takeOut(_ key: String, _ window: CalWindow, _ which: (Int64) -> Bool) throws {
        for e in times(of: key, window) where which(e.isAllDay ? CalTime.day(of: e.startDate) : ms(e.startDate)) {
            try store.remove(e, span: .thisEvent, commit: false)
        }
        try store.commit()
    }

    private func times(of key: String, _ window: CalWindow) -> [EKEvent] {
        guard let calendar = first(key)?.calendar else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: date(window.from), end: date(window.to), calendars: [calendar]))
            .filter { $0.calendarItemIdentifier == key && !$0.isDetached }
    }

    /// As it's kept now.
    private func again(_ key: String, _ window: CalWindow) throws -> CalEvent {
        guard let e = first(key) else { throw CalError(text: "It wasn't saved") }
        var event = read(e, id: key)
        if event.repeats { event.dates = times(of: key, window).map { $0.isAllDay ? CalTime.day(of: $0.startDate) : ms($0.startDate) }.sorted() }
        return event
    }

    func remove(_ event: CalEvent) throws {
        guard let e = known[event.id], CalPlanner.key(read(e, id: event.id)) == CalPlanner.key(event), !read(e, id: event.id).people else {
            throw CalError(text: "This changed in the meantime, so nothing was deleted.")
        }
        try store.remove(e, span: event.repeats ? .futureEvents : .thisEvent, commit: true)
    }

    /// In iCloud if that's where new events go, so it's on the person's other devices too.
    func makeCalendar(named name: String) throws -> CalInfo {
        let source = store.sources.first { $0.sourceType == .calDAV && $0.title.localizedCaseInsensitiveContains("icloud") }
            ?? store.sources.first { $0.sourceType == .local } ?? store.defaultCalendarForNewEvents?.source
        // Made before, but the answer got lost.
        if let there = own().first(where: { $0.title == name && $0.allowsContentModifications && $0.source == source }) { return Self.info(there) }
        let calendar = EKCalendar(for: .event, eventStore: store)
        calendar.title = name
        calendar.source = source
        calendar.cgColor = CGColor(red: 0.2, green: 0.66, blue: 0.33, alpha: 1)
        try store.saveCalendar(calendar, commit: true)
        return Self.info(calendar)
    }

    // MARK: How events repeat

    private static let days: [(String, EKWeekday)] = [("SU", .sunday), ("MO", .monday), ("TU", .tuesday), ("WE", .wednesday),
                                                      ("TH", .thursday), ("FR", .friday), ("SA", .saturday)]

    static func text(_ rule: EKRecurrenceRule) -> String {
        var parts: [String] = []
        switch rule.frequency {
        case .daily: parts.append("FREQ=DAILY")
        case .weekly: parts.append("FREQ=WEEKLY")
        case .monthly: parts.append("FREQ=MONTHLY")
        case .yearly: parts.append("FREQ=YEARLY")
        @unknown default: return "?"
        }
        if rule.interval > 1 { parts.append("INTERVAL=\(rule.interval)") }
        if let end = rule.recurrenceEnd {
            if end.occurrenceCount > 0 { parts.append("COUNT=\(end.occurrenceCount)") } else if let last = end.endDate {
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.timeZone = TimeZone(identifier: "UTC")
                f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
                parts.append("UNTIL=\(f.string(from: last))")
            }
        }
        func list(_ key: String, _ numbers: [NSNumber]?) {
            if let numbers, !numbers.isEmpty { parts.append("\(key)=" + numbers.map(\.stringValue).joined(separator: ",")) }
        }
        list("BYMONTH", rule.monthsOfTheYear)
        list("BYWEEKNO", rule.weeksOfTheYear)
        list("BYYEARDAY", rule.daysOfTheYear)
        list("BYMONTHDAY", rule.daysOfTheMonth)
        if let on = rule.daysOfTheWeek, !on.isEmpty {
            parts.append("BYDAY=" + on.map { d in (d.weekNumber == 0 ? "" : "\(d.weekNumber)") + (days.first { $0.1 == d.dayOfTheWeek }?.0 ?? "") }.joined(separator: ","))
        }
        list("BYSETPOS", rule.setPositions)
        return parts.joined(separator: ";")
    }

    static func rule(_ rule: RepeatRule) -> EKRecurrenceRule? {
        let every: [String: EKRecurrenceFrequency] = ["DAILY": .daily, "WEEKLY": .weekly, "MONTHLY": .monthly, "YEARLY": .yearly]
        guard let frequency = every[rule.parts["FREQ"] ?? ""] else { return nil }
        var on: [EKRecurrenceDayOfWeek] = []
        for part in (rule.parts["BYDAY"] ?? "").split(separator: ",") {
            guard let day = days.first(where: { $0.0 == String(part.suffix(2)) })?.1 else { return nil }
            let week = part.dropLast(2)
            if week.isEmpty { on.append(EKRecurrenceDayOfWeek(day)) } else {
                guard let n = Int(week.replacingOccurrences(of: "+", with: "")) else { return nil }
                on.append(EKRecurrenceDayOfWeek(day, weekNumber: n))
            }
        }
        var end: EKRecurrenceEnd?
        if let count = rule.parts["COUNT"].flatMap({ Int($0) }) { end = EKRecurrenceEnd(occurrenceCount: count) }
        if let until = rule.until { end = EKRecurrenceEnd(end: Date(timeIntervalSince1970: Double(until) / 1000)) }
        func list(_ key: String) -> [NSNumber]? { let n = rule.numbers(key); return n.isEmpty ? nil : n.map { NSNumber(value: $0) } }
        return EKRecurrenceRule(recurrenceWith: frequency, interval: max(1, Int(rule.parts["INTERVAL"] ?? "") ?? 1), daysOfTheWeek: on.isEmpty ? nil : on,
                                daysOfTheMonth: list("BYMONTHDAY"), monthsOfTheYear: list("BYMONTH"), weeksOfTheYear: list("BYWEEKNO"),
                                daysOfTheYear: list("BYYEARDAY"), setPositions: list("BYSETPOS"), end: end)
    }
}
