import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Display & Notch Geometry

struct DisplayGeometry {
    let screenName: String
    let screenWidthPt: Double
    let screenHeightPt: Double
    let aspectRatio: Double
    let barFraction: Double
    let cornerRadiusFraction: Double
    let detectedNotch: Bool

    /// Default MacBook notch height ratio (~37.5 / 1112) used when no notched display is active
    /// (for example, in clamshell mode with an external monitor).
    private static let fallbackBarFraction = 37.5 / 1112.0
    /// Default screen corner radius (~14 pt on a 1112 pt tall MacBook display).
    private static let defaultCornerRadiusPt = 14.0
    private static let fallbackScreenHeightPt = 1112.0

    static func detect(
        aspectOverride: Double? = nil,
        barFractionOverride: Double? = nil,
        radiusFractionOverride: Double? = nil
    ) -> DisplayGeometry {
        let screens = NSScreen.screens
        let notchedScreen = screens.first { $0.safeAreaInsets.top > 0 }
        let targetScreen = notchedScreen ?? NSScreen.main ?? screens.first

        let widthPt = targetScreen.map { Double($0.frame.width) } ?? 1710.0
        let heightPt = targetScreen.map { Double($0.frame.height) } ?? fallbackScreenHeightPt
        let safeTopPt = targetScreen.map { Double($0.safeAreaInsets.top) } ?? 0.0
        let hasNotch = safeTopPt > 0

        let aspect = aspectOverride ?? (widthPt / max(heightPt, 1.0))
        let barFrac = barFractionOverride ?? (hasNotch ? (safeTopPt / heightPt) : fallbackBarFraction)
        let radiusFrac = radiusFractionOverride ?? (defaultCornerRadiusPt / max(heightPt, 1.0))

        return DisplayGeometry(
            screenName: targetScreen?.localizedName ?? "Default Mac Display",
            screenWidthPt: widthPt,
            screenHeightPt: heightPt,
            aspectRatio: aspect,
            barFraction: barFrac,
            cornerRadiusFraction: radiusFrac,
            detectedNotch: hasNotch
        )
    }
}

// MARK: - Processing Options & Errors

struct Options {
    var inputPaths: [String] = []
    var explicitOutputPath: String?
    var overwrite = false
    var setWallpaper = false
    var dryRun = false
    var aspectOverride: Double?
    var barFractionOverride: Double?
    var radiusFractionOverride: Double?
}

enum DenotchError: LocalizedError {
    case invalidArguments(String)
    case unreadableImage(String)
    case graphicsContextFailed(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let msg): return msg
        case .unreadableImage(let path): return "Could not read image: \(path)"
        case .graphicsContextFailed(let path): return "Could not render image: \(path)"
        case .writeFailed(let path): return "Could not write output image: \(path)"
        }
    }
}

// MARK: - Image Orientation & Color Space Helpers

/// Returns the image rendered upright with EXIF orientation applied.
func normalizeOrientation(image: CGImage, orientation: CGImagePropertyOrientation) -> CGImage? {
    if orientation == .up {
        return image
    }

    let width = image.width
    let height = image.height
    let swapsAxes = orientation == .left || orientation == .leftMirrored
        || orientation == .right || orientation == .rightMirrored

    let targetWidth = swapsAxes ? height : width
    let targetHeight = swapsAxes ? width : height

    var transform = CGAffineTransform.identity

    switch orientation {
    case .down, .downMirrored:
        transform = transform.translatedBy(x: CGFloat(targetWidth), y: CGFloat(targetHeight))
        transform = transform.rotated(by: .pi)
    case .left, .leftMirrored:
        transform = transform.translatedBy(x: CGFloat(targetWidth), y: 0)
        transform = transform.rotated(by: .pi / 2)
    case .right, .rightMirrored:
        transform = transform.translatedBy(x: 0, y: CGFloat(targetHeight))
        transform = transform.rotated(by: -.pi / 2)
    default:
        break
    }

    switch orientation {
    case .upMirrored, .downMirrored:
        transform = transform.translatedBy(x: CGFloat(targetWidth), y: 0)
        transform = transform.scaledBy(x: -1, y: 1)
    case .leftMirrored, .rightMirrored:
        transform = transform.translatedBy(x: CGFloat(targetHeight), y: 0)
        transform = transform.scaledBy(x: -1, y: 1)
    default:
        break
    }

    guard let ctx = makeRGBAContext(
        width: targetWidth,
        height: targetHeight,
        preferredColorSpace: image.colorSpace
    ) else {
        return nil
    }

    ctx.concatenate(transform)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()
}

func makeRGBAContext(width: Int, height: Int, preferredColorSpace: CGColorSpace?) -> CGContext? {
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    if let cs = preferredColorSpace, cs.model == .rgb {
        if let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: bitmapInfo
        ) {
            return ctx
        }
    }

    let fallbackCS = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: fallbackCS,
        bitmapInfo: bitmapInfo
    )
}

func loadOrientedCGImage(at url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw DenotchError.unreadableImage(url.path)
    }

    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let rawOrientation = (properties?[kCGImagePropertyOrientation] as? UInt32) ?? 1
    let orientation = CGImagePropertyOrientation(rawValue: rawOrientation) ?? .up

    guard let oriented = normalizeOrientation(image: rawImage, orientation: orientation) else {
        throw DenotchError.graphicsContextFailed(url.path)
    }
    return oriented
}

// MARK: - Core De-Notch Pipeline

struct ProcessingSummary {
    let inputSize: (width: Int, height: Int)
    let croppedSize: (width: Int, height: Int)
    let barHeightPx: Int
    let cornerRadiusPx: Int
    let outputURL: URL
}

/// Computes the exact centered sub-rect used by macOS default "Fill Screen" wallpaper scaling.
func computeFillScreenCropRect(imageWidth: Int, imageHeight: Int, screenAspect: Double) -> CGRect {
    let imgW = Double(imageWidth)
    let imgH = Double(imageHeight)
    let imgAspect = imgW / max(imgH, 1.0)

    let cropW: Int
    let cropH: Int

    if imgAspect > screenAspect {
        cropH = imageHeight
        cropW = max(1, min(imageWidth, Int((imgH * screenAspect).rounded())))
    } else {
        cropW = imageWidth
        cropH = max(1, min(imageHeight, Int((imgW / screenAspect).rounded())))
    }

    let originX = (imageWidth - cropW) / 2
    let originY = (imageHeight - cropH) / 2
    return CGRect(x: originX, y: originY, width: cropW, height: cropH)
}

func uniqueOutputURL(for inputURL: URL, explicitOutputPath: String?, overwrite: Bool) -> URL {
    if let explicit = explicitOutputPath {
        return URL(fileURLWithPath: explicit)
    }

    let directory = inputURL.deletingLastPathComponent()
    let stem = inputURL.deletingPathExtension().lastPathComponent
    let baseStem = stem.hasSuffix("_denotched") ? stem : "\(stem)_denotched"

    let firstCandidate = directory.appendingPathComponent("\(baseStem).png")
    if overwrite || !FileManager.default.fileExists(atPath: firstCandidate.path) {
        return firstCandidate
    }

    var index = 2
    while true {
        let candidate = directory.appendingPathComponent("\(baseStem)_\(index).png")
        if !FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        index += 1
    }
}

func processImage(
    at inputURL: URL,
    geometry: DisplayGeometry,
    explicitOutputPath: String?,
    overwrite: Bool,
    dryRun: Bool
) throws -> ProcessingSummary {
    let orientedImage = try loadOrientedCGImage(at: inputURL)
    let imgW = orientedImage.width
    let imgH = orientedImage.height

    let cropRect = computeFillScreenCropRect(
        imageWidth: imgW,
        imageHeight: imgH,
        screenAspect: geometry.aspectRatio
    )
    let cropW = Int(cropRect.width)
    let cropH = Int(cropRect.height)

    // Ceil ensures the bar covers every pixel of the notch with no bright hairline beneath it.
    let barHeightPx = max(1, min(cropH - 2, Int(ceil(Double(cropH) * geometry.barFraction))))
    let visibleHeightPx = max(1, cropH - barHeightPx)

    let rawRadius = (Double(cropH) * geometry.cornerRadiusFraction).rounded()
    let maxRadius = min(Double(cropW), Double(visibleHeightPx)) * 0.25
    let radiusPx = Int(max(2.0, min(maxRadius, rawRadius)))

    let outputURL = uniqueOutputURL(
        for: inputURL,
        explicitOutputPath: explicitOutputPath,
        overwrite: overwrite
    )

    if dryRun {
        return ProcessingSummary(
            inputSize: (imgW, imgH),
            croppedSize: (cropW, cropH),
            barHeightPx: barHeightPx,
            cornerRadiusPx: radiusPx,
            outputURL: outputURL
        )
    }

    guard let croppedImage = orientedImage.cropping(to: cropRect),
          let ctx = makeRGBAContext(
              width: cropW,
              height: cropH,
              preferredColorSpace: orientedImage.colorSpace
          ) else {
        throw DenotchError.graphicsContextFailed(inputURL.path)
    }

    // Fill the entire canvas with pure black so the top bar and outer corner regions are opaque black.
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: cropW, height: cropH))

    // Clip the wallpaper to the area below the black bar with rounded top & bottom corners.
    let visibleRect = CGRect(x: 0, y: 0, width: cropW, height: visibleHeightPx)
    let roundedPath = CGPath(
        roundedRect: visibleRect,
        cornerWidth: CGFloat(radiusPx),
        cornerHeight: CGFloat(radiusPx),
        transform: nil
    )

    ctx.saveGState()
    ctx.addPath(roundedPath)
    ctx.clip()
    ctx.interpolationQuality = .high
    // Draw across the full cropped rect so the black bar overlays the top strip without shifting the image.
    ctx.draw(croppedImage, in: CGRect(x: 0, y: 0, width: cropW, height: cropH))
    ctx.restoreGState()

    guard let finalImage = ctx.makeImage() else {
        throw DenotchError.graphicsContextFailed(inputURL.path)
    }

    guard let destination = CGImageDestinationCreateWithURL(
        outputURL as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw DenotchError.writeFailed(outputURL.path)
    }

    CGImageDestinationAddImage(destination, finalImage, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw DenotchError.writeFailed(outputURL.path)
    }

    return ProcessingSummary(
        inputSize: (imgW, imgH),
        croppedSize: (cropW, cropH),
        barHeightPx: barHeightPx,
        cornerRadiusPx: radiusPx,
        outputURL: outputURL
    )
}

func applyWallpaper(url: URL) {
    let targetScreen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main
    guard let screen = targetScreen else { return }
    do {
        try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: [:])
    } catch {
        fputs("Warning: failed to set desktop wallpaper: \(error.localizedDescription)\n", stderr)
    }
}

// MARK: - CLI Parsing & Entrypoint

func printUsage() {
    let text = """
    Usage: denotch [options] <image1> [image2 ...]

    Crops each image to match your Mac's default Fill Screen wallpaper aspect ratio,
    overlays a top black bar matching the notch height, and adds rounded corners
    below the black bar and at the bottom screen corners.

    Options:
      -o, --output <path>        Explicit output file path (single input only)
      --overwrite                Overwrite <name>_denotched.png if it already exists
      --set-wallpaper            Set the last generated image as the desktop wallpaper
      --aspect <float>           Override screen aspect ratio (width / height)
      --bar-fraction <float>     Override notch bar fraction of screen height
      --radius-fraction <float>  Override corner radius fraction of screen height
      --dry-run                  Print geometry and output path without writing files
      -h, --help                 Show this help message
    """
    print(text)
}

func parseOptions(_ args: [String]) throws -> Options {
    var options = Options()
    var i = 0

    func requireValue(_ flag: String) throws -> String {
        i += 1
        guard i < args.count else {
            throw DenotchError.invalidArguments("Missing value for \(flag)")
        }
        return args[i]
    }

    func requireDouble(_ flag: String) throws -> Double {
        let raw = try requireValue(flag)
        guard let val = Double(raw), val > 0 else {
            throw DenotchError.invalidArguments("Invalid positive number for \(flag): \(raw)")
        }
        return val
    }

    while i < args.count {
        let arg = args[i]
        switch arg {
        case "-h", "--help":
            printUsage()
            exit(0)
        case "-o", "--output":
            options.explicitOutputPath = try requireValue(arg)
        case "--overwrite":
            options.overwrite = true
        case "--set-wallpaper":
            options.setWallpaper = true
        case "--dry-run":
            options.dryRun = true
        case "--aspect":
            options.aspectOverride = try requireDouble(arg)
        case "--bar-fraction":
            let v = try requireDouble(arg)
            guard v < 0.5 else {
                throw DenotchError.invalidArguments("--bar-fraction must be < 0.5")
            }
            options.barFractionOverride = v
        case "--radius-fraction":
            options.radiusFractionOverride = try requireDouble(arg)
        default:
            if arg.hasPrefix("-") {
                throw DenotchError.invalidArguments("Unknown option: \(arg)")
            }
            options.inputPaths.append(arg)
        }
        i += 1
    }

    if options.inputPaths.isEmpty {
        throw DenotchError.invalidArguments("No input image paths provided.")
    }
    if options.explicitOutputPath != nil && options.inputPaths.count > 1 {
        throw DenotchError.invalidArguments("--output can only be used with a single input image.")
    }

    return options
}

func main() {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.isEmpty {
        printUsage()
        exit(1)
    }

    do {
        let options = try parseOptions(args)
        let geometry = DisplayGeometry.detect(
            aspectOverride: options.aspectOverride,
            barFractionOverride: options.barFractionOverride,
            radiusFractionOverride: options.radiusFractionOverride
        )

        var lastOutputURL: URL?
        var hadFailure = false

        for path in options.inputPaths {
            let inputURL = URL(fileURLWithPath: path)
            do {
                let summary = try processImage(
                    at: inputURL,
                    geometry: geometry,
                    explicitOutputPath: options.explicitOutputPath,
                    overwrite: options.overwrite,
                    dryRun: options.dryRun
                )
                lastOutputURL = summary.outputURL
                print(
                    "\(summary.outputURL.path) "
                        + "(\(summary.inputSize.width)x\(summary.inputSize.height) -> "
                        + "\(summary.croppedSize.width)x\(summary.croppedSize.height), "
                        + "bar=\(summary.barHeightPx)px, radius=\(summary.cornerRadiusPx)px)"
                )
            } catch {
                hadFailure = true
                fputs("Error: \(error.localizedDescription)\n", stderr)
            }
        }

        if options.setWallpaper, !options.dryRun, let wallpaperURL = lastOutputURL {
            applyWallpaper(url: wallpaperURL)
        }

        if hadFailure {
            exit(1)
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

main()
