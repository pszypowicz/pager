import AppKit
import Foundation

enum CLICommand {
    case post
    case remove
}

/// Thin front-end for the tmux hook and `bell.sh`. It translates flags into a
/// distributed notification and hands off to the daemon, then exits. It never
/// touches UserNotifications - only the long-lived daemon owns that.
enum CLI {
    static func printUsage(to handle: FileHandle = .standardOutput) {
        let text = """
        pager - deliver and clear macOS notifications via a background agent.

        Usage:
          pager post   --key <id> [--title T] [--subtitle S] [--body B]
                       [--sound NAME] [--image PATH]
                       [--session-id SID] [--window-id WID]
          pager remove --key <id>
          pager daemon
          pager logs

        post    Deliver (or replace) the notification identified by --key.
                Clicking it focuses the tmux session/window named by
                --session-id / --window-id.
        remove  Withdraw the notification with the matching --key.
        daemon  Run the background agent (normally launched at login); rarely
                invoked by hand.
        logs    Stream the daemon's log output live (Ctrl-C to stop).

        Flags:
          --key         Notification identity and dedup/removal key. Required.
                        Pass the tmux #{window_id}: unique and stable across
                        renumber-windows.
          --title       Bold line. Default: "Pager".
          --subtitle    Second line.
          --body        Message text.
          --sound       System sound basename (e.g. Funk). Empty = silent.
          --image       Absolute path to an image shown as a thumbnail on the
                        notification (per-page, distinct from the app icon).
          --session-id  tmux #{session_id}, carried for the click action.
          --window-id   tmux #{window_id}, carried for the click action.
          -h, --help    Show this help.

        Example:
          pager post --key @7 --title "Claude needs you" \\
            --subtitle "work / window 3" --body "waiting for input" \\
            --sound Funk --session-id '$2' --window-id @7
        """
        handle.write(Data((text + "\n").utf8))
    }

    /// "<version> (<short-commit><dirty> <build-date>)". All three come from the
    /// BuildMetadata plugin (git tag + commit at build time), not Bundle.main:
    /// launched via the Homebrew symlink the executable resolves outside its
    /// .app, so the Info.plist version would be unreadable.
    static func printVersion() {
        print("pager \(BuildMetadata.version) (\(BuildMetadata.gitHash) \(BuildMetadata.buildDate))")
    }

    /// Stream the daemon's unified-log output live (debug and up). Ctrl-C to
    /// stop. Most flow is logged at .info/.debug, which the unified log does not
    /// persist, so live streaming is the way to watch a page/click/remove cycle.
    static func showLogs() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/log")
        proc.arguments = [
            "stream", "--level", "debug",
            "--predicate", "subsystem == \"\(PagerIPC.bundleID)\"",
        ]
        do {
            try proc.run()
        } catch {
            FileHandle.standardError.write(
                Data("pager: failed to launch log: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
        proc.waitUntilExit()
        exit(proc.terminationStatus)
    }

    static func run(command: CLICommand, args: [String]) {
        if args.contains("-h") || args.contains("--help") {
            printUsage()
            exit(0)
        }

        let fields = parseFlags(args)
        guard let key = fields[PagerIPC.Key.id], !key.isEmpty else {
            FileHandle.standardError.write(Data("pager: --key is required\n".utf8))
            printUsage(to: FileHandle.standardError)
            exit(2)
        }

        let dnc = DistributedNotificationCenter.default()
        switch command {
        case .post:
            // The daemon must be observing before we post - distributed
            // notifications are not queued. It is a login item, so it is almost
            // always up; only cold start (right after login, or after a crash)
            // needs the launch-and-wait path.
            ensureDaemonRunning()
            dnc.postNotificationName(
                PagerIPC.postName, object: nil, userInfo: fields, deliverImmediately: true)
        case .remove:
            // Fire-and-forget: the dismiss hook runs on every focus change, so
            // it must stay cheap. If the daemon is down there is nothing to
            // clear, so we do not launch it here.
            dnc.postNotificationName(
                PagerIPC.removeName, object: nil,
                userInfo: [PagerIPC.Key.id: key], deliverImmediately: true)
        }

        // deliverImmediately hands off synchronously to distnoted, but spin the
        // runloop briefly so the message flushes before the process exits.
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        exit(0)
    }

    /// Map recognized flags to their IPC userInfo keys. Unknown flags are
    /// ignored rather than fatal so the CLI tolerates future additions.
    private static func parseFlags(_ args: [String]) -> [String: String] {
        let mapping: [String: String] = [
            "--key": PagerIPC.Key.id,
            "--title": PagerIPC.Key.title,
            "--subtitle": PagerIPC.Key.subtitle,
            "--body": PagerIPC.Key.body,
            "--sound": PagerIPC.Key.sound,
            "--image": PagerIPC.Key.image,
            "--session-id": PagerIPC.Key.sessionID,
            "--window-id": PagerIPC.Key.windowID,
        ]
        var fields: [String: String] = [:]
        var i = 0
        while i < args.count {
            if let key = mapping[args[i]], i + 1 < args.count {
                fields[key] = args[i + 1]
                i += 2
            } else {
                i += 1
            }
        }
        return fields
    }

    /// Launch the daemon if it is not already running and wait until it is
    /// observing. Best-effort: if the app is not installed (dev before first
    /// `open Pager.app`) the launch fails and the post is simply lost.
    private static func ensureDaemonRunning() {
        if !NSRunningApplication.runningApplications(withBundleIdentifier: PagerIPC.bundleID).isEmpty {
            return
        }

        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-g", "-b", PagerIPC.bundleID]
        try? open.run()
        open.waitUntilExit()

        // Wait for the process, then grant a short grace for it to finish
        // launching and register its observer before we post into the void.
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if !NSRunningApplication.runningApplications(withBundleIdentifier: PagerIPC.bundleID).isEmpty {
                Thread.sleep(forTimeInterval: 0.5)
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}
