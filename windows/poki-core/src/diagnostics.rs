//! File-backed diagnostics sink. Metadata-only events, bounded to 100 lines, atomic rewrite.
//! Turn 20 section 20 adds one structured request record into this same diagnostics type.

use crate::json::Json;
use crate::traits::{DiagnosticEvent, DiagnosticsError, DiagnosticsSink};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RequestToolCallDiagnostics {
    pub name: String,
    pub arguments_validated: bool,
    pub argument_keys: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RequestTimingDiagnostics {
    pub total_ms: Option<f64>,
    pub perception_ms: Option<f64>,
    pub skill_ms: Option<f64>,
    pub model_ms: Option<f64>,
    pub tool_ms: Option<f64>,
}

/// One structured record per request. No raw user text field exists in this type.
/// The four model fields stay separate: suggestion, attempted, confirmed, verified.
#[derive(Debug, Clone, PartialEq)]
pub struct RequestDiagnosticsRecord {
    pub mode: String,
    pub model: String,
    pub backend: String,
    pub why_model_chosen: String,
    pub app_state: String,
    pub screen_state: String,
    pub memory_ids_used: Vec<String>,
    pub skill_id: Option<String>,
    pub skill_confidence: Option<f64>,
    pub deterministic_or_model: String,
    pub local_or_cloud: String,
    pub escalation_reason: Option<String>,
    pub context_used_tokens: u32,
    pub context_limit_tokens: u32,
    pub tool_calls: Vec<RequestToolCallDiagnostics>,
    pub verification_result: String,
    pub recoveries: Vec<String>,
    pub timings: RequestTimingDiagnostics,
    pub memory_headroom_bytes: Option<u64>,
    pub heat_state: String,
    pub final_outcome: String,
    pub model_suggestion: Option<String>,
    pub model_attempted: Option<String>,
    pub model_confirmed: Option<String>,
    pub model_verified: Option<String>,
}

impl RequestDiagnosticsRecord {
    pub fn to_json(&self) -> Json {
        let optional_string = |value: &Option<String>| match value {
            Some(v) => Json::string(v), None => Json::Null,
        };
        let optional_number = |value: Option<f64>| match value {
            Some(v) => Json::Number(v), None => Json::Null,
        };
        Json::object(vec![
            ("mode", Json::string(&self.mode)),
            ("model", Json::string(&self.model)),
            ("backend", Json::string(&self.backend)),
            ("whyModelChosen", Json::string(&self.why_model_chosen)),
            ("appState", Json::string(&self.app_state)),
            ("screenState", Json::string(&self.screen_state)),
            ("memoryIdsUsed", Json::array(self.memory_ids_used.iter().map(Json::string).collect())),
            ("skillId", optional_string(&self.skill_id)),
            ("skillConfidence", optional_number(self.skill_confidence)),
            ("deterministicOrModel", Json::string(&self.deterministic_or_model)),
            ("localOrCloud", Json::string(&self.local_or_cloud)),
            ("escalationReason", optional_string(&self.escalation_reason)),
            ("contextUsedTokens", Json::Number(self.context_used_tokens as f64)),
            ("contextLimitTokens", Json::Number(self.context_limit_tokens as f64)),
            ("toolCalls", Json::array(self.tool_calls.iter().map(|call| Json::object(vec![
                ("name", Json::string(&call.name)),
                ("argumentsValidated", Json::Bool(call.arguments_validated)),
                ("argumentKeys", Json::array(call.argument_keys.iter().map(Json::string).collect())),
            ])).collect())),
            ("verificationResult", Json::string(&self.verification_result)),
            ("recoveries", Json::array(self.recoveries.iter().map(Json::string).collect())),
            ("timings", Json::object(vec![
                ("totalMs", optional_number(self.timings.total_ms)),
                ("perceptionMs", optional_number(self.timings.perception_ms)),
                ("skillMs", optional_number(self.timings.skill_ms)),
                ("modelMs", optional_number(self.timings.model_ms)),
                ("toolMs", optional_number(self.timings.tool_ms)),
            ])),
            ("memoryHeadroomBytes", match self.memory_headroom_bytes { Some(v) => Json::Number(v as f64), None => Json::Null }),
            ("heatState", Json::string(&self.heat_state)),
            ("finalOutcome", Json::string(&self.final_outcome)),
            ("modelSuggestion", optional_string(&self.model_suggestion)),
            ("modelAttempted", optional_string(&self.model_attempted)),
            ("modelConfirmed", optional_string(&self.model_confirmed)),
            ("modelVerified", optional_string(&self.model_verified)),
        ])
    }

    pub fn to_json_string(&self) -> String { self.to_json().stringify() }
}

pub struct FileDiagnosticsSink {
    path: PathBuf,
    events: Vec<DiagnosticEvent>,
    limit: usize,
    request_diagnostics_enabled: bool,
    latest_request: Option<RequestDiagnosticsRecord>,
}

impl FileDiagnosticsSink {
    pub fn open(path: impl Into<PathBuf>) -> Result<Self, DiagnosticsError> {
        let path = path.into();
        let mut sink = Self {
            path, events: Vec::new(), limit: 100, request_diagnostics_enabled: false,
            latest_request: None,
        };
        sink.reload()?;
        Ok(sink)
    }

    pub fn request_diagnostics_enabled(&self) -> bool { self.request_diagnostics_enabled }

    pub fn set_request_diagnostics_enabled(&mut self, enabled: bool) {
        self.request_diagnostics_enabled = enabled;
    }

    pub fn latest_request(&self) -> Option<&RequestDiagnosticsRecord> {
        self.latest_request.as_ref()
    }

    /// Records one structured request only when the default-off request flag is on.
    pub fn record_request(&mut self, record: RequestDiagnosticsRecord) -> Result<bool, DiagnosticsError> {
        if !self.request_diagnostics_enabled { return Ok(false); }
        self.latest_request = Some(record);
        self.save_request()?;
        Ok(true)
    }

    fn request_path(&self) -> PathBuf {
        self.path.with_file_name("request-diagnostics.json")
    }

    fn save_request(&self) -> Result<(), DiagnosticsError> {
        let record = self.latest_request.as_ref().ok_or(DiagnosticsError::Storage("no request record"))?;
        let path = self.request_path();
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|_| DiagnosticsError::Storage("cannot create folder"))?;
        }
        let temp = path.with_extension("tmp");
        fs::write(&temp, record.to_json_string()).map_err(|_| DiagnosticsError::Storage("cannot write request diagnostics"))?;
        fs::rename(&temp, &path).map_err(|_| DiagnosticsError::Storage("cannot replace request diagnostics"))?;
        Ok(())
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    fn escape(value: &str) -> String {
        value.replace('\\', "\\\\").replace('\n', "\\n").replace('|', "\\p")
    }

    fn unescape(value: &str) -> String {
        value.replace("\\p", "|").replace("\\n", "\n").replace("\\\\", "\\")
    }

    fn reload(&mut self) -> Result<(), DiagnosticsError> {
        self.events.clear();
        let text = match fs::read_to_string(&self.path) {
            Ok(text) => text,
            Err(_) => return Ok(()),
        };
        for line in text.lines() {
            let parts: Vec<&str> = line.split('|').collect();
            if parts.len() != 4 {
                continue;
            }
            let code = if parts[2].is_empty() { None } else { Some(Self::unescape(parts[2])) };
            self.events.push(DiagnosticEvent {
                kind: Self::unescape(parts[0]),
                stage: Self::unescape(parts[1]),
                code,
                detail: Self::unescape(parts[3]),
            });
        }
        if self.events.len() > self.limit {
            let start = self.events.len() - self.limit;
            self.events.drain(0..start);
        }
        Ok(())
    }

    fn save(&self) -> Result<(), DiagnosticsError> {
        let mut out = String::new();
        for event in &self.events {
            out.push_str(&format!(
                "{}|{}|{}|{}\n",
                Self::escape(&event.kind),
                Self::escape(&event.stage),
                Self::escape(event.code.as_deref().unwrap_or("")),
                Self::escape(&event.detail)
            ));
        }
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|_| DiagnosticsError::Storage("cannot create folder"))?;
        }
        let temp = self.path.with_extension("tmp");
        fs::write(&temp, out).map_err(|_| DiagnosticsError::Storage("cannot write diagnostics"))?;
        fs::rename(&temp, &self.path).map_err(|_| DiagnosticsError::Storage("cannot replace diagnostics"))?;
        Ok(())
    }
}

impl DiagnosticsSink for FileDiagnosticsSink {
    fn record(&mut self, event: DiagnosticEvent) -> Result<(), DiagnosticsError> {
        // Re-run redaction defensively even if the caller built the event directly.
        let clean = DiagnosticEvent {
            kind: event.kind,
            stage: event.stage,
            code: event.code,
            detail: crate::traits::redact_diagnostic(&event.detail),
        };
        self.events.push(clean);
        if self.events.len() > self.limit {
            let start = self.events.len() - self.limit;
            self.events.drain(0..start);
        }
        self.save()
    }

    fn recent(&self, limit: usize) -> Vec<DiagnosticEvent> {
        let start = self.events.len().saturating_sub(limit);
        self.events[start..].to_vec()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_file(label: &str) -> PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        std::env::temp_dir()
            .join(format!("poki-diag-{}-{}-{}", std::process::id(), label, n))
            .join("events.txt")
    }

    #[test]
    fn sink_bounds_persists_and_redacts() {
        let path = temp_file("sink");
        {
            let mut sink = FileDiagnosticsSink::open(&path).unwrap();
            for i in 0..120 {
                sink.record(DiagnosticEvent::new("inference", "loading", None, &format!("step {i}"))).unwrap();
            }
            assert_eq!(sink.recent(500).len(), 100);
            let raw = DiagnosticEvent {
                kind: "error".into(),
                stage: "preflight".into(),
                code: Some("memory_or_thermal_preflight".into()),
                detail: "Authorization: Bearer topsecret123 token=abc999".into(),
            };
            sink.record(raw).unwrap();
            let last = sink.recent(1).pop().unwrap();
            assert!(!last.detail.contains("topsecret123"));
            assert!(!last.detail.contains("abc999"));
            assert!(last.detail.contains("[redacted]"));
            assert_eq!(last.code.as_deref(), Some("memory_or_thermal_preflight"));
        }
        let reopened = FileDiagnosticsSink::open(&path).unwrap();
        assert_eq!(reopened.recent(500).len(), 100);
        let last = reopened.recent(1).pop().unwrap();
        assert_eq!(last.stage, "preflight");
        assert!(!last.detail.contains("topsecret123"));
        assert_eq!(reopened.recent(0).len(), 0);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn sink_escapes_separators_in_details() {
        let path = temp_file("escape");
        let mut sink = FileDiagnosticsSink::open(&path).unwrap();
        sink.record(DiagnosticEvent {
            kind: "note".into(),
            stage: "test".into(),
            code: None,
            detail: "a|b\\c\nd".into(),
        }).unwrap();
        let reopened = FileDiagnosticsSink::open(&path).unwrap();
        let last = reopened.recent(1).pop().unwrap();
        // Redaction normalizes the newline to a space; pipe and backslash survive the file round trip.
        assert_eq!(last.detail, "a|b\\c d");
        assert_eq!(last.code, None);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn request_record_is_structured_default_off_and_keeps_four_model_fields() {
        let path = temp_file("request");
        let mut sink = FileDiagnosticsSink::open(&path).unwrap();
        assert!(!sink.request_diagnostics_enabled(), "request diagnostics flag defaults off");
        let record = RequestDiagnosticsRecord {
            mode: "Local Only".into(), model: "qwen3-1.7b".into(), backend: "mlx".into(),
            why_model_chosen: "verified local match".into(), app_state: "active".into(),
            screen_state: "normal".into(), memory_ids_used: vec!["mem-1".into()],
            skill_id: Some("skill-1".into()), skill_confidence: Some(0.9),
            deterministic_or_model: "deterministic".into(), local_or_cloud: "local".into(),
            escalation_reason: None, context_used_tokens: 512, context_limit_tokens: 4096,
            tool_calls: vec![RequestToolCallDiagnostics {
                name: "tap".into(), arguments_validated: true, argument_keys: vec!["x".into(), "y".into()],
            }],
            verification_result: "passed".into(), recoveries: vec!["one retry".into()],
            timings: RequestTimingDiagnostics {
                total_ms: Some(120.0), perception_ms: Some(10.0), skill_ms: Some(4.0),
                model_ms: Some(100.0), tool_ms: Some(10.0),
            },
            memory_headroom_bytes: Some(900_000_000), heat_state: "nominal".into(),
            final_outcome: "success".into(), model_suggestion: Some("qwen3-1.7b".into()),
            model_attempted: Some("qwen3-1.7b".into()), model_confirmed: Some("qwen3-1.7b".into()),
            model_verified: Some("qwen3-1.7b".into()),
        };
        assert_eq!(sink.record_request(record.clone()).unwrap(), false);
        assert_eq!(sink.latest_request(), None);
        assert!(!path.with_file_name("request-diagnostics.json").exists());
        sink.set_request_diagnostics_enabled(true);
        assert_eq!(sink.record_request(record.clone()).unwrap(), true);
        let saved = sink.latest_request().unwrap();
        assert_eq!(saved.model_suggestion.as_deref(), Some("qwen3-1.7b"));
        assert_eq!(saved.model_attempted.as_deref(), Some("qwen3-1.7b"));
        assert_eq!(saved.model_confirmed.as_deref(), Some("qwen3-1.7b"));
        assert_eq!(saved.model_verified.as_deref(), Some("qwen3-1.7b"));
        let json = saved.to_json_string();
        assert!(json.contains("\"modelSuggestion\"") && json.contains("\"modelAttempted\"")
            && json.contains("\"modelConfirmed\"") && json.contains("\"modelVerified\""));
        assert!(json.contains("\"perceptionMs\":10") && json.contains("\"skillMs\":4"));
        assert!(!json.to_lowercase().contains("raw_user_text"));
        assert!(!json.to_lowercase().contains("usertext"));
        assert!(path.with_file_name("request-diagnostics.json").exists());
        let reopened = FileDiagnosticsSink::open(&path).unwrap();
        assert_eq!(reopened.request_diagnostics_enabled(), false);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }
}
