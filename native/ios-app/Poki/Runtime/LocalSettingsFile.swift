import Foundation

/// Settings file shared with Windows through `shared/contracts/settings.schema.json`.
/// Strict: unknown keys, wrong types, out-of-range values and other versions are rejected.
enum LocalSettingsFileError: Error, Equatable {
    case invalidJSON
    case unsupportedVersion(Int)
    case unknownKey(String)
    case missingKey(String)
    case invalidValue(String)
}

struct LocalSettingsFile: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let allowedKeys: Set<String> = [
        "schemaVersion", "localOnly", "contextProfile", "maxOutputTokens", "diagnosticsEnabled"
    ]
    static let profiles = ["minimal", "conservative", "balanced", "extended"]

    var schemaVersion: Int
    var localOnly: Bool
    var contextProfile: String
    var maxOutputTokens: Int
    var diagnosticsEnabled: Bool

    static let `default` = LocalSettingsFile(
        schemaVersion: currentSchemaVersion, localOnly: true, contextProfile: "minimal",
        maxOutputTokens: 128, diagnosticsEnabled: false)

    func validate() throws {
        if schemaVersion != Self.currentSchemaVersion {
            throw LocalSettingsFileError.unsupportedVersion(schemaVersion)
        }
        if !Self.profiles.contains(contextProfile) {
            throw LocalSettingsFileError.invalidValue("contextProfile")
        }
        if !(1...4096).contains(maxOutputTokens) {
            throw LocalSettingsFileError.invalidValue("maxOutputTokens")
        }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> LocalSettingsFile {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LocalSettingsFileError.invalidJSON
        }
        for key in object.keys where !allowedKeys.contains(key) {
            throw LocalSettingsFileError.unknownKey(key)
        }
        for key in allowedKeys where object[key] == nil {
            throw LocalSettingsFileError.missingKey(key)
        }
        guard let settings = try? JSONDecoder().decode(LocalSettingsFile.self, from: data) else {
            throw LocalSettingsFileError.invalidJSON
        }
        try settings.validate()
        return settings
    }
}
