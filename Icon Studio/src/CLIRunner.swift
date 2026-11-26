import Foundation

enum CLIRunner {
    static let version = "1.0.0"

    static func printUsage(programName: String) {
        let text = """
        Icon Studio CLI v\(version) — Add authentic macOS drop shadows & padding to Icon Composer exports
        and generate ready-to-use PNG + ICNS files (zero external dependencies).

        Usage:
          \(programName) [OPTIONS] <icon.png | folder> [more ...]

        Options:
          -t, --template <value>     Template .icns/.png path, or 'auto' (default), 'light', 'dark'.
                                     Discovers templates automatically from _templates/.
          -o, --output <path>        Output directory (or output file path for a single input).
              --split-folders        Write PNGs to <output>/PNGs/ and ICNSs to <output>/ICNSs/.
              --png-only             Export shadowed 1024x1024 PNG only.
              --icns-only            Export multi-resolution .icns only.
              --suffix <text>        Filename suffix appended to stem (e.g. '-shadow').
                                     Defaults to '-shadow' only when writing a PNG alongside an input
                                     PNG of the same name without --force.
              --fit <mode>           Icon tile framing: auto (default), full, trim.
              --shadow-opacity <n>   Shadow strength multiplier 0.0–1.5 (default: 1.0).
              --scale-adjust <n>     Tile scale multiplier 0.85–1.15 (default: 1.0).
              --bit-depth <mode>     Output depth/gamut: auto (default), 16, 8, srgb8.
              --no-16pt-boost        Disable Apple 16pt optical scale boost inside .icns.
          -f, --force                Overwrite existing output files.
          -h, --help                 Show this help message and exit.
              --version              Print version and exit.

        Examples:
          # Convert a single export to shadowed PNG + ICNS next to it
          \(programName) FileZilla.png

          # Batch-convert a folder into PNGs/ and ICNSs/ subfolders
          \(programName) --split-folders -o FileZilla exports/

          # Use a specific template and export PNG only
          \(programName) -t "_templates/Dark Icon Shadow Template.icns" --png-only dark-icon.png
        """
        print(text)
    }

    static func run(arguments: [String]) -> Int32 {
        let programName = URL(fileURLWithPath: arguments.first ?? "icon-shadow.sh").lastPathComponent
        var templateArg = "auto"
        var outputArg: String? = nil
        var splitFolders = false
        var exportPNG = true
        var exportICNS = true
        var suffixArg: String? = nil
        var options = CompositeOptions()
        var force = false
        var inputs: [String] = []

        var i = 1
        while i < arguments.count {
            let arg = arguments[i]
            switch arg {
            case "--cli":
                i += 1
            case "-h", "--help":
                printUsage(programName: programName)
                return 0
            case "--version":
                print("Icon Studio \(version)")
                return 0
            case "-t", "--template":
                guard i + 1 < arguments.count else {
                    fputs("Error: \(arg) requires a value.\n", stderr)
                    return 1
                }
                templateArg = arguments[i + 1]
                i += 2
            case "-o", "--output":
                guard i + 1 < arguments.count else {
                    fputs("Error: \(arg) requires a path.\n", stderr)
                    return 1
                }
                outputArg = arguments[i + 1]
                i += 2
            case "--split-folders":
                splitFolders = true
                i += 1
            case "--png-only":
                exportPNG = true
                exportICNS = false
                i += 1
            case "--icns-only":
                exportPNG = false
                exportICNS = true
                i += 1
            case "--suffix":
                guard i + 1 < arguments.count else {
                    fputs("Error: \(arg) requires a value.\n", stderr)
                    return 1
                }
                suffixArg = arguments[i + 1]
                i += 2
            case "--fit":
                guard i + 1 < arguments.count, let mode = IconFitMode(rawValue: arguments[i + 1].lowercased()) else {
                    fputs("Error: --fit must be one of: auto, full, trim.\n", stderr)
                    return 1
                }
                options.fitMode = mode
                i += 2
            case "--shadow-opacity":
                guard i + 1 < arguments.count, let v = Double(arguments[i + 1]), v >= 0.0, v <= 2.0 else {
                    fputs("Error: --shadow-opacity must be a number between 0.0 and 2.0.\n", stderr)
                    return 1
                }
                options.shadowOpacity = v
                i += 2
            case "--scale-adjust":
                guard i + 1 < arguments.count, let v = Double(arguments[i + 1]), v >= 0.5, v <= 1.5 else {
                    fputs("Error: --scale-adjust must be a number between 0.5 and 1.5.\n", stderr)
                    return 1
                }
                options.scaleAdjust = v
                i += 2
            case "--bit-depth":
                guard i + 1 < arguments.count, let bd = BitDepthMode(rawValue: arguments[i + 1].lowercased()) else {
                    fputs("Error: --bit-depth must be one of: auto, 16, 8, srgb8.\n", stderr)
                    return 1
                }
                options.bitDepth = bd
                i += 2
            case "--no-16pt-boost":
                options.apple16ptOpticalScale = false
                i += 1
            case "-f", "--force":
                force = true
                i += 1
            case "--":
                i += 1
                while i < arguments.count {
                    inputs.append(arguments[i])
                    i += 1
                }
            default:
                if arg.hasPrefix("-") {
                    fputs("Error: Unknown option '\(arg)'. Run with --help for usage.\n", stderr)
                    return 1
                }
                inputs.append(arg)
                i += 1
            }
        }

        if inputs.isEmpty {
            printUsage(programName: programName)
            return 1
        }

        let fm = FileManager.default
        let discoveredTemplates = TemplateDiscovery.discoverTemplates()
        let allowedInputExts: Set<String> = ["png", "tif", "tiff", "icns", "jpg", "jpeg", "heic", "webp"]

        // Expand input files and directories
        var inputURLs: [URL] = []
        for raw in inputs {
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                fputs("Error: File or directory not found: \(raw)\n", stderr)
                return 1
            }
            if isDir.boolValue {
                if let contents = try? fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    let matching = contents
                        .filter { allowedInputExts.contains($0.pathExtension.lowercased()) }
                        .filter { !$0.deletingPathExtension().lastPathComponent.hasSuffix("-shadow") }
                        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                    inputURLs.append(contentsOf: matching)
                }
            } else {
                inputURLs.append(url)
            }
        }

        if inputURLs.isEmpty {
            fputs("Error: No supported icon image files found in inputs.\n", stderr)
            return 1
        }

        // Resolve template URL helper
        func resolveTemplateURL(for iconURL: URL) -> URL? {
            let lower = templateArg.lowercased()
            if lower == "auto" {
                return TemplateDiscovery.matchTemplate(forIconURL: iconURL, from: discoveredTemplates, fallback: nil)?.url
            }
            if lower == "light" {
                return discoveredTemplates.first(where: { $0.isLightHint })?.url ?? discoveredTemplates.first?.url
            }
            if lower == "dark" {
                return discoveredTemplates.first(where: { $0.isDarkHint })?.url ?? discoveredTemplates.first?.url
            }
            let explicit = URL(fileURLWithPath: templateArg).standardizedFileURL
            if fm.fileExists(atPath: explicit.path) {
                return explicit
            }
            if let byName = discoveredTemplates.first(where: {
                $0.name.localizedCaseInsensitiveCompare(templateArg) == .orderedSame ||
                $0.url.lastPathComponent.localizedCaseInsensitiveCompare(templateArg) == .orderedSame
            }) {
                return byName.url
            }
            return nil
        }

        var shadowCache: [URL: TemplateShadow] = [:]
        func getShadow(for templateURL: URL) throws -> TemplateShadow {
            if let cached = shadowCache[templateURL] { return cached }
            let extracted = try ShadowEngine.extractShadow(from: templateURL)
            shadowCache[templateURL] = extracted
            return extracted
        }

        // Determine if -o refers to a single explicit file path (only valid for single input & single format)
        var explicitSingleFileOut: URL? = nil
        var outputDir: URL? = nil
        if let outStr = outputArg {
            let outURL = URL(fileURLWithPath: outStr).standardizedFileURL
            let ext = outURL.pathExtension.lowercased()
            if !splitFolders && inputURLs.count == 1 && (ext == "png" || ext == "icns") {
                explicitSingleFileOut = outURL
                if ext == "png" { exportPNG = true; exportICNS = false }
                if ext == "icns" { exportPNG = false; exportICNS = true }
            } else {
                outputDir = outURL
            }
        }

        var errorCount = 0
        var writtenCount = 0

        for iconURL in inputURLs {
            guard let tmplURL = resolveTemplateURL(for: iconURL) else {
                fputs("Error: Could not find shadow template '\(templateArg)'. Place templates in _templates/ or pass -t <path>.\n", stderr)
                return 1
            }

            if iconURL.standardizedFileURL == tmplURL.standardizedFileURL {
                continue
            }

            do {
                let template = try getShadow(for: tmplURL)
                let result = try ShadowEngine.composite(iconURL: iconURL, onto: template, options: options)

                let stem = iconURL.deletingPathExtension().lastPathComponent
                let baseDir = outputDir ?? iconURL.deletingLastPathComponent()

                // Compute destination paths
                let pngURL: URL?
                let icnsURL: URL?

                if let singleOut = explicitSingleFileOut {
                    pngURL = exportPNG ? singleOut : nil
                    icnsURL = exportICNS ? singleOut : nil
                } else if splitFolders {
                    let suffix = suffixArg ?? ""
                    pngURL = exportPNG ? baseDir.appendingPathComponent("PNGs", isDirectory: true).appendingPathComponent("\(stem)\(suffix).png") : nil
                    icnsURL = exportICNS ? baseDir.appendingPathComponent("ICNSs", isDirectory: true).appendingPathComponent("\(stem)\(suffix).icns") : nil
                } else {
                    let defaultSuffix: String
                    if let s = suffixArg {
                        defaultSuffix = s
                    } else if outputDir == nil && iconURL.pathExtension.lowercased() == "png" && !force {
                        defaultSuffix = "-shadow"
                    } else {
                        defaultSuffix = ""
                    }
                    pngURL = exportPNG ? baseDir.appendingPathComponent("\(stem)\(defaultSuffix).png") : nil
                    let icnsSuffix = suffixArg ?? ""
                    icnsURL = exportICNS ? baseDir.appendingPathComponent("\(stem)\(icnsSuffix).icns") : nil
                }

                if let dst = pngURL {
                    if fm.fileExists(atPath: dst.path) && !force {
                        fputs("Skipped (exists, use -f to overwrite): \(dst.path)\n", stderr)
                        errorCount += 1
                    } else {
                        try result.writePNG(to: dst)
                        print("Wrote PNG:  \(dst.path) (\(result.outputDescription))")
                        writtenCount += 1
                    }
                }

                if let dst = icnsURL {
                    if fm.fileExists(atPath: dst.path) && !force {
                        fputs("Skipped (exists, use -f to overwrite): \(dst.path)\n", stderr)
                        errorCount += 1
                    } else {
                        try result.writeICNS(to: dst, template: template)
                        print("Wrote ICNS: \(dst.path)")
                        writtenCount += 1
                    }
                }
            } catch {
                fputs("Error processing \(iconURL.lastPathComponent): \(error.localizedDescription)\n", stderr)
                errorCount += 1
            }
        }

        if writtenCount == 0 && errorCount > 0 {
            return 1
        }
        return errorCount > 0 ? 1 : 0
    }
}
