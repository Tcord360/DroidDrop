import AppKit

/// What a click on a phone notification opens.
enum NoteOpening: String, CaseIterable, Identifiable {
    case webApp, browser, phone
    var id: String { rawValue }

    var label: String {
        switch self {
        case .webApp: return "Its Mac app, web app, or the browser"
        case .browser: return "The default browser"
        case .phone: return "The app on the phone's screen"
        }
    }

    var explanation: String {
        switch self {
        case .webApp: return "The app on this Mac if you have it, such as Discord or WhatsApp. Otherwise the web app, if you added the site to the Dock with Safari (macOS 15 or newer), or your default browser. Apps without a website open on the phone's screen."
        case .browser: return "Always your default browser, also when you have an app for it on this Mac. Apps without a website open on the phone's screen."
        case .phone: return "Shows the phone's screen in a window and opens the notification there. Android asks on the phone each time whether the screen may be shown, until you turn that off below."
        }
    }
}

/// Where a click on a Gmail notification leads. Gmail doesn't say which mail it is.
enum GmailOpening: String, CaseIterable, Identifiable {
    case search, mail, phone
    var id: String { rawValue }

    var label: String {
        switch self {
        case .search: return "A search for that email"
        case .mail: return "The email itself, with your Gmail connected"
        case .phone: return "The email on the phone's screen"
        }
    }
}

/// Where a phone notification leads. It travels inside the Mac's notification, so a click still works after a restart.
struct NoteLink: Codable, Equatable {
    var key: String
    var package: String
    var title = ""
    var text = ""
    /// The small text at the top. For mail apps that's usually the address the mail came in on.
    var account: String?
    /// The app's own name for the conversation (Android's shortcut id).
    var chat: String?
    var isGroup = false
    /// A chat message, not a like or a reminder. Optional, for notifications an older version left on screen.
    var isMessage: Bool?
    /// The app's website, as the app itself told Android.
    var site: String?
    var posted = Date()
    /// The time the app itself put on it. For mail that can be when the mail came in.
    var time: Date?

    /// The closest page to this notification, or nil when the app has none.
    var url: URL? {
        if isGmail { return gmail }
        if Self.phoneOnly.contains(package) { return nil }
        if let page = conversation ?? (isMessage == true ? Self.inboxes[package] : nil) ?? Self.pages[package] { return URL(string: page) }
        // A website's own notification; the browser puts the site in the notification's name.
        if Self.browsers.contains(package) {
            guard let r = key.range(of: #"https://[A-Za-z0-9.-]+"#, options: .regularExpression) else { return nil }
            return URL(string: String(key[r]) + "/")
        }
        guard let site, site.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://\(site)/")
    }

    /// A well-known site, which can send notifications to this Mac as well.
    var hasKnownSite: Bool { isGmail || Self.pages[package] != nil }

    var isGmail: Bool { package == "com.google.android.gm" }

    /// The address the mail came in on, when Gmail says it.
    var mailbox: String? { account.flatMap { $0.contains("@") && !$0.contains(" ") ? $0 : nil } }

    /// Gmail takes an address with or without dots, and googlemail.com for gmail.com. The phone can have it written differently.
    static func isSameMailbox(_ a: String, _ b: String) -> Bool {
        func plain(_ address: String) -> String {
            let parts = address.lowercased().split(separator: "@", maxSplits: 1)
            guard parts.count == 2, ["gmail.com", "googlemail.com"].contains(parts[1]) else { return address.lowercased() }
            return parts[0].prefix { $0 != "+" }.filter { $0 != "." } + "@gmail.com"
        }
        return plain(a) == plain(b)
    }

    private static func gmailPage(_ mailbox: String?) -> String {
        "https://mail.google.com/mail/" + (mailbox.map { "?authuser=\(escape($0))" } ?? "")
    }

    /// An email itself, by Gmail's number for its conversation.
    static func gmail(_ mailbox: String, conversation: String) -> URL? { URL(string: gmailPage(mailbox) + "#inbox/" + conversation) }

    /// Searches that find this mail, the most exact one first.
    var gmailSearches: [String] {
        let time = mailTime.map { "-in:sent after:\(Int($0.timeIntervalSince1970)) before:\(Int($1.timeIntervalSince1970))" }
        return [time.flatMap { t in wordSearch.map { t + " " + $0 } }, time, wordSearch.map { $0 + " " + sinceYesterday }].compactMap { $0 }
    }

    /// Gmail doesn't say which mail it is, so this searches for it.
    private var gmail: URL? {
        let page = Self.gmailPage(mailbox)
        // By time when that's possible: Gmail marks every word of a search in the mail.
        if let (from, to) = mailTime {
            return URL(string: page + "#search/" + Self.escape("-in:sent after:\(Int(from.timeIntervalSince1970)) before:\(Int(to.timeIntervalSince1970))"))
        }
        guard let wordSearch else { return URL(string: page + "#inbox") }
        return URL(string: page + "#search/" + Self.escape(wordSearch + " " + sinceYesterday))
    }

    /// The words in the notification, as a search. Nil when there are none to use.
    private var wordSearch: String? {
        let subject = Self.searchWords(text.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
        // A few words of the subject are enough. Every condition more is another chance to find nothing.
        let sender = subject.count >= 3 ? [] : Self.searchWords(title)
        let search = [("from", sender), ("subject", subject)].filter { !$1.isEmpty }.map { "\($0):(\($1.joined(separator: " ")))" }
        return search.isEmpty ? nil : search.joined(separator: " ")
    }

    /// A day of room, because phones can be late with mail.
    private var sinceYesterday: String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy/MM/dd"
        return "after:\(day.string(from: posted.addingTimeInterval(-86400)))"
    }

    /// When the mail came in, with some room. Nil if the phone doesn't say (an older DroidDrop there) or it makes no sense.
    private var mailTime: (Date, Date)? {
        guard let time else { return nil }
        let late = posted.timeIntervalSince(time)
        guard late > -60, late < 7 * 86400 else { return nil }
        // Right at the notification it may be the notification's own time, and the mail came in somewhat earlier.
        return (time.addingTimeInterval(late > 5 ? -60 : -600), time.addingTimeInterval(60))
    }

    /// The words that are surely whole in the mail itself. Gmail shortens names and subjects with "…", also in the
    /// middle ("[Tcord3…] Run failed"), and reads signs such as - and : as part of the search.
    static func searchWords(_ text: String) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace).filter { !$0.contains("…") && !$0.contains("...") }
            .map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.inverted).lowercased() }
            .filter { $0.count >= 2 && $0.allSatisfy { $0.isLetter || $0.isNumber } && !["re", "fw", "fwd"].contains($0) }
        return Array(words.prefix(10))
    }

    /// The conversation itself, for apps whose own name for it works on their website too.
    private var conversation: String? {
        guard let chat else { return nil }
        func digits(after prefix: String = "", before suffix: String = "") -> String? {
            guard chat.hasPrefix(prefix), chat.hasSuffix(suffix), chat.count > prefix.count + suffix.count else { return nil }
            let n = chat.dropFirst(prefix.count).dropLast(suffix.count)
            return n.count <= 20 && n.allSatisfy { $0.isASCII && $0.isNumber } ? String(n) : nil
        }
        switch package {
        case "com.whatsapp", "com.whatsapp.w4b":
            return digits(before: "@s.whatsapp.net").map { "https://web.whatsapp.com/send?phone=\($0)" }
        case "org.telegram.messenger", "org.telegram.messenger.web":
            return digits(after: "ndid_").map { "https://web.telegram.org/a/#\($0)" }
        case "com.discord":
            // A channel in a server also needs the server's id, which the notification doesn't have.
            if isGroup && title.contains("#") { return nil }
            let numbers: [Substring] = chat.split(whereSeparator: { !($0.isASCII && $0.isNumber) })
            let ids = numbers.map(String.init).filter { (17...20).contains($0.count) }
            return ids.count == 1 ? "https://discord.com/channels/@me/\(ids[0])" : nil
        default: return nil
        }
    }

    /// The conversation in the Mac's own app. Nil when the notification doesn't say enough; then the app just comes to the front.
    var appLink: URL? {
        guard let page = conversation, let site = URLComponents(string: page) else { return nil }
        switch site.host {
        case "web.whatsapp.com": return URL(string: "whatsapp://send?\(site.query ?? "")")
        case "web.telegram.org": return URL(string: "tg://user?id=\(site.fragment ?? "")")
        case "discord.com": return URL(string: "discord://-\(site.path)")
        default: return nil
        }
    }

    private static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn:
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
    }

    private static let browsers: Set = ["com.android.chrome", "com.chrome.beta", "com.sec.android.app.sbrowser", "com.sec.android.app.sbrowser.beta",
                                        "com.microsoft.emmx", "com.brave.browser", "com.vivaldi.browser", "com.opera.browser", "org.mozilla.firefox"]

    /// Chat apps without a web version. Their websites are only about the app, so the phone's screen is more use.
    private static let phoneOnly: Set = ["org.thoughtcrime.securesms", "com.viber.voip", "jp.naver.line.android", "com.tencent.mm",
                                         "com.kakao.talk", "com.bereal.ft", "com.samsung.android.messaging"]

    /// Where messages are, for apps that also send other notifications.
    private static let inboxes = [
        "com.instagram.android": "https://www.instagram.com/direct/inbox/",
        "com.facebook.katana": "https://www.facebook.com/messages/",
        "com.twitter.android": "https://x.com/messages",
        "com.linkedin.android": "https://www.linkedin.com/messaging/",
        "com.reddit.frontpage": "https://www.reddit.com/chat",
        "com.zhiliaoapp.musically": "https://www.tiktok.com/messages",
    ]

    /// Apps whose website isn't simply the address they open links from.
    private static let pages = [
        "com.google.android.apps.messaging": "https://messages.google.com/web/conversations",
        "com.google.android.calendar": "https://calendar.google.com/",
        "com.google.android.apps.docs": "https://drive.google.com/",
        "com.google.android.apps.docs.editors.docs": "https://docs.google.com/document/",
        "com.google.android.apps.docs.editors.sheets": "https://docs.google.com/spreadsheets/",
        "com.google.android.apps.docs.editors.slides": "https://docs.google.com/presentation/",
        "com.google.android.apps.photos": "https://photos.google.com/",
        "com.google.android.keep": "https://keep.google.com/",
        "com.google.android.apps.dynamite": "https://chat.google.com/",
        "com.google.android.apps.tachyon": "https://meet.google.com/",
        "com.google.android.youtube": "https://www.youtube.com/",
        "com.google.android.apps.youtube.music": "https://music.youtube.com/",
        "com.google.android.apps.maps": "https://www.google.com/maps",
        "com.google.android.googlequicksearchbox": "https://www.google.com/",
        "com.google.android.apps.magazines": "https://news.google.com/",
        "com.google.android.apps.chromecast.app": "https://home.google.com/",
        "com.microsoft.office.outlook": "https://outlook.live.com/mail/",
        "com.microsoft.teams": "https://teams.microsoft.com/v2/",
        "com.microsoft.skydrive": "https://onedrive.live.com/",
        "com.whatsapp": "https://web.whatsapp.com/",
        "com.whatsapp.w4b": "https://web.whatsapp.com/",
        "org.telegram.messenger": "https://web.telegram.org/a/",
        "org.telegram.messenger.web": "https://web.telegram.org/a/",
        "com.discord": "https://discord.com/channels/@me",
        "com.Slack": "https://app.slack.com/client",
        "com.facebook.orca": "https://www.facebook.com/messages/",
        "com.facebook.katana": "https://www.facebook.com/notifications",
        "com.instagram.android": "https://www.instagram.com/",
        "com.instagram.barcelona": "https://www.threads.com/",
        "com.twitter.android": "https://x.com/notifications",
        "com.linkedin.android": "https://www.linkedin.com/notifications/",
        "com.reddit.frontpage": "https://www.reddit.com/notifications",
        "com.snapchat.android": "https://www.snapchat.com/web",
        "com.zhiliaoapp.musically": "https://www.tiktok.com/",
        "com.pinterest": "https://www.pinterest.com/",
        "com.spotify.music": "https://open.spotify.com/",
        "com.netflix.mediaclient": "https://www.netflix.com/",
        "tv.twitch.android.app": "https://www.twitch.tv/",
        "com.github.android": "https://github.com/notifications",
        "com.anthropic.claude": "https://claude.ai/",
        "com.openai.chatgpt": "https://chatgpt.com/",
        "notion.id": "https://www.notion.so/",
        "com.todoist": "https://app.todoist.com/",
        "com.dropbox.android": "https://www.dropbox.com/home",
        "com.yahoo.mobile.client.android.mail": "https://mail.yahoo.com/",
        "ch.protonmail.android": "https://mail.proton.me/",
        "com.strava": "https://www.strava.com/dashboard",
        "xyz.blueskyweb.app": "https://bsky.app/notifications",
        "com.tumblr": "https://www.tumblr.com/",
        "com.valvesoftware.android.steam.community": "https://store.steampowered.com/",
        "com.valvesoftware.android.steam.friendsui": "https://steamcommunity.com/chat/",
        "com.roblox.client": "https://www.roblox.com/home",
        "im.vector.app": "https://app.element.io/",
        "us.zoom.videomeetings": "https://app.zoom.us/wc",
        "com.google.android.apps.classroom": "https://classroom.google.com/",
        "com.google.android.apps.tasks": "https://tasks.google.com/",
        "com.google.android.apps.bard": "https://gemini.google.com/app",
        "com.android.vending": "https://play.google.com/store/apps",
        "com.microsoft.todos": "https://to-do.live.com/",
        "com.trello": "https://trello.com/",
        "com.asana.app": "https://app.asana.com/",
        "com.ticktick.task": "https://ticktick.com/webapp/",
        "com.duolingo": "https://www.duolingo.com/learn",
        "com.patreon.android": "https://www.patreon.com/home",
    ]

    /// macOS itself picks the web app from the Dock when one covers the address (since macOS 15).
    /// Naming the browser goes around that.
    static func open(_ url: URL, inBrowser: Bool) {
        if inBrowser, let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com/")!) {
            NSWorkspace.shared.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
