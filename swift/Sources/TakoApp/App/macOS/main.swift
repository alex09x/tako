// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT
import AppKit
import Cocoa
import TakoKit

// The background process that keeps the sessions under Tako's permissions. It
// has no window and must not reach AppKit or the app's state.
if CommandLine.arguments.dropFirst().first == ServerHost.argument {
    ServerHost.run(broker: CommandLine.arguments.dropFirst(2).first.flatMap { pid_t($0) })
}

// The Homebrew link points to the GUI executable. Forward subcommands before
// AppKit starts, leaving Finder launches, +actions and GUI flags untouched.
private let routeToCLI: Bool = {
    guard let first = CommandLine.arguments.dropFirst().first else {
        return (CommandLine.arguments[0] as NSString).lastPathComponent == "tako"
    }
    let options = ["--help", "-h", "--json", "--socket", "--bundle-id", "--target", "--ssh-port", "--share-ssh"]
    return !first.hasPrefix("+") && (!first.hasPrefix("-") || options.contains(first))
}()
if routeToCLI, let cli = CommandLineTool.bundled {
    var words = (["tako"] + Array(CommandLine.arguments.dropFirst())).map { strdup($0) }
    words.append(nil)
    words.withUnsafeMutableBufferPointer { _ = execv(cli, $0.baseAddress!) }
    perror("takoctl")
    exit(126)
}

// Initialize Tako global state. We do this once right away because the
// CLI APIs require it and it lets us ensure it is done immediately for the
// rest of the app.
if tako_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) != TAKO_SUCCESS {
    Tako.logger.critical("tako_init failed")

    // We also write to stderr if this is executed from the CLI or zig run
    switch Tako.launchSource {
    case .cli, .zig_run:
        let stderrHandle = FileHandle.standardError
        stderrHandle.write(
            "Tako failed to initialize! If you're executing Tako from the command line\n" +
            "then this is usually because an invalid action or multiple actions were specified.\n" +
            "Actions start with the `+` character.\n\n" +
            "View all available actions by running `tako +help`.\n")
        exit(1)

    case .app:
        // For the app we exit immediately. We should handle this case more
        // gracefully in the future.
        exit(1)
    }
}

// This will run the CLI action and exit if one was specified. A CLI
// action is a command starting with a `+`, such as `tako +boo`.
tako_cli_try_action()

_ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
