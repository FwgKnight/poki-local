//! Operating modes for Windows parity (turn 20, section 4), matching the iOS mapping.

use crate::json::Json;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OperatingMode {
    Automatic,
    LocalOnly,
    Hybrid,
    CloudPreferred,
    MaximumSpeed,
    MaximumAccuracy,
    BatterySaver,
    Learning,
    Benchmark,
    Experimental,
    CleanSlate,
    Custom,
}

impl OperatingMode {
    pub const ALL: [OperatingMode; 12] = [
        OperatingMode::Automatic, OperatingMode::LocalOnly, OperatingMode::Hybrid,
        OperatingMode::CloudPreferred, OperatingMode::MaximumSpeed, OperatingMode::MaximumAccuracy,
        OperatingMode::BatterySaver, OperatingMode::Learning, OperatingMode::Benchmark,
        OperatingMode::Experimental, OperatingMode::CleanSlate, OperatingMode::Custom,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            OperatingMode::Automatic => "automatic",
            OperatingMode::LocalOnly => "local_only",
            OperatingMode::Hybrid => "hybrid",
            OperatingMode::CloudPreferred => "cloud_preferred",
            OperatingMode::MaximumSpeed => "maximum_speed",
            OperatingMode::MaximumAccuracy => "maximum_accuracy",
            OperatingMode::BatterySaver => "battery_saver",
            OperatingMode::Learning => "learning",
            OperatingMode::Benchmark => "benchmark",
            OperatingMode::Experimental => "experimental",
            OperatingMode::CleanSlate => "clean_slate",
            OperatingMode::Custom => "custom",
        }
    }

    pub fn display_name(self) -> &'static str {
        match self {
            OperatingMode::Automatic => "Automatic",
            OperatingMode::LocalOnly => "Local Only",
            OperatingMode::Hybrid => "Hybrid",
            OperatingMode::CloudPreferred => "Cloud Preferred",
            OperatingMode::MaximumSpeed => "Maximum Speed",
            OperatingMode::MaximumAccuracy => "Maximum Accuracy",
            OperatingMode::BatterySaver => "Battery Saver",
            OperatingMode::Learning => "Learning",
            OperatingMode::Benchmark => "Benchmark",
            OperatingMode::Experimental => "Experimental",
            OperatingMode::CleanSlate => "Clean Slate",
            OperatingMode::Custom => "Custom",
        }
    }

    /// Accepts snake_case and hyphenated forms such as `local-only`.
    pub fn parse(value: &str) -> Option<OperatingMode> {
        let normalized = value.trim().to_lowercase().replace('-', "_").replace(' ', "_");
        OperatingMode::ALL.iter().copied().find(|mode| mode.as_str() == normalized)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ModelChoicePreference {
    Balanced,
    LocalFirst,
    CloudFirst,
    Fastest,
    MostAccurate,
    SmallestLocal,
}

impl ModelChoicePreference {
    pub fn as_str(self) -> &'static str {
        match self {
            ModelChoicePreference::Balanced => "balanced",
            ModelChoicePreference::LocalFirst => "local_first",
            ModelChoicePreference::CloudFirst => "cloud_first",
            ModelChoicePreference::Fastest => "fastest",
            ModelChoicePreference::MostAccurate => "most_accurate",
            ModelChoicePreference::SmallestLocal => "smallest_local",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VerificationLevel {
    None,
    Low,
    Standard,
    Strict,
}

impl VerificationLevel {
    pub fn as_str(self) -> &'static str {
        match self {
            VerificationLevel::None => "none",
            VerificationLevel::Low => "low",
            VerificationLevel::Standard => "standard",
            VerificationLevel::Strict => "strict",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OperatingModePolicy {
    pub mode: OperatingMode,
    pub cloud_allowed: bool,
    pub model_preference: ModelChoicePreference,
    pub context_ceiling: u32,
    pub learning_enabled: bool,
    pub benchmark_enabled: bool,
    pub deterministic_first: bool,
    pub verification: VerificationLevel,
}

impl OperatingModePolicy {
    pub fn for_mode(mode: OperatingMode) -> Self {
        let (cloud_allowed, model_preference, context_ceiling, learning_enabled, benchmark_enabled, deterministic_first, verification) = match mode {
            OperatingMode::Automatic => (true, ModelChoicePreference::Balanced, 4096, false, false, false, VerificationLevel::Standard),
            OperatingMode::LocalOnly => (false, ModelChoicePreference::LocalFirst, 4096, false, false, true, VerificationLevel::Standard),
            OperatingMode::Hybrid => (true, ModelChoicePreference::LocalFirst, 4096, false, false, false, VerificationLevel::Standard),
            OperatingMode::CloudPreferred => (true, ModelChoicePreference::CloudFirst, 4096, false, false, false, VerificationLevel::Standard),
            OperatingMode::MaximumSpeed => (true, ModelChoicePreference::Fastest, 2048, false, false, false, VerificationLevel::Low),
            OperatingMode::MaximumAccuracy => (true, ModelChoicePreference::MostAccurate, 8192, false, false, true, VerificationLevel::Strict),
            OperatingMode::BatterySaver => (false, ModelChoicePreference::SmallestLocal, 2048, false, false, true, VerificationLevel::Standard),
            OperatingMode::Learning => (true, ModelChoicePreference::Balanced, 4096, true, false, false, VerificationLevel::Standard),
            OperatingMode::Benchmark => (true, ModelChoicePreference::Balanced, 4096, false, true, true, VerificationLevel::Strict),
            OperatingMode::Experimental => (false, ModelChoicePreference::LocalFirst, 4096, true, true, false, VerificationLevel::Standard),
            OperatingMode::CleanSlate => (false, ModelChoicePreference::LocalFirst, 2048, false, false, true, VerificationLevel::Standard),
            OperatingMode::Custom => (false, ModelChoicePreference::LocalFirst, 4096, false, false, true, VerificationLevel::Standard),
        };
        Self {
            mode, cloud_allowed, model_preference, context_ceiling, learning_enabled,
            benchmark_enabled, deterministic_first, verification,
        }
    }

    /// One cloud gate for every cloud path. Refusal is a plain message and sends nothing.
    pub fn cloud_decision(&self, provider: &str) -> Result<(), String> {
        if self.cloud_allowed { return Ok(()); }
        let name = if provider.trim().is_empty() { "cloud" } else { provider.trim() };
        Err(format!(
            "{} does not allow cloud models. Cloud path {} was refused. Nothing was sent.",
            self.mode.display_name(), name
        ))
    }

    pub fn lines(&self) -> Vec<String> {
        vec![
            format!("mode: {}", self.mode.display_name()),
            format!("cloud_allowed: {}", self.cloud_allowed),
            format!("model_preference: {}", self.model_preference.as_str()),
            format!("context_ceiling: {}", self.context_ceiling),
            format!("learning: {}", if self.learning_enabled { "on" } else { "off" }),
            format!("benchmark: {}", if self.benchmark_enabled { "on" } else { "off" }),
            format!("deterministic_first: {}", self.deterministic_first),
            format!("verification: {}", self.verification.as_str()),
        ]
    }
}

/// Stores one mode value. Missing or invalid file means Automatic.
pub struct ModeStore {
    path: PathBuf,
    mode: OperatingMode,
}

impl ModeStore {
    pub fn open(path: impl Into<PathBuf>) -> Result<Self, String> {
        let path = path.into();
        let mut store = Self { path, mode: OperatingMode::Automatic };
        if store.path.exists() {
            let text = fs::read_to_string(&store.path).map_err(|e| format!("cannot read mode file: {e}"))?;
            if !text.trim().is_empty() {
                let root = Json::parse(&text).map_err(|e| format!("cannot parse mode file: {e}"))?;
                let version = root.get("schemaVersion").and_then(Json::as_u64).unwrap_or(1);
                if version > 1 { return Err(format!("unsupported mode schema version {version}")); }
                if let Some(raw) = root.get("mode").and_then(Json::as_str) {
                    store.mode = OperatingMode::parse(raw).ok_or_else(|| format!("unknown stored mode {raw}"))?;
                }
            }
        }
        Ok(store)
    }

    pub fn path(&self) -> &Path { &self.path }
    pub fn mode(&self) -> OperatingMode { self.mode }
    pub fn policy(&self) -> OperatingModePolicy { OperatingModePolicy::for_mode(self.mode) }

    pub fn set_mode(&mut self, mode: OperatingMode) -> Result<(), String> {
        self.mode = mode;
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|e| format!("cannot create mode folder: {e}"))?;
        }
        let value = Json::object(vec![
            ("schemaVersion", Json::Number(1.0)),
            ("mode", Json::string(mode.as_str())),
        ]);
        let temp = self.path.with_extension("tmp");
        fs::write(&temp, value.stringify()).map_err(|e| format!("cannot write mode file: {e}"))?;
        fs::rename(&temp, &self.path).map_err(|e| format!("cannot replace mode file: {e}"))?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_file(label: &str) -> PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        std::env::temp_dir().join(format!("poki-mode-{}-{}-{}", std::process::id(), label, n)).join("mode.json")
    }

    #[test]
    fn all_twelve_modes_match_ios_mapping() {
        assert_eq!(OperatingMode::ALL.len(), 12);
        let expected = [
            (OperatingMode::Automatic, true, "balanced", 4096, false, false, false, "standard"),
            (OperatingMode::LocalOnly, false, "local_first", 4096, false, false, true, "standard"),
            (OperatingMode::Hybrid, true, "local_first", 4096, false, false, false, "standard"),
            (OperatingMode::CloudPreferred, true, "cloud_first", 4096, false, false, false, "standard"),
            (OperatingMode::MaximumSpeed, true, "fastest", 2048, false, false, false, "low"),
            (OperatingMode::MaximumAccuracy, true, "most_accurate", 8192, false, false, true, "strict"),
            (OperatingMode::BatterySaver, false, "smallest_local", 2048, false, false, true, "standard"),
            (OperatingMode::Learning, true, "balanced", 4096, true, false, false, "standard"),
            (OperatingMode::Benchmark, true, "balanced", 4096, false, true, true, "strict"),
            (OperatingMode::Experimental, false, "local_first", 4096, true, true, false, "standard"),
            (OperatingMode::CleanSlate, false, "local_first", 2048, false, false, true, "standard"),
            (OperatingMode::Custom, false, "local_first", 4096, false, false, true, "standard"),
        ];
        for (mode, cloud, pref, ceiling, learning, benchmark, deterministic, verification) in expected {
            let policy = OperatingModePolicy::for_mode(mode);
            assert_eq!(policy.mode, mode);
            assert_eq!(policy.cloud_allowed, cloud, "{mode:?}");
            assert_eq!(policy.model_preference.as_str(), pref, "{mode:?}");
            assert_eq!(policy.context_ceiling, ceiling, "{mode:?}");
            assert_eq!(policy.learning_enabled, learning, "{mode:?}");
            assert_eq!(policy.benchmark_enabled, benchmark, "{mode:?}");
            assert_eq!(policy.deterministic_first, deterministic, "{mode:?}");
            assert_eq!(policy.verification.as_str(), verification, "{mode:?}");
        }
        assert_eq!(OperatingMode::parse("local-only"), Some(OperatingMode::LocalOnly));
        assert_eq!(OperatingMode::parse("clean_slate"), Some(OperatingMode::CleanSlate));
    }

    #[test]
    fn local_only_refuses_every_cloud_path_with_plain_message() {
        let policy = OperatingModePolicy::for_mode(OperatingMode::LocalOnly);
        for provider in ["openai", "chatgpt", "codex", "anthropic", "gemini", "custom", "remote"] {
            let error = policy.cloud_decision(provider).unwrap_err();
            assert!(error.contains("Local Only"), "{provider}: {error}");
            assert!(error.to_lowercase().contains("cloud"));
            assert!(error.contains("refused"));
            assert!(error.contains("Nothing was sent."));
        }
        for mode in [OperatingMode::BatterySaver, OperatingMode::Experimental, OperatingMode::CleanSlate] {
            assert!(OperatingModePolicy::for_mode(mode).cloud_decision("chatgpt").is_err());
        }
        assert!(OperatingModePolicy::for_mode(OperatingMode::Automatic).cloud_decision("openai").is_ok());
    }

    #[test]
    fn mode_store_defaults_to_automatic_and_round_trips() {
        let path = temp_file("store");
        let mut store = ModeStore::open(&path).unwrap();
        assert_eq!(store.mode(), OperatingMode::Automatic);
        store.set_mode(OperatingMode::LocalOnly).unwrap();
        let reopened = ModeStore::open(&path).unwrap();
        assert_eq!(reopened.policy(), OperatingModePolicy::for_mode(OperatingMode::LocalOnly));
        assert!(reopened.policy().cloud_decision("openai").is_err());
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }
}
