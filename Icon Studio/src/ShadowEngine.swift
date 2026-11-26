import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// MARK: - Error Types

enum ShadowEngineError: LocalizedError {
    case unreadableImage(URL)
    case missingOpaqueTile(URL)
    case emptyImage(URL)
    case bitmapContextFailed
    case imageCreationFailed
    case pngWriteFailed(URL)
    case iconutilFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableImage(let url):
            return "Could not read image: \(url.lastPathComponent)"
        case .missingOpaqueTile(let url):
            return "Could not find an opaque icon tile in template: \(url.lastPathComponent)"
        case .emptyImage(let url):
            return "Image appears completely transparent: \(url.lastPathComponent)"
        case .bitmapContextFailed:
            return "Failed to allocate graphics bitmap context."
        case .imageCreationFailed:
            return "Failed to encode output image."
        case .pngWriteFailed(let url):
            return "Failed to write PNG to \(url.path)."
        case .iconutilFailed(let msg):
            return "iconutil failed: \(msg)"
        }
    }
}

// MARK: - Configuration Types

enum IconFitMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case fullCanvas = "full"
    case trimTransparent = "trim"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto (Smart)"
        case .fullCanvas: return "Full Canvas (Icon Composer)"
        case .trimTransparent: return "Trim Transparent Margins"
        }
    }

    var helpText: String {
        switch self {
        case .auto:
            return "Detects opaque tiles automatically and falls back to silhouette bounds for Clear/Glass icons."
        case .fullCanvas:
            return "Treats the entire export canvas as the icon tile. Ideal for edge-to-edge Icon Composer exports."
        case .trimTransparent:
            return "Trims any transparent border around the artwork before fitting it onto the template tile."
        }
    }
}

enum BitDepthMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case p3_16bit = "16"
    case p3_8bit = "8"
    case srgb_8bit = "srgb8"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto (Match Input)"
        case .p3_16bit: return "16-bit Display P3"
        case .p3_8bit: return "8-bit Display P3"
        case .srgb_8bit: return "8-bit sRGB"
        }
    }
}

struct CompositeOptions: Equatable {
    var fitMode: IconFitMode = .auto
    var shadowOpacity: Double = 1.0
    var scaleAdjust: Double = 1.0
    var bitDepth: BitDepthMode = .auto
    var apple16ptOpticalScale: Bool = true
}

struct PixelRect: Equatable {
    let x0: Int
    let y0: Int
    let x1: Int // exclusive
    let y1: Int // exclusive

    var width: Int { max(0, x1 - x0) }
    var height: Int { max(0, y1 - y0) }
    var area: Int { width * height }
}

// MARK: - Template Discovery

struct TemplateEntry: Identifiable, Hashable {
    let id: String
    let name: String
    let url: URL
    let isBundledFallback: Bool

    var isDarkHint: Bool {
        name.localizedCaseInsensitiveContains("dark")
    }

    var isLightHint: Bool {
        name.localizedCaseInsensitiveContains("light") || name.localizedCaseInsensitiveContains("default")
    }
}

enum TemplateDiscovery {
    static let supportedExtensions: Set<String> = ["icns", "png", "tif", "tiff"]

    static func findRepoRoot() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        // 1. Current working directory and its ancestors
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath))

        // 2. Executable location and its ancestors (handles Icon Studio/build/Icon Studio.app/Contents/MacOS/IconStudio)
        if let execPath = Bundle.main.executableURL {
            candidates.append(execPath.deletingLastPathComponent())
        }
        candidates.append(Bundle.main.bundleURL)

        var visited = Set<String>()
        for start in candidates {
            var cur = start.standardizedFileURL
            for _ in 0..<8 {
                if visited.contains(cur.path) { break }
                visited.insert(cur.path)
                let templatesDir = cur.appendingPathComponent("_templates", isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: templatesDir.path, isDirectory: &isDir), isDir.boolValue {
                    return cur
                }
                let parent = cur.deletingLastPathComponent()
                if parent.path == cur.path { break }
                cur = parent
            }
        }
        return nil
    }

    static func discoverTemplates() -> [TemplateEntry] {
        let fm = FileManager.default
        var entries: [TemplateEntry] = []
        var seenNames = Set<String>()

        func scan(directory: URL, isBundled: Bool) {
            guard let items = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            let sorted = items.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            for url in sorted {
                let ext = url.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                let key = url.lastPathComponent.lowercased()
                if seenNames.contains(key) { continue }
                seenNames.insert(key)
                entries.append(TemplateEntry(
                    id: url.standardizedFileURL.path,
                    name: stem,
                    url: url.standardizedFileURL,
                    isBundledFallback: isBundled
                ))
            }
        }

        if let repoRoot = findRepoRoot() {
            scan(directory: repoRoot.appendingPathComponent("_templates", isDirectory: true), isBundled: false)
        }
        if let resURL = Bundle.main.resourceURL {
            scan(directory: resURL.appendingPathComponent("Templates", isDirectory: true), isBundled: true)
        }
        return entries
    }

    static func matchTemplate(forIconURL url: URL, from templates: [TemplateEntry], fallback: TemplateEntry?) -> TemplateEntry? {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        let pathLower = url.path.lowercased()
        let tokens = name.split { !$0.isLetter && !$0.isNumber }.map(String.init)

        if tokens.contains("dark") || name.contains("dark") || pathLower.contains("/dark/") {
            if let dark = templates.first(where: { $0.isDarkHint }) { return dark }
        }
        if tokens.contains("light") || name.contains("light") || pathLower.contains("/light/") {
            if let light = templates.first(where: { $0.isLightHint }) { return light }
        }
        // Icon Composer's "Default" rendition (and anything unlabeled) is light mode.
        return fallback
            ?? templates.first(where: { $0.isLightHint && !$0.isDarkHint })
            ?? templates.first
    }
}

// MARK: - Extracted Template Shadow

final class TemplateShadow {
    let sourceURL: URL
    let width: Int
    let height: Int
    let tileBox: PixelRect
    let shadowColor: (r: Float, g: Float, b: Float)
    /// Non-premultiplied alpha map of the extracted shadow (size = width * height).
    let shadowAlpha: [Float]
    /// Premultiplied float32 Display P3 RGBA buffer of the extracted shadow (at 100% opacity).
    let shadowPremulRGBA: [Float]
    /// Preview of the original template image.
    let templatePreview: CGImage
    /// Preview of the extracted pure shadow image.
    let shadowPreview: CGImage

    init(
        sourceURL: URL,
        width: Int,
        height: Int,
        tileBox: PixelRect,
        shadowColor: (r: Float, g: Float, b: Float),
        shadowAlpha: [Float],
        shadowPremulRGBA: [Float],
        templatePreview: CGImage,
        shadowPreview: CGImage
    ) {
        self.sourceURL = sourceURL
        self.width = width
        self.height = height
        self.tileBox = tileBox
        self.shadowColor = shadowColor
        self.shadowAlpha = shadowAlpha
        self.shadowPremulRGBA = shadowPremulRGBA
        self.templatePreview = templatePreview
        self.shadowPreview = shadowPreview
    }
}

// MARK: - Composite Result

struct SourceMetadata: Equatable {
    let width: Int
    let height: Int
    let bitsPerComponent: Int
    let colorSpaceName: String
    let isWideGamut: Bool
    let detectedTileBox: PixelRect
    let usedTranslucentFallback: Bool
}

final class CompositeResult {
    let sourceURL: URL
    let templateName: String
    let canvasWidth: Int
    let canvasHeight: Int
    let targetTileBox: PixelRect
    let sourceMetadata: SourceMetadata
    let options: CompositeOptions
    /// Premultiplied float32 Display P3 RGBA buffer of the composited result.
    let premulRGBA: [Float]
    /// Original unshadowed icon (for before/after preview).
    let originalCGImage: CGImage
    /// Ready-to-display shadowed CGImage.
    let outputCGImage: CGImage
    /// Resolved output bit depth and color space.
    let resolvedBitsPerComponent: Int
    let resolvedColorSpace: CGColorSpace

    init(
        sourceURL: URL,
        templateName: String,
        canvasWidth: Int,
        canvasHeight: Int,
        targetTileBox: PixelRect,
        sourceMetadata: SourceMetadata,
        options: CompositeOptions,
        premulRGBA: [Float],
        originalCGImage: CGImage,
        outputCGImage: CGImage,
        resolvedBitsPerComponent: Int,
        resolvedColorSpace: CGColorSpace
    ) {
        self.sourceURL = sourceURL
        self.templateName = templateName
        self.canvasWidth = canvasWidth
        self.canvasHeight = canvasHeight
        self.targetTileBox = targetTileBox
        self.sourceMetadata = sourceMetadata
        self.options = options
        self.premulRGBA = premulRGBA
        self.originalCGImage = originalCGImage
        self.outputCGImage = outputCGImage
        self.resolvedBitsPerComponent = resolvedBitsPerComponent
        self.resolvedColorSpace = resolvedColorSpace
    }

    var outputDescription: String {
        let csLabel = (resolvedColorSpace.name == CGColorSpace.displayP3) ? "Display P3" : "sRGB"
        return "\(canvasWidth)×\(canvasHeight) · \(csLabel) \(resolvedBitsPerComponent)-bit · Tile \(targetTileBox.width)×\(targetTileBox.height)"
    }

    func pngData() throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw ShadowEngineError.imageCreationFailed
        }
        CGImageDestinationAddImage(dest, outputCGImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ShadowEngineError.imageCreationFailed
        }
        return data as Data
    }

    func writePNG(to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ShadowEngineError.pngWriteFailed(url)
        }
        CGImageDestinationAddImage(dest, outputCGImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ShadowEngineError.pngWriteFailed(url)
        }
    }

    func writeICNS(to url: URL, template: TemplateShadow? = nil) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // Apple ICNS OSType chunks in descending resolution order (largest first for Preview & Finder).
        // All 10 standard macOS iconset slots encoded natively as embedded PNGs (zero external subprocesses).
        let slots: [(ostype: String, px: Int, is16pt: Bool)] = [
            ("ic10", 1024, false), // 512x512@2x
            ("ic09", 512,  false), // 512x512
            ("ic14", 512,  false), // 256x256@2x
            ("ic08", 256,  false), // 256x256
            ("ic13", 256,  false), // 128x128@2x
            ("ic07", 128,  false), // 128x128
            ("ic12", 64,   false), // 32x32@2x
            ("icp5", 32,   false), // 32x32
            ("ic11", 32,   true),  // 16x16@2x
            ("icp4", 16,   true),  // 16x16
        ]

        // Precompute optional 16pt optically scaled master (~87.5% tile instead of ~80.5%, matching Xcode/Apple)
        var optical16Image: CGImage? = nil
        if options.apple16ptOpticalScale, let tmpl = template {
            var boosted = options
            boosted.scaleAdjust = options.scaleAdjust * (14.0 / 16.0) / (Double(tmpl.tileBox.width) / Double(tmpl.width))
            if let boostedRes = try? ShadowEngine.composite(
                iconURL: sourceURL,
                onto: tmpl,
                options: boosted,
                preloadedSource: originalCGImage
            ) {
                optical16Image = boostedRes.outputCGImage
            }
        }

        // Encode each distinct (px, is16pt) PNG payload once and reuse for @1x/@2x pairs (512, 256)
        var pngCache: [String: Data] = [:]
        var chunks: [(tag: [UInt8], payload: Data)] = []

        for slot in slots {
            let cacheKey = "\(slot.px)-\(slot.is16pt && optical16Image != nil)"
            let pngBytes: Data
            if let cached = pngCache[cacheKey] {
                pngBytes = cached
            } else {
                let sourceForSlot: CGImage = (slot.is16pt ? (optical16Image ?? outputCGImage) : outputCGImage)
                let useBPC = (slot.px <= 32) ? 8 : resolvedBitsPerComponent
                let useCS: CGColorSpace = (slot.px <= 32)
                    ? (CGColorSpace(name: CGColorSpace.sRGB) ?? resolvedColorSpace)
                    : resolvedColorSpace

                let resized: CGImage
                if slot.px == sourceForSlot.width && slot.px == sourceForSlot.height && useBPC == resolvedBitsPerComponent {
                    resized = sourceForSlot
                } else {
                    resized = try ShadowEngine.resizeCGImage(
                        sourceForSlot,
                        width: slot.px,
                        height: slot.px,
                        bitsPerComponent: useBPC,
                        colorSpace: useCS
                    )
                }

                let buf = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(buf as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
                    throw ShadowEngineError.imageCreationFailed
                }
                CGImageDestinationAddImage(dest, resized, nil)
                guard CGImageDestinationFinalize(dest) else {
                    throw ShadowEngineError.imageCreationFailed
                }
                pngBytes = buf as Data
                pngCache[cacheKey] = pngBytes
            }

            let tagBytes = Array(slot.ostype.utf8)
            precondition(tagBytes.count == 4)
            chunks.append((tagBytes, pngBytes))
        }

        // Assemble standard Apple ICNS container: 'icns' + UInt32BE totalSize + [OSType + UInt32BE chunkSize + PNG]*
        let totalLength = 8 + chunks.reduce(0) { $0 + 8 + $1.payload.count }
        var icns = Data(capacity: totalLength)

        func appendUInt32BE(_ value: UInt32) {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { icns.append(contentsOf: $0) }
        }

        icns.append(contentsOf: Array("icns".utf8))
        appendUInt32BE(UInt32(totalLength))
        for chunk in chunks {
            icns.append(contentsOf: chunk.tag)
            appendUInt32BE(UInt32(8 + chunk.payload.count))
            icns.append(chunk.payload)
        }

        try icns.write(to: url, options: .atomic)
    }
}

// MARK: - Core Shadow Engine

enum ShadowEngine {
    static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Load the highest-resolution frame from an image file (.png, .icns, .tiff, etc.).
    static func loadBestCGImage(from url: URL) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ShadowEngineError.unreadableImage(url)
        }
        let count = CGImageSourceGetCount(src)
        guard count > 0 else {
            throw ShadowEngineError.unreadableImage(url)
        }

        var bestIdx = 0
        var bestArea = -1
        for i in 0..<count {
            if let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
               let w = props[kCGImagePropertyPixelWidth] as? Int,
               let h = props[kCGImagePropertyPixelHeight] as? Int {
                let area = w * h
                if area > bestArea {
                    bestArea = area
                    bestIdx = i
                }
            }
        }

        guard let img = CGImageSourceCreateImageAtIndex(src, bestIdx, nil) else {
            throw ShadowEngineError.unreadableImage(url)
        }
        return img
    }

    /// Render a CGImage into a 32-bit float premultiplied RGBA buffer in Display P3.
    static func renderPremulFloatRGBA(_ image: CGImage, width: Int? = nil, height: Int? = nil) throws -> (w: Int, h: Int, rgba: [Float]) {
        let w = width ?? image.width
        let h = height ?? image.height
        var buf = [Float](repeating: 0, count: w * h * 4)
        let bi = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.premultipliedLast.rawValue |
            CGBitmapInfo.floatComponents.rawValue |
            CGBitmapInfo.byteOrder32Little.rawValue
        )
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 32,
            bytesPerRow: w * 16,
            space: displayP3,
            bitmapInfo: bi.rawValue
        ) else {
            throw ShadowEngineError.bitmapContextFailed
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (w, h, buf)
    }

    /// Create a CGImage (16-bit or 8-bit, Display P3 or sRGB) from a premultiplied float32 Display P3 RGBA buffer.
    static func makeCGImage(
        fromPremulFloat buf: [Float],
        width w: Int,
        height h: Int,
        bitsPerComponent: Int,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        // First create a float32 CGImage in Display P3, then convert cleanly to target space/depth if needed.
        var floatData = buf
        let floatBytes = Data(bytes: &floatData, count: w * h * 16)
        guard let provider = CGDataProvider(data: floatBytes as CFData) else {
            throw ShadowEngineError.imageCreationFailed
        }
        let floatBI = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.premultipliedLast.rawValue |
            CGBitmapInfo.floatComponents.rawValue |
            CGBitmapInfo.byteOrder32Little.rawValue
        )
        guard let p3FloatImg = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 32,
            bitsPerPixel: 128,
            bytesPerRow: w * 16,
            space: displayP3,
            bitmapInfo: floatBI,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw ShadowEngineError.imageCreationFailed
        }

        if bitsPerComponent == 16 {
            var u16 = [UInt16](repeating: 0, count: w * h * 4)
            let bi = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            guard let ctx = CGContext(
                data: &u16,
                width: w,
                height: h,
                bitsPerComponent: 16,
                bytesPerRow: w * 8,
                space: colorSpace,
                bitmapInfo: bi.rawValue
            ) else {
                throw ShadowEngineError.bitmapContextFailed
            }
            ctx.draw(p3FloatImg, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let out = ctx.makeImage() else { throw ShadowEngineError.imageCreationFailed }
            return out
        } else {
            var u8 = [UInt8](repeating: 0, count: w * h * 4)
            let bi = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let ctx = CGContext(
                data: &u8,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: bi.rawValue
            ) else {
                throw ShadowEngineError.bitmapContextFailed
            }
            ctx.draw(p3FloatImg, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let out = ctx.makeImage() else { throw ShadowEngineError.imageCreationFailed }
            return out
        }
    }

    static func resizeCGImage(
        _ image: CGImage,
        width w: Int,
        height h: Int,
        bitsPerComponent: Int,
        colorSpace: CGColorSpace
    ) throws -> CGImage {
        if bitsPerComponent == 16 {
            var u16 = [UInt16](repeating: 0, count: w * h * 4)
            let bi = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            guard let ctx = CGContext(
                data: &u16,
                width: w,
                height: h,
                bitsPerComponent: 16,
                bytesPerRow: w * 8,
                space: colorSpace,
                bitmapInfo: bi.rawValue
            ) else { throw ShadowEngineError.bitmapContextFailed }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let out = ctx.makeImage() else { throw ShadowEngineError.imageCreationFailed }
            return out
        } else {
            var u8 = [UInt8](repeating: 0, count: w * h * 4)
            let bi = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            guard let ctx = CGContext(
                data: &u8,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: bi.rawValue
            ) else { throw ShadowEngineError.bitmapContextFailed }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let out = ctx.makeImage() else { throw ShadowEngineError.imageCreationFailed }
            return out
        }
    }

    // MARK: - Shadow Extraction

    /// Extract the pure drop shadow and tile bounding box from a shadowed template (.icns or .png).
    static func extractShadow(from templateURL: URL) throws -> TemplateShadow {
        let templateImg = try loadBestCGImage(from: templateURL)
        let (w, h, rgba) = try renderPremulFloatRGBA(templateImg)

        let solidThresh: Float = 200.0 / 255.0
        var tile = [Bool](repeating: false, count: w * h)
        var tx0 = w, ty0 = h, tx1 = 0, ty1 = 0
        var foundSolid = false

        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                if rgba[(row + x) * 4 + 3] > solidThresh {
                    tile[row + x] = true
                    foundSolid = true
                    if x < tx0 { tx0 = x }
                    if y < ty0 { ty0 = y }
                    if x + 1 > tx1 { tx1 = x + 1 }
                    if y + 1 > ty1 { ty1 = y + 1 }
                }
            }
        }
        guard foundSolid else {
            throw ShadowEngineError.missingOpaqueTile(templateURL)
        }
        let tileBox = PixelRect(x0: tx0, y0: ty0, x1: tx1, y1: ty1)

        // Step 1: Dilate solid tile by 4px to guarantee pure shadow ring for color & peak alpha sampling
        let dilateRing = max(2, min(6, w / 256))
        let grownRing = dilate(tile, width: w, height: h, iterations: dilateRing)

        var sumR: Double = 0, sumG: Double = 0, sumB: Double = 0, sumW: Double = 0
        var maxRingAlpha: Float = 0
        for i in 0..<(w * h) {
            if !grownRing[i] {
                let a = rgba[i * 4 + 3]
                if a > 0 {
                    // rgba is premultiplied: rgb_premul = rgb_straight * a
                    sumR += Double(rgba[i * 4])
                    sumG += Double(rgba[i * 4 + 1])
                    sumB += Double(rgba[i * 4 + 2])
                    sumW += Double(a)
                    if a > maxRingAlpha { maxRingAlpha = a }
                }
            }
        }
        let sr = Float(sumW > 0 ? sumR / sumW : 0)
        let sg = Float(sumW > 0 ? sumG / sumW : 0)
        let sb = Float(sumW > 0 ? sumB / sumW : 0)

        // Step 2: Precise contamination mask so we strip 100% of old artwork anti-aliasing
        // while preserving almost 100% of the crisp contact shadow right next to the tile edge.
        let alphaCap = max(0.22, min(0.55, maxRingAlpha * 1.35))
        var contaminated = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let a = rgba[i * 4 + 3]
            if tile[i] || a > alphaCap {
                contaminated[i] = true
            } else if a > 0 {
                let dr = abs(rgba[i * 4] - sr * a)
                let dg = abs(rgba[i * 4 + 1] - sg * a)
                let db = abs(rgba[i * 4 + 2] - sb * a)
                if max(dr, max(dg, db)) > 0.008 {
                    contaminated[i] = true
                }
            }
        }
        let inpaintMask = dilate(contaminated, width: w, height: h, iterations: 1)

        // Step 3: Exact 2D Euclidean Distance Transform to copy nearest pure-shadow alpha under the tile
        let pureSources = inpaintMask.map { !$0 }
        var shadowA = [Float](repeating: 0, count: w * h)
        if pureSources.contains(true) {
            let nearest = nearestFeatureIndices(features: pureSources, width: w, height: h)
            for i in 0..<(w * h) {
                shadowA[i] = inpaintMask[i] ? rgba[nearest[i] * 4 + 3] : rgba[i * 4 + 3]
            }
        }

        // Step 4: Gently smooth deeply-interior shadow alpha (>8px inside tile) so translucent
        // Clear/Glass icons never show a harsh Voronoi ridge underneath, while keeping the border untouched.
        let deepInterior = erode(tile, width: w, height: h, iterations: max(2, w / 128))
        smoothMaskedInterior(&shadowA, mask: deepInterior, width: w, height: h, passes: 4, radius: max(2, w / 64))

        // Build premultiplied float32 Display P3 shadow buffer
        var shadowPremul = [Float](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = max(0, min(1, shadowA[i]))
            shadowPremul[i * 4]     = sr * a
            shadowPremul[i * 4 + 1] = sg * a
            shadowPremul[i * 4 + 2] = sb * a
            shadowPremul[i * 4 + 3] = a
        }

        let shadowPreview = try makeCGImage(fromPremulFloat: shadowPremul, width: w, height: h, bitsPerComponent: 8, colorSpace: displayP3)

        return TemplateShadow(
            sourceURL: templateURL,
            width: w,
            height: h,
            tileBox: tileBox,
            shadowColor: (sr, sg, sb),
            shadowAlpha: shadowA,
            shadowPremulRGBA: shadowPremul,
            templatePreview: templateImg,
            shadowPreview: shadowPreview
        )
    }

    // MARK: - Compositing

    static func composite(
        iconURL: URL,
        onto template: TemplateShadow,
        options: CompositeOptions = CompositeOptions(),
        preloadedSource: CGImage? = nil
    ) throws -> CompositeResult {
        let srcImg = try preloadedSource ?? loadBestCGImage(from: iconURL)
        let (iw, ih, srcRGBA) = try renderPremulFloatRGBA(srcImg)

        let csName = (srcImg.colorSpace?.name as String?) ?? "RGB"
        let isWideGamut = csName.localizedCaseInsensitiveContains("P3") || csName.localizedCaseInsensitiveContains("Extended")

        // Detect icon tile bounds according to fitMode
        let (srcBox, usedTranslucentFallback) = try detectIconBounds(
            rgba: srcRGBA,
            width: iw,
            height: ih,
            mode: options.fitMode,
            url: iconURL
        )

        let metadata = SourceMetadata(
            width: iw,
            height: ih,
            bitsPerComponent: srcImg.bitsPerComponent,
            colorSpaceName: isWideGamut ? "Display P3" : (csName.localizedCaseInsensitiveContains("sRGB") ? "sRGB" : csName),
            isWideGamut: isWideGamut,
            detectedTileBox: srcBox,
            usedTranslucentFallback: usedTranslucentFallback
        )

        // Compute target rect centered on template's tileBox, applying optional scaleAdjust
        let tw = Double(template.tileBox.width) * options.scaleAdjust
        let th = Double(template.tileBox.height) * options.scaleAdjust
        let centerX = Double(template.tileBox.x0) + Double(template.tileBox.width) * 0.5
        let centerY = Double(template.tileBox.y0) + Double(template.tileBox.height) * 0.5
        let targetX0 = centerX - tw * 0.5
        let targetY0 = centerY - th * 0.5

        // Scale the entire input image so that `srcBox` lands exactly on `(targetX0, targetY0, tw, th)`
        let sx = tw / Double(max(1, srcBox.width))
        let sy = th / Double(max(1, srcBox.height))
        let drawW = Double(iw) * sx
        let drawH = Double(ih) * sy
        let drawTopLeftX = targetX0 - Double(srcBox.x0) * sx
        let drawTopLeftY = targetY0 - Double(srcBox.y0) * sy

        // Convert top-left coordinates to CoreGraphics bottom-left coordinates
        let cw = template.width
        let ch = template.height
        let cgY = Double(ch) - (drawTopLeftY + drawH)

        var iconLayer = [Float](repeating: 0, count: cw * ch * 4)
        let bi = CGBitmapInfo(rawValue:
            CGImageAlphaInfo.premultipliedLast.rawValue |
            CGBitmapInfo.floatComponents.rawValue |
            CGBitmapInfo.byteOrder32Little.rawValue
        )
        guard let ctx = CGContext(
            data: &iconLayer,
            width: cw,
            height: ch,
            bitsPerComponent: 32,
            bytesPerRow: cw * 16,
            space: displayP3,
            bitmapInfo: bi.rawValue
        ) else {
            throw ShadowEngineError.bitmapContextFailed
        }
        ctx.interpolationQuality = .high
        ctx.draw(srcImg, in: CGRect(x: drawTopLeftX, y: cgY, width: drawW, height: drawH))

        // Porter-Duff Source-Over: icon OVER (shadow * opacity) in premultiplied float32
        let opacity = Float(max(0.0, min(2.0, options.shadowOpacity)))
        let sr = template.shadowColor.r
        let sg = template.shadowColor.g
        let sb = template.shadowColor.b
        let sAlpha = template.shadowAlpha

        var out = [Float](repeating: 0, count: cw * ch * 4)
        for idx in 0..<(cw * ch) {
            let i = idx * 4
            let sa = iconLayer[i + 3]
            let inv = 1.0 - sa
            let da = min(1.0, sAlpha[idx] * opacity)
            out[i]     = iconLayer[i]     + (sr * da) * inv
            out[i + 1] = iconLayer[i + 1] + (sg * da) * inv
            out[i + 2] = iconLayer[i + 2] + (sb * da) * inv
            out[i + 3] = sa               + da        * inv
        }

        // Resolve output bit depth and color space
        let (outBPC, outCS): (Int, CGColorSpace)
        switch options.bitDepth {
        case .auto:
            let bpc = (srcImg.bitsPerComponent >= 16) ? 16 : 8
            let cs = (isWideGamut || bpc == 16) ? displayP3 : sRGB
            (outBPC, outCS) = (bpc, cs)
        case .p3_16bit:
            (outBPC, outCS) = (16, displayP3)
        case .p3_8bit:
            (outBPC, outCS) = (8, displayP3)
        case .srgb_8bit:
            (outBPC, outCS) = (8, sRGB)
        }

        let outImg = try makeCGImage(fromPremulFloat: out, width: cw, height: ch, bitsPerComponent: outBPC, colorSpace: outCS)
        let targetBox = PixelRect(
            x0: Int(targetX0.rounded()),
            y0: Int(targetY0.rounded()),
            x1: Int((targetX0 + tw).rounded()),
            y1: Int((targetY0 + th).rounded())
        )

        return CompositeResult(
            sourceURL: iconURL,
            templateName: template.sourceURL.deletingPathExtension().lastPathComponent,
            canvasWidth: cw,
            canvasHeight: ch,
            targetTileBox: targetBox,
            sourceMetadata: metadata,
            options: options,
            premulRGBA: out,
            originalCGImage: srcImg,
            outputCGImage: outImg,
            resolvedBitsPerComponent: outBPC,
            resolvedColorSpace: outCS
        )
    }

    // MARK: - Helpers

    private static func detectIconBounds(
        rgba: [Float],
        width w: Int,
        height h: Int,
        mode: IconFitMode,
        url: URL
    ) throws -> (PixelRect, Bool) {
        if mode == .fullCanvas {
            return (PixelRect(x0: 0, y0: 0, x1: w, y1: h), false)
        }

        func box(threshold: Float) -> PixelRect? {
            var x0 = w, y0 = h, x1 = 0, y1 = 0
            var found = false
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    if rgba[(row + x) * 4 + 3] > threshold {
                        found = true
                        if x < x0 { x0 = x }
                        if y < y0 { y0 = y }
                        if x + 1 > x1 { x1 = x + 1 }
                        if y + 1 > y1 { y1 = y + 1 }
                    }
                }
            }
            return found ? PixelRect(x0: x0, y0: y0, x1: x1, y1: y1) : nil
        }

        if mode == .trimTransparent {
            guard let b = box(threshold: 16.0 / 255.0) else {
                throw ShadowEngineError.emptyImage(url)
            }
            return (b, false)
        }

        // Smart Auto mode:
        // 1. Check solid pixels (alpha > 200/255)
        // 2. Check silhouette pixels (alpha > 16/255)
        // If solid pixels are absent or occupy far less than the silhouette (typical for Clear/Liquid Glass
        // icons where only small specular highlights exceed 200/255), fall back cleanly to the silhouette box.
        let silhouette = box(threshold: 16.0 / 255.0)
        guard let sil = silhouette else {
            throw ShadowEngineError.emptyImage(url)
        }
        if let solid = box(threshold: 200.0 / 255.0) {
            let widthRatio = Double(solid.width) / Double(max(1, sil.width))
            let heightRatio = Double(solid.height) / Double(max(1, sil.height))
            if widthRatio >= 0.72 && heightRatio >= 0.72 {
                return (solid, false)
            }
        }
        return (sil, true)
    }

    private static func dilate(_ mask: [Bool], width w: Int, height h: Int, iterations: Int) -> [Bool] {
        guard iterations > 0 else { return mask }
        var cur = mask
        for _ in 0..<iterations {
            var next = cur
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    if cur[row + x] { continue }
                    if (x > 0 && cur[row + x - 1]) ||
                       (x + 1 < w && cur[row + x + 1]) ||
                       (y > 0 && cur[row - w + x]) ||
                       (y + 1 < h && cur[row + w + x]) {
                        next[row + x] = true
                    }
                }
            }
            cur = next
        }
        return cur
    }

    private static func erode(_ mask: [Bool], width w: Int, height h: Int, iterations: Int) -> [Bool] {
        guard iterations > 0 else { return mask }
        var cur = mask
        for _ in 0..<iterations {
            var next = cur
            for y in 0..<h {
                let row = y * w
                for x in 0..<w {
                    if !cur[row + x] { continue }
                    if x == 0 || x + 1 == w || y == 0 || y + 1 == h ||
                       !cur[row + x - 1] || !cur[row + x + 1] ||
                       !cur[row - w + x] || !cur[row + w + x] {
                        next[row + x] = false
                    }
                }
            }
            cur = next
        }
        return cur
    }

    /// O(W*H) separable sliding-window box blur restricted strictly to masked deep-interior pixels.
    private static func smoothMaskedInterior(
        _ values: inout [Float],
        mask: [Bool],
        width w: Int,
        height h: Int,
        passes: Int,
        radius r: Int
    ) {
        guard r > 0, passes > 0, w > 0, h > 0 else { return }
        var tmp = values
        var prefix = [Float](repeating: 0, count: max(w, h) + 1)

        for _ in 0..<passes {
            // Horizontal pass using prefix sums
            for y in 0..<h {
                let row = y * w
                prefix[0] = 0
                for x in 0..<w {
                    prefix[x + 1] = prefix[x] + values[row + x]
                }
                for x in 0..<w {
                    if !mask[row + x] {
                        tmp[row + x] = values[row + x]
                    } else {
                        let lo = max(0, x - r)
                        let hi = min(w - 1, x + r)
                        tmp[row + x] = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
                    }
                }
            }
            // Vertical pass using prefix sums
            for x in 0..<w {
                prefix[0] = 0
                for y in 0..<h {
                    prefix[y + 1] = prefix[y] + tmp[y * w + x]
                }
                for y in 0..<h {
                    if !mask[y * w + x] {
                        values[y * w + x] = tmp[y * w + x]
                    } else {
                        let lo = max(0, y - r)
                        let hi = min(h - 1, y + r)
                        values[y * w + x] = (prefix[hi + 1] - prefix[lo]) / Float(hi - lo + 1)
                    }
                }
            }
        }
    }

    /// Exact O(W*H) 2D Euclidean Distance Transform (Felzenszwalb & Huttenlocher)
    /// returning the flat index of the nearest pixel where `features[idx] == true`.
    private static func nearestFeatureIndices(features: [Bool], width w: Int, height h: Int) -> [Int] {
        let inf: Float = 1e20
        var d1 = [Float](repeating: inf, count: w * h)
        var srcX = [Int](repeating: 0, count: w * h)
        var v = [Int](repeating: 0, count: max(w, h))
        var z = [Float](repeating: 0, count: max(w, h) + 1)

        // Pass 1: Horizontal
        for y in 0..<h {
            let row = y * w
            var k = -1
            for x in 0..<w {
                if !features[row + x] { continue }
                if k == -1 {
                    k = 0
                    v[0] = x
                    z[0] = -inf
                    z[1] = inf
                } else {
                    while true {
                        let vk = v[k]
                        let s = Float(x * x - vk * vk) / Float(2 * (x - vk))
                        if s <= z[k] {
                            k -= 1
                            if k < 0 {
                                k = 0
                                v[0] = x
                                z[0] = -inf
                                z[1] = inf
                                break
                            }
                        } else {
                            k += 1
                            v[k] = x
                            z[k] = s
                            z[k + 1] = inf
                            break
                        }
                    }
                }
            }
            if k >= 0 {
                var q = 0
                for x in 0..<w {
                    while z[q + 1] < Float(x) { q += 1 }
                    let dx = Float(x - v[q])
                    d1[row + x] = dx * dx
                    srcX[row + x] = v[q]
                }
            }
        }

        // Pass 2: Vertical
        var nearest = [Int](repeating: 0, count: w * h)
        for x in 0..<w {
            var k = -1
            for y in 0..<h {
                let fy = d1[y * w + x]
                if fy >= inf * 0.5 { continue }
                if k == -1 {
                    k = 0
                    v[0] = y
                    z[0] = -inf
                    z[1] = inf
                } else {
                    while true {
                        let vk = v[k]
                        let fvk = d1[vk * w + x]
                        let s = ((fy + Float(y * y)) - (fvk + Float(vk * vk))) / Float(2 * (y - vk))
                        if s <= z[k] {
                            k -= 1
                            if k < 0 {
                                k = 0
                                v[0] = y
                                z[0] = -inf
                                z[1] = inf
                                break
                            }
                        } else {
                            k += 1
                            v[k] = y
                            z[k] = s
                            z[k + 1] = inf
                            break
                        }
                    }
                }
            }
            if k >= 0 {
                var q = 0
                for y in 0..<h {
                    while z[q + 1] < Float(y) { q += 1 }
                    let ny = v[q]
                    let nx = srcX[ny * w + x]
                    nearest[y * w + x] = ny * w + nx
                }
            }
        }
        return nearest
    }
}
