// How events repeat, as in calendar files (RFC 5545 RRULE, without "RRULE:"), which is also how Android keeps it.

import Foundation

struct RepeatRule: Equatable {
    /// In capitals, like ["FREQ": "WEEKLY", "BYDAY": "MO,WE"].
    var parts: [String: String]

    /// Nothing for what a calendar app can't show: more than once a day, or parts we don't know.
    init?(_ text: String) {
        var parts: [String: String] = [:]
        for piece in text.uppercased().replacingOccurrences(of: "RRULE:", with: "").split(separator: ";") {
            let pair = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2 else { return nil }
            parts[pair[0]] = pair[1]
        }
        let known: Set = ["FREQ", "INTERVAL", "COUNT", "UNTIL", "WKST", "BYDAY", "BYMONTHDAY", "BYMONTH", "BYSETPOS", "BYYEARDAY", "BYWEEKNO"]
        guard let every = parts["FREQ"], ["DAILY", "WEEKLY", "MONTHLY", "YEARLY"].contains(every),
              parts.keys.allSatisfy(known.contains) else { return nil }
        self.parts = parts
    }

    var text: String {
        let order = ["FREQ", "INTERVAL", "COUNT", "UNTIL", "WKST", "BYMONTH", "BYWEEKNO", "BYYEARDAY", "BYMONTHDAY", "BYDAY", "BYSETPOS"]
        return order.compactMap { key in parts[key].map { "\(key)=\($0)" } }.joined(separator: ";")
    }

    func numbers(_ key: String) -> [Int] { (parts[key] ?? "").split(separator: ",").compactMap { Int($0) } }

    /// The last moment, in ms. A date without a time counts to the end of that day.
    var until: Int64? {
        guard let text = parts["UNTIL"] else { return nil }
        let digits = text.filter(\.isNumber)
        guard digits.count >= 8, let year = Int(digits.prefix(4)), let month = Int(digits.dropFirst(4).prefix(2)),
              let day = Int(digits.dropFirst(6).prefix(2)) else { return nil }
        let midnight = CalTime.day(year, month, day)
        guard digits.count >= 14, let hour = Int(digits.dropFirst(8).prefix(2)), let minute = Int(digits.dropFirst(10).prefix(2)),
              let second = Int(digits.dropFirst(12).prefix(2)) else { return midnight + CalTime.dayMs - 1000 }
        return midnight + Int64(hour * 3600 + minute * 60 + second) * 1000
    }

    /// The same for the same repetition, however an app wrote it. Without the end, which apps write in different ways.
    func canonical(start: Int64, zone: String, allDay: Bool) -> String {
        var p = parts
        p["WKST"] = nil; p["UNTIL"] = nil; p["COUNT"] = nil
        if p["INTERVAL"] == "1" { p["INTERVAL"] = nil }
        for key in p.keys { p[key] = p[key]!.split(separator: ",").map { $0.hasPrefix("+") ? String($0.dropFirst()) : String($0) }.sorted().joined(separator: ",") }
        // What the first day already says.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = allDay ? TimeZone(identifier: "UTC")! : TimeZone(identifier: zone) ?? .current
        let first = calendar.dateComponents([.month, .day, .weekday], from: Date(timeIntervalSince1970: Double(start) / 1000))
        let names = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]
        if p["FREQ"] == "WEEKLY", p["BYDAY"] == names[first.weekday! - 1] { p["BYDAY"] = nil }
        if p["FREQ"] == "MONTHLY" || p["FREQ"] == "YEARLY", p["BYDAY"] == nil, p["BYMONTHDAY"] == "\(first.day!)" { p["BYMONTHDAY"] = nil }
        if p["FREQ"] == "YEARLY", p["BYDAY"] == nil, p["BYMONTHDAY"] == nil, p["BYMONTH"] == "\(first.month!)" { p["BYMONTH"] = nil }
        return p.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
    }

    /// Whether both stop at the same time. Apps differ in how they write the last day.
    func endsLike(_ other: RepeatRule) -> Bool {
        if parts["COUNT"] != other.parts["COUNT"] { return false }
        switch (until, other.until) {
        case (nil, nil): return true
        case (let a?, let b?): return abs(a - b) <= CalTime.dayMs * 3 / 2
        default: return false
        }
    }

    /// Whether days at the end are gone, compared with how it was.
    func isShorter(than before: RepeatRule) -> Bool {
        if endsLike(before) { return false }
        if let now = parts["COUNT"].flatMap({ Int($0) }), let then = before.parts["COUNT"].flatMap({ Int($0) }) { return now < then }
        if let now = until, let then = before.until { return now < then }
        return until != nil || parts["COUNT"] != nil
    }
}

/// Times travel as ms since 1970. Days without a time are midnight UTC of that date, wherever you are.
enum CalTime {
    static let dayMs: Int64 = 86_400_000

    static func day(_ year: Int, _ month: Int, _ day: Int) -> Int64 {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        return Int64(utc.date(from: DateComponents(year: year, month: month, day: day))!.timeIntervalSince1970) * 1000
    }

    /// The date `moment` falls on here.
    static func day(of moment: Date, in calendar: Calendar = .current) -> Int64 {
        let c = calendar.dateComponents([.year, .month, .day], from: moment)
        return day(c.year!, c.month!, c.day!)
    }

    /// Midnight here on a date that came as midnight UTC.
    static func midnight(_ day: Int64, in calendar: Calendar = .current) -> Date {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double(day) / 1000))
        return calendar.date(from: DateComponents(year: c.year, month: c.month, day: c.day))!
    }
}
