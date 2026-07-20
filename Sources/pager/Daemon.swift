import AppKit
import Foundation
import ServiceManagement
import UserNotifications
import os

private let log = Logger(subsystem: PagerIPC.bundleID, category: "daemon")

enum Daemon {
    static func run() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Agent app: no Dock icon, no menu bar. It only posts notifications and
        // handles their clicks.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let didRegisterLoginItemKey = "didRegisterLoginItem"

    /// Ghostty is the terminal the click brings forward. Its bundle id is fixed.
    private static let ghosttyBundleID = "com.mitchellh.ghostty"

    /// Absolute candidates for tmux - a launchd-started agent does not inherit
    /// the interactive shell PATH, so bare `tmux` would not resolve.
    private static let tmuxCandidates = [
        "/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux",
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        log.notice(
            "Pager daemon starting version=\(BuildMetadata.version, privacy: .public) commit=\(BuildMetadata.gitHash, privacy: .public)")

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                log.error("Notification authorization failed: \(error.localizedDescription, privacy: .public)")
            } else {
                log.info("Notification authorization granted=\(granted)")
            }
        }

        // CLI requests arrive as distributed notifications. Registering on the
        // main runloop (which NSApplication.run spins) means the selectors fire
        // on the main thread.
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(
            self, selector: #selector(handlePost(_:)), name: PagerIPC.postName, object: nil)
        dnc.addObserver(
            self, selector: #selector(handleRemove(_:)), name: PagerIPC.removeName, object: nil)

        registerLoginItemOnFirstLaunch()
    }

    // MARK: - CLI requests

    @objc private func handlePost(_ note: Notification) {
        let info = note.userInfo ?? [:]
        guard let key = info[PagerIPC.Key.id] as? String, !key.isEmpty else {
            log.error("post without a key; ignoring")
            return
        }

        let content = UNMutableNotificationContent()
        let title = info[PagerIPC.Key.title] as? String
        content.title = (title?.isEmpty == false) ? title! : "Pager"
        if let subtitle = info[PagerIPC.Key.subtitle] as? String, !subtitle.isEmpty {
            content.subtitle = subtitle
        }
        if let body = info[PagerIPC.Key.body] as? String, !body.isEmpty {
            content.body = body
        }

        let sessionID = info[PagerIPC.Key.sessionID] as? String ?? ""
        let windowID = info[PagerIPC.Key.windowID] as? String ?? ""
        content.userInfo = [PagerIPC.Key.sessionID: sessionID, PagerIPC.Key.windowID: windowID]

        // Collapse repeated pages from one session into a single thread.
        if !sessionID.isEmpty {
            content.threadIdentifier = sessionID
        }

        if let sound = info[PagerIPC.Key.sound] as? String, !sound.isEmpty {
            content.sound = UNNotificationSound(named: UNNotificationSoundName(Self.resolveSound(sound)))
        }

        if let image = info[PagerIPC.Key.image] as? String, !image.isEmpty,
            let attachment = Self.makeAttachment(path: image) {
            content.attachments = [attachment]
        }

        let hasImage = (info[PagerIPC.Key.image] as? String).map { !$0.isEmpty } ?? false
        log.info(
            "post key=\(key, privacy: .public) session=\(sessionID, privacy: .public) window=\(windowID, privacy: .public) sound=\(content.sound != nil) image=\(hasImage)")

        // identifier == key: a second post with the same key replaces the first
        // in place rather than stacking a duplicate.
        let request = UNNotificationRequest(identifier: key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                log.error(
                    "post add failed key=\(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            } else {
                log.debug("post delivered key=\(key, privacy: .public)")
            }
        }
    }

    @objc private func handleRemove(_ note: Notification) {
        guard let key = note.userInfo?[PagerIPC.Key.id] as? String, !key.isEmpty else { return }
        log.debug("remove key=\(key, privacy: .public)")
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [key])
        center.removePendingNotificationRequests(withIdentifiers: [key])
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // The daemon is an accessory app, but present as a banner + sound
        // regardless of its activation state.
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let sessionID = info[PagerIPC.Key.sessionID] as? String ?? ""
        let windowID = info[PagerIPC.Key.windowID] as? String ?? ""
        log.info(
            "click key=\(response.notification.request.identifier, privacy: .public) session=\(sessionID, privacy: .public) window=\(windowID, privacy: .public)")

        // Acting on the page also clears it.
        center.removeDeliveredNotifications(
            withIdentifiers: [response.notification.request.identifier])

        Self.focus(sessionID: sessionID, windowID: windowID)
        completionHandler()
    }

    // MARK: - Focus the tmux window that paged

    private static func focus(sessionID: String, windowID: String) {
        // Off the main thread: waiting on subprocesses must not stall the
        // runloop that delivers notifications.
        DispatchQueue.global(qos: .userInitiated).async {
            if let tmux = tmuxPath(), !windowID.isEmpty {
                if let client = mostRecentClient(tmux: tmux) {
                    let target = sessionID.isEmpty ? windowID : sessionID
                    log.info(
                        "focus: switch-client -c \(client, privacy: .public) -t \(target, privacy: .public)")
                    run(tmux, ["switch-client", "-c", client, "-t", target])
                } else {
                    log.info("focus: no attached client to switch")
                }
                // window ids are server-unique, so this selects the right
                // window in its own session regardless of the client.
                run(tmux, ["select-window", "-t", windowID])
            } else {
                log.info("focus: tmux unavailable or no window id; activating Ghostty only")
            }
            // Bring Ghostty forward last, so it surfaces already showing the
            // target window.
            run("/usr/bin/open", ["-b", ghosttyBundleID])
        }
    }

    /// The attached client with the most recent activity - the one the user is
    /// most plausibly looking at - so a cross-session jump redirects that client.
    private static func mostRecentClient(tmux: String) -> String? {
        guard let out = run(tmux, ["list-clients", "-F", "#{client_activity} #{client_name}"])
        else { return nil }
        var best: (activity: Int, name: String)?
        for line in out.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let activity = Int(parts[0]) else { continue }
            let name = String(parts[1])
            if best == nil || activity > best!.activity {
                best = (activity, name)
            }
        }
        return best?.name
    }

    private static func tmuxPath() -> String? {
        tmuxCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @discardableResult
    private static func run(_ path: String, _ args: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        log.debug("run \(path, privacy: .public) \(args.joined(separator: " "), privacy: .public)")
        do {
            try process.run()
        } catch {
            log.error("run \(path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Attachment

    /// Build a thumbnail attachment from a caller-supplied image. The file is
    /// copied into the temp dir first because UNNotificationAttachment
    /// relocates the file it is handed into the system attachment store -
    /// attaching the original directly would move the caller's icon out from
    /// under it.
    private static func makeAttachment(path: String) -> UNNotificationAttachment? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            log.error("image not found: \(path, privacy: .public)")
            return nil
        }
        let source = URL(fileURLWithPath: path)
        let temp = fm.temporaryDirectory
            .appendingPathComponent("pager-\(UUID().uuidString)")
            .appendingPathExtension(source.pathExtension)
        do {
            try fm.copyItem(at: source, to: temp)
            return try UNNotificationAttachment(identifier: "image", url: temp, options: nil)
        } catch {
            log.error("attachment failed: \(error.localizedDescription, privacy: .public)")
            try? fm.removeItem(at: temp)
            return nil
        }
    }

    // MARK: - Sound

    /// UNNotificationSound(named:) resolves names against the app bundle and
    /// ~/Library/Sounds, but not /System/Library/Sounds. Copy the requested
    /// system sound into ~/Library/Sounds once so its basename resolves.
    /// Returns the "<name>.aiff" basename to hand to UNNotificationSoundName.
    private static func resolveSound(_ name: String) -> String {
        let file = name.hasSuffix(".aiff") ? name : name + ".aiff"
        let fm = FileManager.default
        let sounds = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Sounds")
        let dest = sounds.appendingPathComponent(file)
        if !fm.fileExists(atPath: dest.path) {
            let system = URL(fileURLWithPath: "/System/Library/Sounds").appendingPathComponent(file)
            if fm.fileExists(atPath: system.path) {
                try? fm.createDirectory(at: sounds, withIntermediateDirectories: true)
                try? fm.copyItem(at: system, to: dest)
            }
        }
        return file
    }

    // MARK: - Login item

    /// A pager is useless unless it is running to catch pages, so the first
    /// launch opts into launch at login. Mirrors the MicGuard guard: never
    /// re-register (a dev build would repoint the login item at itself).
    private func registerLoginItemOnFirstLaunch() {
        guard Bundle.main.bundleIdentifier == PagerIPC.bundleID,
            !UserDefaults.standard.bool(forKey: Self.didRegisterLoginItemKey)
        else { return }
        UserDefaults.standard.set(true, forKey: Self.didRegisterLoginItemKey)
        guard SMAppService.mainApp.status != .enabled else { return }
        do {
            try SMAppService.mainApp.register()
            log.info("Launch at Login enabled (first launch)")
        } catch {
            log.error("Launch at Login registration failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
