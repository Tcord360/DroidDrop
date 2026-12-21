import Foundation

/// Where DropDroid keeps its settings, and whether it runs inside MacMod's.
///
/// The app uses its own preferences. The MacMod's plug-in (see /macmod) points `store` at
/// DropDroid's preferences file and sets `embedded`, so the app and the plug-in share one set of
/// settings, and MacMod's handles updates and Open at Login.
enum AppDefaults {
    static var store: UserDefaults = .standard
    static var embedded = false
}
