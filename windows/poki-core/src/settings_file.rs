//! JSON settings file shared with iOS through `shared/contracts/settings.schema.json`.
//! Hand-written JSON encode/decode so the core needs no external crate. The parser is strict:
//! it rejects unknown keys, duplicate keys, wrong types, out-of-range values and other versions.

use crate::ContextProfile;

pub const SETTINGS_SCHEMA_VERSION: u32 = 1;
pub const SETTINGS_SCHEMA_TEXT: &str = include_str!("../../../shared/contracts/settings.schema.json");
/// Older line-based `key=value` settings store version. It is not the shared JSON format.
pub const LEGACY_SETTINGS_STORE_VERSION: u32 = 1;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SettingsFile {
    pub schema_version: u32,
    pub local_only: bool,
    pub context_profile: ContextProfile,
    pub max_output_tokens: i64,
    pub diagnostics_enabled: bool,
}

impl Default for SettingsFile {
    fn default() -> Self {
        Self {
            schema_version: SETTINGS_SCHEMA_VERSION,
            local_only: true,
            context_profile: ContextProfile::Minimal,
            max_output_tokens: 128,
            diagnostics_enabled: false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SettingsFileError {
    InvalidJson(&'static str),
    UnsupportedVersion(i64),
    UnknownKey(String),
    MissingKey(&'static str),
    DuplicateKey(String),
    WrongType(&'static str),
}

impl std::fmt::Display for SettingsFileError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SettingsFileError::InvalidJson(why) => write!(f, "invalid settings JSON: {why}"),
            SettingsFileError::UnsupportedVersion(v) => write!(f, "unsupported settings schemaVersion {v}"),
            SettingsFileError::UnknownKey(key) => write!(f, "unknown setting key: {key}"),
            SettingsFileError::MissingKey(key) => write!(f, "missing setting key: {key}"),
            SettingsFileError::DuplicateKey(key) => write!(f, "duplicate setting key: {key}"),
            SettingsFileError::WrongType(why) => write!(f, "wrong setting type: {why}"),
        }
    }
}

impl std::error::Error for SettingsFileError {}

impl SettingsFile {
    pub fn validate(&self) -> Result<(), SettingsFileError> {
        if self.schema_version != SETTINGS_SCHEMA_VERSION {
            return Err(SettingsFileError::UnsupportedVersion(self.schema_version as i64));
        }
        if !(1..=4096).contains(&self.max_output_tokens) {
            return Err(SettingsFileError::WrongType("maxOutputTokens must be 1..=4096"));
        }
        Ok(())
    }

    /// Canonical compact JSON with a fixed key order (matches the schema property names).
    pub fn to_json(&self) -> String {
        format!(
            "{{\"schemaVersion\":{},\"localOnly\":{},\"contextProfile\":\"{}\",\"maxOutputTokens\":{},\"diagnosticsEnabled\":{}}}",
            self.schema_version,
            self.local_only,
            self.context_profile.as_str(),
            self.max_output_tokens,
            self.diagnostics_enabled
        )
    }

    pub fn parse(text: &str) -> Result<Self, SettingsFileError> {
        let trimmed = text.trim();
        let inner = trimmed
            .strip_prefix('{')
            .and_then(|rest| rest.strip_suffix('}'))
            .ok_or(SettingsFileError::InvalidJson("not a JSON object"))?
            .trim();
        let mut schema_version: Option<i64> = None;
        let mut local_only: Option<bool> = None;
        let mut context_profile: Option<String> = None;
        let mut max_output_tokens: Option<i64> = None;
        let mut diagnostics_enabled: Option<bool> = None;
        let mut seen: Vec<String> = Vec::new();

        if !inner.is_empty() {
            for pair in split_fields(inner)? {
                let (key, raw) = pair.split_once(':').ok_or(SettingsFileError::InvalidJson("field needs key:value"))?;
                let key = unquote(key.trim())?;
                if seen.contains(&key) {
                    return Err(SettingsFileError::DuplicateKey(key));
                }
                seen.push(key.clone());
                let raw = raw.trim();
                match key.as_str() {
                    "schemaVersion" => {
                        schema_version = Some(parse_integer(raw, "schemaVersion")?);
                    }
                    "localOnly" => local_only = Some(parse_bool(raw, "localOnly")?),
                    "contextProfile" => {
                        let value = unquote(raw)?;
                        let profile = match value.as_str() {
                            "minimal" => ContextProfile::Minimal,
                            "conservative" => ContextProfile::Conservative,
                            "balanced" => ContextProfile::Balanced,
                            "extended" => ContextProfile::Extended,
                            _ => return Err(SettingsFileError::WrongType("contextProfile value")),
                        };
                        context_profile = Some(profile.as_str().to_string());
                    }
                    "maxOutputTokens" => max_output_tokens = Some(parse_integer(raw, "maxOutputTokens")?),
                    "diagnosticsEnabled" => diagnostics_enabled = Some(parse_bool(raw, "diagnosticsEnabled")?),
                    other => return Err(SettingsFileError::UnknownKey(other.to_string())),
                }
            }
        }

        let schema_version = schema_version.ok_or(SettingsFileError::MissingKey("schemaVersion"))?;
        if schema_version != SETTINGS_SCHEMA_VERSION as i64 {
            return Err(SettingsFileError::UnsupportedVersion(schema_version));
        }
        let local_only = local_only.ok_or(SettingsFileError::MissingKey("localOnly"))?;
        let context_profile = context_profile.ok_or(SettingsFileError::MissingKey("contextProfile"))?;
        let max_output_tokens = max_output_tokens.ok_or(SettingsFileError::MissingKey("maxOutputTokens"))?;
        let diagnostics_enabled = diagnostics_enabled.ok_or(SettingsFileError::MissingKey("diagnosticsEnabled"))?;
        let profile = match context_profile.as_str() {
            "minimal" => ContextProfile::Minimal,
            "conservative" => ContextProfile::Conservative,
            "balanced" => ContextProfile::Balanced,
            _ => ContextProfile::Extended,
        };
        let settings = Self {
            schema_version: schema_version as u32,
            local_only,
            context_profile: profile,
            max_output_tokens,
            diagnostics_enabled,
        };
        settings.validate()?;
        Ok(settings)
    }
}

fn split_fields(inner: &str) -> Result<Vec<String>, SettingsFileError> {
    let mut fields = Vec::new();
    let mut current = String::new();
    let mut in_string = false;
    let mut escaped = false;
    for ch in inner.chars() {
        if in_string {
            current.push(ch);
            if escaped {
                escaped = false;
            } else if ch == '\\' {
                escaped = true;
            } else if ch == '"' {
                in_string = false;
            }
            continue;
        }
        match ch {
            '"' => {
                in_string = true;
                current.push(ch);
            }
            ',' => {
                if current.trim().is_empty() {
                    return Err(SettingsFileError::InvalidJson("empty field"));
                }
                fields.push(current.trim().to_string());
                current.clear();
            }
            '{' | '}' | '[' | ']' => return Err(SettingsFileError::InvalidJson("nested value")),
            _ => current.push(ch),
        }
    }
    if in_string {
        return Err(SettingsFileError::InvalidJson("unterminated string"));
    }
    if !current.trim().is_empty() {
        fields.push(current.trim().to_string());
    }
    Ok(fields)
}

fn unquote(raw: &str) -> Result<String, SettingsFileError> {
    if raw.len() < 2 || !raw.starts_with('"') || !raw.ends_with('"') {
        return Err(SettingsFileError::WrongType("expected a JSON string"));
    }
    let body = &raw[1..raw.len() - 1];
    if body.contains('\\') || body.contains('"') {
        return Err(SettingsFileError::InvalidJson("escapes are not supported in settings strings"));
    }
    Ok(body.to_string())
}

fn parse_bool(raw: &str, key: &'static str) -> Result<bool, SettingsFileError> {
    match raw {
        "true" => Ok(true),
        "false" => Ok(false),
        _ => Err(SettingsFileError::WrongType(key)),
    }
}

fn parse_integer(raw: &str, key: &'static str) -> Result<i64, SettingsFileError> {
    if raw.is_empty() || raw.contains('.') {
        return Err(SettingsFileError::WrongType(key));
    }
    raw.parse::<i64>().map_err(|_| SettingsFileError::WrongType(key))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_file_roundtrips_canonical_json() {
        let settings = SettingsFile {
            schema_version: 1,
            local_only: true,
            context_profile: ContextProfile::Conservative,
            max_output_tokens: 256,
            diagnostics_enabled: true,
        };
        let json = settings.to_json();
        assert_eq!(
            json,
            "{\"schemaVersion\":1,\"localOnly\":true,\"contextProfile\":\"conservative\",\"maxOutputTokens\":256,\"diagnosticsEnabled\":true}"
        );
        assert_eq!(SettingsFile::parse(&json).unwrap(), settings);
        assert_eq!(SettingsFile::parse(&SettingsFile::default().to_json()).unwrap(), SettingsFile::default());

        // Pretty-printed JSON with whitespace and another key order is accepted.
        let spaced = "{\n  \"diagnosticsEnabled\": false,\n  \"schemaVersion\": 1,\n  \"maxOutputTokens\": 512,\n  \"localOnly\": true,\n  \"contextProfile\": \"balanced\"\n}";
        let parsed = SettingsFile::parse(spaced).unwrap();
        assert_eq!(parsed.context_profile, ContextProfile::Balanced);
        assert_eq!(parsed.max_output_tokens, 512);
        assert!(!parsed.diagnostics_enabled);
    }

    #[test]
    fn settings_file_rejects_invalid_input() {
        assert_eq!(
            SettingsFile::parse("{\"schemaVersion\":2,\"localOnly\":true,\"contextProfile\":\"minimal\",\"maxOutputTokens\":128,\"diagnosticsEnabled\":false}"),
            Err(SettingsFileError::UnsupportedVersion(2))
        );
        assert!(matches!(
            SettingsFile::parse("{\"schemaVersion\":1,\"localOnly\":true,\"contextProfile\":\"minimal\",\"maxOutputTokens\":128,\"diagnosticsEnabled\":false,\"cloudFallback\":true}"),
            Err(SettingsFileError::UnknownKey(_))
        ));
        assert_eq!(
            SettingsFile::parse("{\"schemaVersion\":1,\"localOnly\":\"yes\",\"contextProfile\":\"minimal\",\"maxOutputTokens\":128,\"diagnosticsEnabled\":false}"),
            Err(SettingsFileError::WrongType("localOnly"))
        );
        assert_eq!(
            SettingsFile::parse("{\"schemaVersion\":1,\"localOnly\":true,\"contextProfile\":\"huge\",\"maxOutputTokens\":128,\"diagnosticsEnabled\":false}"),
            Err(SettingsFileError::WrongType("contextProfile value"))
        );
        assert!(matches!(
            SettingsFile::parse("{\"schemaVersion\":1,\"localOnly\":true,\"contextProfile\":\"minimal\",\"maxOutputTokens\":0,\"diagnosticsEnabled\":false}"),
            Err(SettingsFileError::WrongType(_))
        ));
        assert!(matches!(
            SettingsFile::parse("{\"schemaVersion\":1,\"localOnly\":true}"),
            Err(SettingsFileError::MissingKey("contextProfile"))
        ));
        assert!(matches!(
            SettingsFile::parse("{\"schemaVersion\":1,\"schemaVersion\":1}"),
            Err(SettingsFileError::DuplicateKey(_))
        ));
        assert!(matches!(SettingsFile::parse("not json"), Err(SettingsFileError::InvalidJson(_))));
        assert!(matches!(SettingsFile::parse("{}"), Err(SettingsFileError::MissingKey("schemaVersion"))));
        let mut bad = SettingsFile::default();
        bad.max_output_tokens = 5000;
        assert!(matches!(bad.validate(), Err(SettingsFileError::WrongType(_))));
        bad.schema_version = 9;
        assert_eq!(bad.validate(), Err(SettingsFileError::UnsupportedVersion(9)));
    }

    #[test]
    fn schema_contract_matches_fields() {
        for field in ["schemaVersion", "localOnly", "contextProfile", "maxOutputTokens", "diagnosticsEnabled", "additionalProperties"] {
            assert!(SETTINGS_SCHEMA_TEXT.contains(field), "schema must declare {field}");
        }
        for profile in ["minimal", "conservative", "balanced", "extended"] {
            assert!(SETTINGS_SCHEMA_TEXT.contains(profile));
        }
        for key in ["schemaVersion", "localOnly", "contextProfile", "maxOutputTokens", "diagnosticsEnabled"] {
            assert!(SettingsFile::default().to_json().contains(&format!("\"{key}\"")));
        }
        assert_eq!(SETTINGS_SCHEMA_VERSION, 1);
    }
}
