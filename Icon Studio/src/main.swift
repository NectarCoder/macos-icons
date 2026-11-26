import Foundation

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
