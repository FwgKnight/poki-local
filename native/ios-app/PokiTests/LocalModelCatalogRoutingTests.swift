import XCTest
@testable import Poki

final class LocalModelCatalogRoutingTests: XCTestCase {
    private func entry(id: String, format: String = "mlx", size: Int64 = 100, context: Int = 4_096,
                       roles: [String] = ["chat"], compatibility: ModelCompatibilityLabel = .likely,
                       measured: Bool = false, evidence: ModelEvidenceLevel? = nil,
                       capabilities: ModelCapabilityFlags? = nil,
                       memory: ModelMemoryEstimate? = nil) -> LocalModelCatalogEntry {
        LocalModelCatalogEntry(
            schemaVersion: 1, id: id, family: "Test", revision: "rev-1", format: format,
            quantization: "4bit", parameters: "1B", license: "Apache-2.0", source: "fixture",
            sizeBytes: size, contextLimit: context, roles: roles, compatibility: compatibility,
            measured: measured,
            files: [LocalModelCatalogFile(name: "model.safetensors", sizeBytes: size, sha256: nil)],
            capabilities: capabilities, memoryEstimate: memory, evidence: evidence)
    }

    func testFiltersByCapabilityFormatSizeAndContext() {
        let catalog = LocalModelCatalogRecord(schemaVersion: 1, version: "test", generatedAt: "2027-01-02", entries: [
            entry(id: "tool", capabilities: ModelCapabilityFlags(chat: true, toolCalling: true)),
            entry(id: "chat-only", capabilities: ModelCapabilityFlags(chat: true)),
            entry(id: "big", format: "gguf", size: 500),
        ])
        var filter = LocalModelCatalogFilter()
        filter.capability = .toolCalling
        XCTAssertEqual(catalog.filtered(by: filter).map(\\.id), ["tool"])
        filter = LocalModelCatalogFilter()
        filter.format = "gguf"
        XCTAssertEqual(catalog.filtered(by: filter).map(\\.id), ["big"])
        filter = LocalModelCatalogFilter()
        filter.maxSizeBytes = 100
        XCTAssertEqual(Set(catalog.filtered(by: filter).map(\\.id)), ["tool", "chat-only"])
        filter = LocalModelCatalogFilter()
        filter.minContextLimit = 5_000
        XCTAssertTrue(catalog.filtered(by: filter).isEmpty)
    }

    func testUnknownCapabilityDoesNotPass() {
        let catalog = LocalModelCatalogRecord(schemaVersion: 1, version: "test", generatedAt: "2027-01-02",
                                   entries: [entry(id: "unknown")])
        var filter = LocalModelCatalogFilter()
        filter.capability = .vision
        XCTAssertTrue(catalog.filtered(by: filter).isEmpty)
    }

    func testTheoreticalAndVerifiedCompatibilityStayApart() {
        let theoretical = entry(id: "theory", compatibility: .likely, measured: false)
        let verified = entry(id: "verified", compatibility: .testedOnDevice, measured: true,
                             evidence: .verifiedOnDevice, capabilities: ModelCapabilityFlags(chat: true))
        let catalog = LocalModelCatalogRecord(schemaVersion: 1, version: "test", generatedAt: "2027-01-02",
                                   entries: [theoretical, verified])
        XCTAssertEqual(theoretical.resolvedEvidence, .theoretical)
        XCTAssertEqual(verified.resolvedEvidence, .verifiedOnDevice)
        var filter = LocalModelCatalogFilter()
        filter.evidence = .verifiedOnDevice
        XCTAssertEqual(catalog.filtered(by: filter).map(\\.id), ["verified"])
        // Routing puts real evidence first even when the theoretical model is smaller.
        XCTAssertEqual(catalog.routingOrder(for: "chat").map(\\.id), ["verified", "theory"])
    }

    func testVerifiedDeviceNeedsMeasuredEvidence() {
        let broken = entry(id: "bad", measured: false, evidence: .verifiedOnDevice)
        XCTAssertTrue(broken.validate().contains("verified_on_device requires measured evidence"))
        let ok = entry(id: "ok", compatibility: .testedOnDevice, measured: true, evidence: .verifiedOnDevice)
        XCTAssertTrue(ok.validate().isEmpty)
    }

    func testMemoryEstimateUsesKnownKVCostOnly() {
        let unknown = ModelMemoryEstimate(weightsBytes: 100)
        XCTAssertNil(unknown.estimatedResidentBytes(contextTokens: 2_048),
                     "No guessed KV number when the field is absent")
        let known = ModelMemoryEstimate(weightsBytes: 100, kvCacheBytesPerToken: 2,
                                        runtimeOverheadBytes: 10, safetyMarginBytes: 5)
        XCTAssertEqual(known.estimatedResidentBytes(contextTokens: 10), 135)
        XCTAssertNil(known.estimatedResidentBytes(contextTokens: 0))
        let catalog = LocalModelCatalogRecord(schemaVersion: 1, version: "test", generatedAt: "2027-01-02", entries: [
            entry(id: "fits", size: 100, memory: ModelMemoryEstimate(weightsBytes: 100, kvCacheBytesPerToken: 1)),
            entry(id: "unknown", size: 100),
        ])
        var filter = LocalModelCatalogFilter()
        filter.maxEstimatedResidentBytes = 1_000
        filter.contextTokens = 100
        XCTAssertEqual(catalog.filtered(by: filter).map(\\.id), ["fits"])
    }

    func testBuiltInCatalogStaysTheoreticalUntilMeasured() {
        let catalog = LocalModelCatalogRecord.current
        XCTAssertEqual(catalog.validate(), [])
        for item in catalog.entries {
            XCTAssertEqual(item.resolvedEvidence, .theoretical)
            XCTAssertFalse(item.measured)
        }
        XCTAssertFalse(LocalModelManager(catalog: catalog, root: "/models", fs: LocalFileSystem(),
                                         source: NeverModelSource()).hasVerifiedCompatibility(for: "qwen3-1.7b"))
    }
}

/// Test-only source that fails if anything tries to download during a catalog check.
private final class NeverModelSource: ModelDownloadSource {
    func fetch(entry: LocalModelCatalogEntry, file: LocalModelCatalogFile, offset: Int64) throws -> ModelDownloadChunk {
        ModelDownloadChunk(bytes: Data(), totalSize: nil, supportsRange: false, complete: false)
    }
}
