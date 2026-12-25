import AppKit

/// Apps on this Mac that show the same things as an app on the phone, by the phone app's package.
enum MacApps {
    /// Bundle identifiers, the most likely one first.
    private static let known: [String: [String]] = [
        "com.discord": ["com.hnc.Discord", "com.hnc.DiscordPTB", "com.hnc.DiscordCanary"],
        "com.whatsapp": ["net.whatsapp.WhatsApp", "desktop.WhatsApp"],
        "com.whatsapp.w4b": ["net.whatsapp.WhatsApp", "desktop.WhatsApp"],
        "org.telegram.messenger": ["ru.keepcoder.Telegram", "org.telegram.desktop", "com.tdesktop.Telegram"],
        "org.telegram.messenger.web": ["ru.keepcoder.Telegram", "org.telegram.desktop", "com.tdesktop.Telegram"],
        "org.thoughtcrime.securesms": ["org.whispersystems.signal-desktop"],
        "com.viber.voip": ["com.viber.osx"],
        "jp.naver.line.android": ["jp.naver.line.mac"],
        "com.tencent.mm": ["com.tencent.xinWeChat"],
        "com.kakao.talk": ["com.kakao.KakaoTalkMac"],
        "com.Slack": ["com.tinyspeck.slackmacgap"],
        "com.facebook.orca": ["com.facebook.archon"],
        "com.twitter.android": ["maccatalyst.com.atebits.Tweetie2"],
        "com.microsoft.teams": ["com.microsoft.teams2", "com.microsoft.teams"],
        "com.microsoft.office.outlook": ["com.microsoft.Outlook"],
        "com.microsoft.todos": ["com.microsoft.to-do-mac"],
        "us.zoom.videomeetings": ["us.zoom.xos"],
        "im.vector.app": ["im.riot.app"],
        "com.spotify.music": ["com.spotify.client"],
        "com.valvesoftware.android.steam.community": ["com.valvesoftware.steam"],
        "com.valvesoftware.android.steam.friendsui": ["com.valvesoftware.steam"],
        "com.anthropic.claude": ["com.anthropic.claudefordesktop"],
        "com.openai.chatgpt": ["com.openai.chat"],
        "notion.id": ["notion.id"],
        "com.todoist": ["com.todoist.mac.Todoist"],
        "com.ticktick.task": ["com.TickTick.task.mac"],
        "com.trello": ["com.atlassian.trello"],
        "ch.protonmail.android": ["ch.protonmail.desktop"],
    ]

    /// Where an app is; the tests put something else here.
    nonisolated(unsafe) static var find: (_ bundle: String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }

    /// The Mac's version of this phone app, when it's installed.
    static func installed(for package: String) -> URL? { (known[package] ?? []).lazy.compactMap { find($0) }.first }

    /// Whether the Mac's version is running, so that it can show notifications itself.
    @MainActor static func isRunning(for package: String) -> Bool {
        (known[package] ?? []).contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    /// Brings the app to the front, at the conversation when there's a link to it. Says whether that worked.
    static func open(_ app: URL, _ link: URL?, done: @escaping @MainActor (Bool) -> Void) {
        let finished: @Sendable (NSRunningApplication?, Error?) -> Void = { _, error in Task { @MainActor in done(error == nil) } }
        let how = NSWorkspace.OpenConfiguration()
        if let link { NSWorkspace.shared.open([link], withApplicationAt: app, configuration: how, completionHandler: finished) }
        else { NSWorkspace.shared.openApplication(at: app, configuration: how, completionHandler: finished) }
    }
}
