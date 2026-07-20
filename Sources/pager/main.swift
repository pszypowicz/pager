import Foundation

// One binary, two roles. Launched by LaunchServices (login item / `open`) it
// runs the daemon; invoked as `pager post|remove` from a shell or a tmux hook
// it acts as a thin CLI client and exits. Dispatch on the first argument.
let arguments = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case "post":
    CLI.run(command: .post, args: Array(arguments.dropFirst()))
case "remove":
    CLI.run(command: .remove, args: Array(arguments.dropFirst()))
case "-h", "--help", "help":
    CLI.printUsage()
case "-v", "--version", "version":
    CLI.printVersion()
case "logs":
    CLI.showLogs()
case "daemon", nil:
    Daemon.run()
case let first? where first.hasPrefix("-"):
    // LaunchServices may append its own flags (e.g. -psn_/-NS...). Anything
    // dash-prefixed that is not a known flag means "launched as the app".
    Daemon.run()
case let first?:
    FileHandle.standardError.write(Data("pager: unknown subcommand: \(first)\n".utf8))
    CLI.printUsage(to: FileHandle.standardError)
    exit(2)
}
