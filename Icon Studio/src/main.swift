import Foundation
import AppKit

let args = CommandLine.arguments

let cliTriggerFlags: Set<String> = [
    "--cli", "-h", "--help", "--version",
    "-t", "--template", "-o", "--output",
    "--split-folders", "--png-only", "--icns-only",
    "--suffix", "--fit", "--shadow-opacity",
    "--scale-adjust", "--bit-depth", "--no-16pt-boost", "-f", "--force"
]

// Ignore macOS LaunchServices -psn_* arguments when opened from Finder
let filteredArgs = args.dropFirst().filter { !$0.hasPrefix("-psn_") }
let isCLIMode = filteredArgs.contains { cliTriggerFlags.contains($0) }

// Enforce supported macOS versions: macOS 26 (Tahoe) and later
let osVer = ProcessInfo.processInfo.operatingSystemVersion
if osVer.majorVersion < 26 {
    let message = "Icon Studio requires macOS 26 (Tahoe) or later. Detected macOS \(osVer.majorVersion).\(osVer.minorVersion)."
    if isCLIMode {
        fputs("Error: \(message)\n", stderr)
    } else {
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            app.setActivationPolicy(.regular)
            app.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Unsupported macOS Version"
            alert.informativeText = message
            alert.addButton(withTitle: "Quit")
            alert.runModal()
        }
    }
    exit(1)
}

if isCLIMode {
    let status = CLIRunner.run(arguments: args)
    exit(status)
} else {
    let initialURLs = filteredArgs
        .filter { !$0.hasPrefix("-") }
        .map { URL(fileURLWithPath: $0).standardizedFileURL }
    MainActor.assumeIsolated {
        launchIconStudioGUI(initialURLs: initialURLs)
    }
}
