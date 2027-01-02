import Foundation

/// Removes credential-shaped text from diagnostics before export. The app already avoids logging
/// secrets; this is a second, defensive layer for traces and any pasted lines.
enum LocalDiagnosticsRedactor {
    static let placeholder = "[redacted]"

    private static let rules: [(pattern: String, replacement: String)] = [
        ("-----BEGIN [A-Z ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z ]*PRIVATE KEY-----", "[redacted key material]"),
        ("(?i)\\b(bearer\\s+)[A-Za-z0-9._\\-+/=]{6,}", "$1" + placeholder),
        ("(?i)\\bsk-[A-Za-z0-9_\\-]{8,}", placeholder),
        ("(?i)\\b((?:api[_-]?key|access[_-]?token|refresh[_-]?token|token|authorization|auth|secret|password|passcode|signature|sig|x-api-key|cookie)\\s*[:=]\\s*)[^\\s,;\"']+", "$1" + placeholder),
        ("(?i)([?&](?:api[_-]?key|key|token|access[_-]?token|auth|secret|sig|signature)=)[^&\\s\"'<>]+", "$1" + placeholder),
        ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "[redacted email]")
    ]

    static func scrub(_ text: String) -> String {
        var result = text
        for rule in rules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, options: [], range: range,
                                                    withTemplate: rule.replacement)
        }
        return result
    }
}

/// Minimal ZIP writer: store method only (no compression), UTF-8 names, no timestamps.
/// Small and dependency-free so it can run on iOS without extra libraries.
enum LocalZipArchive {
    static func build(entries: [(name: String, data: Data)]) -> Data {
        var output = Data()
        var central = Data()
        var count: UInt16 = 0
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let nameLength = UInt16(nameData.count)
            let offset = UInt32(output.count)
            output.appendLE(UInt32(0x04034b50))
            output.appendLE(UInt16(20))
            output.appendLE(UInt16(0x0800))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(UInt16(0))
            output.appendLE(crc)
            output.appendLE(size)
            output.appendLE(size)
            output.appendLE(nameLength)
            output.appendLE(UInt16(0))
            output.append(nameData)
            output.append(entry.data)

            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(crc)
            central.appendLE(size)
            central.appendLE(size)
            central.appendLE(nameLength)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0))
            central.appendLE(UInt32(0))
            central.appendLE(offset)
            central.append(nameData)
            count &+= 1
        }
        let centralOffset = UInt32(output.count)
        output.append(central)
        output.appendLE(UInt32(0x06054b50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(count)
        output.appendLE(count)
        output.appendLE(UInt32(central.count))
        output.appendLE(centralOffset)
        output.appendLE(UInt16(0))
        return output
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }
    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}

/// Builds the metadata-only ZIP diagnostic bundle. Conversations, prompts, replies, screenshots,
/// screen text and credentials are not parameters; trace lines pass through the redactor.
enum LocalDiagnosticsZip {
    static let excludedByDefault = [
        "conversations", "prompts", "replies", "screenshots", "screen text",
        "tool arguments", "credentials"
    ]

    static func manifest(now: Date) -> Data {
        let payload: [String: Any] = [
            "formatVersion": LocalDiagnosticsBundle.formatVersion,
            "generated": ISO8601DateFormatter().string(from: now),
            "files": [
                "manifest.json", "diagnostics-report.txt", "inference-history.json",
                "inference-telemetry.csv", "validations.json", "trace.txt", "error-summary.txt"
            ],
            "excludedByDefault": excludedByDefault
        ]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .prettyPrinted])) ?? Data("{}".utf8)
    }

    static func errorSummary(_ history: LocalInferenceHistory) -> Data {
        var counts: [String: Int] = [:]
        for record in history.records where record.outcome != .succeeded && record.outcome != .running {
            let kind = LocalInferenceErrorKind.classify(failureCode: record.failureCode)
            counts[kind.rawValue, default: 0] += 1
        }
        let payload: [String: Any] = ["counts": counts]
        return (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .prettyPrinted])) ?? Data("{}".utf8)
    }

    static func bundle(device: String, appBuild: String,
                       model: String, revision: String, fileAudit: LocalModelFileAudit,
                       history: LocalInferenceHistory,
                       validations: [LocalModelValidationRecord],
                       trace: [String], now: Date = Date()) -> Data {
        let scrubbedTrace = trace.map { LocalDiagnosticsRedactor.scrub($0) }
        let report = LocalDiagnosticsBundle.text(device: device, appBuild: appBuild,
                                                 model: model, revision: revision,
                                                 fileAudit: fileAudit, history: history,
                                                 validations: validations,
                                                 trace: scrubbedTrace, now: now)
        var entries: [(name: String, data: Data)] = []
        entries.append(("manifest.json", manifest(now: now)))
        entries.append(("diagnostics-report.txt", Data(report.utf8)))
        entries.append(("inference-history.json", (try? history.export()) ?? Data("{}".utf8)))
        entries.append(("inference-telemetry.csv", Data(history.csv().utf8)))
        entries.append(("validations.json", (try? JSONEncoder().encode(validations)) ?? Data("[]".utf8)))
        entries.append(("trace.txt", Data((scrubbedTrace.isEmpty ? "No trace events." : scrubbedTrace.joined(separator: "\n")).utf8)))
        entries.append(("error-summary.txt", Data((String(data: errorSummary(history), encoding: .utf8) ?? "{}").utf8)))
        return LocalZipArchive.build(entries: entries)
    }
}
