import XCTest
@testable import Poki

private final class FakeOCRAdapter: OCRAdapter {
    let engineName = "fake_ocr"
    var blocks: [OCRTextBlock]
    var failure: OCRFailure?
    private(set) var calls = 0

    init(blocks: [OCRTextBlock] = [], failure: OCRFailure? = nil) {
        self.blocks = blocks
        self.failure = failure
    }

    func recognizeText(in frame: ImageFrame) throws -> OCRResult {
        calls += 1
        if let failure { throw failure }
        return OCRResult(blocks: blocks, engine: engineName)
    }
}

final class LocalVisionPipelineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func frame(width: Int, height: Int, fill: UInt8 = 10) -> ImageFrame {
        ImageFrame(width: width, height: height, pixels: [UInt8](repeating: fill, count: width * height), timestamp: t0, id: UUID())!
    }

    private func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, text: String = "ok", confidence: Double = 0.9) -> OCRTextBlock {
        OCRTextBlock(text: text, confidence: confidence, boundingBox: NormalizedRect(x: x, y: y, width: w, height: h))
    }

    func testInvalidFramesAndRegionsAreRejected() {
        XCTAssertNil(ImageFrame(width: 0, height: 4, pixels: []))
        XCTAssertNil(ImageFrame(width: 2, height: 2, pixels: [1, 2, 3]))
        var bad = frame(width: 2, height: 2)
        bad = ImageFrame(width: 2, height: 2, pixels: [1, 2, 3, 4], timestamp: t0)!
        XCTAssertNoThrow(try LocalScreenshotPipeline.normalise(bad))
        let tiny = frame(width: 2, height: 2)
        XCTAssertThrowsError(try LocalScreenshotPipeline.normalise(tiny, maxDimension: 0)) { error in
            XCTAssertEqual(error as? VisionPipelineError, .imageTooLarge(0))
        }
        XCTAssertThrowsError(try LocalScreenshotPipeline.crop(tiny, region: NormalizedRect(x: 0, y: 0, width: 0, height: 0))) { error in
            XCTAssertEqual(error as? VisionPipelineError, .invalidRegion)
        }
        XCTAssertThrowsError(try LocalScreenshotPipeline.scale(tiny, maxWidth: 0, maxHeight: 10))
    }

    func testNormaliseKeepsSmallFrameAndBoundsLargeFrame() throws {
        let small = frame(width: 4, height: 2)
        let same = try LocalScreenshotPipeline.normalise(small, maxDimension: 100)
        XCTAssertEqual(same, small, "A frame that fits is returned unchanged, including its timestamp")
        let large = frame(width: 400, height: 200)
        let normal = try LocalScreenshotPipeline.normalise(large, maxDimension: 100)
        XCTAssertEqual(normal.width, 100)
        XCTAssertEqual(normal.height, 50)
        XCTAssertEqual(normal.pixels.count, 5_000)
        XCTAssertEqual(normal.timestamp, t0)
        XCTAssertLessThanOrEqual(max(normal.width, normal.height), 100)
    }

    func testScaleDownNeverScalesUpAndPreservesTimestamp() throws {
        let source = frame(width: 8, height: 4)
        let scaled = try LocalScreenshotPipeline.scale(source, maxWidth: 4, maxHeight: 4)
        XCTAssertEqual(scaled.width, 4)
        XCTAssertEqual(scaled.height, 2)
        XCTAssertEqual(scaled.timestamp, t0)
        let notUpscaled = try LocalScreenshotPipeline.scale(source, maxWidth: 100, maxHeight: 100)
        XCTAssertEqual(notUpscaled.width, 8)
        XCTAssertEqual(notUpscaled.height, 4)
        // Nearest-neighbour keeps pixel values for a flat image.
        XCTAssertTrue(scaled.pixels.allSatisfy { $0 == 10 })
    }

    func testCropUsesNormalizedRegionAndKeepsTimestamp() throws {
        // 4x4 frame with a unique value per pixel: value = y * 4 + x.
        let pixels = (0..<16).map { UInt8($0) }
        let source = ImageFrame(width: 4, height: 4, pixels: pixels, timestamp: t0)!
        let cropped = try LocalScreenshotPipeline.crop(source, region: NormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        XCTAssertEqual(cropped.width, 2)
        XCTAssertEqual(cropped.height, 2)
        XCTAssertEqual(cropped.pixels, [10, 11, 14, 15])
        XCTAssertEqual(cropped.timestamp, t0)
        // Out-of-bounds region clamps instead of reading outside the image.
        let clamped = try LocalScreenshotPipeline.crop(source, region: NormalizedRect(x: -1, y: -1, width: 0.5, height: 0.5))
        XCTAssertEqual(clamped.width, 2)
        XCTAssertEqual(clamped.height, 2)
        XCTAssertEqual(clamped.pixels, [0, 1, 4, 5])
    }

    func testRegionOfInterestUnionsBoxesWithPaddingAndClamps() {
        XCTAssertNil(LocalScreenshotPipeline.regionOfInterest(around: []))
        let blocks = [box(0.1, 0.2, 0.2, 0.1), box(0.5, 0.4, 0.3, 0.2)]
        let roi = LocalScreenshotPipeline.regionOfInterest(around: blocks, padding: 0.05)
        XCTAssertEqual(roi, NormalizedRect(x: 0.05, y: 0.15, width: 0.8, height: 0.5))
        let clamped = LocalScreenshotPipeline.regionOfInterest(around: [box(0.0, 0.0, 1.0, 1.0)], padding: 0.2)
        XCTAssertEqual(clamped, NormalizedRect(x: 0, y: 0, width: 1, height: 1))
    }

    func testFrameComparisonDetectsChangeAndBoundingBox() throws {
        let a = ImageFrame(width: 4, height: 4, pixels: [UInt8](repeating: 10, count: 16), timestamp: t0)!
        let identical = try LocalFrameComparer.compare(a, a)
        XCTAssertFalse(identical.changed)
        XCTAssertEqual(identical.changedPixelRatio, 0)
        XCTAssertNil(identical.boundingBox)

        // A small difference (below 8) does not count as change.
        let noise = ImageFrame(width: 4, height: 4, pixels: [UInt8](repeating: 15, count: 16), timestamp: t0)!
        XCTAssertFalse(try LocalFrameComparer.compare(a, noise).changed)

        // Two changed pixels at (1,0) and (2,0): ratio 2/16 = 0.125 >= 0.02.
        var pixels = a.pixels
        pixels[1] = 200
        pixels[2] = 200
        let b = ImageFrame(width: 4, height: 4, pixels: pixels, timestamp: t0.addingTimeInterval(1))!
        let diff = try LocalFrameComparer.compare(a, b)
        XCTAssertTrue(diff.changed)
        XCTAssertEqual(diff.changedPixelRatio, 0.125, accuracy: 1e-12)
        XCTAssertEqual(diff.boundingBox, NormalizedRect(x: 0.25, y: 0.0, width: 0.5, height: 0.25))
        // A strict threshold above the ratio means "not changed", while the ratio is still reported.
        let strict = try LocalFrameComparer.compare(a, b, threshold: 0.5)
        XCTAssertFalse(strict.changed)
        XCTAssertEqual(strict.changedPixelRatio, 0.125, accuracy: 1e-12)

        // Different sizes cannot be compared.
        XCTAssertThrowsError(try LocalFrameComparer.compare(a, frame(width: 2, height: 2))) { error in
            XCTAssertEqual(error as? VisionPipelineError, .invalidFrame)
        }
    }

    func testAppleVisionAdapterReportsNotAvailableOffAppleOrFakeResult() throws {
        let adapter = AppleVisionOCRAdapter()
        XCTAssertEqual(adapter.engineName, "apple_vision")
        #if !(canImport(Vision) && canImport(UIKit))
        XCTAssertThrowsError(try adapter.recognizeText(in: frame(width: 4, height: 4))) { error in
            guard case .notAvailable = error as? OCRFailure else { return XCTFail("Expected notAvailable, got \(error)") }
        }
        #endif
        // The fake adapter proves the protocol shape, confidence and boxes.
        let fake = FakeOCRAdapter(blocks: [box(0.1, 0.2, 0.3, 0.1, text: "Send", confidence: 0.97)])
        let result = try fake.recognizeText(in: frame(width: 8, height: 8))
        XCTAssertEqual(result.engine, "fake_ocr")
        XCTAssertEqual(result.blocks[0].text, "Send")
        XCTAssertEqual(result.blocks[0].confidence, 0.97, accuracy: 1e-12)
        XCTAssertEqual(result.blocks[0].boundingBox, NormalizedRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1))
        XCTAssertEqual(fake.calls, 1)
    }

    func testCoordinateMappingBackToScreenPoints() {
        let image = ImageSize(width: 100, height: 50)
        let view = ScreenPointRect(x: 0, y: 0, width: 400, height: 400)
        // Fit: scale = min(4, 8) = 4, drawn 400x200, vertical offset 100.
        let fitted = CoordinateMapper.screenRect(for: NormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                                                 imageSize: image, viewSize: view, mode: .fit)
        XCTAssertEqual(fitted.x, 200, accuracy: 1e-9)
        XCTAssertEqual(fitted.y, 200, accuracy: 1e-9)
        XCTAssertEqual(fitted.width, 200, accuracy: 1e-9)
        XCTAssertEqual(fitted.height, 100, accuracy: 1e-9)
        // Fill: scale = max(4, 8) = 8, drawn 800x400, horizontal offset -200.
        let filled = CoordinateMapper.screenRect(for: NormalizedRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5),
                                                 imageSize: image, viewSize: view, mode: .fill)
        XCTAssertEqual(filled.x, 200, accuracy: 1e-9)
        XCTAssertEqual(filled.y, 200, accuracy: 1e-9)
        XCTAssertEqual(filled.width, 400, accuracy: 1e-9)
        XCTAssertEqual(filled.height, 200, accuracy: 1e-9)
        // Out-of-range boxes clamp to the image.
        let clamped = CoordinateMapper.screenRect(for: NormalizedRect(x: -1, y: -1, width: 3, height: 3),
                                                  imageSize: image, viewSize: view, mode: .fit)
        XCTAssertEqual(clamped.x, 0, accuracy: 1e-9)
        XCTAssertEqual(clamped.y, 100, accuracy: 1e-9)
        XCTAssertEqual(clamped.width, 400, accuracy: 1e-9)
        XCTAssertEqual(clamped.height, 200, accuracy: 1e-9)
    }

    func testScreenUnderstandingPrefersAccessibilityThenOCRThenVision() {
        let image = frame(width: 8, height: 8)
        let withText = FakeOCRAdapter(blocks: [box(0.1, 0.1, 0.4, 0.2, text: "Settings", confidence: 0.9)])
        // Accessibility wins even when a screenshot and OCR are present.
        let accessibility = ScreenUnderstanding.read(frame: image, accessibilityText: "Settings button", ocr: withText)
        XCTAssertEqual(accessibility.source, .accessibility)
        XCTAssertEqual(accessibility.text, "Settings button")
        XCTAssertEqual(withText.calls, 0, "OCR must not run when accessibility text exists")

        // OCR runs next.
        let ocrOnly = ScreenUnderstanding.read(frame: image, accessibilityText: nil, ocr: withText)
        XCTAssertEqual(ocrOnly.source, .ocr)
        XCTAssertEqual(ocrOnly.text, "Settings")
        XCTAssertEqual(ocrOnly.blocks.count, 1)
        XCTAssertEqual(withText.calls, 1)

        // No OCR text and vision disabled: empty, no substitution.
        let emptyOCR = FakeOCRAdapter(blocks: [])
        let empty = ScreenUnderstanding.read(frame: image, accessibilityText: "  ", ocr: emptyOCR)
        XCTAssertEqual(empty.source, .empty)
        XCTAssertEqual(empty.text, "")
        // Vision allowed: reports that a vision model would be required; it does not fake a result.
        let needsVision = ScreenUnderstanding.read(frame: image, accessibilityText: nil, ocr: emptyOCR, allowVisionModel: true)
        XCTAssertEqual(needsVision.source, .visionModelRequired)
        XCTAssertEqual(needsVision.text, "")
        // OCR unavailable keeps the result empty and never substitutes a vision model.
        let failing = FakeOCRAdapter(failure: .notAvailable("no Vision"))
        let unavailable = ScreenUnderstanding.read(frame: image, accessibilityText: nil, ocr: failing, allowVisionModel: true)
        XCTAssertEqual(unavailable.source, .empty)
        XCTAssertTrue(unavailable.note.contains("OCR not available"))
        XCTAssertTrue(unavailable.note.contains("No vision model is substituted"))
        // No frame and no accessibility text.
        let nothing = ScreenUnderstanding.read(frame: nil, accessibilityText: nil, ocr: emptyOCR)
        XCTAssertEqual(nothing.source, .empty)
    }
}
