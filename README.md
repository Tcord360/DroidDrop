# DroidDrop — Android → Mac → iCloud Photos

DroidDrop used to be called PhotoSync, and briefly DropDroid. A few hidden names still say PhotoSync, because changing them would lose your settings, pairing or permissions: the app IDs (`com.photosync.…`), the Mac's settings folder in `~/Library/Application Support`, the sleep helper's log and what the phone and Mac call each other on the network.

Two small apps:

- **DroidDrop for Android** finds your Mac on your Wi-Fi and sends it any photos and videos it hasn't sent before.
- **DroidDrop for Mac** (menu bar) receives them into an inbox folder, adds them to the Photos app, and can then remove the inbox copy. With iCloud Photos turned on, Photos uploads everything to iCloud by itself.

```
Android phone ──Wi-Fi──▶ Mac inbox folder ──▶ Photos library ──▶ iCloud Photos
                                     └─ optional: move inbox copy to Trash / delete it
```

## 1. Mac app

Needs macOS 13 Ventura or newer and Apple's free developer tools (`xcode-select --install` in Terminal if you don't have them).

```bash
cd mac
./build_app.sh
```

Move the resulting `DroidDrop.app` to Applications and open it. A droplet icon appears in the menu bar.

- When asked, **allow access to Photos** and **allow incoming network connections**.
- In the **Photos** app, open Settings › iCloud and turn on **iCloud Photos**. Choose **Optimize Mac Storage** there too, otherwise Photos keeps a full-size copy of every photo on your Mac and you won't save space.

Menu bar options:

| Setting | What it does |
|---|---|
| Add received photos to Photos | Imports each received file into the Photos library |
| Album | Also puts them in this album (default "From Android"; leave empty for none) |
| After adding | **Keep the file**, **Move file to Trash**, or **Delete file**. This only ever happens *after* Photos has accepted the photo |
| Inbox | Where received files land (default `~/Pictures/DroidDrop Inbox`) |
| Clean Up N | Applies the "After adding" setting to files that were imported earlier |

## 2. Android app

Install `DroidDrop-android.apk` on the phone (Android 8 or newer; you'll need to allow installing apps from your browser or file manager). To build it yourself instead, open the `android` folder in Android Studio and press Run.

1. Open DroidDrop and allow access to **all** photos and videos (and notifications, for the progress bar).
2. Your Mac appears in the list. Tap it and enter the 6-digit code from the Mac's menu bar.
   If it doesn't appear, tap **Enter IP address** and type the address shown in the Mac menu.
3. Choose whether to send the photos already on the phone or only new ones.

Options: include videos, camera photos only (skips screenshots/WhatsApp/downloads), only on Wi-Fi, and automatic sync about every 30 minutes.

## With a cable

Plug the phone into the Mac, and everything goes over the cable instead of Wi-Fi: photos, files, the clipboard, notifications, screens, all of it. It also works without any Wi-Fi, and pairing does too. Pull the cable and it goes on over Wi-Fi; plug it in and it's back on the cable. What's going on, like a file, a screen or DeX, just continues.

- **The first time**, unlock the phone and let DroidDrop use the cable when Android asks; tick the box to always allow it. macOS may ask whether the phone may connect. If the Mac doesn't know the phone yet, click **Connect** next to it in the Mac menu.
- The Mac menu says *by cable* and the phone's Mac tab *Connected with a cable*.
- A connection that's already open, like a screen that's being shown, stays where it is. A file that's being sent finishes first.
- **How fast it is** depends on the slowest part: the phone's USB port, the cable and the Mac's port. A Thunderbolt cable works, but doesn't make a phone's port faster.
- Samsung phones block USB while they're locked. Plug it in unlocked, or unlock it afterwards.
- While the cable is used, macOS apps that copy files over USB (MTP) can't see the phone. A phone that shares its internet connection over USB keeps doing that, and DroidDrop then stays on Wi-Fi. Turn the cable off in Settings › Phone on the Mac.
- With USB debugging on and allowed for this Mac, it goes through adb, and nothing on the phone changes.

## Without Wi-Fi: Bluetooth

When there's no Wi-Fi, hotspot or cable, the phone and the Mac can connect straight to each other over Bluetooth. Turn on **Bluetooth as a backup** in the phone's Mac tab, and allow it on both. It needs Android 12 or newer.

- **What works:** notifications and replies, alarms, ringing, battery, locking the Mac, media buttons, calendars, the trackpad and keyboard both ways, and copied text.
- **What waits:** photos, screens, DeX, the phone's storage and the Mac's files, and copied pictures over 1 MB. Bluetooth carries some 40 KB a second.
- **Files** up to 1 MB just go. For more, both the phone and the Mac ask first and say how long it takes: **Send anyway**, or wait for Wi-Fi, after which they go by themselves.
- It's only used when nothing else leads to the Mac, and it moves back by itself. That can take a minute or two; turning on the phone's screen makes it look right away.
- You don't pair anything in Bluetooth settings. Everything is encrypted with the key the phone and Mac already share.

## Clipboard sync

Copy on your Mac and paste on your phone, and the other way around: text and pictures, encrypted, straight from one device to the other. In DroidDrop's settings on the Mac, open **Clipboard** and click **Pair a Phone**; on the phone, tap **Set up clipboard sync** and compare the code. A phone that was away gets the last thing you copied if it's back within 10 minutes. What a password manager marks as private stays on the Mac.

Android doesn't let apps see the clipboard in the background, so sending from the phone by itself needs DroidDrop turned on under Accessibility. Without that, use *Send to Mac* in the menu of selected text or the *Send clipboard* tile.

It used to be a MacMod's tool of its own, [MacClip](https://github.com/Tcord360/MacClip), whose README describes the [protocol](https://github.com/Tcord360/MacClip#protocol). DroidDrop turns that tool off and goes on with its settings and paired phones (`ClipMove.swift`). The Mac side is `mac/Sources/DroidDropMac/Clip*.swift`, the phone side `android/app/src/main/java/com/photosync/android/clip`. `clip_test.py` tests the first with the real clipboard, `clip_e2e.py` the second on an emulator.

## Phone and Mac

Once the phone is paired for photos, tap **Connect** under *Phone and Mac* in the app. Both screens show a 6-digit code; if it's the same, confirm on both. Then you get:

- **Phone notifications on the Mac.** Allow DroidDrop to read notifications when the phone asks, and allow notifications on the Mac. Closing one on the Mac closes it on the phone, messages have a **Reply** button, and **Mute This App** keeps an app off your Mac. Choose the apps under **Apps that send notifications** on the phone or in Settings › Phone on the Mac, with one button for all of them. Silent and ongoing notifications stay on the phone. From Android 15 on, Android itself hides one-time codes from apps like this one.
- **Your Mac's notifications on the phone** (off at first). Turn it on in the phone's Mac tab, or in Settings › Phone on the Mac. They also come while the Mac is locked, clearing one on the Mac clears it on the phone, and one that the phone shows already isn't shown again. Choose the apps on either side; an app that's missing from the list shows up once it has sent a notification. macOS has no official way to read other apps' notifications, so DroidDrop reads Notification Center's database (`MacNotes.swift`), which needs **Full Disk Access** in System Settings › Privacy & Security. That also opens your other files to the app, and a macOS update can break this.
- **Show the phone app's own name and icon** (Settings › Phone, off until you turn it on). macOS always shows the name and icon of the app that sends a notification, and on a lock screen with hidden previews nothing else, so DroidDrop makes a tiny app for each phone app, with its name and icon, in its support folder. macOS asks once per app whether it may send notifications; until you allow it, its notifications come from DroidDrop as before. Each app gets its own line in System Settings › Notifications, and a Focus that allows DroidDrop has to allow these apps too.
- **Hide what this Mac already shows** (off at first) leaves out a phone notification when the same one comes in on the Mac itself. macOS doesn't share notifications between apps, so with its Accessibility permission DroidDrop reads the banners on the screen, remembers them for a minute in memory, and compares (`TwinNotes.swift`). It doesn't see banners that a Focus or an app's own settings hold back.
- **Clicking a notification** opens the app's website. In Settings › Phone, choose what that opens: the app on this Mac if there is one (`MacApps.swift` has the list, such as Discord, WhatsApp, Telegram and Signal), the web app if you added the site to the Dock with Safari (macOS 15 or newer) and otherwise your default browser, always the default browser, or the notification itself in a window with the phone's screen. Gmail doesn't tell other apps which mail a notification is about, so a click searches for mail that came in at that time; under **For Gmail, open** you can choose the mail itself instead, on the phone's screen or, with your Gmail connected, on the Mac. Connecting takes an [app password](https://myaccount.google.com/apppasswords) from Google, which gives access to all your mail; it stays in the Mac's keychain, goes only to Google, and is used when you connect and when you click a Gmail notification (`GmailLookup.swift`). Every Gmail address on the phone has to be connected by itself; Settings lists the ones that aren't, and says why the last click could only search. Telegram and Discord chats open directly, and WhatsApp's when it tells the number; a message in a Discord server opens Discord, because the notification doesn't say which server. Messages from Instagram, Facebook, X, LinkedIn, Reddit and TikTok open the inbox there. Signal, Viber and other chat apps without a web version open on the phone's screen. Apps without a website open on the phone's screen. `NoteLink.swift` has the list of websites; for other apps the phone finds it in the app's own links (Android 12 or newer).
- **The phone's screen without a question every time.** Android asks each time whether the screen may be shown. To allow it once and for all, turn on USB debugging, connect the phone with a cable, and click **Stop Asking…** in Settings › Phone. It needs adb, which comes with Android Studio. By hand it's `adb shell appops set com.photosync.android PROJECT_MEDIA allow` (`default` instead of `allow` brings the question back). Turn on **Control from your Mac** too, or DroidDrop asks with a notification of its own.
- **Alarms on the Mac.** When an alarm rings on the phone, the Mac shows it with **Dismiss** and **Snooze**. Either one works on both: what you do on the Mac happens on the phone, and stopping it on the phone clears it on the Mac. The phone does the ringing, so without a connection an alarm just rings there as always; swiping it away on the Mac leaves it ringing too. DroidDrop draws the alarm itself, with the icon of the phone's clock app, because macOS hides two buttons behind Options, in macOS's own Liquid Glass and at the place and size of its notifications (`GlassCard.swift`); Settings has a clearer kind too. It moves down for macOS's own notifications and back up when they go, if DroidDrop (or MacMod's) may use Accessibility; without that they can overlap (`NativeBanners.swift`). Choose its sound there, one of macOS's or a file of your own, once or repeating, and have the trackpad vibrate in a ready-made pattern, one you tap yourself with a key for each of its three strengths, or one made from the rhythm of a sound (`AlarmSignals.swift`, `VibrationPattern.swift`; `TrackpadVibration.swift` uses a private part of macOS, because the public one only works under a finger). In Settings › Phone, choose how long it stays on screen, 12-hour (AM/PM) or 24-hour time, and whether to snooze for as long as the phone's clock is set to, or for a time of your own. For a time of your own, and when the clock app stopped without snoozing, DroidDrop on the phone rings itself. An alarm or timer that you swiped away, or that left the screen by itself, goes to macOS's Notification Center as missed; a click there shows it again while it still rings. One that you dismissed or snoozed doesn't, and the phone's own "Missed alarm" isn't shown twice. It needs DroidDrop's access to notifications, and works with the clock apps of Samsung, Google and Android itself. Samsung's Clock only reacts to its own buttons on the screen, so there DroidDrop also needs **Stop alarms from your Mac** (an accessibility service that only looks at the Clock, when you choose a button). It works with others that show a ringing alarm the usual way.
- **Files both ways.** On the phone, share any file and choose **DroidDrop**. It goes straight to *Downloads* on the Mac, or to the folder you choose in Settings › Phone; while that folder isn't there, like on a disk that's away, to *Downloads*. Shared text and links go to the Mac's clipboard if Clipboard sync is on, and otherwise arrive as a text file. On the Mac, click the paper plane next to your phone and drop files on the window; they arrive in the phone's *Download* folder. A bar in the notifications and in the app shows how far your files are and how long they still take. If the Mac is asleep or offline, the phone says so, with a switch to send them automatically when it's back. Files for a phone that's away wait for it.
- **Find my phone.** Click the bell in the Mac menu, and the phone rings at full volume, even on silent. It stops after a minute, or when you tap it.
- **Battery.** The Mac menu shows how full the phone is. The Mac notifies you when the phone is down to 20% and when it's full; change or turn off both levels in Settings › Phone. For a MacBook, the phone does the same about the Mac's battery: choose **Mac battery low** and **Mac charged** in the phone's Mac tab. Both work while the two are connected. A phone that stops charging at 80 or 90% to protect its battery never gets to full, so choose that level.
- **The phone's storage in Finder.** Click the disk next to your phone in the Mac menu. The first time, the phone asks for access to all files. Turn on **Open the phone's storage automatically** in Settings › Phone to have it there whenever the phone is connected. It disappears about 20 seconds after the phone does. What you delete there is gone at once, not in the Trash. An SD card shows up as a second folder (Android 11 or newer).
- **Lock your Mac.** In the phone's Mac tab, tap **Lock your Mac**. It locks right away, like Lock Screen in the Apple menu.
- **The phone as trackpad and keyboard.** In the phone's Mac tab, tap **Trackpad and keyboard**. Tap to click, two fingers to right-click or scroll, tap-then-hold to drag, three fingers for Mission Control and spaces. macOS has to allow DroidDrop (or MacMod's) to control the Mac; it shows the steps the first time. Turn it off in Settings › Phone.
- **The Mac's trackpad and keyboard on the phone.** Click the pointer next to your phone in the Mac menu, or **Control Phone**. A pointer appears on the phone; Esc or a right-click is Back, ⌘H is Home, ⌘R shows recent apps. Press ⌘Esc to get your Mac's pointer back; Settings can change those keys, and ⌃ and ⌘ together always works too. Android asks for this in Accessibility the first time. Typing needs Android 13 or newer.
- **The phone's screen on the Mac.** Click the pointer next to your phone in the Mac menu and choose **Show Phone Screen**. Android asks on the phone each time whether the screen may be shown. Click to tap, drag to swipe, and type with the window in front.
- **Mirroring in full screen.** Click the arrows next to your phone in the Mac menu (**Mirror in Full Screen**), or **Mirror this screen to your Mac** in the phone's Mac tab. The phone's screen fills the Mac's, turns along when you turn the phone, and a circle shows where your finger is, with a ring at each tap. ⌘W closes it and ⌃⌘F leaves full screen. The circles need **USB debugging** turned on on the phone, and a USB cable once (the same as DeX), because Android tells no app about touches meant for others. Without that, the mirroring works without circles.
- **Samsung DeX on the Mac's screen.** Click **Start** at Samsung DeX in the Mac menu, or **Start DeX** in Settings → Phone, or **Start DeX on your Mac** in the phone's Mac tab. It fills the screen, and the Mac's trackpad and keyboard work in it as a real mouse and keyboard; ⌘ is Control there. Press ⌘Esc to get your Mac's pointer back; Settings can change those keys, and ⌃ and ⌘ together always works too. It needs One UI 8 or newer and **USB debugging** turned on in the phone's Developer options, because Android lets only its own tool for developers (adb) start DeX on a display like this. DroidDrop shows the steps, and offers to get adb from Google if the Mac doesn't have it. Start it with a USB cable once; after that it also works over Wi-Fi (wireless debugging isn't needed, and Settings can turn this off). A restart of the phone ends that; plugging the cable in once brings it back, without opening DeX. Samsung doesn't support this way, so an update of One UI can break it. The sound stays on the phone, and protected video (Netflix) stays black.
- **The Mac's screen on the phone.** In the phone's Mac tab, tap **Your Mac's screen**. The glass works as a trackpad for the pointer in the picture: slide to move, tap to click, two fingers to right-click or scroll. To drag, hold still until it buzzes (or tap first), then slide. Pinch to zoom in; the picture follows the pointer. **Full screen** hides everything else, and the back gesture brings it back. Switch displays if the Mac has more than one. macOS has to allow screen recording for DroidDrop (or MacMod's); it shows the steps the first time.
- **The phone as a second display.** In the phone's Mac tab, tap **Second display for your Mac**. The Mac gets an extra display with the phone's shape, next to the others, so you can drag windows onto it. If macOS asks what to do with the new display, choose Extend. Move it in System Settings › Displays; macOS remembers that. The phone is a touchscreen for it: tap to click, slide to scroll, hold and then slide to drag, hold and let go to right-click. Swipe back for the keyboard and **Size**, which sets how much fits. When you close it, or a minute after the phone is locked or gone, the display goes and macOS moves its windows back. It needs the same permissions as the Mac's screen. macOS has no official way for apps to add a display, so a macOS update can break this.
- **The Mac's files on the phone.** In the phone's Mac tab, tap **Your Mac's files** to look around, open, share, rename and download files, or add some from the phone. The Mac is also a place in Android's Files app, so any app can open and save files there. The first time, the Mac asks whether that's allowed, and macOS may ask about folders like Documents; turn it off in Settings › Phone. The phone sees your home folder, iCloud Drive and other disks, but no hidden files, not the Library folder and not the inside of apps. An app on the phone changes a copy; the Mac puts it in the place of the original in one step, once all of it has arrived. The version before stays under *File › Revert To* in Mac apps that have it. If the file also changed on the Mac, both are kept. What you delete goes to the Mac's Trash.
- **What plays on your Mac, on the phone.** A video in the browser, Spotify, Music: whatever the Mac shows as Now Playing also shows on the phone as something that plays, with its picture. Android's own player, widget apps and headset buttons control it. The sound stays on the Mac, and music on the phone just keeps playing. Turn it off with **What plays on your Mac** in the phone's Mac tab.
- **What plays on the phone, on the Mac.** See and control it in the Mac menu, and in macOS's own media player: Now Playing in Control Center and the menu bar (from macOS 27.3 on a Live Activity), with the media keys. macOS has one place there, so what plays on the Mac itself goes first. Turn it off in Settings › Phone. When the phone only repeats what the Mac plays, like Spotify does on all your devices, it isn't shown. Neither is what a Linux computer plays, which KDE Connect, GSConnect or Zorin Connect show on the phone. The phone needs access to notifications for this, because that's how Android lets one app control another's media.
- **One calendar.** Turn on **Merge the Mac's and the phone's calendars** in Settings › Calendar on the Mac, and **Calendars on your Mac** on the phone. Events from Apple's calendars then also show on the phone, and Google's on the Mac, without signing in to Google. You choose which calendars take part and where copies go, and see what will happen before anything does. After that it syncs when something changes, when the Mac wakes up, when the phone connects, and every so often (30 minutes unless you choose otherwise under **Also sync every**). See [Merging calendars](#merging-calendars) for the rules.
- **A phone icon in the menu bar** with a card for your phone: its name, mobile signal and battery, and a round button for each thing to do with it. Rest the pointer on a button to see its name. Drop files on the icon to send them. Choose what's in the menu, and in what order, in Settings › Phone Icon, or turn it off there.
- **A notification when the phone connects**, if you turn it on in the phone icon's menu (*Notify When Phone Connects*) or in Settings › Phone. A connection that drops and is back within a minute stays quiet.

## Controls in Glass Center

Glass Center (`com.glasscenter.app`, a control panel for the phone) can show DroidDrop's controls: the Mac connection, sending the clipboard, locking the Mac, the trackpad, the Mac's screen, the second display, the Mac's files, syncing photos and DeX. DroidDrop offers them through a `ContentProvider` (`controls/GlassProvider.kt`), which only answers an app with Glass Center's name and signing key, on Android 9 and newer. What they are and do is in `controls/Controls.kt`.

## Merging calendars

- **Nothing is deleted for you.** An event you delete on one side stays on the other and doesn't come back. That's also so for one day of a repeating event, and for its last days. Only duplicates can be deleted, one at a time, after you choose in **Review**.
- **Changes follow**, both ways. If the title, place, notes or time changed on both sides, you pick which one is right.
- **Nobody gets mail because of it.** Events with other people in them are copied without those people, and the original is never written to. If you change the copy, only the copy changes.
- **Duplicates wait.** The same event twice in one place, or two that are almost the same (*Dentist* and *Dentist appointment* at the same time), are shown for you to decide.
- **The same Google account on the Mac too?** Then its events are there already and aren't copied. Copies from the Mac go to a new calendar that's only on the phone, or you'd see each of them twice on the Mac.
- On the Mac, copies go to a new calendar called *From Phone*, unless you choose another. If you want to stop, you can remove that calendar in one go.
- It looks from a year back to two years ahead. New copies get the alerts of the original; later changes to alerts don't follow. A repeating event that's more often than daily, or has loose extra dates, isn't copied.
- After the first time, more than 40 new events or changes at once wait until you've looked at them.

`CalendarPlan.swift` has the rules, `CalendarMerger.swift` carries them out, and `MacCalendars.swift` and `PhoneCalendars.kt` read and write. The tests only use made-up calendars.

## Receiving while the Mac sleeps

Turn on **Receive while asleep or lid closed** in the Mac menu and choose a timetable (every 15 minutes to 4 hours). The first time, macOS asks for your password: that installs a small helper (`/Library/LaunchDaemons/com.photosync.sleephelper.plist`, source in `mac/helper/`), because a sleeping Mac runs no apps.

- The Mac wakes on the timetable, counted on the clock (for example every hour on the hour).
- With the lid closed, it stays awake only while the phone is sending or Photos is importing, at least 90 seconds and at most the limit you chose, then goes straight back to sleep.
- The phone knows the same timetable and syncs 40 seconds after each wake.
- It skips wake-ups below 20% battery (unless charging), and backs off as soon as anyone uses the Mac. "Can't sleep" mode is always undone, even if the helper crashes or the Mac restarts.
- Log: `/Library/Logs/PhotoSync-sleephelper.log`. Turn the toggle off, then **Remove sleep helper** to uninstall it.

Rough cost: about 2–5 minutes awake per wake-up, so roughly 0.5–1% battery per hour with hourly wake-ups.

## Updates

Both apps have an **Update** button: at the bottom of the Mac menu, and at the bottom of the Android app, or at the top of either when a newer version is ready. It downloads the newest build from this repository's [latest release](https://github.com/Tcord360/DroidDrop/releases/tag/latest).

- **Your settings are kept.** On the Mac, preferences, paired phones and sync history live outside the app (`~/Library/Preferences/com.photosync.mac.plist`, `~/Library/Application Support/PhotoSync`). Only the app itself is replaced, and a backup goes into `Application Support/PhotoSync/Backups` first. On Android, the system keeps an app's data when an update is signed with the same key.
- **A new version is built automatically** every time code is pushed to `main`, through GitHub Actions (`.github/workflows/build.yml`).
- **If the Android app was signed with another key** (builds made without the `ANDROID_KEYSTORE` secret below), Android makes you uninstall it before installing a newer version. The update button detects this and saves the new APK to Downloads. After reinstalling, pair with the Mac and choose **Restore**. The Mac keeps a copy of each phone's settings, updated whenever you change one, plus its history of sent photos. Restoring brings both back, so nothing is sent twice.
- **Optional: two repository secrets keep the signing key the same between builds:** `ANDROID_KEYSTORE` and `MAC_SIGNING_P12`. Without them, Android refuses to install the update, and macOS asks for Photos access again after each one.

## Good to know

- **Nothing is sent twice.** The Mac remembers every photo it has received, per phone, even after you delete it from the inbox or from Photos.
- **Location data is kept.** Photos keep their GPS info, provided you allowed the app access to all photos.
- **The app can't see when the iCloud upload finishes.** Apple doesn't let apps read iCloud upload status. Once Photos has a photo, Photos uploads it. You can check progress at the bottom of the Library view in Photos.
- **Removing inbox copies is safe** because Photos keeps its own copy. To actually free disk space, you need **Optimize Mac Storage** (see above).
- **Nothing is deleted from the phone.**
- **Background syncs may be delayed.** Android may postpone them to save battery. Open the app and tap **Sync now** if you want it immediately.
- **Use it on your home network only**, or with a cable. Photos go over plain HTTP on your local network, protected by a pairing token. (Clipboard sync and Phone and Mac are encrypted.) Fine at home, but don't use it on public Wi-Fi.

## Protocol (for tinkering)

| Request | Body / headers | Reply |
|---|---|---|
| `GET /ping` | – | `{"app":"PhotoSync","name":…}` |
| `POST /pair` | `{"code","deviceName"}` | `{"token","name"}` |
| `POST /check` | `{"keys":[…]}` + `X-PhotoSync-Token` | `{"missing":[…]}` |
| `PUT /upload` | raw file + `X-PhotoSync-Token`, `X-Key`, `X-Filename`, `X-Mime`, `X-Date-Taken` | `{"ok":true}` |

`GET /ping` also gives `"link"`, the port of the encrypted connection below. `POST /link` with `{"id"}` and the token lets the phone with that id pair for it during the next two minutes.

**Phone and Mac** (port 8768 or a free one) uses [Clipboard Sync's protocol](https://github.com/Tcord360/MacClip#protocol): the same pairing, encryption and framing. The messages inside:

| Message | From | |
|---|---|---|
| `status` | phone | `battery` in %, `charging` |
| `mac-notes-set` | phone | `on`: show the Mac's notifications on the phone; the Mac answers with `mac`, where `notes` is `on`, `off` or `denied` |
| `mac-note` | Mac | `key`, `id` (the app's bundle identifier), `app`, `title`, `sub`, `text`, `when` (ms); a PNG icon follows, when there is one |
| `mac-note-gone` | Mac | `key`; it was cleared on the Mac |
| `mac-apps-ask` | phone | asks for `mac-apps` |
| `mac-apps` | Mac | `apps`: a list of `id`, `name` and `on` |
| `mac-apps-set` | phone | `on`, and `id` for one app or without it for all; the Mac answers with `mac-apps` |
| `mac-battery` | Mac | `battery` in %, `charging` (on power), when the phone connects and when either changes; only from a Mac with a battery |
| `note` | phone | `key`, `pkg`, `app`, `title`, `text`, `reply` (can be answered); a PNG icon follows. `when` is the time the app put on it, and `photo` says the icon is a picture from the message and not the app's icon. To find it on the web: `time`, `group`, `msg` (a chat message), and when known `sub` (small text, often the account), `chat` (the app's id for the conversation) and `site` |
| `note-gone` | phone | `key` of a notification that was closed |
| `note-dismiss`, `note-reply` | Mac | `key`, and `text` for a reply |
| `note-open` | Mac | `key`, `pkg`; opens the notification on the phone, or its app when it's gone |
| `icon-ask` | Mac | `pkg`; asks for that app's icon |
| `app-icon` | phone | `pkg`; a square PNG of 512 pixels follows |
| `apps-ask` | Mac | asks for `apps` |
| `apps` | phone | `apps`: a list of `pkg`, `name` and `on`, whether its notifications go to the Mac |
| `apps-set` | Mac | `on`, and `pkg` for one app or without it for all, also ones installed later; the phone answers with `apps` |
| `alarm` | phone | `id`, `title`, `time`, `pkg`, `app` (the clock app; `icon-ask` gets its icon): an alarm rings; also said again after connecting |
| `alarm-gone` | phone | `id`; it stopped, whoever did that |
| `alarm-dismiss`, `alarm-snooze` | Mac | `id`; for snoozing `minutes`, or 0 for what the clock app is set to |
| `alarm-stuck` | phone | `id`; it still rings after one of those. `access`: the phone has to allow DroidDrop to press the clock's buttons first. `details`: what the clock shows, without names |
| `ring` | Mac | `on`; the phone answers with `ringing` and `on`, also when someone stops it there |
| `file-begin`, `file-data`, `file-end` | both | `id`; `name` and `size` at the start, up to 512 KB per piece |
| `file-got` | both | `id`, `got`: how many bytes arrived. Only when `file-begin` had `ack`, as over Bluetooth, where at most 64 KB is underway |
| `file-ok`, `file-error` | both | the answer, once the file is saved or refused |
| `storage` | phone | `on` (the person's choice), `allowed` (by Android), `camera` (the camera's folder) |
| `mac-ask` | phone | asks for the Mac's details |
| `mac-lock` | phone | locks the Mac |
| `bluetooth` | phone | `on`: the person turned Bluetooth as a backup on or off there |
| `mac` | Mac | `model`, `chip`, `system`, `memory`, `disk` and `free` in bytes, `screens` with `name`, `builtin`, `inches`, `width`, `height`; `files`: `on`, `off`, or `ask` when nobody at the Mac chose yet; `dex` when the phone can send `dex-start`; `locked`; `bluetooth`: `on`, `off`, or what's in the way (`ask`, `denied`, `unpowered`, `none`, `missing`); `inbox`, the name of the folder that files from the phone go to. Also sent when that changes |
| `files-ask` | phone | shows the question about its files on the Mac |
| `storage-ask` | Mac | shows the question about access to all files on the phone |
| `storage-open` | Mac | `id`, `base`; the phone opens another connection for it, see below |
| `control-start`, `control-stop` | phone | its trackpad is open or closed |
| `control` | Mac | `on` (the person's choice), `allowed` (by macOS) |
| `input` | phone | `k`: `move` (`x`, `y`), `button` (`b`, `on`, and `drag` when it can't be half a double click), `scroll` (`p`: `begin`, `move`, `end`; at the end `x` and `y` are the speed per second), `text` (`s`), `key` (`key`, `mods`) |
| `touch-start`, `touch-stop` | Mac | starts and ends control of the phone |
| `touch-state` | phone | `on`, `allowed` (by Android), `typing` (whether it can take text) |
| `touch` | Mac | `k`: like `input`, with `key`'s `shift`, and `do` (`back`, `home`, `recents`, `copy`, …) |
| `screen-ask`, `screen-stop` | Mac | asks to see the phone's screen, with the `id` of the connection for the video, and `note` and `pkg` to open that notification once it's allowed |
| `screen-off` | phone | `id`; the person said no |
| `mac-screen-start`, `mac-screen-stop`, `mac-screen-next` | phone | starts and ends the Mac's screen, or goes to its next display; `seen` and `pointer` say that the phone confirms pictures and draws the pointer itself. With `extra`, it's a display made for the phone, with `w` and `h` pixels and `tall` points high; `keep` in the stop message leaves that display there for a minute |
| `mac-screen` | Mac | `on` (the person's choice), `allowed` (by macOS), `id` of the connection for the video, `displays`, and the pointer's place as `x`, `y`. For a display made for the phone also `extra`, its width in points as `wide`, `waiting` while macOS asks what to do with it, or `failed` |
| `media-ask` | both | `on`: whether this side wants to hear what plays on the other. Nothing about media is sent before this |
| `media` | both | `on`, and unless that's false `title`, `artist`, `album`, `app`, `pkg`, `playing`, `pos` and `dur` in ms (no `dur` when it's unknown), `rate`, `can` (a list of what `media-do` can do) and `art`, a name for the picture. The first time a picture is named, its JPEG follows |
| `media-do` | both | `do`: `play`, `pause`, `next`, `previous` or `seek` with `pos` |
| `cal-ask` | Mac | shows the question about the phone's calendars |
| `cal-state` | phone | `on`: whether the Mac may merge the calendars |
| `cal-changed` | phone | something changed in them |
| `cal-list`, `cal-read`, `cal-add`, `cal-change`, `cal-remove`, `cal-new` | Mac | `id`, and what it's about: a time window as `from` and `to` (ms), `ids`, an `event` (`CalEvent` in `CalendarPlan.swift`), the `cal` it goes to, the `fields` to change, times to leave out as `without`, the `name` of a new calendar |
| `cal-answer` | phone | the `id` of the question; the answer follows as JSON (for `cal-read` one event per line, in pieces while `more` is true), or `error` |
| `ping`, `pong` | both | every 25 seconds while the phone is awake; the Mac asks when its storage is open and it went quiet |

**Storage.** The phone runs a small WebDAV server (`DavServer.kt`) that isn't on the network. The Mac opens a port only it can reach, and macOS mounts `http://127.0.0.1:<port><base>/`; `base` has a random part that the phone checks. For each connection macOS makes, the Mac sends `storage-open`, and the phone connects once more with `"tunnel": id` in its first encrypted message. After that, `data` messages carry the bytes both ways. `mac/Tests/link/storage_test.py` mounts it for real.

**The Mac's files.** The phone opens connections of its own with `"tunnel": "files"`, and asks one thing after another; it may ask the next before the answer to the last. The Mac answers each with `ok` or `error` (`code`, and `error` in words). Paths look like `home/Documents/a.txt`; an `item` has `path`, `name`, `kind` (`file`, `folder`, `package`), `size`, `modified` (ms), `write` and `rev`, which changes when the file does.

| Request | | Answer |
|---|---|---|
| `roots` | | `roots`: where paths begin |
| `list`, `stat` | `path` | a JSON list of items after the header; `item` |
| `read` | `path`, `at`, `n` (up to 512 KB), `rev` | the bytes, or the error `changed` |
| `thumb` | `path`, `px` | a JPEG |
| `write-begin`, `write`, `write-end` | `path` of the original, or of the folder and `name` for a new file; at the end `size`, `sha` (SHA-256) and the `rev` it's based on | `item`, `conflict` |
| `mkdir`, `move`, `trash` | `path`; `name`; for `move` also `to`, a folder | `item` |

**Screens.** The video has a connection of its own, opened by the phone with `"tunnel": id`. `format` carries `w`, `h` and the H.264 parameter sets, and each `frame` one picture with start codes; `key` says whether it stands on its own. The Mac sends `key-frame` when it needs such a picture. For the Mac's screen, frames are numbered with `n` and the phone answers each with `seen` and that `n`; no more than three are underway, so pictures don't queue up in a slow network, and the Mac lowers the detail when they take long. `pointer` says where the Mac's pointer went (`x`, `y`) or carries a picture of it (`w`, `h`, its tip at `tipX`, `tipY`, on a display `of` points wide). On a shown screen, `input` and `touch` also have `k`: `to`, which puts the pointer at `x`, `y` from 0 to 1.

**DeX.** The first time, with the cable, this doesn't use the connection above. The Mac asks adb's server for `exec:` with `app_process` and `DexServer` from the phone app's own APK, so it runs as the user `shell`, which may make displays DeX starts on and plug in a mouse and keyboard (`/dev/uhid`). The Mac also starts `DexHelper` that way, in a session of its own, so it stays until the phone restarts. It hands the app a Binder through the content provider `DexDoor`, which only listens to `shell`, and only answers the app. The app tells the Mac with `dex-state` (`ready`). Then the Mac can ask with `dex-open` (`id`, `size`): the phone opens another connection with that id as `tunnel`, like for its storage, and passes on what `DexServer` says and hears (`dex-state` with the `id` if that fails). On it, both also send `here` to notice when the other is gone. `dex-quit` ends the helper. The phone's `dex-start` does what **Start** on the Mac does. Over the cable, messages go over DexServer's input and output, framed as above but without encryption of our own: `dex` (`display`, `way`), `locked` (`on`), `error` (`code`), `format` and `frame` from the phone, and `mouse` (`b` buttons, `x`, `y`, `w` wheel, `h` sideways), `keys` (`m` modifiers, `k` the keys that are down, as USB numbers) and `key-frame` from the Mac. From One UI 8.5 on, apps only get windows on displays that can switch between mirroring and their own content; if the display it makes can't, it falls back to the second screen that Android's developer options can simulate. Settings it changes are put back at the end, or the next time if it was cut off. How to do this without being an app comes from [scrcpy](https://github.com/Genymobile/scrcpy) (Apache License 2.0). `dex_e2e.py` tests it on an emulator and `mac/Tests/link/dex_test.py` the Mac's side.

**The cable.** The Mac starts it, in one of two ways. If the phone allows USB debugging there, through adb's server, to the abstract socket `com.photosync.android.cable` that the app listens on (`Adb.swift`). Otherwise it asks the phone to be an [accessory](https://source.android.com/docs/core/interaction/accessories/aoa) of `DroidDrop`, `DroidDrop for Mac`, which gives both apps a pair of USB pipes (`AndroidUSB.swift`). Either way `CableMux` on both sides carries many connections over it. On the phone they start at a port only the phone itself can reach, and on the Mac they end at the ports above, so nothing else knows about the cable.

Each frame is a kind (1 byte), a connection (4 bytes), a length (2 bytes) and at most 16,377 bytes. Numbers are big-endian. What's written to USB in one go is a multiple of 16,384 bytes or not a multiple of 512, with `pad` where needed.

| Kind | From | |
|---|---|---|
| 0 `hello` | both | `DroidDrop cable\n` and JSON, in a write of its own. The phone starts: `v`, a random `session`, `phone` (its id), `name`, `paired` (a hash of its photo token). The Mac answers with the same `session`, its `name`, and `proof`, made with that token. Without the right `proof` the phone sends no photos there. A new `session` ends all connections |
| 1 `ping`, 2 `pong` | both | after 20 seconds of silence, all connections end |
| 3 `open` | phone | the name of where it goes: `photos`, `link` or `clip` |
| 4 `data`, 6 `end`, 7 `reset` | both | |
| 5 `credit` | both | 4 bytes: how many more may be sent. Each connection starts with 512 KB, so one that isn't read doesn't hold up the rest |
| 8 `pad` | both | nothing |
| 9 `again` | Mac | asks for a new `hello` |

`cable_peer.py` is either end of it for tests.

**Bluetooth.** The Mac publishes an L2CAP channel (Bluetooth Low Energy) and announces a service whose UUID ends in that channel's number, so the phone doesn't have to ask for it (`Bluetooth.swift`, `Bluetooth.kt`). What goes over it is the cable's protocol, with only `link` and `clip`, and a `hello` without names, because everyone nearby can hear that. The phone says `"way": "bluetooth"` in its first encrypted message. The channel closes when nothing uses it any more. GitHub's machines have no Bluetooth, so `link_test.py` and `link_e2e.py` use a socket in its place.

**Changing between the cable and Wi-Fi.** Photos and everything on port 8768 go through `Steady` on the phone and `SteadyServer` on the Mac, so a connection outlives the way it takes. The phone connects to port 8768, over the cable if it's there, and says which connection this one carries on with. Both sides keep what the other hasn't confirmed, and send it again over the next way. When the cable comes in, the phone moves everything to it; when a way breaks off, it takes the next at once, and gives up after 15 seconds. A Mac app from before this hangs up, and then the phone connects like it did.

The phone starts with JSON, framed like `hello` above: `{"t":"steady"}` with `id` (the phone's), `s` (a random id for the connection), `name` (`link` or `photos`), `n` (counts up with every way), `got` (how many bytes it has) and `proof`, an HMAC of all that with the paired key. The Mac answers with `t`, `got`, `gone` (it doesn't know this connection any more), its own `proof`, and the first time `hosts` and `port`: where it is without the cable. After that, each piece is a kind (1 byte), a length (4 bytes) and that many bytes: 0 `data`, 1 `ack` (8 bytes: how many bytes reached the app), 2 `end` (counts as one byte), 3 `reset`, 4 `ping`, 5 `pong`. How much may be underway follows from the speed, about 0.15 seconds' worth. `steady_peer.py` is either end of it for tests.

The Mac advertises itself over Bonjour as `_photosync._tcp` (port 8765, or a free port if that's taken).
`android/app/src/test/mock_mac.py` is a stand-in Mac server; `./gradlew testReleaseUnitTest` runs the round-trip test against it.

## What plays on the Mac

Since macOS 15.4 only Apple's own programs may ask macOS what plays. `mac/MediaRemoteAdapter` is [ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD 3-Clause), which has macOS's own `perl` ask. If a new macOS closes that way too, the phone just shows nothing from the Mac.

## MacMod's plug-in

The Mac app is also one of the tools in [MacMod's](https://github.com/Tcord360/MacMods).
Every push to `main` builds the plug-in (`macmod/build_module.sh`) and publishes it to the `macmod`
release; MacMod's update button installs it from there, without updating MacMod's itself.
The plug-in and the app share their settings, paired phones and history, so the Android app
works with either one without pairing again (run only one of them at a time).
