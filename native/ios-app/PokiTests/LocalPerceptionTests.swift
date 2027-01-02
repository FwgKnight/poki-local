import XCTest
@testable import Poki

final class LocalPerceptionTests: XCTestCase {
    private final class FakeOCR: OCRAdapter {
        let engineName = "fake_ocr"
        var calls = 0
        var result: Result<OCRResult, Error>

        init(result: Result<OCRResult, Error>) { self.result = result }

        func recognizeText(in frame: ImageFrame) throws -> OCRResult {
            calls += 1
            return try result.get()
        }
    }

    private func frame(width: Int = 8, height: Int = 8, pixels: [UInt8]? = nil) -> ImageFrame {
        ImageFrame(width: width, height: height, pixels: pixels ?? [UInt8](repeating: 0, count: width * height),
                   timestamp: Date(timeIntervalSince1970: 1_700_000_000))!
    }

    private func blocks(_ texts: [String]) -> [OCRTextBlock] {
        texts.map { OCRTextBlock(text: $0, confidence: 0.9,
                                 boundingBox: NormalizedRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2)) }
    }

    func testChineseLoadingAndDialogScreensClassified() {
        XCTAssertEqual(LocalPerceptionUIState.classify(blocks: blocks(["正在加载，请稍候"])), .loading)
        XCTAssertEqual(LocalPerceptionUIState.classify(blocks: blocks(["请稍候"])), .loading)
        XCTAssertEqual(LocalPerceptionUIState.classify(blocks: blocks(["确定", "取消"])), .dialog)
        XCTAssertEqual(LocalPerceptionUIState.classify(blocks: blocks(["无响应"])), .interrupted)
        XCTAssertEqual(LocalPerceptionUIState.classify(blocks: blocks(["联系人"])), .normal)
        XCTAssertEqual(LocalPerceptionUIState.classify(blocks: blocks([])), .unknown)
    }

    func testFallbackOCRReportsNotAvailable() {
        let adapter = NotAvailableOCRAdapter()
        XCTAssertThrowsError(try adapter.recognizeText(in: frame())) { error in
            XCTAssertEqual(error as? OCRFailure, .notAvailable("OCR is not available on this device or build."))
        }
        let service = LocalPerceptionService(adapter: adapter)
        let snapshot = service.inspect(frame: frame(), appBundleID: "com.apple.contacts")
        XCTAssertEqual(snapshot.uiState, .unknown)
        XCTAssertTrue(snapshot.skipped == false)
        XCTAssertTrue(snapshot.evidence.contains("ocr not available"))
    }

    func testFakeOCRTextAndUnchangedFrameSkip() {
        let fake = FakeOCR(result: .success(OCRResult(blocks: blocks(["正在加载，请稍候"]), engine: "fake_ocr")))
        let service = LocalPerceptionService(adapter: fake)
        let first = service.inspect(frame: frame(), appBundleID: "com.apple.contacts")
        XCTAssertEqual(first.uiState, .loading)
        XCTAssertEqual(first.text, "正在加载，请稍候")
        XCTAssertEqual(fake.calls, 1)
        let second = service.inspect(frame: frame(), appBundleID: "com.apple.contacts")
        XCTAssertTrue(second.skipped)
        XCTAssertEqual(fake.calls, 1, "OCR must not run on an unchanged frame")
        XCTAssertEqual(service.gate.skippedUnchangedFrames, 1)
    }

    func testTemplateMatchingFindsPatternWithoutFixedCoordinates() throws {
        var pixels = [UInt8](repeating: 0, count: 64)
        for y in 2..<4 {
            for x in 3..<5 { pixels[y * 8 + x] = 255 }
        }
        let template = PerceptionTemplate(id: "icon-add", kind: .icon, appBundleID: "com.apple.contacts",
                                          compatibility: "any", width: 2, height: 2,
                                          grayscale: [255, 255, 255, 255], threshold: 0.9)
        XCTAssertTrue(template.validate().isEmpty)
        let matches = try LocalTemplateMatcher.match(frame: frame(pixels: pixels), templates: [template])
        XCTAssertEqual(matches.count, 1)
        let match = try XCTUnwrap(matches.first)
        XCTAssertEqual(match.templateID, "icon-add")
        XCTAssertEqual(match.score, 1.0, accuracy: 0.0001)
        XCTAssertEqual(match.rect.x, 3.0 / 8.0, accuracy: 0.0001)
        XCTAssertEqual(match.rect.y, 2.0 / 8.0, accuracy: 0.0001)
        XCTAssertEqual(match.rect.width, 2.0 / 8.0, accuracy: 0.0001)
        XCTAssertEqual(match.rect.height, 2.0 / 8.0, accuracy: 0.0001)
    }

    func testFingerprintChangesOnlyWhenCroppedRegionChanges() throws {
        let base = frame(pixels: [UInt8](repeating: 10, count: 64))
        let region = NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
        let first = try ScreenFingerprintHasher.fingerprint(frame: base, region: region)
        let same = try ScreenFingerprintHasher.fingerprint(frame: base, region: region)
        XCTAssertEqual(first.sha256Hex, same.sha256Hex)
        var outsidePixels = [UInt8](repeating: 10, count: 64)
        outsidePixels[0 * 8 + 7] = 200
        let outside = try ScreenFingerprintHasher.fingerprint(frame: frame(pixels: outsidePixels), region: region)
        XCTAssertEqual(first.sha256Hex, outside.sha256Hex, "Change outside the crop must not change the fingerprint")
        var insidePixels = [UInt8](repeating: 10, count: 64)
        insidePixels[0 * 8 + 0] = 200
        let inside = try ScreenFingerprintHasher.fingerprint(frame: frame(pixels: insidePixels), region: region)
        XCTAssertNotEqual(first.sha256Hex, inside.sha256Hex)
        XCTAssertThrowsError(try ScreenFingerprintHasher.fingerprint(frame: base,
                                                                     region: NormalizedRect(x: 0, y: 0, width: 0, height: 0)))
    }

    func testRegionComparisonReportsChangedAreas() throws {
        let previous = frame(pixels: [UInt8](repeating: 0, count: 64))
        var pixels = [UInt8](repeating: 0, count: 64)
        for x in 0..<8 { pixels[0 * 8 + x] = 255 }
        let current = frame(pixels: pixels)
        let changes = try LocalRegionComparer.compare(previous: previous, current: current, regions: [
            PerceptionRegion(name: "top", rect: NormalizedRect(x: 0, y: 0, width: 1, height: 0.5)),
            PerceptionRegion(name: "bottom", rect: NormalizedRect(x: 0, y: 0.5, width: 1, height: 0.5)),
        ])
        XCTAssertEqual(changes.count, 2)
        XCTAssertTrue(changes[0].changed)
        XCTAssertEqual(changes[0].name, "top")
        XCTAssertNotNil(changes[0].changedBoundingBox)
        XCTAssertGreaterThan(changes[0].changedPixelRatio, 0)
        XCTAssertFalse(changes[1].changed)
        XCTAssertEqual(changes[1].name, "bottom")
    }

    func testGateAndConfigurableEventPeriodicSchedule() {
        let gate = LocalPerceptionGate()
        let same = frame()
        XCTAssertTrue(gate.shouldProcess(same))
        XCTAssertFalse(gate.shouldProcess(same))
        XCTAssertEqual(gate.skippedUnchangedFrames, 1)
        var changed = [UInt8](repeating: 0, count: 64)
        changed[10] = 255
        XCTAssertTrue(gate.shouldProcess(frame(pixels: changed)))
        gate.reset()
        XCTAssertEqual(gate.skippedUnchangedFrames, 0)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var schedule = LocalPerceptionSchedule(periodicInterval: 2, minimumEventInterval: 0.25)
        XCTAssertTrue(schedule.shouldCheck(event: true, now: t0))
        XCTAssertFalse(schedule.shouldCheck(event: true, now: t0.addingTimeInterval(0.1)))
        XCTAssertTrue(schedule.shouldCheck(event: true, now: t0.addingTimeInterval(0.3)))
        XCTAssertFalse(schedule.shouldCheck(event: false, now: t0.addingTimeInterval(1.0)))
        XCTAssertTrue(schedule.shouldCheck(event: false, now: t0.addingTimeInterval(2.3)))
        var noPeriodic = LocalPerceptionSchedule(periodicInterval: 0, minimumEventInterval: 0.25)
        XCTAssertTrue(noPeriodic.shouldCheck(event: true, now: t0))
        XCTAssertFalse(noPeriodic.shouldCheck(event: false, now: t0.addingTimeInterval(100)))
        let flagOff = LocalPerceptionFlags.enabled(in: UserDefaults(suiteName: "LocalPerceptionTests-\(UUID().uuidString)")!)
        XCTAssertFalse(flagOff)
    }

    private final class FakeFrameSource: LocalPerceptionFrameSource {
        let sourceName = "fake_frame_source"
        var calls = 0
        var result: Result<ImageFrame, Error>
        init(result: Result<ImageFrame, Error>) { self.result = result }
        func captureFrame() throws -> ImageFrame {
            calls += 1
            return try result.get()
        }
    }

    func testFrameSourceIsFlagGatedAndFakeSourceFeedsPerception() {
        let suite = "LocalPerceptionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let fake = FakeFrameSource(result: .success(frame()))
        let ocr = FakeOCR(result: .success(OCRResult(blocks: blocks(["联系人"]), engine: "fake_ocr")))
        let service = LocalPerceptionService(adapter: ocr)
        let off = service.inspect(source: fake, appBundleID: "com.apple.contacts", defaults: defaults)
        XCTAssertTrue(off.skipped)
        XCTAssertEqual(off.evidence, "perception flag is off")
        XCTAssertEqual(fake.calls, 0, "flag off must not capture a frame")
        XCTAssertEqual(ocr.calls, 0, "flag off must not run OCR")

        defaults.set(true, forKey: LocalPerceptionFlags.enabledKey)
        let on = service.inspect(source: fake, appBundleID: "com.apple.contacts", defaults: defaults)
        XCTAssertFalse(on.skipped)
        XCTAssertEqual(fake.calls, 1)
        XCTAssertEqual(ocr.calls, 1)
        XCTAssertEqual(on.uiState, .normal)
        XCTAssertTrue(on.evidence.contains("ocr=fake_ocr"))
        XCTAssertTrue(on.evidence.contains("blocks=1"))
    }

    func testScreenshotFrameSourceUsesPipelineAndRefusesBadImage() {
        let source = LocalScreenshotPipelineFrameSource { Data([0, 1, 2, 3]) }
        XCTAssertEqual(source.sourceName, "screenshot_pipeline")
        XCTAssertThrowsError(try source.captureFrame())
        let failing = FakeFrameSource(result: .failure(LocalPerceptionError.invalidFrame))
        let suite = "LocalPerceptionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: LocalPerceptionFlags.enabledKey)
        let service = LocalPerceptionService(adapter: NotAvailableOCRAdapter())
        let snapshot = service.inspect(source: failing, appBundleID: "com.apple.contacts", defaults: defaults)
        XCTAssertFalse(snapshot.skipped)
        XCTAssertTrue(snapshot.evidence.contains("frame source fake_frame_source failed"))
        XCTAssertEqual(failing.calls, 1)
    }
}
