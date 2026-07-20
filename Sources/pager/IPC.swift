import Foundation

/// Contract shared between the CLI front-end and the daemon. The CLI posts a
/// distributed notification; the daemon (a login-item agent) observes it on
/// the main runloop and drives UNUserNotificationCenter. Distributed
/// notifications carry only property-list userInfo, so every field is a String.
enum PagerIPC {
    static let bundleID = "cz.szypowi.pager"

    /// CLI -> daemon: deliver (or replace) a notification. userInfo carries the
    /// Key.* fields below.
    static let postName = Notification.Name("cz.szypowi.pager.post")

    /// CLI -> daemon: withdraw the notification whose identifier == Key.id.
    static let removeName = Notification.Name("cz.szypowi.pager.remove")

    enum Key {
        /// Notification identifier and dedup/removal key. The caller passes the
        /// tmux #{window_id} here: it is server-unique and stable across
        /// `renumber-windows`, so a page still matches its window at dismiss
        /// time after indices reshuffle.
        static let id = "key"
        static let title = "title"
        static let subtitle = "subtitle"
        static let body = "body"
        /// System sound basename (e.g. "Funk"); empty means silent.
        static let sound = "sound"
        /// Absolute path to an image shown as a per-notification thumbnail
        /// (UNNotificationAttachment), beside the app badge. Lets different
        /// callers/hooks look distinct without changing the app icon.
        static let image = "image"
        /// tmux #{session_id} / #{window_id}, carried so the click handler can
        /// focus the exact session and window that paged.
        static let sessionID = "sessionId"
        static let windowID = "windowId"
    }
}
