//! Shared inference-provider contract. Implementations live in backend crates such as
//! `poki-inference`. A provider must advertise only real capabilities and must never simulate
//! success or route to cloud inference silently.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ModelFormat {
    Mlx,
    Gguf,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelDescriptor {
    pub id: String,
    pub revision: String,
    pub format: ModelFormat,
    pub size_bytes: u64,
}

#[derive(Debug, Clone, PartialEq)]
pub struct GenerationRequest {
    pub prompt: String,
    pub instructions: String,
    pub max_tokens: usize,
    pub temperature: f32,
    pub stop_sequences: Vec<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum GenerationChunk {
    Text(String),
    ToolCall(String),
    Done { generated_tokens: usize, stop_reason: String },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum InferenceError {
    NotAvailable(&'static str),
    ModelNotLoaded,
    InvalidRequest(&'static str),
    BackendFailure(String),
    Cancelled,
}

/// Error taxonomy used by diagnostics. Names match the iOS taxonomy where they overlap.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorClass {
    ModelMissing,
    ModelIncomplete,
    ModelCorrupt,
    UnsupportedArchitecture,
    TokenizerFailure,
    TemplateFailure,
    BackendInitializationFailure,
    InsufficientMemory,
    MemoryPressureCancellation,
    GpuAllocationFailure,
    GpuExecutionFailure,
    PromptProcessingFailure,
    GenerationFailure,
    InvalidStructuredOutput,
    InvalidToolCall,
    ToolPermissionDenied,
    ToolExecutionFailure,
    AutomationVerificationFailure,
    ThermalRestriction,
    StorageFailure,
    UserCancellation,
    SuspectedTermination,
    UnknownFailure,
}

impl ErrorClass {
    pub fn as_str(self) -> &'static str {
        match self {
            ErrorClass::ModelMissing => "model_missing",
            ErrorClass::ModelIncomplete => "model_incomplete",
            ErrorClass::ModelCorrupt => "model_corrupt",
            ErrorClass::UnsupportedArchitecture => "unsupported_architecture",
            ErrorClass::TokenizerFailure => "tokenizer_failure",
            ErrorClass::TemplateFailure => "template_failure",
            ErrorClass::BackendInitializationFailure => "backend_initialization_failure",
            ErrorClass::InsufficientMemory => "insufficient_memory",
            ErrorClass::MemoryPressureCancellation => "memory_pressure_cancellation",
            ErrorClass::GpuAllocationFailure => "gpu_allocation_failure",
            ErrorClass::GpuExecutionFailure => "gpu_execution_failure",
            ErrorClass::PromptProcessingFailure => "prompt_processing_failure",
            ErrorClass::GenerationFailure => "generation_failure",
            ErrorClass::InvalidStructuredOutput => "invalid_structured_output",
            ErrorClass::InvalidToolCall => "invalid_tool_call",
            ErrorClass::ToolPermissionDenied => "tool_permission_denied",
            ErrorClass::ToolExecutionFailure => "tool_execution_failure",
            ErrorClass::AutomationVerificationFailure => "automation_verification_failure",
            ErrorClass::ThermalRestriction => "thermal_restriction",
            ErrorClass::StorageFailure => "storage_failure",
            ErrorClass::UserCancellation => "user_cancellation",
            ErrorClass::SuspectedTermination => "suspected_termination",
            ErrorClass::UnknownFailure => "unknown_failure",
        }
    }
}

impl InferenceError {
    /// Stable diagnostic code stored in records.
    pub fn code(&self) -> &'static str {
        match self {
            InferenceError::NotAvailable(_) => "backend_not_available",
            InferenceError::ModelNotLoaded => "model_not_loaded",
            InferenceError::InvalidRequest(_) => "invalid_request",
            InferenceError::BackendFailure(_) => "backend_failure",
            InferenceError::Cancelled => "caller_cancelled",
        }
    }

    /// Maps an error to the diagnostics taxonomy without guessing a cause.
    pub fn error_class(&self) -> ErrorClass {
        match self {
            InferenceError::NotAvailable(_) => ErrorClass::BackendInitializationFailure,
            InferenceError::ModelNotLoaded => ErrorClass::ModelMissing,
            InferenceError::InvalidRequest(_) => ErrorClass::PromptProcessingFailure,
            InferenceError::BackendFailure(_) => ErrorClass::GenerationFailure,
            InferenceError::Cancelled => ErrorClass::UserCancellation,
        }
    }
}

impl std::fmt::Display for InferenceError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            InferenceError::NotAvailable(why) => write!(f, "inference backend not available: {why}"),
            InferenceError::ModelNotLoaded => write!(f, "no model is loaded"),
            InferenceError::InvalidRequest(why) => write!(f, "invalid inference request: {why}"),
            InferenceError::BackendFailure(why) => write!(f, "backend failure: {why}"),
            InferenceError::Cancelled => write!(f, "generation cancelled"),
        }
    }
}

impl std::error::Error for InferenceError {}

/// Providers advertise only what they really support.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ProviderCapabilities {
    pub streaming: bool,
    pub structured_output: bool,
    pub native_tool_calling: bool,
    pub cancellation: bool,
    pub cpu: bool,
    pub gpu_offload: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct MemoryReport {
    pub weight_bytes: u64,
    pub kv_cache_bytes: u64,
    pub peak_bytes: u64,
    pub headroom_bytes: u64,
}

/// Common inference-provider interface. Implementations never open a network listener and never
/// fall back to cloud inference.
pub trait InferenceProvider {
    fn name(&self) -> &'static str;
    fn capabilities(&self) -> ProviderCapabilities;
    fn load(&mut self, model: &ModelDescriptor) -> Result<(), InferenceError>;
    fn unload(&mut self) -> Result<(), InferenceError>;
    fn is_loaded(&self) -> bool;
    fn tokenize_count(&self, text: &str) -> Result<usize, InferenceError>;
    fn generate(
        &mut self,
        request: &GenerationRequest,
        on_chunk: &mut dyn FnMut(GenerationChunk),
    ) -> Result<(), InferenceError>;
    fn cancel(&mut self);
    fn memory_report(&self) -> MemoryReport;
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn error_codes_are_unique_and_stable() {
        let errors = [
            InferenceError::NotAvailable("x"),
            InferenceError::ModelNotLoaded,
            InferenceError::InvalidRequest("x"),
            InferenceError::BackendFailure("x".into()),
            InferenceError::Cancelled,
        ];
        let codes: Vec<&str> = errors.iter().map(|e| e.code()).collect();
        assert_eq!(codes, vec![
            "backend_not_available", "model_not_loaded", "invalid_request",
            "backend_failure", "caller_cancelled"
        ]);
        for error in &errors {
            assert!(!error.to_string().is_empty());
        }
    }

    #[test]
    fn error_mapping_never_returns_unknown_for_known_errors() {
        assert_eq!(InferenceError::NotAvailable("x").error_class(), ErrorClass::BackendInitializationFailure);
        assert_eq!(InferenceError::ModelNotLoaded.error_class(), ErrorClass::ModelMissing);
        assert_eq!(InferenceError::InvalidRequest("x").error_class(), ErrorClass::PromptProcessingFailure);
        assert_eq!(InferenceError::BackendFailure("x".into()).error_class(), ErrorClass::GenerationFailure);
        assert_eq!(InferenceError::Cancelled.error_class(), ErrorClass::UserCancellation);
        assert_eq!(ErrorClass::UserCancellation.as_str(), "user_cancellation");
        assert_eq!(ErrorClass::UnknownFailure.as_str(), "unknown_failure");
    }
}
