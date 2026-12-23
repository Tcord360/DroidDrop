// MacCalendars against macOS's own calendars, for GitHub's Macs. It makes calendars called "DroidDrop Test …",
// only ever touches those, and removes them at the end. calendar_test.sh gives it access.

import EventKit
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> Any = "") {
    print(ok ? "ok  \(what)" : "FAILED: \(what) \(detail())")
    if !ok { failures += 1 }
}

@MainActor func test() async throws {
    print("access:", MacCalendarAccess.state)
    guard await MacCalendarAccess.ask() else { print("FAILED: no access to the calendars"); failures += 1; return }
    let prefix = "DroidDrop Test"
    let store = EKEventStore()
    func clean() { for c in store.calendars(for: .event) where c.title.hasPrefix(prefix) { try? store.removeCalendar(c, commit: true) } }
    clean()
    defer { clean() }
    let mac = MacCalendars(only: { $0.hasPrefix(prefix) })
    let window = CalWindow.around()
    let day = CalTime.dayMs, today = CalTime.day(of: Date()), noon = today + 11 * 3_600_000
    let home = try await mac.makeCalendar(named: prefix + " Home")
    check("a calendar is made once", try await mac.makeCalendar(named: prefix + " Home").id == home.id)
    check("only the test's calendars", try await mac.calendars().map(\.id) == [home.id])
    func all() async throws -> [CalEvent] { _ = try await mac.calendars(); return try await mac.events(in: window, ids: []) }

    let dentist = CalEvent(id: "p", cal: "p", title: "Dentist", place: "Main St 1", notes: "Bring\nthe card", start: noon, end: noon + 3_600_000,
                           zone: "America/New_York", alerts: [10])
    let saved = try await mac.add(dentist, to: home.id, window: window)
    var read = try await all()
    check("an event comes back as it was", read == [saved] && CalField.allCases.allSatisfy { $0.same(saved, dentist) } && saved.alerts == [10] && saved.zone == dentist.zone, read)

    let days = CalEvent(id: "p", cal: "p", title: "Holiday", allDay: true, start: today + day, end: today + 4 * day)
    let holiday = try await mac.add(days, to: home.id, window: window)
    check("whole days stay the same dates", CalField.when.same(holiday, days) && holiday.zone == "UTC", holiday)

    for text in ["FREQ=DAILY;INTERVAL=2;COUNT=5", "FREQ=WEEKLY;BYDAY=MO,WE,FR;COUNT=9", "FREQ=MONTHLY;BYDAY=2TU;COUNT=4", "FREQ=MONTHLY;BYDAY=-1FR;COUNT=4",
                 "FREQ=MONTHLY;BYMONTHDAY=15;COUNT=3", "FREQ=YEARLY;COUNT=2", "FREQ=WEEKLY;UNTIL=20991231T225959Z", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=3"] {
        let back = MacCalendars.rule(RepeatRule(text)!).map(MacCalendars.text) ?? "nothing"
        var a = dentist, b = dentist
        a.rule = text; b.rule = back
        check("repeats like \(text)", CalField.when.same(a, b), back)
    }

    var series = CalEvent(id: "p", cal: "p", title: "Class", start: noon, end: noon + 3_600_000, zone: "Europe/Amsterdam", rule: "FREQ=WEEKLY;COUNT=6")
    // Counted in Amsterdam, so the clock changing doesn't matter.
    var there = Calendar(identifier: .gregorian)
    there.timeZone = TimeZone(identifier: "Europe/Amsterdam")!
    let weeks = (0..<6).map { Int64(there.date(byAdding: .day, value: $0 * 7, to: Date(timeIntervalSince1970: Double(noon) / 1000))!.timeIntervalSince1970) * 1000 }
    series.dates = [weeks[0], weeks[1], weeks[3], weeks[4], weeks[5]]
    let copy = try await mac.add(series, to: home.id, window: window)
    check("a repeating event keeps its gaps", copy.dates == series.dates && copy.moved == [] && CalField.when.same(copy, series), copy)
    read = try await all()
    check("and reads the same later", read.first { $0.title == "Class" } == copy, read)

    // Someone moves one time in the Calendar app.
    store.reset()
    let times = store.events(matching: store.predicateForEvents(withStart: Date(timeIntervalSince1970: Double(noon) / 1000 - 60), end: Date(timeIntervalSince1970: Double(weeks[5]) / 1000 + 7200),
                                                                 calendars: store.calendars(for: .event).filter { $0.calendarIdentifier == home.id }))
    let one = times.first { $0.title == "Class" && Int64($0.startDate.timeIntervalSince1970) * 1000 == weeks[1] }!
    one.startDate += 86_400; one.endDate += 86_400
    try store.save(one, span: .thisEvent, commit: true)
    for e in [one, times.first { $0.title == "Class" && !$0.isDetached }!] {
        print("names:", e.isDetached, e.calendarItemIdentifier, e.calendarItemExternalIdentifier ?? "-", e.eventIdentifier ?? "-")
    }
    read = try await all()
    let moved = read.first { $0.title == "Class" && !$0.repeats }, rest = read.first { $0.title == "Class" && $0.repeats }
    check("one moved time is an event by itself", moved?.start == weeks[1] + day && moved?.id.hasPrefix(copy.id + "/") == true, read)
    check("and the others know", rest?.moved == [weeks[1]] && rest?.dates == [weeks[0], weeks[3], weeks[4], weeks[5]], rest as Any)
    if let rest {
        let less = try await mac.change(rest, fields: [], without: [weeks[3]], window: window)
        check("a time that was moved on the phone is left out", less.dates == [weeks[0], weeks[4], weeks[5]], less)
    }
    if var m = moved {
        m.title = "Class, other room"
        let after = try await mac.change(m, fields: [.title], without: [], window: window)
        read = try await all()
        check("a moved time can be changed by itself", after.title == m.title && read.filter { $0.title == "Class, other room" }.count == 1 && read.filter { $0.title == "Class" }.count == 1, read)
    }

    var change = try await all().first { $0.title == "Dentist" }!
    change.title = "Dentist, 2nd"; change.notes = "not this"; change.start += day; change.end += day
    let changed = try await mac.change(change, fields: [.title, .when], without: [], window: window)
    check("only changes what changed", changed.title == "Dentist, 2nd" && changed.start == noon + day && changed.notes == dentist.notes, changed)

    do { try await mac.remove(saved); check("only deletes what the person saw", false) } catch { check("only deletes what the person saw", true) }

    // The whole merge, with a phone that only exists here.
    let phone = MadeUpCalendars("p", [CalInfo(id: "google", name: "anna@example.com", account: "anna@example.com")])
    phone.put("Dinner", noon + 3 * day)
    phone.put("Swim", noon) { $0.rule = "FREQ=WEEKLY;COUNT=4"; $0.zone = "UTC" }
    let merger = CalMerger(mac: mac, phone: phone, memory: CalMemory(choice: CalChoice(mac: [home.id], phone: ["google"], macTarget: home.id, phoneTarget: "google"))) { _ in }
    func merge() async throws -> (CalPlan, CalResult) {
        let now = try await merger.read(window), plan = merger.plan(now)
        return (plan, try await merger.carryOut(plan, now, names: [:]))
    }
    let (_, first) = try await merge()
    check("merges both ways", first.added == [.mac: 2, .phone: 4] && first.problems.isEmpty, first)
    for _ in 0..<2 {
        let (again, _) = try await merge()
        check("and then there's nothing left to do", again.isEmpty && again.reviews.isEmpty, "\(again.copies) \(again.changes)")
    }
    let macTitles = try await all().map(\.title).sorted()
    check("the same on both", macTitles == phone.titles, "\(macTitles) \(phone.titles)")
    let twin = try await mac.add(CalEvent(id: "p", cal: "p", title: "Dinner", start: noon + 3 * day, end: noon + 3 * day + 3_600_000), to: home.id, window: window)
    let (double, _) = try await merge()
    check("a duplicate waits for an answer", double.reviews.map(\.kind) == [.duplicate(.mac)] && double.isEmpty, double.reviews)
    if let review = double.reviews.first { try await merger.delete(twin, of: review) }
    check("and is deleted once the person says so", try await all().filter { $0.title == "Dinner" }.count == 1)
    check("nothing on the phone was deleted", phone.removed.isEmpty)
}

Task { @MainActor in
    do { try await test() } catch { print("FAILED: \(error)"); failures += 1 }
    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}
RunLoop.main.run()
