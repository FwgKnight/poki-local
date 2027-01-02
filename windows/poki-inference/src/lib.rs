//! Project Poki inference-provider boundary for the Windows edition.
//!
//! Status: source skeleton. The llama.cpp backend is PLANNED and not linked. The mock provider
//! exists only for contract tests. An unavailable provider must return an explicit error and
//! must never simulate success.

/// Model file format. MLX and GGUF weights are not interchangeable.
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

/// Honest placeholder used until a real backend is linked. Every call fails with a clear reason.
#[derive(Debug, Default)]
pub struct UnavailableProvider {
    reason: &'static str,
}

impl UnavailableProvider {
    pub fn new(reason: &'static str) -> Self {
        Self { reason }
    }
}

impl InferenceProvider for UnavailableProvider {
    fn name(&self) -> &'static str {
        "unavailable"
    }

    fn capabilities(&self) -> ProviderCapabilities {
        ProviderCapabilities::default()
    }

    fn load(&mut self, _model: &ModelDescriptor) -> Result<(), InferenceError> {
        Err(InferenceError::NotAvailable(self.reason))
    }

    fn unload(&mut self) -> Result<(), InferenceError> {
        Ok(())
    }

    fn is_loaded(&self) -> bool {
        false
    }

    fn tokenize_count(&self, _text: &str) -> Result<usize, InferenceError> {
        Err(InferenceError::NotAvailable(self.reason))
    }

    fn generate(
        &mut self,
        _request: &GenerationRequest,
        _on_chunk: &mut dyn FnMut(GenerationChunk),
    ) -> Result<(), InferenceError> {
        Err(InferenceError::NotAvailable(self.reason))
    }

    fn cancel(&mut self) {}

    fn memory_report(&self) -> MemoryReport {
        MemoryReport::default()
    }
}

/// Test-only provider. Counts tokens as whitespace-separated words. Never used in production.
#[derive(Debug, Default)]
pub struct MockProvider {
    model: Option<ModelDescriptor>,
    reply_chunks: Vec<String>,
    cancelled: bool,
    calls: usize,
}

impl MockProvider {
    pub fn with_chunks(chunks: &[&str]) -> Self {
        Self {
            model: None,
            reply_chunks: chunks.iter().map(|s| s.to_string()).collect(),
            cancelled: false,
            calls: 0,
        }
    }

    pub fn calls(&self) -> usize {
        self.calls
    }
}

impl InferenceProvider for MockProvider {
    fn name(&self) -> &'static str {
        "mock"
    }

    fn capabilities(&self) -> ProviderCapabilities {
        ProviderCapabilities {
            streaming: true,
            structured_output: false,
            native_tool_calling: false,
            cancellation: true,
            cpu: true,
            gpu_offload: false,
        }
    }

    fn load(&mut self, model: &ModelDescriptor) -> Result<(), InferenceError> {
        self.model = Some(model.clone());
        self.cancelled = false;
        Ok(())
    }

    fn unload(&mut self) -> Result<(), InferenceError> {
        self.model = None;
        Ok(())
    }

    fn is_loaded(&self) -> bool {
        self.model.is_some()
    }

    fn tokenize_count(&self, text: &str) -> Result<usize, InferenceError> {
        if !self.is_loaded() {
            return Err(InferenceError::ModelNotLoaded);
        }
        Ok(text.split_whitespace().count())
    }

    fn generate(
        &mut self,
        request: &GenerationRequest,
        on_chunk: &mut dyn FnMut(GenerationChunk),
    ) -> Result<(), InferenceError> {
        if !self.is_loaded() {
            return Err(InferenceError::ModelNotLoaded);
        }
        if request.max_tokens == 0 {
            return Err(InferenceError::InvalidRequest("max_tokens must be positive"));
        }
        self.calls += 1;
        let mut produced = 0usize;
        for chunk in &self.reply_chunks {
            if self.cancelled {
                return Err(InferenceError::Cancelled);
            }
            if produced >= request.max_tokens {
                break;
            }
            let take: String = chunk.chars().take(request.max_tokens - produced).collect();
            produced += take.chars().count();
            on_chunk(GenerationChunk::Text(take));
        }
        on_chunk(GenerationChunk::Done {
            generated_tokens: produced.min(request.max_tokens),
            stop_reason: if self.cancelled { "cancelled".to_string() } else { "stop".to_string() },
        });
        Ok(())
    }

    fn cancel(&mut self) {
        self.cancelled = true;
    }

    fn memory_report(&self) -> MemoryReport {
        MemoryReport {
            weight_bytes: self.model.as_ref().map(|m| m.size_bytes).unwrap_or(0),
            kv_cache_bytes: 0,
            peak_bytes: 0,
            headroom_bytes: 0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn model() -> ModelDescriptor {
        ModelDescriptor {
            id: "qwen3-test".into(),
            revision: "rev".into(),
            format: ModelFormat::Gguf,
            size_bytes: 1_000,
        }
    }

    fn request(max_tokens: usize) -> GenerationRequest {
        GenerationRequest {
            prompt: "What is 1 + 1?".into(),
            instructions: "Answer briefly.".into(),
            max_tokens,
            temperature: 0.0,
            stop_sequences: vec![],
        }
    }

    #[test]
    fn unavailable_provider_never_simulates_success() {
        let mut provider = UnavailableProvider::new("llama.cpp backend is not linked");
        assert!(!provider.is_loaded());
        assert!(matches!(provider.load(&model()), Err(InferenceError::NotAvailable(_))));
        assert!(matches!(provider.tokenize_count("hello world"), Err(InferenceError::NotAvailable(_))));
        let mut got = Vec::new();
        assert!(matches!(
            provider.generate(&request(8), &mut |c| got.push(c)),
            Err(InferenceError::NotAvailable(_))
        ));
        assert!(got.is_empty());
        assert_eq!(provider.capabilities(), ProviderCapabilities::default());
    }

    #[test]
    fn mock_provider_streams_chunks_and_reports_state() {
        let mut provider = MockProvider::with_chunks(&["2", " is", " the", " answer"]);
        assert!(matches!(provider.generate(&request(8), &mut |_| {}), Err(InferenceError::ModelNotLoaded)));
        assert_eq!(provider.tokenize_count("hi"), Err(InferenceError::ModelNotLoaded));
        provider.load(&model()).unwrap();
        assert!(provider.is_loaded());
        assert_eq!(provider.tokenize_count("a b  c"), Ok(3));
        let mut chunks = Vec::new();
        provider.generate(&request(16), &mut |c| chunks.push(c)).unwrap();
        assert_eq!(chunks.len(), 5);
        assert_eq!(chunks[0], GenerationChunk::Text("2".into()));
        assert!(matches!(chunks[4], GenerationChunk::Done { .. }));
        assert_eq!(provider.calls(), 1);
        assert_eq!(provider.memory_report().weight_bytes, 1_000);
        provider.unload().unwrap();
        assert!(!provider.is_loaded());
    }

    #[test]
    fn mock_provider_respects_token_limit_and_cancellation() {
        let mut provider = MockProvider::with_chunks(&["abcdef", "ghijkl"]);
        provider.load(&model()).unwrap();
        let mut chunks = Vec::new();
        provider.generate(&request(4), &mut |c| chunks.push(c)).unwrap();
        match &chunks[0] {
            GenerationChunk::Text(t) => assert_eq!(t.chars().count(), 4),
            other => panic!("unexpected chunk: {other:?}"),
        }
        // A cancelled provider stops with an explicit error, not a pretend answer.
        provider.cancel();
        assert!(matches!(provider.generate(&request(4), &mut |_| {}), Err(InferenceError::Cancelled)));
        assert!(matches!(provider.generate(&request(0), &mut |_| {}), Err(InferenceError::InvalidRequest(_))));
    }
}
