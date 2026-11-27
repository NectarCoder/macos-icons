import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - GUI State Models

enum TemplateSelection: Hashable {
    case auto
    case entry(TemplateEntry)
    case custom(URL)

    var displayName: String {
        switch self {
        case .auto: return "Auto (Match Light / Dark)"
        case .entry(let e): return e.name
        case .custom(let u): return u.deletingPathExtension().lastPathComponent
        }
    }
}

enum OutputOrganization: String, CaseIterable, Identifiable {
    case splitFolders = "split"
    case singleFolder = "single"
    case alongsideInput = "alongside"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .splitFolders: return "PNGs/ & ICNSs/ subfolders"
        case .singleFolder: return "Single output folder"
        case .alongsideInput: return "Next to each input"
        }
    }
}

enum PreviewMode: String, CaseIterable, Identifiable {
    case result = "Result"
    case compare = "Compare"
    case shadow = "Shadow"

    var id: String { rawValue }
}

enum PreviewBackdrop: String, CaseIterable, Identifiable {
    case glass = "Glass"
    case light = "Light"
    case dark = "Dark"
    case dock = "Dock"
    case grid = "Grid"

    var id: String { rawValue }
}

enum QueueItemStatus: Equatable {
    case ready
    case exported
    case failed(String)
}

struct IconQueueItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    var status: QueueItemStatus
    var dimensionsText: String?

    init(url: URL) {
        self.id = UUID()
        self.url = url.standardizedFileURL
        self.name = url.deletingPathExtension().lastPathComponent
        self.status = .ready
        self.dimensionsText = nil
    }
}

// MARK: - ViewModel

@MainActor
final class IconStudioViewModel: ObservableObject {
    @Published var items: [IconQueueItem] = []
    @Published var selectedItemID: UUID? = nil

    @Published var templates: [TemplateEntry] = []
    @Published var templateSelection: TemplateSelection = .auto

    @Published var options: CompositeOptions = CompositeOptions()

    @Published var exportPNG: Bool = true
    @Published var exportICNS: Bool = true
    @Published var outputOrg: OutputOrganization = .splitFolders
    @Published var outputDirectory: URL? = nil
    @Published var filenameSuffix: String = ""
    @Published var overwriteExisting: Bool = true

    @Published var previewMode: PreviewMode = .result
    @Published var backdrop: PreviewBackdrop = .glass

    @Published var activeResult: CompositeResult? = nil
    @Published var activeShadow: TemplateShadow? = nil
    @Published var previewError: String? = nil
    @Published var isRenderingPreview: Bool = false

    @Published var isExporting: Bool = false
    @Published var exportProgress: Double = 0.0
    @Published var exportSummary: String? = nil
    @Published var lastExportDirectory: URL? = nil
    @Published var toastMessage: String? = nil

    // UI state kept on ObservableObject (avoids SwiftUIMacros plugin dependency in Command Line Tools)
    @Published var isDropTargeted: Bool = false
    @Published var showAdvanced: Bool = false
    @Published var hoveredItemID: UUID? = nil
    @Published var thumbnails: [URL: NSImage] = [:]

    private var shadowCache: [URL: TemplateShadow] = [:]
    private var previewTask: Task<Void, Never>? = nil
    private var toastTask: Task<Void, Never>? = nil
    private var tempPastedFiles: [URL] = []

    static let supportedInputExtensions: Set<String> = ["png", "tif", "tiff", "icns", "jpg", "jpeg", "heic", "webp"]

    init() {
        reloadTemplates()
    }

    var selectedItem: IconQueueItem? {
        guard let id = selectedItemID else { return items.first }
        return items.first(where: { $0.id == id }) ?? items.first
    }

    var canExport: Bool {
        !items.isEmpty && (exportPNG || exportICNS) && !isExporting && activeTemplateURL(for: selectedItem?.url) != nil
    }

    func reloadTemplates() {
        let found = TemplateDiscovery.discoverTemplates()
        templates = found
        if case .entry(let current) = templateSelection, !found.contains(current) {
            templateSelection = .auto
        }
        refreshPreview()
    }

    func activeTemplateURL(for iconURL: URL?) -> URL? {
        switch templateSelection {
        case .auto:
            if let iconURL {
                return TemplateDiscovery.matchTemplate(forIconURL: iconURL, from: templates, fallback: nil)?.url
            }
            return templates.first(where: { $0.isLightHint && !$0.isDarkHint })?.url ?? templates.first?.url
        case .entry(let entry):
            return entry.url
        case .custom(let url):
            return url
        }
    }

    func activeTemplateLabel(for iconURL: URL?) -> String {
        guard let url = activeTemplateURL(for: iconURL) else { return "None" }
        return url.deletingPathExtension().lastPathComponent
    }

    // MARK: - Queue Management

    func addURLs(_ urls: [URL]) {
        let fm = FileManager.default
        var discovered: [URL] = []

        func collect(from url: URL) {
            let std = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: std.path, isDirectory: &isDir) else { return }
            if isDir.boolValue {
                if let children = try? fm.contentsOfDirectory(
                    at: std,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    let sorted = children.sorted {
                        $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                    }
                    for child in sorted {
                        let ext = child.pathExtension.lowercased()
                        if Self.supportedInputExtensions.contains(ext) {
                            discovered.append(child.standardizedFileURL)
                        }
                    }
                }
            } else if Self.supportedInputExtensions.contains(std.pathExtension.lowercased()) {
                discovered.append(std)
            }
        }

        for u in urls { collect(from: u) }
        guard !discovered.isEmpty else {
            showToast("No supported PNG / TIFF / ICNS images found")
            return
        }

        let existingPaths = Set(items.map { $0.url.path })
        var addedCount = 0
        var firstAddedID: UUID? = nil

        for url in discovered where !existingPaths.contains(url.path) {
            var item = IconQueueItem(url: url)
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int {
                item.dimensionsText = "\(w)×\(h)"
            }
            items.append(item)
            loadThumbnailIfNeeded(for: url)
            if firstAddedID == nil { firstAddedID = item.id }
            addedCount += 1
        }

        if selectedItemID == nil, let id = firstAddedID ?? items.first?.id {
            selectedItemID = id
        }

        // Smart default output directory on first drop
        if outputDirectory == nil, let first = discovered.first {
            let parent = first.deletingLastPathComponent()
            let folderName = parent.lastPathComponent.lowercased()
            if folderName == "raw sources" || folderName == "exports" || folderName == "raw" {
                outputDirectory = parent.deletingLastPathComponent()
            } else {
                outputDirectory = parent
            }
        }

        exportSummary = nil
        if addedCount > 0 {
            showToast("Added \(addedCount) \(addedCount == 1 ? "icon" : "icons")")
        }
        refreshPreview()
    }

    func removeItem(_ id: UUID) {
        let wasSelected = (selectedItemID == id)
        items.removeAll { $0.id == id }
        if wasSelected {
            selectedItemID = items.first?.id
        }
        if items.isEmpty {
            activeResult = nil
            previewError = nil
        } else {
            refreshPreview()
        }
    }

    func clearQueue() {
        items.removeAll()
        selectedItemID = nil
        activeResult = nil
        previewError = nil
        exportSummary = nil
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.title = "Add Icon Composer Exports"
        panel.message = "Select one or more PNG, TIFF, or ICNS files (or folders)."
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.png, .tiff, .icns, .jpeg, .heic]
        if panel.runModal() == .OK {
            addURLs(panel.urls)
        }
    }

    func pickCustomTemplate() {
        let panel = NSOpenPanel()
        panel.title = "Choose Shadow Template"
        panel.message = "Select an existing shadowed macOS .icns or .png icon to extract its shadow."
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.icns, .png, .tiff]
        if let repoRoot = TemplateDiscovery.findRepoRoot() {
            panel.directoryURL = repoRoot.appendingPathComponent("_templates", isDirectory: true)
        }
        if panel.runModal() == .OK, let url = panel.url {
            templateSelection = .custom(url.standardizedFileURL)
            refreshPreview()
        }
    }

    func pickOutputDirectory() {
        let panel = NSOpenPanel()
        panel.title = "Choose Output Folder"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = outputDirectory ?? TemplateDiscovery.findRepoRoot()
        if panel.runModal() == .OK, let url = panel.url {
            outputDirectory = url.standardizedFileURL
        }
    }

    // MARK: - Clipboard & Quick Actions

    func pasteFromClipboard() {
        let pb = NSPasteboard.general
        // 1. Try pasted file URLs from Finder
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addURLs(urls)
            return
        }
        // 2. Try pasted image data (e.g., copied from Preview or Icon Composer)
        if let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("IconStudio-Pasted", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            let name = "Pasted-Icon-\(Int(Date().timeIntervalSince1970)).png"
            let url = tmpDir.appendingPathComponent(name)
            do {
                try png.write(to: url)
                tempPastedFiles.append(url)
                addURLs([url])
                showToast("Pasted icon from clipboard")
            } catch {
                showToast("Failed to read clipboard image")
            }
            return
        }
        showToast("Clipboard does not contain an image or file")
    }

    func copySelectedPNGToClipboard() {
        guard let result = activeResult else { return }
        do {
            let pngBytes = try result.pngData()
            let rep = NSBitmapImageRep(cgImage: result.outputCGImage)
            let pb = NSPasteboard.general
            pb.clearContents()
            let item = NSPasteboardItem()
            item.setData(pngBytes, forType: .png)
            if let tiff = rep.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
            pb.writeObjects([item])
            showToast("Copied PNG — press ⌘V in Finder's Get Info icon well!")
        } catch {
            showToast("Copy failed: \(error.localizedDescription)")
        }
    }

    func quickSaveSelected(format: String) {
        guard let result = activeResult else { return }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        let stem = result.sourceURL.deletingPathExtension().lastPathComponent
        if format == "icns" {
            panel.title = "Save ICNS File"
            panel.allowedContentTypes = [.icns]
            panel.nameFieldStringValue = "\(stem).icns"
        } else {
            panel.title = "Save Shadowed PNG"
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "\(stem).png"
        }
        panel.directoryURL = outputDirectory ?? result.sourceURL.deletingLastPathComponent()

        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let tmpl = activeShadow
        Task.detached(priority: .userInitiated) {
            do {
                if format == "icns" {
                    try result.writeICNS(to: dest, template: tmpl)
                } else {
                    try result.writePNG(to: dest)
                }
                await MainActor.run {
                    self.lastExportDirectory = dest.deletingLastPathComponent()
                    self.showToast("Saved \(dest.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    self.showToast("Save failed: \(error.localizedDescription)")
                }
            }
        }
    }

    func revealLastExport() {
        guard let dir = lastExportDirectory ?? outputDirectory else { return }
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    func loadThumbnailIfNeeded(for url: URL) {
        let std = url.standardizedFileURL
        guard thumbnails[std] == nil else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let cg = try? ShadowEngine.loadBestCGImage(from: std) else { return }
            let ns = NSImage(cgImage: cg, size: NSSize(width: 68, height: 68))
            DispatchQueue.main.async {
                self?.thumbnails[std] = ns
            }
        }
    }

    // MARK: - Live Preview Rendering

    func refreshPreview() {
        previewTask?.cancel()
        let currentItem = selectedItem
        guard let tmplURL = activeTemplateURL(for: currentItem?.url) else {
            activeShadow = nil
            activeResult = nil
            previewError = "No shadow template found. Choose a template or place .icns files in _templates/."
            return
        }

        let currentOptions = options
        let cachedShadow = shadowCache[tmplURL]

        isRenderingPreview = true
        previewError = nil

        previewTask = Task.detached(priority: .userInitiated) {
            do {
                let shadow: TemplateShadow
                if let cached = cachedShadow {
                    shadow = cached
                } else {
                    shadow = try ShadowEngine.extractShadow(from: tmplURL)
                }

                guard !Task.isCancelled else { return }

                let compositeRes: CompositeResult?
                if let item = currentItem {
                    compositeRes = try ShadowEngine.composite(iconURL: item.url, onto: shadow, options: currentOptions)
                } else {
                    compositeRes = nil
                }

                guard !Task.isCancelled else { return }

                await self.applyPreviewResult(tmplURL: tmplURL, shadow: shadow, result: compositeRes)
            } catch {
                guard !Task.isCancelled else { return }
                await self.applyPreviewError(error.localizedDescription)
            }
        }
    }

    private func applyPreviewResult(tmplURL: URL, shadow: TemplateShadow, result: CompositeResult?) {
        shadowCache[tmplURL] = shadow
        activeShadow = shadow
        activeResult = result
        isRenderingPreview = false
        previewError = nil
    }

    private func applyPreviewError(_ message: String) {
        isRenderingPreview = false
        previewError = message
    }

    private func updateExportItemStatus(id: UUID, status: QueueItemStatus, progress: Double) {
        if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].status = status
        }
        exportProgress = progress
    }

    private func finishExport(cache: [URL: TemplateShadow], lastDir: URL?, pngCount: Int, icnsCount: Int, failCount: Int) {
        shadowCache = cache
        isExporting = false
        lastExportDirectory = lastDir
        var parts: [String] = []
        if pngCount > 0 { parts.append("\(pngCount) PNG\(pngCount == 1 ? "" : "s")") }
        if icnsCount > 0 { parts.append("\(icnsCount) ICNS\(icnsCount == 1 ? "" : "s")") }
        if failCount > 0 { parts.append("\(failCount) failed") }
        let summary = parts.isEmpty ? "Nothing written" : "Exported " + parts.joined(separator: " & ")
        exportSummary = summary
        showToast(summary)
    }

    // MARK: - Batch Export

    func exportAll() {
        guard canExport else { return }
        let itemsSnapshot = items
        let optionsSnapshot = options
        let doPNG = exportPNG
        let doICNS = exportICNS
        let org = outputOrg
        let chosenDir = outputDirectory
        let suffix = filenameSuffix
        let overwrite = overwriteExisting
        let templatesSnapshot = templates
        let selectionSnapshot = templateSelection
        let initialCache = shadowCache

        isExporting = true
        exportProgress = 0
        exportSummary = nil

        Task.detached(priority: .userInitiated) {
            var localCache = initialCache
            var pngCount = 0
            var icnsCount = 0
            var failCount = 0
            var lastDir: URL? = chosenDir
            let fm = FileManager.default

            func resolveTemplate(for iconURL: URL) -> URL? {
                switch selectionSnapshot {
                case .auto:
                    return TemplateDiscovery.matchTemplate(forIconURL: iconURL, from: templatesSnapshot, fallback: nil)?.url
                case .entry(let e):
                    return e.url
                case .custom(let u):
                    return u
                }
            }

            for (idx, item) in itemsSnapshot.enumerated() {
                do {
                    guard let tmplURL = resolveTemplate(for: item.url) else {
                        throw ShadowEngineError.missingOpaqueTile(item.url)
                    }
                    let shadow: TemplateShadow
                    if let cached = localCache[tmplURL] {
                        shadow = cached
                    } else {
                        shadow = try ShadowEngine.extractShadow(from: tmplURL)
                        localCache[tmplURL] = shadow
                    }

                    let result = try ShadowEngine.composite(iconURL: item.url, onto: shadow, options: optionsSnapshot)

                    let stem = item.url.deletingPathExtension().lastPathComponent
                    let baseDir: URL
                    switch org {
                    case .splitFolders, .singleFolder:
                        baseDir = chosenDir ?? item.url.deletingLastPathComponent()
                    case .alongsideInput:
                        baseDir = item.url.deletingLastPathComponent()
                    }
                    lastDir = baseDir

                    let pngDest: URL?
                    let icnsDest: URL?

                    switch org {
                    case .splitFolders:
                        pngDest = doPNG ? baseDir.appendingPathComponent("PNGs", isDirectory: true).appendingPathComponent("\(stem)\(suffix).png") : nil
                        icnsDest = doICNS ? baseDir.appendingPathComponent("ICNSs", isDirectory: true).appendingPathComponent("\(stem)\(suffix).icns") : nil
                    case .singleFolder:
                        let safeSuffix = (suffix.isEmpty && baseDir == item.url.deletingLastPathComponent() && item.url.pathExtension.lowercased() == "png" && !overwrite) ? "-shadow" : suffix
                        pngDest = doPNG ? baseDir.appendingPathComponent("\(stem)\(safeSuffix).png") : nil
                        icnsDest = doICNS ? baseDir.appendingPathComponent("\(stem)\(suffix).icns") : nil
                    case .alongsideInput:
                        let pngSuffix = suffix.isEmpty && item.url.pathExtension.lowercased() == "png" ? "-shadow" : suffix
                        pngDest = doPNG ? baseDir.appendingPathComponent("\(stem)\(pngSuffix).png") : nil
                        icnsDest = doICNS ? baseDir.appendingPathComponent("\(stem)\(suffix).icns") : nil
                    }

                    if let dst = pngDest {
                        if overwrite || !fm.fileExists(atPath: dst.path) {
                            try result.writePNG(to: dst)
                            pngCount += 1
                        }
                    }
                    if let dst = icnsDest {
                        if overwrite || !fm.fileExists(atPath: dst.path) {
                            try result.writeICNS(to: dst, template: shadow)
                            icnsCount += 1
                        }
                    }

                    let progress = Double(idx + 1) / Double(itemsSnapshot.count)
                    await self.updateExportItemStatus(id: item.id, status: .exported, progress: progress)
                } catch {
                    failCount += 1
                    let msg = error.localizedDescription
                    let progress = Double(idx + 1) / Double(itemsSnapshot.count)
                    await self.updateExportItemStatus(id: item.id, status: .failed(msg), progress: progress)
                }
            }

            await self.finishExport(
                cache: localCache,
                lastDir: lastDir,
                pngCount: pngCount,
                icnsCount: icnsCount,
                failCount: failCount
            )
        }
    }
}

// MARK: - SwiftUI Views & macOS Liquid Glass Helpers

/// Native AppKit behind-window vibrancy (the exact wallpaper-tinted translucency used by Finder & System Settings).
struct WindowVibrancyView: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var isEmphasized: Bool = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .followsWindowActiveState
        view.isEmphasized = isEmphasized
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.isEmphasized = isEmphasized
    }
}

struct LiquidGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let base: Glass = {
                var g = Glass.regular
                if let tint { g = g.tint(tint) }
                if interactive { g = g.interactive() }
                return g
            }()
            content.glassEffect(base, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
        }
    }
}

struct LiquidGlassProminentButtonModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

struct LiquidGlassButtonModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func liquidGlass<S: InsettableShape>(in shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: shape, interactive: interactive, tint: tint))
    }

    func liquidGlassProminentButton() -> some View {
        modifier(LiquidGlassProminentButtonModifier())
    }

    func liquidGlassButton() -> some View {
        modifier(LiquidGlassButtonModifier())
    }
}

struct SubtleDivider: View {
    var vertical: Bool = false
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

struct SegmentedPillPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 1 : 2) {
            ForEach(options) { option in
                let isSelected = (selection == option)
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.system(size: compact ? 11.5 : 12, weight: .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, compact ? 7 : 10)
                        .padding(.vertical, 4)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color(nsColor: .controlBackgroundColor))
                                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 0.5)
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                                    )
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(compact ? 2 : 3)
        .background(Color.primary.opacity(0.07), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .fixedSize(horizontal: true, vertical: true)
        .animation(.easeInOut(duration: 0.14), value: selection)
    }
}

struct CheckerboardView: View {
    var squareSize: CGFloat = 12
    var body: some View {
        Canvas { ctx, size in
            let cols = Int(ceil(size.width / squareSize))
            let rows = Int(ceil(size.height / squareSize))
            let c1 = Color(white: 0.90)
            let c2 = Color(white: 0.78)
            for r in 0..<rows {
                for c in 0..<cols {
                    let rect = CGRect(x: CGFloat(c) * squareSize, y: CGFloat(r) * squareSize, width: squareSize, height: squareSize)
                    ctx.fill(Path(rect), with: .color((r + c).isMultiple(of: 2) ? c1 : c2))
                }
            }
        }
    }
}

struct BackdropBackground: View {
    let backdrop: PreviewBackdrop

    var body: some View {
        switch backdrop {
        case .glass:
            ZStack {
                WindowVibrancyView(material: .underWindowBackground, blendingMode: .behindWindow)
                LinearGradient(
                    colors: [Color.white.opacity(0.06), Color.clear, Color.black.opacity(0.04)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        case .light:
            LinearGradient(
                colors: [Color(red: 0.96, green: 0.97, blue: 0.98), Color(red: 0.91, green: 0.93, blue: 0.96)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .dark:
            LinearGradient(
                colors: [Color(red: 0.14, green: 0.15, blue: 0.18), Color(red: 0.09, green: 0.10, blue: 0.12)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .dock:
            LinearGradient(
                colors: [
                    Color(red: 0.18, green: 0.34, blue: 0.58),
                    Color(red: 0.35, green: 0.25, blue: 0.52),
                    Color(red: 0.20, green: 0.44, blue: 0.56)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        case .grid:
            CheckerboardView(squareSize: 14)
        }
    }
}

struct ContentView: View {
    @ObservedObject var vm: IconStudioViewModel

    var body: some View {
        HStack(spacing: 0) {
            queueSidebar
                .frame(width: 248)
                .clipped()

            SubtleDivider(vertical: true)

            previewStage
                .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            SubtleDivider(vertical: true)

            inspectorSidebar
                .frame(width: 304)
                .clipped()
        }
        .background(WindowVibrancyView(material: .underWindowBackground, blendingMode: .behindWindow))
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 994, minHeight: 650)
        .overlay {
            if vm.isDropTargeted {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.09).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous)))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $vm.isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .onChange(of: vm.selectedItemID) { vm.refreshPreview() }
        .onChange(of: vm.templateSelection) { vm.refreshPreview() }
        .onChange(of: vm.options) { vm.refreshPreview() }
    }

    // MARK: - Left Queue Sidebar

    private var queueSidebar: some View {
        VStack(spacing: 0) {
            // Clearance for native traffic light buttons in fullSizeContentView
            Spacer().frame(height: 36)

            HStack {
                Label("Icons", systemImage: "square.stack.3d.up")
                    .font(.headline)
                if !vm.items.isEmpty {
                    Text("\(vm.items.count)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.10), in: Capsule())
                }
                Spacer()
                Button {
                    vm.openFilePicker()
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.borderless)
                .help("Add icon exports (⌘O)")

                if !vm.items.isEmpty {
                    Button {
                        vm.clearQueue()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help("Clear queue")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            SubtleDivider()

            if vm.items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("No Icons Queued")
                        .font(.subheadline.weight(.medium))
                    Text("Drop Icon Composer exports anywhere or click + to add files.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $vm.selectedItemID) {
                    ForEach(vm.items) { item in
                        QueueRowView(
                            item: item,
                            thumbnail: vm.thumbnails[item.url],
                            isHovering: vm.hoveredItemID == item.id,
                            onHoverChanged: { hovering in
                                vm.hoveredItemID = hovering ? item.id : (vm.hoveredItemID == item.id ? nil : vm.hoveredItemID)
                            },
                            onRemove: {
                                vm.removeItem(item.id)
                            }
                        )
                        .tag(item.id)
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }

            SubtleDivider()

            HStack(spacing: 8) {
                Button {
                    vm.openFilePicker()
                } label: {
                    Label("Add Files…", systemImage: "doc.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .liquidGlassButton()
                .controlSize(.regular)

                Button {
                    vm.pasteFromClipboard()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                }
                .liquidGlassButton()
                .help("Paste image or file from clipboard (⌘V)")
            }
            .padding(12)
        }
        .background(WindowVibrancyView(material: .sidebar, blendingMode: .behindWindow))
    }

    // MARK: - Center Preview Stage

    private var previewStage: some View {
        VStack(spacing: 0) {
            // Top Preview Controls Bar (unified translucent titlebar area)
            previewTopBar

            SubtleDivider()

            // Main Canvas
            ZStack {
                BackdropBackground(backdrop: vm.backdrop)

                if let err = vm.previewError {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.callout)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    .padding(24)
                    .liquidGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                } else if vm.previewMode == .shadow {
                    if let shadow = vm.activeShadow {
                        VStack(spacing: 14) {
                            Image(nsImage: NSImage(cgImage: shadow.shadowPreview, size: NSSize(width: 512, height: 512)))
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(1, contentMode: .fit)
                                .frame(maxWidth: 360, maxHeight: 360)

                            Text("Extracted Pure Drop Shadow (zero template artwork)")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .liquidGlass(in: Capsule())
                        }
                        .padding(24)
                    }
                } else if let result = vm.activeResult {
                    if vm.previewMode == .compare {
                        comparePreview(result: result)
                    } else if vm.backdrop == .dock {
                        dockShowcasePreview(result: result)
                    } else {
                        singleResultPreview(result: result)
                    }
                } else {
                    emptyDropHero
                }

                if vm.isRenderingPreview {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                        .liquidGlass(in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(14)
                }

                // Toast Notification
                if let toast = vm.toastMessage {
                    VStack {
                        Spacer()
                        Label(toast, systemImage: "checkmark.circle.fill")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .liquidGlass(in: Capsule())
                            .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
                            .padding(.bottom, 16)
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.easeOut(duration: 0.2), value: vm.toastMessage)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SubtleDivider()

            // Bottom Action & Metadata Bar
            HStack(spacing: 10) {
                if let result = vm.activeResult {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.outputDescription)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if result.sourceMetadata.usedTranslucentFallback {
                            Text("Translucent / Clear icon auto-detected via silhouette bounds")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                        }
                    }
                } else if let shadow = vm.activeShadow {
                    Text("Template ready: \(shadow.tileBox.width)×\(shadow.tileBox.height) tile on \(shadow.width)×\(shadow.height) canvas")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Drop Icon Composer exports to begin")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    vm.copySelectedPNGToClipboard()
                } label: {
                    Label("Copy PNG (Get Info)", systemImage: "doc.on.doc")
                }
                .liquidGlassButton()
                .disabled(vm.activeResult == nil)
                .help("Copies the shadowed PNG to the clipboard so you can press ⌘V directly in Finder's Get Info panel")

                Menu {
                    Button("Save Shadowed PNG…") { vm.quickSaveSelected(format: "png") }
                    Button("Save ICNS…") { vm.quickSaveSelected(format: "icns") }
                } label: {
                    Label("Save Single", systemImage: "square.and.arrow.down")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(vm.activeResult == nil)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(WindowVibrancyView(material: .headerView, blendingMode: .behindWindow))
        }
    }

    private var previewTopBar: some View {
        ViewThatFits(in: .horizontal) {
            // Spacious layout for normal/wide windows
            HStack(spacing: 12) {
                SegmentedPillPicker(
                    options: PreviewMode.allCases,
                    selection: $vm.previewMode,
                    title: { $0.rawValue },
                    compact: false
                )

                Spacer(minLength: 8)

                SegmentedPillPicker(
                    options: PreviewBackdrop.allCases,
                    selection: $vm.backdrop,
                    title: { $0.rawValue },
                    compact: false
                )
            }
            .padding(.horizontal, 16)

            // Compact layout for smaller window widths
            HStack(spacing: 8) {
                SegmentedPillPicker(
                    options: PreviewMode.allCases,
                    selection: $vm.previewMode,
                    title: { $0.rawValue },
                    compact: true
                )

                Spacer(minLength: 6)

                SegmentedPillPicker(
                    options: PreviewBackdrop.allCases,
                    selection: $vm.backdrop,
                    title: { $0.rawValue },
                    compact: true
                )
            }
            .padding(.horizontal, 12)

            // Ultra-narrow fallback: collapse backdrop into a menu so controls never overflow
            HStack(spacing: 8) {
                SegmentedPillPicker(
                    options: PreviewMode.allCases,
                    selection: $vm.previewMode,
                    title: { $0.rawValue },
                    compact: true
                )

                Spacer(minLength: 6)

                Menu {
                    ForEach(PreviewBackdrop.allCases) { bg in
                        Button {
                            vm.backdrop = bg
                        } label: {
                            if vm.backdrop == bg {
                                Label(bg.rawValue, systemImage: "checkmark")
                            } else {
                                Text(bg.rawValue)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.caption)
                        Text(vm.backdrop.rawValue)
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 12)
        }
        .padding(.top, 14)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        .background(WindowVibrancyView(material: .headerView, blendingMode: .behindWindow))
    }

    private func singleResultPreview(result: CompositeResult) -> some View {
        VStack(spacing: 14) {
            Image(nsImage: NSImage(cgImage: result.outputCGImage, size: NSSize(width: 512, height: 512)))
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 380, maxHeight: 380)

            Text(result.sourceURL.deletingPathExtension().lastPathComponent)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .liquidGlass(in: Capsule())
        }
        .padding(24)
    }

    private func comparePreview(result: CompositeResult) -> some View {
        HStack(spacing: 28) {
            VStack(spacing: 10) {
                Image(nsImage: NSImage(cgImage: result.originalCGImage, size: NSSize(width: 256, height: 256)))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 220, maxHeight: 220)
                Text("Original Export (No Padding / Shadow)")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .liquidGlass(in: Capsule())
            }

            Image(systemName: "arrow.right")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(8)
                .liquidGlass(in: Circle())

            VStack(spacing: 10) {
                Image(nsImage: NSImage(cgImage: result.outputCGImage, size: NSSize(width: 256, height: 256)))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: 220, maxHeight: 220)
                Text("Shadowed & Padded (\(result.targetTileBox.width)px)")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .liquidGlass(in: Capsule())
            }
        }
        .padding(24)
    }

    private func dockShowcasePreview(result: CompositeResult) -> some View {
        let resultImg = NSImage(cgImage: result.outputCGImage, size: NSSize(width: 512, height: 512))
        let tmplImg = vm.activeShadow.map { NSImage(cgImage: $0.templatePreview, size: NSSize(width: 512, height: 512)) }
        return VStack(spacing: 28) {
            Spacer()
            // Large Finder / Get Info scale
            Image(nsImage: resultImg)
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(width: 210, height: 210)

            Spacer()

            // Simulated macOS Liquid Glass Dock shelf comparing against the template icon side by side
            VStack(spacing: 8) {
                HStack(spacing: 14) {
                    if let tmplImg {
                        Image(nsImage: tmplImg)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 68, height: 68)
                    }
                    Image(nsImage: resultImg)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 68, height: 68)
                    Image(nsImage: resultImg)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 44, height: 44)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.24), radius: 18, y: 8)

                Text("Dock Scale Check (Template vs Yours · 68pt & 44pt)")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(.bottom, 22)
        }
        .padding(.horizontal, 24)
    }

    private var emptyDropHero: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 84, height: 84)
                    .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                Image(systemName: "sparkles.rectangle.stack")
                    .font(.system(size: 34))
                    .foregroundStyle(Color.accentColor)
            }

            Text("Drop Icon Composer Exports Here")
                .font(.title3.weight(.semibold))

            Text("Turns shadowless PNGs or TIFFs into perfectly padded,\nmacOS-shadowed 1024×1024 PNG & multi-res ICNS files.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                Button {
                    vm.openFilePicker()
                } label: {
                    Label("Choose Icons…", systemImage: "folder.badge.plus")
                }
                .liquidGlassProminentButton()
                .controlSize(.large)

                Button {
                    vm.pasteFromClipboard()
                } label: {
                    Label("Paste (⌘V)", systemImage: "doc.on.clipboard")
                }
                .liquidGlassButton()
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 8)
        .padding(32)
    }

    // MARK: - Right Inspector Sidebar

    private var inspectorSidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. Shadow Template Section
                    inspectorSection(title: "Shadow Template", icon: "shadow") {
                        Picker("Template", selection: $vm.templateSelection) {
                            Text("Auto (Match Light / Dark)").tag(TemplateSelection.auto)
                            if !vm.templates.isEmpty {
                                Divider()
                                ForEach(vm.templates) { entry in
                                    Text(entry.name).tag(TemplateSelection.entry(entry))
                                }
                            }
                            if case .custom(let url) = vm.templateSelection {
                                Divider()
                                Text("Custom: \(url.deletingPathExtension().lastPathComponent)").tag(TemplateSelection.custom(url))
                            }
                        }
                        .labelsHidden()

                        HStack(spacing: 8) {
                            Button("Custom…") { vm.pickCustomTemplate() }
                                .controlSize(.small)
                            Button {
                                vm.reloadTemplates()
                                vm.showToast("Reloaded templates")
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .controlSize(.small)
                            .help("Reload templates from _templates/")
                            Spacer()
                            if let shadow = vm.activeShadow {
                                Text("\(shadow.tileBox.width)px tile")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if case .auto = vm.templateSelection, let item = vm.selectedItem {
                            Text("Active for selection: \(vm.activeTemplateLabel(for: item.url))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Shadow Strength")
                                    .font(.caption)
                                Spacer()
                                Text("\(Int((vm.options.shadowOpacity * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if abs(vm.options.shadowOpacity - 1.0) > 0.005 {
                                    Button("Reset") { vm.options.shadowOpacity = 1.0 }
                                        .font(.caption2)
                                        .buttonStyle(.link)
                                }
                            }
                            Slider(value: $vm.options.shadowOpacity, in: 0.0...1.5, step: 0.05)
                        }
                    }

                    // 2. Icon Framing Section
                    inspectorSection(title: "Icon Framing", icon: "crop") {
                        Picker("Fit Mode", selection: $vm.options.fitMode) {
                            ForEach(IconFitMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                        .labelsHidden()

                        Text(vm.options.fitMode.helpText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Tile Scale")
                                    .font(.caption)
                                Spacer()
                                Text("\(Int((vm.options.scaleAdjust * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                if abs(vm.options.scaleAdjust - 1.0) > 0.005 {
                                    Button("Reset") { vm.options.scaleAdjust = 1.0 }
                                        .font(.caption2)
                                        .buttonStyle(.link)
                                }
                            }
                            Slider(value: $vm.options.scaleAdjust, in: 0.85...1.15, step: 0.01)
                        }
                    }

                    // 3. Output Section
                    inspectorSection(title: "Export Output", icon: "square.and.arrow.up") {
                        HStack(spacing: 14) {
                            Toggle("PNG (1024px)", isOn: $vm.exportPNG)
                            Toggle("ICNS", isOn: $vm.exportICNS)
                        }
                        .font(.callout)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Folder Layout")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Layout", selection: $vm.outputOrg) {
                                ForEach(OutputOrganization.allCases) { org in
                                    Text(org.displayName).tag(org)
                                }
                            }
                            .labelsHidden()
                        }

                        if vm.outputOrg != .alongsideInput {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Output Folder")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 6) {
                                    Text(vm.outputDirectory?.path ?? "Same as input folder")
                                        .font(.caption)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
                                    Button("Choose…") { vm.pickOutputDirectory() }
                                        .controlSize(.small)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Filename Suffix (optional)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("e.g. -shadow (leave blank to keep name)", text: $vm.filenameSuffix)
                                .textFieldStyle(.roundedBorder)
                                .font(.callout)
                        }

                        DisclosureGroup("Advanced", isExpanded: $vm.showAdvanced) {
                            VStack(alignment: .leading, spacing: 10) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Color & Bit Depth")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Picker("Bit Depth", selection: $vm.options.bitDepth) {
                                        ForEach(BitDepthMode.allCases) { bd in
                                            Text(bd.displayName).tag(bd)
                                        }
                                    }
                                    .labelsHidden()
                                }

                                Toggle("Apple 16pt optical sizing (.icns)", isOn: $vm.options.apple16ptOpticalScale)
                                    .font(.caption)
                                    .help("Scales 16×16 and 16×16@2x iconset entries slightly larger (14/16) like Xcode-compiled icons for crisp Finder list views.")

                                Toggle("Overwrite existing files", isOn: $vm.overwriteExisting)
                                    .font(.caption)
                            }
                            .padding(.top, 6)
                        }
                        .font(.caption.weight(.semibold))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 16)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.hidden)

            SubtleDivider()

            // Sticky Export Footer
            VStack(spacing: 8) {
                if vm.isExporting {
                    ProgressView(value: vm.exportProgress)
                        .progressViewStyle(.linear)
                }

                Button {
                    vm.exportAll()
                } label: {
                    let count = vm.items.count
                    let label = count <= 1 ? "Export PNG & ICNS" : "Export All (\(count) Icons)"
                    let finalLabel: String = {
                        if vm.exportPNG && vm.exportICNS { return label }
                        if vm.exportPNG { return count <= 1 ? "Export PNG" : "Export All PNGs (\(count))" }
                        if vm.exportICNS { return count <= 1 ? "Export ICNS" : "Export All ICNSs (\(count))" }
                        return "Select a Format"
                    }()
                    HStack {
                        Image(systemName: vm.isExporting ? "hourglass" : "wand.and.stars")
                        Text(vm.isExporting ? "Exporting…" : finalLabel)
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .liquidGlassProminentButton()
                .controlSize(.large)
                .disabled(!vm.canExport)

                if let summary = vm.exportSummary {
                    HStack {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("Reveal in Finder") {
                            vm.revealLastExport()
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                    }
                }
            }
            .padding(14)
        }
        .background(WindowVibrancyView(material: .sidebar, blendingMode: .behindWindow))
    }

    private func inspectorSection<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        )
    }

    // MARK: - Drag and Drop Handler

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        var droppedURLs: [URL] = []
        let lock = NSLock()

        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                if let url {
                    lock.lock()
                    droppedURLs.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            let finalURLs = droppedURLs
            if !finalURLs.isEmpty {
                vm.addURLs(finalURLs)
            }
        }
        return true
    }
}

struct QueueRowView: View {
    let item: IconQueueItem
    let thumbnail: NSImage?
    let isHovering: Bool
    let onHoverChanged: (Bool) -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.secondary.opacity(0.15))
                        .overlay(Image(systemName: "photo").font(.caption).foregroundStyle(.secondary))
                }
            }
            .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 6) {
                    if let dims = item.dimensionsText {
                        Text(dims)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    statusBadge
                }
            }

            Spacer(minLength: 4)

            if isHovering {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onHover(perform: onHoverChanged)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch item.status {
        case .ready:
            EmptyView()
        case .exported:
            Label("Exported", systemImage: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.green)
        case .failed(let msg):
            Label("Error", systemImage: "exclamationmark.triangle.fill")
                .font(.caption2)
                .foregroundStyle(.orange)
                .help(msg)
        }
    }
}

// MARK: - AppKit Host & Menu Bar

@MainActor
final class IconStudioAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let vm = IconStudioViewModel()
    var window: NSWindow?
    let initialURLs: [URL]

    init(initialURLs: [URL]) {
        self.initialURLs = initialURLs
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenus()

        let contentView = ContentView(vm: vm)
        let hosting = NSHostingController(rootView: contentView)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1140, height: 730),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Icon Studio"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isOpaque = false
        win.backgroundColor = .clear
        win.toolbarStyle = .unified
        win.minSize = NSSize(width: 994, height: 650)
        win.contentViewController = hosting
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        self.window = win

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if !initialURLs.isEmpty {
            vm.addURLs(initialURLs)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        vm.addURLs(urls)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func setupMenus() {
        let mainMenu = NSMenu()

        // App Menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Icon Studio", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Icon Studio", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Icon Studio", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // File Menu
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let openItem = NSMenuItem(title: "Add Icons…", action: #selector(menuAddIcons), keyEquivalent: "o")
        openItem.target = self
        fileMenu.addItem(openItem)

        let exportItem = NSMenuItem(title: "Export All", action: #selector(menuExportAll), keyEquivalent: "e")
        exportItem.target = self
        fileMenu.addItem(exportItem)

        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // Edit Menu
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        let copyItem = NSMenuItem(title: "Copy Shadowed PNG (for Get Info)", action: #selector(menuCopyPNG), keyEquivalent: "c")
        copyItem.target = self
        editMenu.addItem(copyItem)

        let pasteItem = NSMenuItem(title: "Paste Icon", action: #selector(menuPaste), keyEquivalent: "v")
        pasteItem.target = self
        editMenu.addItem(pasteItem)

        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuAddIcons() { vm.openFilePicker() }
    @objc private func menuExportAll() { vm.exportAll() }
    @objc private func menuCopyPNG() { vm.copySelectedPNGToClipboard() }
    @objc private func menuPaste() { vm.pasteFromClipboard() }
}

@MainActor
func launchIconStudioGUI(initialURLs: [URL]) {
    let app = NSApplication.shared
    let delegate = IconStudioAppDelegate(initialURLs: initialURLs)
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
