import XCTest
@testable import DroidDropMac

@MainActor
final class CalendarTests: XCTestCase {
    private let window = CalWindow.around()
    private let noon = CalTime.day(of: Date()) + 12 * 3_600_000
    private let day = CalTime.dayMs
    private var mac: MadeUpCalendars!
    private var phone: MadeUpCalendars!
    private var memory = CalMemory()

    override func setUp() async throws {
        mac = MadeUpCalendars("m", [CalInfo(id: "home", name: "Home", account: "iCloud"), CalInfo(id: "feed", name: "Holidays", account: "Other", writable: false, own: false)])
        phone = MadeUpCalendars("p", [CalInfo(id: "google", name: "anna@example.com", account: "anna@example.com")])
        memory = CalMemory(choice: CalChoice(mac: ["home"], phone: ["google"], macTarget: "home", phoneTarget: "google"))
    }

    private func merger() -> CalMerger { CalMerger(mac: mac, phone: phone, memory: memory) { self.memory = $0 } }

    @discardableResult
    private func sync(file: StaticString = #filePath, line: UInt = #line) async throws -> (CalPlan, CalResult) {
        let m = merger()
        let now = try await m.read(window)
        let plan = m.plan(now)
        let result = try await m.carryOut(plan, now, names: [.mac: "From Phone", .phone: "From Mac"])
        XCTAssertTrue(mac.removed.isEmpty && phone.removed.isEmpty, "a merge deleted something", file: file, line: line)
        return (plan, result)
    }

    /// Nothing may happen when nothing changed.
    private func assertQuiet(file: StaticString = #filePath, line: UInt = #line) async throws {
        let before = mac.writes + phone.writes
        let (plan, _) = try await sync()
        XCTAssertTrue(plan.isEmpty, "\(plan.copies) \(plan.changes)", file: file, line: line)
        XCTAssertEqual(mac.writes + phone.writes, before, file: file, line: line)
    }

    func testBothShowEverythingOnce() async throws {
        mac.put("Dentist", noon) { $0.place = "Main St 1"; $0.notes = "Bring card" }
        mac.put("Birthday Eva", noon - noon % CalTime.dayMs, minutes: 1440) { $0.allDay = true }
        phone.put("Dinner", noon + day)
        mac.put("Gym", noon + 2 * day); phone.put("gym ", noon + 2 * day)
        let (plan, result) = try await sync()
        XCTAssertEqual(result.added, [.mac: 1, .phone: 2])
        XCTAssertTrue(plan.reviews.isEmpty)
        XCTAssertEqual(mac.titles, ["Birthday Eva", "Dentist", "Dinner", "Gym"])
        XCTAssertEqual(phone.titles, ["Birthday Eva", "Dentist", "Dinner", "gym "])
        XCTAssertEqual(phone.events.values.first { $0.title == "Dentist" }?.place, "Main St 1")
        for _ in 0..<3 { try await assertQuiet() }
        // Everything forgotten, for example after a new installation: still no second copies.
        memory.links = []
        try await assertQuiet()
        XCTAssertEqual(memory.links.count, 4)
    }

    func testDeletedStaysOnTheOtherSideAndDoesNotComeBack() async throws {
        let a = mac.put("Mine", noon), b = phone.put("Theirs", noon + day)
        try await sync()
        mac.events[a] = nil
        phone.events[b] = nil
        let (plan, _) = try await sync()
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.kept, 2)
        XCTAssertEqual(mac.titles, ["Theirs"]); XCTAssertEqual(phone.titles, ["Mine"])
        // A copy that's deleted doesn't come back either.
        mac.events = [:]
        try await assertQuiet()
        XCTAssertEqual(mac.titles, [])
        // The person puts it back: it belongs to the old one again.
        mac.put("Mine", noon)
        try await assertQuiet()
        XCTAssertNil(memory.links.first { $0.mac.title == "Mine" }?.gone)
    }

    func testAnAccountThatDisappearsChangesNothing() async throws {
        for i in 0..<5 { mac.put("Event \(i)", noon + Int64(i) * day) }
        try await sync()
        let all = mac.events, calendars = mac.list
        mac.events = [:]; mac.list = []
        try await assertQuiet()
        XCTAssertEqual(phone.titles.count, 5)
        // Back again, with other ids.
        mac.list = calendars
        for (id, e) in all { var e = e; e.id = "new" + id; mac.events[e.id] = e }
        try await assertQuiet()
        XCTAssertEqual(memory.links.filter { $0.gone == nil }.count, 5)
    }

    func testChangesGoBothWays() async throws {
        let a = mac.put("Call", noon) { $0.notes = "x" }
        try await sync()
        let copy = phone.events.keys.first!
        phone.events[copy]!.start += 3_600_000; phone.events[copy]!.end += 3_600_000
        mac.events[a]!.title = "Call Bob"
        let (_, result) = try await sync()
        XCTAssertEqual(result.changed, 2)
        XCTAssertEqual(mac.events[a]!.start, noon + 3_600_000)
        XCTAssertEqual(phone.events[copy]!.title, "Call Bob")
        XCTAssertEqual(phone.events[copy]!.notes, "x")
        try await assertQuiet()
    }

    func testChangedOnBothSidesIsAsked() async throws {
        let a = mac.put("Call", noon)
        try await sync()
        let copy = phone.events.keys.first!
        mac.events[a]!.title = "Call Bob"; phone.events[copy]!.title = "Call Ann"
        let (plan, result) = try await sync()
        XCTAssertEqual(result.changed, 0)
        XCTAssertEqual(plan.reviews.map(\.kind), [.clash(memory.links[0].id, [.title])])
        try await merger().choose(.phone, for: plan.reviews[0])
        XCTAssertEqual(mac.events[a]!.title, "Call Ann")
        try await assertQuiet()
    }

    func testAnAccountThatRewritesTextDoesNotStartALoop() async throws {
        phone.tidy = { $0.notes = $0.notes.replacingOccurrences(of: "\n", with: "<br>"); $0.title = $0.title.trimmingCharacters(in: .whitespaces) }
        mac.tidy = { $0.place = String($0.place.prefix(5)) }
        mac.put("Trip ", noon) { $0.notes = "Line 1\nTom & Jerry" }
        phone.put("Walk", noon + day) { $0.place = "A very long street" }
        try await sync()
        for _ in 0..<3 { try await assertQuiet() }
        XCTAssertEqual(phone.events.values.first { $0.title == "Walk" }?.place, "A very long street")
    }

    func testTwoAppsThatKeepChangingItBackAreLeftAlone() async throws {
        let a = mac.put("Tug", noon)
        try await sync()
        for i in 0..<20 { mac.events[a]!.title = "Tug \(i)"; try await sync() }
        XCTAssertEqual(phone.writes, 1 + 8)
        let (plan, _) = try await sync()
        XCTAssertEqual(plan.restless, 1)
    }

    func testInvitationsAreCopiedButNeverWrittenTo() async throws {
        let a = mac.put("Meeting", noon) { $0.people = true }
        mac.put("Declined", noon + day) { $0.off = true }
        try await sync()
        XCTAssertEqual(phone.titles, ["Meeting"])
        let copy = phone.events.keys.first!
        XCTAssertFalse(phone.events[copy]!.people)
        // On the copy it stays there: writing to the real one could mail everyone.
        phone.events[copy]!.title = "Boring meeting"
        try await assertQuiet()
        XCTAssertEqual(mac.events[a]!.title, "Meeting")
        // The organiser moves it: the copy follows.
        mac.events[a]!.start += day; mac.events[a]!.end += day
        try await sync()
        XCTAssertEqual(phone.events[copy]!.start, noon + day)
        XCTAssertEqual(phone.events[copy]!.title, "Boring meeting")
    }

    func testTheSameGoogleAccountOnTheMac() async throws {
        mac.list.append(CalInfo(id: "g-mac", name: "anna@example.com", account: "Google"))
        phone.put("Dinner", noon) { $0.uid = "1@google.com" }
        mac.put("Dinner", noon, cal: "g-mac") { $0.uid = "1@google.com" }
        mac.put("Dentist", noon + day)
        XCTAssertEqual(CalMirrors.find(mac: Array(mac.events.values), phone: Array(phone.events.values)), ["g-mac": "google"])
        memory.choice!.mac.insert("g-mac")
        let (_, result) = try await sync()
        XCTAssertEqual(result.added, [.mac: 0, .phone: 1])
        // Google brings the copy to the Mac too. It isn't new.
        let copy = phone.events.values.first { $0.title == "Dentist" }!
        phone.events[copy.id]!.uid = "2@google.com"
        mac.put("Dentist", noon + day, cal: "g-mac") { $0.uid = "2@google.com" }
        let (plan, _) = try await sync()
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(phone.titles, ["Dentist", "Dinner"])
        // Moved on the phone: Google moves it on the Mac, not this app.
        let dinner = phone.events.values.first { $0.title == "Dinner" }!.id
        phone.events[dinner]!.start += day; phone.events[dinner]!.end += day
        try await assertQuiet()
    }

    func testDuplicatesWaitForAnAnswer() async throws {
        let a = mac.put("Swim", noon), b = mac.put("Swim", noon)
        let (plan, _) = try await sync()
        XCTAssertEqual(plan.reviews.map(\.kind), [.duplicate(.mac)])
        XCTAssertEqual(phone.titles, ["Swim"], "a duplicate isn't copied")
        XCTAssertEqual(mac.titles, ["Swim", "Swim"])
        // Deleting the one that has the copy: the copy belongs to the other from then on.
        let linked = memory.links[0].mac.id
        try await merger().delete(mac.events[linked]!, of: plan.reviews[0])
        XCTAssertEqual(mac.removed, [linked]); mac.removed = []
        XCTAssertEqual(memory.links[0].mac.id, linked == a ? b : a)
        try await assertQuiet()
        // There's only one left: a second click on an old question does nothing.
        do { try await merger().delete(mac.events.values.first!, of: plan.reviews[0]); XCTFail() } catch {}
        XCTAssertEqual(mac.titles, ["Swim"])
    }

    func testDuplicatesThatMayStayAreNotAskedAgain() async throws {
        mac.put("Swim", noon); mac.put("Swim", noon)
        let (plan, _) = try await sync()
        merger().settle(plan.reviews[0])
        let (again, _) = try await sync()
        XCTAssertTrue(again.reviews.isEmpty)
        // With people in both, neither can be deleted, so there's nothing to ask.
        for id in mac.events.keys { mac.events[id]!.people = true }
        memory.settled = []
        let (third, _) = try await sync()
        XCTAssertTrue(third.reviews.isEmpty)
    }

    func testAlmostTheSameIsAsked() async throws {
        mac.put("Dentist", noon) { $0.notes = "mac" }; phone.put("Dentist appointment", noon, minutes: 30)
        mac.put("Lunch", noon); phone.put("Train", noon)
        let (plan, result) = try await sync()
        XCTAssertEqual(plan.reviews.map(\.kind), [.maybeSame])
        XCTAssertEqual(result.added, [.mac: 1, .phone: 1])
        merger().join(plan.reviews[0])
        let (joined, _) = try await sync()
        XCTAssertTrue(joined.isEmpty && joined.reviews.isEmpty)
        XCTAssertEqual(Set(mac.titles), ["Dentist", "Lunch", "Train"])
        // Or it isn't: then both get both.
        memory.links = memory.links.filter { $0.mac.title != "Dentist" }
        merger().settle(plan.reviews[0])
        try await sync()
        XCTAssertEqual(Set(mac.titles), ["Dentist", "Dentist appointment", "Lunch", "Train"])
        try await assertQuiet()
    }

    func testRepeatingEventsKeepTheirGaps() async throws {
        let a = mac.put("Class", noon) { $0.rule = "FREQ=WEEKLY;COUNT=10" }
        mac.cut[a] = [noon + 7 * day]
        try await sync()
        let copy = phone.events.values.first!
        XCTAssertEqual(phone.cut[copy.id], [noon + 7 * day])
        try await assertQuiet()
        // One more day off on the Mac: that's deleting, so the phone keeps it.
        mac.cut[a]!.insert(noon + 14 * day)
        try await assertQuiet()
    }

    func testOneMovedTimeMovesOnTheOtherSide() async throws {
        let a = mac.put("Class", noon) { $0.rule = "FREQ=WEEKLY;COUNT=10" }
        try await sync()
        let copy = phone.events.keys.first!
        // The calendar makes it an event by itself.
        mac.cut[a] = [noon + 7 * day]
        mac.events[a]!.moved = [noon + 7 * day]
        mac.events["\(a)/1"] = CalEvent(id: "\(a)/1", cal: "home", title: "Class", start: noon + 8 * day, end: noon + 8 * day + 3_600_000)
        try await sync()
        XCTAssertEqual(phone.cut[copy], [noon + 7 * day])
        XCTAssertEqual(phone.events.values.filter { !$0.repeats }.map(\.start), [noon + 8 * day])
        try await assertQuiet()
    }

    func testDeletingTheLastDaysOfASeriesKeepsThemOnTheOtherSide() async throws {
        let a = mac.put("Class", noon) { $0.rule = "FREQ=WEEKLY" }
        try await sync()
        let copy = phone.events.keys.first!
        mac.events[a]!.rule = "FREQ=WEEKLY;UNTIL=" + stamp(noon + 14 * day)
        try await assertQuiet()
        XCTAssertEqual(phone.events[copy]!.rule, "FREQ=WEEKLY")
        try await assertQuiet()
    }

    func testThisAndAllFutureEvents() async throws {
        let a = mac.put("Class", noon) { $0.rule = "FREQ=WEEKLY" }
        try await sync()
        let copy = phone.events.keys.first!
        mac.events[a]!.rule = "FREQ=WEEKLY;UNTIL=" + stamp(noon + 14 * day)
        mac.put("Class", noon + 21 * day + 3_600_000) { $0.rule = "FREQ=WEEKLY" }
        try await sync()
        XCTAssertTrue(phone.events[copy]!.rule.contains("UNTIL"))
        XCTAssertEqual(phone.events.count, 2)
        try await assertQuiet()
    }

    func testRepeatingInAWayThatCannotBeCopied() async throws {
        phone.put("Pills", noon) { $0.rule = "FREQ=HOURLY" }
        let (plan, _) = try await sync()
        XCTAssertEqual(plan.impossible.map(\.title), ["Pills"])
        XCTAssertTrue(mac.events.isEmpty)
    }

    func testALostConnectionLeavesNoDuplicates() async throws {
        for i in 0..<6 { mac.put("Event \(i)", noon + Int64(i) * day) }
        phone.dropsAfter = 3
        do { try await sync(); XCTFail("should have stopped") } catch {}
        // The fourth arrived, but the Mac never heard so.
        XCTAssertEqual(phone.titles.count, 4); XCTAssertEqual(memory.links.count, 3)
        phone.dropsAfter = nil
        try await sync()
        XCTAssertEqual(phone.titles, (0..<6).map { "Event \($0)" })
    }

    func testANewCalendarForCopies() async throws {
        memory.choice!.macTarget = nil
        let b = phone.put("Dinner", noon)
        try await sync()
        XCTAssertEqual(mac.list.last?.name, "From Phone")
        XCTAssertEqual(memory.choice?.macTarget, "m-new")
        try await assertQuiet()
        phone.events[b]!.title = "Late dinner"
        try await sync()
        XCTAssertEqual(mac.titles, ["Late dinner"])
        mac.list.removeLast(); mac.events = [:]
        phone.put("New", noon)
        do { try await sync(); XCTFail("should say the calendar is gone") } catch { XCTAssertTrue(error.localizedDescription.contains("gone")) }
    }

    func testCalendarsThatDoNotTakePart() async throws {
        mac.put("King's Day", noon, cal: "feed")
        phone.list.append(CalInfo(id: "work", name: "Work", account: "w"))
        phone.put("Secret", noon, cal: "work")
        try await assertQuiet()
        XCTAssertEqual(mac.titles, ["King's Day"]); XCTAssertEqual(phone.titles, ["Secret"])
        // It took part before, and doesn't any more: changes stop.
        memory.choice!.phone.insert("work")
        try await sync()
        memory.choice!.phone.remove("work")
        let id = phone.events.keys.first!
        phone.events[id]!.title = "Very secret"
        try await assertQuiet()
        XCTAssertTrue(mac.titles.contains("Secret"))
    }

    // MARK: How events repeat

    private func stamp(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    func testTheSameRepetitionWrittenInAnotherWay() {
        let thursday = CalTime.day(2026, 1, 1) + 9 * 3_600_000 // a Thursday
        func event(_ rule: String) -> CalEvent {
            CalEvent(id: "1", cal: "c", title: "", start: thursday, end: thursday, zone: "Europe/Amsterdam", rule: rule)
        }
        func same(_ a: String, _ b: String) -> Bool { CalField.when.same(event(a), event(b)) }
        XCTAssertTrue(same("FREQ=WEEKLY", "RRULE:FREQ=WEEKLY;INTERVAL=1;WKST=MO;BYDAY=TH"))
        XCTAssertTrue(same("FREQ=WEEKLY;BYDAY=TH,MO", "BYDAY=MO,TH;FREQ=WEEKLY"))
        XCTAssertTrue(same("FREQ=MONTHLY", "FREQ=MONTHLY;BYMONTHDAY=1"))
        XCTAssertTrue(same("FREQ=YEARLY", "FREQ=YEARLY;BYMONTHDAY=1;BYMONTH=1"))
        XCTAssertTrue(same("FREQ=DAILY;UNTIL=20260301", "FREQ=DAILY;UNTIL=20260301T225959Z"))
        XCTAssertFalse(same("FREQ=DAILY;UNTIL=20260301", "FREQ=DAILY;UNTIL=20260401"))
        XCTAssertFalse(same("FREQ=WEEKLY", "FREQ=WEEKLY;INTERVAL=2"))
        XCTAssertFalse(same("FREQ=WEEKLY;BYDAY=TH", "FREQ=WEEKLY;BYDAY=MO,TH"))
        XCTAssertFalse(same("FREQ=WEEKLY;COUNT=5", "FREQ=WEEKLY"))
        XCTAssertNil(RepeatRule("FREQ=DAILY;BYHOUR=9,17"))
        XCTAssertEqual(RepeatRule("BYDAY=2TU;FREQ=MONTHLY")?.text, "FREQ=MONTHLY;BYDAY=2TU")
    }

    func testDaysStayTheSameDateInEveryTimeZone() {
        for zone in ["Pacific/Auckland", "Europe/Amsterdam", "America/Los_Angeles", "UTC", "Asia/Kolkata", "America/Sao_Paulo"] {
            var here = Calendar(identifier: .gregorian)
            here.timeZone = TimeZone(identifier: zone)!
            for day in [CalTime.day(2026, 3, 29), CalTime.day(2026, 12, 25), CalTime.day(2027, 1, 1)] {
                XCTAssertEqual(CalTime.day(of: CalTime.midnight(day, in: here), in: here), day, zone)
            }
        }
    }

    func testWhatItSuggests() async throws {
        mac.list.append(CalInfo(id: "g-mac", name: "anna@example.com", account: "Google"))
        phone.list.append(CalInfo(id: "days", name: "Holidays", account: "anna@example.com", writable: false, own: false))
        var now = try await merger().read(window)
        // The Mac has the Google account too: nothing to copy from it, and no copies into it.
        XCTAssertEqual(CalChoice.suggested(for: now), CalChoice(mac: ["home"], phone: ["google"]))
        mac.list.removeLast()
        now = try await merger().read(window)
        XCTAssertEqual(CalChoice.suggested(for: now), CalChoice(mac: ["home"], phone: ["google"], phoneTarget: "google"))
    }

    func testAPhoneMayLeaveFieldsOut() throws {
        let e = try JSONDecoder().decode(CalEvent.self, from: Data(#"{"id":"1","cal":"2","start":5,"end":6,"later":true}"#.utf8))
        XCTAssertEqual(e, CalEvent(id: "1", cal: "2", title: "", start: 5, end: 6))
    }
}
