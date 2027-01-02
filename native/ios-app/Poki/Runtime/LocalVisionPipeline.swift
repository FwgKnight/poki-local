import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif
#if canImport(Vision) && canImport(UIKit)
import UIKit
import Vision
#endif

// MARK: Vision and OCR (Phase 13) — pure rule layer with fake-image tests

struct NormalizedRect: Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Clamped to the image bounds (0...1). Zero sizes are kept at zero.
    func clamped() -> NormalizedRect {
        let x0 = min(max(0, x), 1)
        let y0 = min(max(0, y), 1)
        let x1 = min(max(x0, x + width), 1)
        let y1 = min(max(y0, y + height), 1)
        return NormalizedRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

struct ImageSize: Equatable, Sendable {
    let width: Int
    let height: Int
}

struct ScreenPointRect: Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

/// Bounded 8-bit grayscale frame. Row-major, one byte per pixel.
struct ImageFrame: Equatable, Sendable {
    let width: Int
    let height: Int
    let pixels: [UInt8]
    let timestamp: Date
    let id: UUID

    init?(width: Int, height: Int, pixels: [UInt8], timestamp: Date = Date(), id: UUID = UUID()) {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
        self.timestamp = timestamp
        self.id = id
    }

    var size: ImageSize { ImageSize(width: width, height: height) }
}

enum VisionPipelineError: Error, Equatable {
    case invalidFrame
    case invalidRegion
    case imageTooLarge(Int)
}

/// Local screenshot pipeline: normalise, scale, crop, region of interest, timestamps and frame
/// comparison. All steps are deterministic and bounded in size so memory stays small.
enum LocalScreenshotPipeline {
    static let maximumDimension = 2_048
    static let maximumPixels = 2_048 * 2_048
    static let changeThreshold = 0.02

    private static func nearest(_ frame: ImageFrame, width: Int, height: Int) -> ImageFrame? {
        guard width > 0, height > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let sy = min(frame.height - 1, Int((Double(y) + 0.5) * Double(frame.height) / Double(height)))
            for x in 0..<width {
                let sx = min(frame.width - 1, Int((Double(x) + 0.5) * Double(frame.width) / Double(width)))
                out[y * width + x] = frame.pixels[sy * frame.width + sx]
            }
        }
        return ImageFrame(width: width, height: height, pixels: out, timestamp: frame.timestamp, id: frame.id)
    }

    /// Turns screenshot PNG data from the existing screenshot pipeline into one bounded,
    /// normalized grayscale frame. No new permission is requested here.
    static func frame(fromPNG data: Data, maxDimension: Int = maximumDimension) throws -> ImageFrame {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw VisionPipelineError.invalidFrame
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { throw VisionPipelineError.invalidFrame }
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &pixels, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw VisionPipelineError.invalidFrame
        }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let frame = ImageFrame(width: width, height: height, pixels: pixels) else {
            throw VisionPipelineError.invalidFrame
        }
        return try normalise(frame, maxDimension: maxDimension)
        #else
        throw VisionPipelineError.invalidFrame
        #endif
    }

    /// Ensures the frame is valid and fits within `maxDimension` on its longest side and within the
    /// pixel budget. A frame that already fits is returned unchanged with its timestamp.
    static func normalise(_ frame: ImageFrame, maxDimension: Int = maximumDimension) throws -> ImageFrame {
        guard frame.width > 0, frame.height > 0, frame.pixels.count == frame.width * frame.height else {
            throw VisionPipelineError.invalidFrame
        }
        guard maxDimension > 0 else { throw VisionPipelineError.imageTooLarge(maxDimension) }
        let longest = max(frame.width, frame.height)
        if longest <= maxDimension && frame.pixels.count <= maximumPixels { return frame }
        let factor = Double(maxDimension) / Double(longest)
        let width = max(1, Int((Double(frame.width) * factor).rounded(.down)))
        let height = max(1, Int((Double(frame.height) * factor).rounded(.down)))
        guard let scaled = nearest(frame, width: width, height: height) else {
            throw VisionPipelineError.invalidFrame
        }
        return scaled
    }

    /// Scales down to fit inside a maximum width and height. Never scales up.
    static func scale(_ frame: ImageFrame, maxWidth: Int, maxHeight: Int) throws -> ImageFrame {
        guard frame.pixels.count == frame.width * frame.height, maxWidth > 0, maxHeight > 0 else {
            throw VisionPipelineError.invalidFrame
        }
        let factor = min(1.0, min(Double(maxWidth) / Double(frame.width), Double(maxHeight) / Double(frame.height)))
        let width = max(1, Int((Double(frame.width) * factor).rounded(.down)))
        let height = max(1, Int((Double(frame.height) * factor).rounded(.down)))
        guard let scaled = nearest(frame, width: width, height: height) else {
            throw VisionPipelineError.invalidFrame
        }
        return scaled
    }

    /// Crops a normalized region of interest. Returns a new frame with the same timestamp.
    static func crop(_ frame: ImageFrame, region: NormalizedRect) throws -> ImageFrame {
        guard frame.pixels.count == frame.width * frame.height else { throw VisionPipelineError.invalidFrame }
        let area = region.clamped()
        guard area.width > 0, area.height > 0 else { throw VisionPipelineError.invalidRegion }
        let x0 = min(frame.width - 1, max(0, Int((area.x * Double(frame.width)).rounded(.down))))
        let y0 = min(frame.height - 1, max(0, Int((area.y * Double(frame.height)).rounded(.down))))
        let x1 = min(frame.width, max(x0 + 1, Int(((area.x + area.width) * Double(frame.width)).rounded(.up))))
        let y1 = min(frame.height, max(y0 + 1, Int(((area.y + area.height) * Double(frame.height)).rounded(.up))))
        let width = x1 - x0
        let height = y1 - y0
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let sourceStart = (y0 + y) * frame.width + x0
            out.replaceSubrange(y * width..<(y + 1) * width, with: frame.pixels[sourceStart..<(sourceStart + width)])
        }
        guard let cropped = ImageFrame(width: width, height: height, pixels: out, timestamp: frame.timestamp) else {
            throw VisionPipelineError.invalidFrame
        }
        return cropped
    }

    /// Union of OCR block boxes, clamped and padded. nil when there are no blocks.
    static func regionOfInterest(around blocks: [OCRTextBlock], padding: Double = 0.05) -> NormalizedRect? {
        guard let first = blocks.first else { return nil }
        var minX = first.boundingBox.x
        var minY = first.boundingBox.y
        var maxX = first.boundingBox.x + first.boundingBox.width
        var maxY = first.boundingBox.y + first.boundingBox.height
        for block in blocks.dropFirst() {
            minX = min(minX, block.boundingBox.x)
            minY = min(minY, block.boundingBox.y)
            maxX = max(maxX, block.boundingBox.x + block.boundingBox.width)
            maxY = max(maxY, block.boundingBox.y + block.boundingBox.height)
        }
        let pad = max(0, padding)
        return NormalizedRect(x: minX - pad, y: minY - pad,
                              width: (maxX - minX) + 2 * pad, height: (maxY - minY) + 2 * pad).clamped()
    }
}

struct FrameDifference: Equatable, Sendable {
    let changedPixelRatio: Double
    let changed: Bool
    let boundingBox: NormalizedRect?
}

enum LocalFrameComparer {
    /// Compares two frames of the same size. A pixel counts as changed when its value differs by
    /// more than 8 (out of 255). The bounding box covers all changed pixels.
    static func compare(_ a: ImageFrame, _ b: ImageFrame,
                        threshold: Double = LocalScreenshotPipeline.changeThreshold) throws -> FrameDifference {
        guard a.width == b.width, a.height == b.height,
              a.pixels.count == a.width * a.height, b.pixels.count == b.width * b.height else {
            throw VisionPipelineError.invalidFrame
        }
        var changed = 0
        var minX = a.width, minY = a.height, maxX = -1, maxY = -1
        for y in 0..<a.height {
            for x in 0..<a.width {
                let index = y * a.width + x
                if abs(Int(a.pixels[index]) - Int(b.pixels[index])) > 8 {
                    changed += 1
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        let ratio = Double(changed) / Double(a.width * a.height)
        let box: NormalizedRect? = changed > 0
            ? NormalizedRect(x: Double(minX) / Double(a.width), y: Double(minY) / Double(a.height),
                             width: Double(maxX - minX + 1) / Double(a.width),
                             height: Double(maxY - minY + 1) / Double(a.height))
            : nil
        return FrameDifference(changedPixelRatio: ratio, changed: ratio >= threshold, boundingBox: box)
    }
}

// MARK: OCR adapter

struct OCRTextBlock: Equatable, Sendable {
    let text: String
    let confidence: Double
    /// Normalized image coordinates with the origin at the top-left.
    let boundingBox: NormalizedRect
}

struct OCRResult: Equatable, Sendable {
    let blocks: [OCRTextBlock]
    let engine: String
}

enum OCRFailure: Error, Equatable {
    case notAvailable(String)
    case invalidImage
    case recognitionFailed(String)
}

protocol OCRAdapter {
    var engineName: String { get }
    func recognizeText(in frame: ImageFrame) throws -> OCRResult
}

/// Apple Vision OCR on Apple platforms; explicit `NotAvailable` elsewhere. No network.
struct AppleVisionOCRAdapter: OCRAdapter {
    let engineName = "apple_vision"

    func recognizeText(in frame: ImageFrame) throws -> OCRResult {
        #if canImport(Vision) && canImport(UIKit)
        guard let image = Self.makeCGImage(frame) else { throw OCRFailure.invalidImage }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        // Chinese sample support for local perception: Simplified, Traditional and English.
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw OCRFailure.recognitionFailed(String(describing: type(of: error)))
        }
        let blocks = (request.results ?? []).compactMap { observation -> OCRTextBlock? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let box = observation.boundingBox
            // Vision uses bottom-left origin; normalized rects use top-left.
            let rect = NormalizedRect(x: Double(box.origin.x),
                                      y: 1.0 - Double(box.origin.y) - Double(box.size.height),
                                      width: Double(box.size.width), height: Double(box.size.height)).clamped()
            return OCRTextBlock(text: candidate.string, confidence: Double(candidate.confidence), boundingBox: rect)
        }
        return OCRResult(blocks: blocks, engine: engineName)
        #else
        throw OCRFailure.notAvailable("Apple Vision OCR is only available on Apple platforms.")
        #endif
    }

    #if canImport(Vision) && canImport(UIKit)
    static func makeCGImage(_ frame: ImageFrame) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(frame.pixels) as CFData) else { return nil }
        return CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: frame.width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    #endif
}

// MARK: OCR block coordinates back to screen points

enum ScreenFitMode: Equatable, Sendable {
    case fit
    case fill
}

enum CoordinateMapper {
    /// Maps a normalized image box (origin top-left) to screen points in a view with `viewSize`
    /// points, for letterboxed (fit) or cropped (fill) image display.
    static func screenRect(for box: NormalizedRect, imageSize: ImageSize,
                           viewSize: ScreenPointRect, mode: ScreenFitMode = .fit) -> ScreenPointRect {
        let area = box.clamped()
        let imageWidth = Double(max(1, imageSize.width))
        let imageHeight = Double(max(1, imageSize.height))
        let scaleX = viewSize.width / imageWidth
        let scaleY = viewSize.height / imageHeight
        let scale = mode == .fit ? min(scaleX, scaleY) : max(scaleX, scaleY)
        let drawnWidth = imageWidth * scale
        let drawnHeight = imageHeight * scale
        let offsetX = (viewSize.width - drawnWidth) / 2
        let offsetY = (viewSize.height - drawnHeight) / 2
        return ScreenPointRect(x: offsetX + area.x * drawnWidth,
                               y: offsetY + area.y * drawnHeight,
                               width: area.width * drawnWidth,
                               height: area.height * drawnHeight)
    }
}

// MARK: Accessibility and OCR first, vision model last

enum ScreenUnderstandingSource: String, Equatable, Sendable {
    case accessibility
    case ocr
    case visionModelRequired = "vision_model_required"
    case empty
}

struct ScreenUnderstandingResult: Equatable, Sendable {
    let source: ScreenUnderstandingSource
    let text: String
    let blocks: [OCRTextBlock]
    let note: String
}

enum ScreenUnderstanding {
    /// Order: accessibility text, then local OCR, then (only if allowed) a vision-model request.
    /// A vision model is never called here; the result only states that it would be required.
    static func read(frame: ImageFrame?, accessibilityText: String?, ocr: any OCRAdapter,
                     allowVisionModel: Bool = false) -> ScreenUnderstandingResult {
        let accessible = accessibilityText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !accessible.isEmpty {
            return ScreenUnderstandingResult(source: .accessibility, text: accessible, blocks: [],
                                            note: "Accessibility text is used before OCR or any vision model.")
        }
        guard let frame else {
            return ScreenUnderstandingResult(source: .empty, text: "", blocks: [],
                                            note: "No screenshot and no accessibility text.")
        }
        do {
            let result = try ocr.recognizeText(in: frame)
            let text = result.blocks.map(\.text).joined(separator: " ")
            if !text.isEmpty {
                return ScreenUnderstandingResult(source: .ocr, text: text, blocks: result.blocks,
                                                note: "OCR (\(result.engine)) is used before any vision model.")
            }
        } catch {
            return ScreenUnderstandingResult(source: .empty, text: "", blocks: [],
                                            note: "OCR not available: \(error). No vision model is substituted.")
        }
        if allowVisionModel {
            return ScreenUnderstandingResult(source: .visionModelRequired, text: "", blocks: [],
                                            note: "OCR found no text. A vision model is required but not available in this source.")
        }
        return ScreenUnderstandingResult(source: .empty, text: "", blocks: [],
                                        note: "OCR found no text and the vision model is disabled.")
    }
}
