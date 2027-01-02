import Foundation
import CryptoKit

// Turn 16, section 11: local perception layer (source only, IMPLEMENTED_UNVERIFIED).
// Default off. Reuses ImageFrame, NormalizedRect, OCRAdapter and AppleVisionOCRAdapter.

enum LocalPerceptionFlags {
    static let enabledKey = "poki.local.perception.enabled"
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

enum LocalUIStateClass: String, Codable, CaseIterable, Sendable {
    case normal
    case loading
    case dialog
    case interrupted
    case unknown
}

/// Always reports NotAvailable. Used when Vision is absent or disabled by policy.
struct NotAvailableOCRAdapter: OCRAdapter {
    let engineName = "not_available"

    func recognizeText(in frame: ImageFrame) throws -> OCRResult {
        throw OCRFailure.notAvailable("OCR is not available on this device or build.")
    }
}

enum LocalPerceptionError: Error, Equatable {
    case invalidRegion
    case invalidFrame
    case templateTooLarge(Int)
    case ocrUnavailable(String)
    case tooManyTemplates(Int)
}

enum LocalPerceptionUIState {
    private static let loadingWords = ["loading", "please wait", "加载", "正在加载", "請稍候", "请稍候", "载入中", "載入中"]
    private static let dialogWords = ["dialog", "alert", "确定", "取消", "確認", "确定要", "ok", "cancel", "allow", "不允许", "允許"]
    private static let interruptedWords = ["interrupted", "not responding", "无响应", "無回應", "已中断", "已中斷", "crash", "闪退"]

    /// Pure text rule over OCR text. Empty text is unknown, not normal.
    static func classify(blocks: [OCRTextBlock]) -> LocalUIStateClass {
        let joined = blocks.map { $0.text }.joined(separator: " ").lowercased()
        if joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .unknown }
        if interruptedWords.contains(where: { joined.contains($0) }) { return .interrupted }
        if loadingWords.contains(where: { joined.contains($0) }) { return .loading }
        if dialogWords.contains(where: { joined.contains($0) }) { return .dialog }
        return .normal
    }

    /// Optional screen-name hint from the OCR text; no fixed coordinate assumptions.
    static func screenHint(blocks: [OCRTextBlock]) -> String? {
        blocks.first?.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: Template and icon matching

enum PerceptionTemplateKind: String, Codable, Equatable, Sendable {
    case template
    case icon
}

struct PerceptionTemplate: Codable, Equatable, Sendable {
    let id: String
    let kind: PerceptionTemplateKind
    let appBundleID: String?
    /// Version range or note, for example "ios>=18" or "any".
    let compatibility: String
    let width: Int
    let height: Int
    let grayscale: [UInt8]
    /// Minimum score 0...1.
    let threshold: Double

    func validate() -> [String] {
        var errors: [String] = []
        if id.isEmpty { errors.append("empty template id") }
        if width < 1 || height < 1 { errors.append("invalid template size") }
        if grayscale.count != width * height { errors.append("template pixel count does not match size") }
        if threshold < 0 || threshold > 1 { errors.append("threshold must be 0...1") }
        return errors
    }
}

struct PerceptionMatch: Equatable, Sendable {
    let templateID: String
    let kind: PerceptionTemplateKind
    let score: Double
    /// Normalized location in the current frame. Never a fixed device coordinate.
    let rect: NormalizedRect
    let evidence: String
}

enum LocalTemplateMatcher {
    static let maximumTemplates = 128
    static let maximumPixelsPerTemplate = 65_536

    /// Scans the whole frame; no fixed coordinates are used. Returns the best match per template.
    static func match(frame: ImageFrame, templates: [PerceptionTemplate]) throws -> [PerceptionMatch] {
        guard templates.count <= maximumTemplates else {
            throw LocalPerceptionError.tooManyTemplates(templates.count)
        }
        var results: [PerceptionMatch] = []
        for template in templates {
            let errors = template.validate()
            guard errors.isEmpty else { throw LocalPerceptionError.invalidFrame }
            if template.width * template.height > maximumPixelsPerTemplate {
                throw LocalPerceptionError.templateTooLarge(template.width * template.height)
            }
            guard template.width <= frame.width, template.height <= frame.height else { continue }
            var bestScore = -1.0
            var bestX = 0
            var bestY = 0
            for y in 0...(frame.height - template.height) {
                for x in 0...(frame.width - template.width) {
                    var total = 0
                    for ty in 0..<template.height {
                        let frameRow = (y + ty) * frame.width + x
                        let templateRow = ty * template.width
                        for tx in 0..<template.width {
                            total += abs(Int(frame.pixels[frameRow + tx]) - Int(template.grayscale[templateRow + tx]))
                        }
                    }
                    let count = template.width * template.height
                    let score = 1.0 - Double(total) / (Double(count) * 255.0)
                    if score > bestScore {
                        bestScore = score
                        bestX = x
                        bestY = y
                    }
                }
            }
            if bestScore >= template.threshold {
                let rect = NormalizedRect(x: Double(bestX) / Double(frame.width),
                                          y: Double(bestY) / Double(frame.height),
                                          width: Double(template.width) / Double(frame.width),
                                          height: Double(template.height) / Double(frame.height))
                results.append(PerceptionMatch(templateID: template.id, kind: template.kind,
                                               score: bestScore, rect: rect,
                                               evidence: "best score \(String(format: "%.3f", bestScore)) in full-frame scan"))
            }
        }
        return results.sorted { $0.score == $1.score ? $0.templateID < $1.templateID : $0.score > $1.score }
    }
}

struct PerceptionKnowledgeLibrary: Equatable, Sendable {
    var templates: [PerceptionTemplate] = []
    var appBundleID: String? = nil

    func templates(for app: String?) -> [PerceptionTemplate] {
        templates.filter { template in
            guard let templateApp = template.appBundleID else { return true }
            return templateApp == app || templateApp == "*"
        }
    }

    mutating func add(_ template: PerceptionTemplate) throws {
        guard template.validate().isEmpty else { throw LocalPerceptionError.invalidFrame }
        guard templates.count < LocalTemplateMatcher.maximumTemplates else {
            throw LocalPerceptionError.tooManyTemplates(templates.count + 1)
        }
        templates.removeAll { $0.id == template.id }
        templates.append(template)
    }
}

// MARK: Fingerprint and region changes

struct ScreenFingerprint: Equatable, Sendable {
    let sha256Hex: String
    let region: NormalizedRect
    let width: Int
    let height: Int
}

enum ScreenFingerprintHasher {
    /// Hashes only the cropped grayscale bytes of the region.
    static func crop(_ frame: ImageFrame, region: NormalizedRect) throws -> (width: Int, height: Int, pixels: [UInt8]) {
        let r = region.clamped()
        let x0 = Int((r.x * Double(frame.width)).rounded(.down))
        let y0 = Int((r.y * Double(frame.height)).rounded(.down))
        let x1 = Int((r.x * Double(frame.width) + r.width * Double(frame.width)).rounded(.up))
        let y1 = Int((r.y * Double(frame.height) + r.height * Double(frame.height)).rounded(.up))
        let left = max(0, min(frame.width, x0))
        let top = max(0, min(frame.height, y0))
        let right = max(left, min(frame.width, x1))
        let bottom = max(top, min(frame.height, y1))
        guard right > left, bottom > top else { throw LocalPerceptionError.invalidRegion }
        var pixels: [UInt8] = []
        pixels.reserveCapacity((right - left) * (bottom - top))
        for y in top..<bottom {
            let row = y * frame.width
            for x in left..<right { pixels.append(frame.pixels[row + x]) }
        }
        return (right - left, bottom - top, pixels)
    }

    static func fingerprint(frame: ImageFrame, region: NormalizedRect) throws -> ScreenFingerprint {
        let cropped = try crop(frame, region: region)
        let digest = SHA256.hash(data: Data(cropped.pixels))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return ScreenFingerprint(sha256Hex: hex, region: region.clamped(),
                                 width: cropped.width, height: cropped.height)
    }
}

struct PerceptionRegion: Equatable, Sendable {
    let name: String
    let rect: NormalizedRect
}

struct RegionChange: Equatable, Sendable {
    let name: String
    let rect: NormalizedRect
    let changed: Bool
    let changedPixelRatio: Double
    let changedBoundingBox: NormalizedRect?
}

enum LocalRegionComparer {
    /// Reports which named regions changed between two frames. Normalized regions only.
    static func compare(previous: ImageFrame, current: ImageFrame,
                        regions: [PerceptionRegion],
                        threshold: Double = 0.02) throws -> [RegionChange] {
        guard previous.width == current.width, previous.height == current.height else {
            throw LocalPerceptionError.invalidFrame
        }
        var output: [RegionChange] = []
        for region in regions {
            let a = try ScreenFingerprintHasher.crop(previous, region: region.rect)
            let b = try ScreenFingerprintHasher.crop(current, region: region.rect)
            let count = max(1, a.pixels.count)
            var changed = 0
            var minX = a.width, minY = a.height, maxX = -1, maxY = -1
            for y in 0..<a.height {
                for x in 0..<a.width {
                    let index = y * a.width + x
                    if abs(Int(a.pixels[index]) - Int(b.pixels[index])) > 8 {
                        changed += 1
                        minX = min(minX, x); minY = min(minY, y)
                        maxX = max(maxX, x); maxY = max(maxY, y)
                    }
                }
            }
            let ratio = Double(changed) / Double(count)
            let box: NormalizedRect? = changed > 0
                ? NormalizedRect(x: Double(minX) / Double(a.width), y: Double(minY) / Double(a.height),
                                 width: Double(maxX - minX + 1) / Double(a.width),
                                 height: Double(maxY - minY + 1) / Double(a.height)).clamped()
                : nil
            output.append(RegionChange(name: region.name, rect: region.rect.clamped(),
                                       changed: ratio >= threshold, changedPixelRatio: ratio,
                                       changedBoundingBox: box))
        }
        return output
    }
}

// MARK: Unchanged-frame skip and schedule

final class LocalPerceptionGate {
    private var lastFrame: ImageFrame?
    private(set) var skippedUnchangedFrames = 0

    func reset() {
        lastFrame = nil
        skippedUnchangedFrames = 0
    }

    /// Returns false and skips OCR/template work when the frame did not change.
    func shouldProcess(_ frame: ImageFrame, threshold: Double = LocalScreenshotPipeline.changeThreshold) -> Bool {
        guard let last = lastFrame else {
            lastFrame = frame
            return true
        }
        let difference = try? LocalFrameComparer.compare(last, frame, threshold: threshold)
        if let difference, !difference.changed {
            skippedUnchangedFrames += 1
            return false
        }
        lastFrame = frame
        return true
    }
}

struct LocalPerceptionSchedule: Equatable, Sendable {
    /// Periodic check interval in seconds. Zero disables periodic checks.
    var periodicInterval: TimeInterval
    /// Minimum time between two event-driven checks.
    var minimumEventInterval: TimeInterval
    var checkOnEvent: Bool
    private(set) var lastCheck: Date?

    init(periodicInterval: TimeInterval = 2.0, minimumEventInterval: TimeInterval = 0.25,
         checkOnEvent: Bool = true, lastCheck: Date? = nil) {
        self.periodicInterval = periodicInterval
        self.minimumEventInterval = minimumEventInterval
        self.checkOnEvent = checkOnEvent
        self.lastCheck = lastCheck
    }

    mutating func shouldCheck(event: Bool, now: Date = Date()) -> Bool {
        if event && checkOnEvent {
            if let lastCheck, now.timeIntervalSince(lastCheck) < minimumEventInterval { return false }
            lastCheck = now
            return true
        }
        guard periodicInterval > 0 else { return false }
        if let lastCheck, now.timeIntervalSince(lastCheck) < periodicInterval { return false }
        lastCheck = now
        return true
    }
}

// MARK: Perception snapshot service

/// One frame source behind a protocol. The real source uses the existing screenshot data
/// pipeline and its grayscale frame conversion. Tests replace it with a fake.
protocol LocalPerceptionFrameSource {
    var sourceName: String { get }
    func captureFrame() throws -> ImageFrame
}

struct LocalScreenshotPipelineFrameSource: LocalPerceptionFrameSource {
    let sourceName = "screenshot_pipeline"
    let maximumDimension: Int
    let capturePNG: () throws -> Data

    init(maximumDimension: Int = LocalScreenshotPipeline.maximumDimension,
         capturePNG: @escaping () throws -> Data) {
        self.maximumDimension = maximumDimension
        self.capturePNG = capturePNG
    }

    func captureFrame() throws -> ImageFrame {
        let data = try capturePNG()
        return try LocalScreenshotPipeline.frame(fromPNG: data, maxDimension: maximumDimension)
    }
}

struct LocalPerceptionSnapshot: Equatable, Sendable {
    let fingerprint: ScreenFingerprint?
    let uiState: LocalUIStateClass
    let text: String
    let matches: [PerceptionMatch]
    let regionChanges: [RegionChange]
    let skipped: Bool
    let evidence: String
}

/// Orchestrates flag-gated local perception. OCR, gate and library are injected so tests
/// use fake images and fake OCR text. Default work uses normalized coordinates only.
final class LocalPerceptionService {
    let adapter: OCRAdapter
    let gate: LocalPerceptionGate
    let library: PerceptionKnowledgeLibrary
    let fingerprintRegion: NormalizedRect
    private var previousFrame: ImageFrame?

    init(adapter: OCRAdapter, gate: LocalPerceptionGate = LocalPerceptionGate(),
         library: PerceptionKnowledgeLibrary = PerceptionKnowledgeLibrary(),
         fingerprintRegion: NormalizedRect = NormalizedRect(x: 0, y: 0, width: 1, height: 1)) {
        self.adapter = adapter
        self.gate = gate
        self.library = library
        self.fingerprintRegion = fingerprintRegion
    }

    /// Flag-gated path from a real frame source. With the default-off flag it does no capture,
    /// no OCR and no template work. Analysis stays local and requests no new permission.
    func inspect(source: LocalPerceptionFrameSource, appBundleID: String?,
                 checkRegions: [PerceptionRegion] = [],
                 threshold: Double = LocalScreenshotPipeline.changeThreshold,
                 defaults: UserDefaults = .standard) -> LocalPerceptionSnapshot {
        guard LocalPerceptionFlags.enabled(in: defaults) else {
            return LocalPerceptionSnapshot(fingerprint: nil, uiState: .unknown, text: "",
                                           matches: [], regionChanges: [], skipped: true,
                                           evidence: "perception flag is off")
        }
        do {
            let frame = try source.captureFrame()
            return inspect(frame: frame, appBundleID: appBundleID,
                           checkRegions: checkRegions, threshold: threshold)
        } catch {
            return LocalPerceptionSnapshot(fingerprint: nil, uiState: .unknown, text: "",
                                           matches: [], regionChanges: [], skipped: false,
                                           evidence: "frame source \(source.sourceName) failed: \(String(describing: error))")
        }
    }

    func inspect(frame: ImageFrame, appBundleID: String?,
                 checkRegions: [PerceptionRegion] = [],
                 threshold: Double = LocalScreenshotPipeline.changeThreshold) -> LocalPerceptionSnapshot {
        if !gate.shouldProcess(frame, threshold: threshold) {
            return LocalPerceptionSnapshot(fingerprint: nil, uiState: .unknown, text: "",
                                           matches: [], regionChanges: [], skipped: true,
                                           evidence: "unchanged frame skipped")
        }
        let previous = previousFrame
        previousFrame = frame
        do {
            let ocr = try adapter.recognizeText(in: frame)
            let uiState = LocalPerceptionUIState.classify(blocks: ocr.blocks)
            let templates = library.templates(for: appBundleID)
            let matches = try LocalTemplateMatcher.match(frame: frame, templates: templates)
            let fingerprint = try ScreenFingerprintHasher.fingerprint(frame: frame, region: fingerprintRegion)
            var changes: [RegionChange] = []
            if let previous {
                changes = try LocalRegionComparer.compare(previous: previous, current: frame,
                                                          regions: checkRegions, threshold: threshold)
            }
            return LocalPerceptionSnapshot(fingerprint: fingerprint, uiState: uiState,
                                           text: ocr.blocks.map { $0.text }.joined(separator: " "),
                                           matches: matches, regionChanges: changes, skipped: false,
                                           evidence: "ocr=\(ocr.engine) blocks=\(ocr.blocks.count) matches=\(matches.count)")
        } catch let error as OCRFailure {
            if case .notAvailable(let reason) = error {
                return LocalPerceptionSnapshot(fingerprint: try? ScreenFingerprintHasher.fingerprint(frame: frame, region: fingerprintRegion),
                                               uiState: .unknown, text: "", matches: [], regionChanges: [],
                                               skipped: false, evidence: "ocr not available: \(reason)")
            }
            return LocalPerceptionSnapshot(fingerprint: nil, uiState: .unknown, text: "",
                                           matches: [], regionChanges: [], skipped: false,
                                           evidence: "ocr failed: \(String(describing: error))")
        } catch {
            return LocalPerceptionSnapshot(fingerprint: nil, uiState: .unknown, text: "",
                                           matches: [], regionChanges: [], skipped: false,
                                           evidence: "perception failed: \(String(describing: error))")
        }
    }
}
