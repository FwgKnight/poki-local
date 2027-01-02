//! Project Poki shared core for the Windows edition.
//!
//! Status: implemented in source and unit-tested on Linux. Not yet compiled or tested on
//! Windows. No network, no UI, no platform calls.

pub mod catalog;
pub mod cloud_diagnostics;
pub mod diagnostics;
pub mod inference;
pub mod json;
pub mod knowledge;
pub mod knowledge_archive;
pub mod modes;
pub mod settings;
pub mod settings_file;
pub mod hardware;
pub mod math_engine;
pub mod paths;
pub mod supervision;
pub mod store;
pub mod traits;
pub mod windows_automation;

/// Conservative headroom that must stay free while a model is resident.
pub const MINIMUM_HEADROOM_BYTES: u64 = 384 * 1_048_576;
/// Extra headroom required before a cold weight load.
pub const LOAD_RESERVE_BYTES: u64 = 768 * 1_048_576;

/// Configurable context profiles. Testing configurations, not guaranteed safe limits.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum ContextProfile {
    Minimal,
    Conservative,
    Balanced,
    Extended,
}

impl ContextProfile {
    pub const ALL: [ContextProfile; 4] = [
        ContextProfile::Minimal,
        ContextProfile::Conservative,
        ContextProfile::Balanced,
        ContextProfile::Extended,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            ContextProfile::Minimal => "minimal",
            ContextProfile::Conservative => "conservative",
            ContextProfile::Balanced => "balanced",
            ContextProfile::Extended => "extended",
        }
    }

    pub fn input_token_limit(self) -> usize {
        match self {
            ContextProfile::Minimal => 512,
            ContextProfile::Conservative => 1_024,
            ContextProfile::Balanced => 2_048,
            ContextProfile::Extended => 4_096,
        }
    }

    pub fn reserved_output_tokens(self) -> usize {
        match self {
            ContextProfile::Minimal => 128,
            ContextProfile::Conservative => 256,
            ContextProfile::Balanced => 384,
            ContextProfile::Extended => 512,
        }
    }

    /// Extra conservative headroom assumed necessary while the model is resident.
    pub fn working_reserve_bytes(self) -> u64 {
        match self {
            ContextProfile::Minimal => 0,
            ContextProfile::Conservative => 128 * 1_048_576,
            ContextProfile::Balanced => 384 * 1_048_576,
            ContextProfile::Extended => 896 * 1_048_576,
        }
    }
}

/// True when the headroom is enough for a load (or for an already loaded model).
pub fn can_load(headroom_bytes: u64, weight_bytes: u64, already_loaded: bool) -> bool {
    if already_loaded {
        headroom_bytes >= MINIMUM_HEADROOM_BYTES
    } else {
        headroom_bytes >= weight_bytes.saturating_add(LOAD_RESERVE_BYTES)
    }
}

/// Largest profile whose conservative working reserve fits. None means refuse to load.
pub fn recommended_profile(headroom_bytes: u64, weight_bytes: u64, already_loaded: bool) -> Option<ContextProfile> {
    if !can_load(headroom_bytes, weight_bytes, already_loaded) {
        return None;
    }
    let available = if already_loaded {
        headroom_bytes
    } else {
        headroom_bytes.saturating_sub(weight_bytes)
    };
    ContextProfile::ALL
        .iter()
        .rev()
        .copied()
        .find(|profile| available >= MINIMUM_HEADROOM_BYTES.saturating_add(profile.working_reserve_bytes()))
}

/// Remembers a configuration that caused memory pressure. The same or a larger profile is not
/// repeated automatically after pressure.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PressureGuard {
    cooldown_seconds: u64,
    last_pressure_at: Option<u64>,
    last_pressure_profile: Option<ContextProfile>,
}

impl PressureGuard {
    pub const DEFAULT_COOLDOWN_SECONDS: u64 = 15;

    pub fn new() -> Self {
        Self {
            cooldown_seconds: Self::DEFAULT_COOLDOWN_SECONDS,
            last_pressure_at: None,
            last_pressure_profile: None,
        }
    }

    pub fn record_pressure(&mut self, profile: ContextProfile, now_seconds: u64) {
        self.last_pressure_at = Some(now_seconds);
        self.last_pressure_profile = Some(match self.last_pressure_profile {
            Some(previous) if previous <= profile => previous,
            _ => profile,
        });
    }

    pub fn reset(&mut self) {
        self.last_pressure_at = None;
        self.last_pressure_profile = None;
    }

    /// A reason to refuse this profile, or None when it may run.
    pub fn refusal(&self, profile: ContextProfile, now_seconds: u64) -> Option<&'static str> {
        if let Some(at) = self.last_pressure_at {
            if now_seconds.saturating_sub(at) < self.cooldown_seconds {
                return Some("Memory pressure is still recent. Wait a few seconds and retry locally.");
            }
        }
        if let Some(blocked) = self.last_pressure_profile {
            if profile.input_token_limit() >= blocked.input_token_limit() {
                return Some("This context profile caused memory pressure before. Use a smaller profile or start a fresh session.");
            }
        }
        None
    }
}

impl Default for PressureGuard {
    fn default() -> Self {
        Self::new()
    }
}

/// Lightweight deterministic request routing for plain conversation.
/// Returns Some(text-to-answer) for clearly conversational input, None for agent tasks.
pub fn plain_request(input: &str) -> Option<String> {
    let value = input.trim();
    if value.is_empty() {
        return None;
    }
    let lower = value.to_lowercase();
    if lower.starts_with("/act ") {
        return None;
    }
    if let Some(rest) = value.strip_prefix("/chat ") {
        return Some(rest.to_string());
    }
    let is_arithmetic = value.chars().all(|c| c.is_ascii_digit()
        || c.is_whitespace()
        || "+*/xX×÷−().=^%?-".contains(c))
        && value.chars().any(|c| c.is_ascii_digit());
    if is_arithmetic {
        return Some(value.to_string());
    }
    let action_words = [
        "open", "launch", "tap", "swipe", "press", "click", "scroll", "send", "call", "search",
        "find", "show", "read", "check", "play", "start", "stop", "install", "delete", "buy",
        "order", "navigate", "visit", "run", "turn", "set", "app", "screen", "phone", "website",
        "settings",
    ];
    let words: Vec<String> = lower
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(|w| w.to_string())
        .collect();
    if words.iter().any(|w| action_words.contains(&w.as_str())) {
        return None;
    }
    if ["hi", "hello", "hey", "thanks", "thank you"].contains(&lower.as_str()) {
        return Some(value.to_string());
    }
    let starters = [
        "what ", "why ", "how ", "who ", "when ", "where ", "explain ", "define ",
        "calculate ", "solve ", "write ", "summarize ", "translate ", "tell me ",
        "can you explain ",
    ];
    if starters.iter().any(|s| lower.starts_with(s)) {
        return Some(value.to_string());
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    const MIB: u64 = 1_048_576;

    #[test]
    fn profiles_are_ordered_and_reserve_output() {
        let limits: Vec<usize> = ContextProfile::ALL.iter().map(|p| p.input_token_limit()).collect();
        assert_eq!(limits, vec![512, 1_024, 2_048, 4_096]);
        for profile in ContextProfile::ALL {
            assert!(profile.reserved_output_tokens() < profile.input_token_limit());
        }
    }

    #[test]
    fn recommended_profile_refuses_unsafe_memory_and_downgrades() {
        let weights = 1_700 * MIB;
        assert_eq!(recommended_profile(700 * MIB, weights, false), None);
        // A cold load needs weights + 768 MiB, so the smallest cold choice is Balanced.
        assert_eq!(recommended_profile(weights + LOAD_RESERVE_BYTES, weights, false), Some(ContextProfile::Balanced));
        // Already loaded: smaller profiles are reachable when headroom is tight.
        assert_eq!(recommended_profile(400 * MIB, weights, true), Some(ContextProfile::Minimal));
        assert_eq!(recommended_profile(520 * MIB, weights, true), Some(ContextProfile::Conservative));
        assert_eq!(recommended_profile(900 * MIB, weights, true), Some(ContextProfile::Balanced));
        assert_eq!(recommended_profile(5_000 * MIB, weights, true), Some(ContextProfile::Extended));
    }

    #[test]
    fn pressure_guard_blocks_cooldown_and_same_or_larger_profile() {
        let mut guard = PressureGuard::new();
        assert_eq!(guard.refusal(ContextProfile::Balanced, 1_000), None);
        guard.record_pressure(ContextProfile::Balanced, 1_000);
        assert!(guard.refusal(ContextProfile::Minimal, 1_005).is_some());
        assert!(guard.refusal(ContextProfile::Balanced, 1_060).is_some());
        assert!(guard.refusal(ContextProfile::Extended, 1_060).is_some());
        assert_eq!(guard.refusal(ContextProfile::Conservative, 1_060), None);
        assert_eq!(guard.refusal(ContextProfile::Minimal, 1_060), None);
        guard.record_pressure(ContextProfile::Minimal, 1_060);
        assert!(guard.refusal(ContextProfile::Minimal, 1_120).is_some());
        guard.reset();
        assert_eq!(guard.refusal(ContextProfile::Extended, 1_120), None);
    }

    #[test]
    fn plain_request_matches_swift_policy_rules() {
        for prompt in ["1+1", "What is 2 + 2?", "Hello", "Explain gravity", "/chat open Calculator"] {
            assert!(plain_request(prompt).is_some(), "{prompt}");
        }
        for prompt in ["Open Calculator", "Can you open Calculator?", "Check the phone screen", "/act what is 1+1", "Do it again", ""] {
            assert!(plain_request(prompt).is_none(), "{prompt}");
        }
    }
}
