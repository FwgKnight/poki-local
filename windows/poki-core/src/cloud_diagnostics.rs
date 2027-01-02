//! Cloud inference diagnostics (turn 22). Metadata only, no network. Windows has no cloud
//! inference client, so the default report states that plainly. This type mirrors the iOS
//! CloudRequestReport fields so a future Windows cloud client can record equivalent metadata.
//! It never labels a route Instant, unlimited or unmetered without reliable server evidence.

use crate::json::Json;

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct CloudUsageTokens {
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
    pub total_tokens: Option<u64>,
    pub cached_input_tokens: Option<u64>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct CloudDiagnosticsReport {
    pub at: String,
    pub provider: String,
    pub authentication_method: String,
    pub requested_model: String,
    pub served_model: Option<String>,
    pub served_model_verified: bool,
    pub requested_reasoning_effort: String,
    pub confirmed_reasoning_effort: Option<String>,
    pub confirmed_reasoning_effort_verified: bool,
    pub execution_location: String,
    pub metering_status: String,
    pub usage_allowance_impact: String,
    pub usage: Option<CloudUsageTokens>,
    pub latency_ms: Option<f64>,
    pub routing_decision: String,
    pub escalation_history: Vec<String>,
    pub fallback_history: Vec<String>,
    pub verified_fields: Vec<String>,
    pub inferred_or_unavailable_fields: Vec<String>,
}

impl CloudDiagnosticsReport {
    /// Honest Windows report: there is no cloud client, so no auth, no request and no usage.
    pub fn windows_unavailable() -> Self {
        Self {
            at: "not recorded".to_string(),
            provider: "none".to_string(),
            authentication_method: "none; no cloud client on Windows".to_string(),
            requested_model: "not applicable".to_string(),
            served_model: None,
            served_model_verified: false,
            requested_reasoning_effort: "not applicable".to_string(),
            confirmed_reasoning_effort: None,
            confirmed_reasoning_effort_verified: false,
            execution_location: "local only; no cloud client on Windows".to_string(),
            metering_status: "not verified; no cloud request is made".to_string(),
            usage_allowance_impact: "not applicable; no cloud request is made".to_string(),
            usage: None,
            latency_ms: None,
            routing_decision: "Cloud inference is not implemented on Windows. No request is sent. Instant is not a verified model id.".to_string(),
            escalation_history: Vec::new(),
            fallback_history: Vec::new(),
            verified_fields: Vec::new(),
            inferred_or_unavailable_fields: vec![
                "authenticationMethod".into(),
                "requestedModel".into(),
                "servedModel".into(),
                "requestedReasoningEffort".into(),
                "confirmedReasoningEffort".into(),
                "meteringStatus".into(),
                "usageAllowanceImpact".into(),
                "latencyMs".into(),
            ],
        }
    }

    pub fn lines(&self) -> Vec<String> {
        let usage = self.usage.as_ref().map(|u| format!(
            "input={} output={} total={} cached={}",
            u.input_tokens.map(|v| v.to_string()).unwrap_or_else(|| "n/a".into()),
            u.output_tokens.map(|v| v.to_string()).unwrap_or_else(|| "n/a".into()),
            u.total_tokens.map(|v| v.to_string()).unwrap_or_else(|| "n/a".into()),
            u.cached_input_tokens.map(|v| v.to_string()).unwrap_or_else(|| "n/a".into()),
        )).unwrap_or_else(|| "not reported".into());
        vec![
            format!("provider={} auth={} execution={}", self.provider, self.authentication_method, self.execution_location),
            format!(
                "requestedModel={} servedModel={} servedModelVerified={}",
                self.requested_model,
                self.served_model.as_deref().unwrap_or("not reported"),
                if self.served_model_verified { "yes" } else { "no" }
            ),
            format!(
                "requestedReasoningEffort={} confirmedReasoningEffort={} confirmedReasoningEffortVerified={}",
                self.requested_reasoning_effort,
                self.confirmed_reasoning_effort.as_deref().unwrap_or("not reported"),
                if self.confirmed_reasoning_effort_verified { "yes" } else { "no" }
            ),
            format!(
                "metering={} allowanceImpact={} latencyMs={}",
                self.metering_status,
                self.usage_allowance_impact,
                self.latency_ms.map(|v| format!("{v:.0}")).unwrap_or_else(|| "n/a".into())
            ),
            format!(
                "routing={} escalations={} fallbacks={}",
                self.routing_decision,
                if self.escalation_history.is_empty() { "none".into() } else { self.escalation_history.join(" > ") },
                if self.fallback_history.is_empty() { "none".into() } else { self.fallback_history.join(" > ") }
            ),
            format!(
                "usage=[{}] verifiedFields={} inferredOrUnavailableFields={}",
                usage,
                self.verified_fields.join(","),
                self.inferred_or_unavailable_fields.join(",")
            ),
        ]
    }

    pub fn to_json(&self) -> Json {
        let opt_string = |value: &Option<String>| match value {
            Some(v) => Json::string(v),
            None => Json::Null,
        };
        let verified = Json::array(self.verified_fields.iter().map(Json::string).collect());
        let inferred = Json::array(self.inferred_or_unavailable_fields.iter().map(Json::string).collect());
        let usage = match &self.usage {
            Some(u) => Json::object(vec![
                ("inputTokens", match u.input_tokens { Some(v) => Json::Number(v as f64), None => Json::Null }),
                ("outputTokens", match u.output_tokens { Some(v) => Json::Number(v as f64), None => Json::Null }),
                ("totalTokens", match u.total_tokens { Some(v) => Json::Number(v as f64), None => Json::Null }),
                ("cachedInputTokens", match u.cached_input_tokens { Some(v) => Json::Number(v as f64), None => Json::Null }),
            ]),
            None => Json::Null,
        };
        Json::object(vec![
            ("at", Json::string(&self.at)),
            ("provider", Json::string(&self.provider)),
            ("authenticationMethod", Json::string(&self.authentication_method)),
            ("requestedModel", Json::string(&self.requested_model)),
            ("servedModel", opt_string(&self.served_model)),
            ("servedModelVerified", Json::Bool(self.served_model_verified)),
            ("requestedReasoningEffort", Json::string(&self.requested_reasoning_effort)),
            ("confirmedReasoningEffort", opt_string(&self.confirmed_reasoning_effort)),
            ("confirmedReasoningEffortVerified", Json::Bool(self.confirmed_reasoning_effort_verified)),
            ("executionLocation", Json::string(&self.execution_location)),
            ("meteringStatus", Json::string(&self.metering_status)),
            ("usageAllowanceImpact", Json::string(&self.usage_allowance_impact)),
            ("usage", usage),
            ("latencyMs", match self.latency_ms { Some(v) => Json::Number(v), None => Json::Null }),
            ("routingDecision", Json::string(&self.routing_decision)),
            ("escalationHistory", Json::array(self.escalation_history.iter().map(Json::string).collect())),
            ("fallbackHistory", Json::array(self.fallback_history.iter().map(Json::string).collect())),
            ("verifiedFields", verified),
            ("inferredOrUnavailableFields", inferred),
        ])
    }

    pub fn to_json_string(&self) -> String {
        self.to_json().stringify()
    }
}

/// Plain guidance for the documented plan-sharing errors. Guidance only; no silent billing switch.
pub fn subscription_error_guidance(code: &str) -> &'static str {
    match code {
        "subscription_sharing_usage_limit_exceeded" => "HTTP 429: plan usage limit reached. Pause inference and open ChatGPT settings, Usage.",
        "subscription_sharing_usage_unavailable" => "HTTP 503: plan usage is unavailable. Back off for a bounded time and retry.",
        "subscription_sharing_unsupported_capability" => "HTTP 400: this capability is unsupported. Read error.param; do not guess an unsupported capability.",
        "subscription_sharing_route_not_supported" => "HTTP 403: this route is not supported for plan sharing.",
        "subscription_sharing_user_not_eligible" => "HTTP 403: this account is not eligible for plan sharing in this app.",
        _ => "No official guidance for this error code. Stop and show the status; never switch billing silently.",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_report_is_honest_and_never_claims_instant_or_unmetered() {
        let report = CloudDiagnosticsReport::windows_unavailable();
        assert!(!report.served_model_verified);
        assert!(!report.confirmed_reasoning_effort_verified);
        assert!(report.metering_status.contains("not verified"));
        assert!(report.routing_decision.contains("not implemented"));
        assert!(report.usage.is_none());
        let text = report.lines().join("\n");
        assert!(text.contains("servedModelVerified=no"));
        assert!(text.contains("confirmedReasoningEffortVerified=no"));
        assert!(text.contains("metering=not verified"));
        assert!(text.contains("Instant is not a verified model id"));
        let lower = text.to_lowercase();
        assert!(!lower.contains("unlimited"));
        assert!(!lower.contains("unmetered"));
        assert!(!lower.contains("instant model id:"));
    }

    #[test]
    fn report_json_keeps_verified_and_inferred_fields_separate() {
        let mut report = CloudDiagnosticsReport::windows_unavailable();
        report.provider = "OpenAI test fixture".into();
        report.authentication_method = "API key".into();
        report.requested_model = "gpt-6.2-sol".into();
        report.served_model = Some("gpt-6.2-sol-2026-12-01".into());
        report.served_model_verified = true;
        report.requested_reasoning_effort = "low".into();
        report.confirmed_reasoning_effort = Some("low".into());
        report.confirmed_reasoning_effort_verified = true;
        report.verified_fields = vec!["servedModel".into(), "confirmedReasoningEffort".into()];
        let json = report.to_json_string();
        assert!(json.contains("\"servedModelVerified\":true"));
        assert!(json.contains("\"confirmedReasoningEffortVerified\":true"));
        assert!(json.contains("\"verifiedFields\":[\"servedModel\",\"confirmedReasoningEffort\"]"));
        assert!(json.contains("\"inferredOrUnavailableFields\""));
        assert!(json.to_lowercase().contains("not verified"));
        assert!(!json.to_lowercase().contains("unlimited"));
        assert!(!json.to_lowercase().contains("unmetered"));
    }

    #[test]
    fn subscription_error_guidance_matches_documented_codes() {
        assert!(subscription_error_guidance("subscription_sharing_usage_limit_exceeded").contains("429"));
        assert!(subscription_error_guidance("subscription_sharing_usage_unavailable").contains("503"));
        assert!(subscription_error_guidance("subscription_sharing_unsupported_capability").contains("error.param"));
        assert!(subscription_error_guidance("subscription_sharing_route_not_supported").contains("403"));
        assert!(subscription_error_guidance("subscription_sharing_user_not_eligible").contains("403"));
        for code in [
            "subscription_sharing_usage_limit_exceeded", "subscription_sharing_usage_unavailable",
            "subscription_sharing_unsupported_capability", "subscription_sharing_route_not_supported",
            "subscription_sharing_user_not_eligible",
        ] {
            assert!(!subscription_error_guidance(code).to_lowercase().contains("instant"));
        }
    }
}
