//! File-backed diagnostics sink. Metadata-only events, bounded to 100 lines, atomic rewrite.

use crate::traits::{DiagnosticEvent, DiagnosticsError, DiagnosticsSink};
use std::fs;
use std::path::{Path, PathBuf};

pub struct FileDiagnosticsSink {
    path: PathBuf,
    events: Vec<DiagnosticEvent>,
    limit: usize,
}

impl FileDiagnosticsSink {
    pub fn open(path: impl Into<PathBuf>) -> Result<Self, DiagnosticsError> {
        let path = path.into();
        let mut sink = Self { path, events: Vec::new(), limit: 100 };
        sink.reload()?;
        Ok(sink)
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
}
