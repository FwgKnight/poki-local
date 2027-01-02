//! Project Poki inference providers for the Windows edition.
//!
//! Status: source skeleton. The shared trait and error types come from `poki-core::inference`.
//! `LlamaCppCpuProvider` is a CPU-only llama.cpp stub: the library is not linked, so every real
//! call returns `InferenceError::NotAvailable`. It must never fake success.
//! `UnavailableProvider` and `MockProvider` exist for contract tests only.

pub use poki_core::inference::{
    ErrorClass, GenerationChunk, GenerationRequest, InferenceError, InferenceProvider,
    MemoryReport, ModelDescriptor, ModelFormat, ProviderCapabilities,
};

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

/// CPU-only llama.cpp provider stub. The llama.cpp library is not linked in this source tree.
/// Capabilities stay false until a real build verifies them. No GPU offload, no server, no cloud.
#[derive(Debug, Default)]
pub struct LlamaCppCpuProvider {
    linked: bool,
}

impl LlamaCppCpuProvider {
    pub const REASON: &'static str = "llama.cpp library is not linked in this build; CPU inference is not available";

    /// True when compiled with the `llama-cpp` feature flag. Even then the provider stays
    /// unavailable until a real llama.cpp library is linked on a Windows build machine.
    pub const FEATURE_ENABLED: bool = cfg!(feature = "llama-cpp");

    pub fn new() -> Self {
        Self { linked: false }
    }

    /// Marks the provider as linked for future real builds only. Calling it without a real library
    /// is not supported; this stub always reports unavailable.
    pub fn is_linked(&self) -> bool {
        self.linked
    }
}

impl InferenceProvider for LlamaCppCpuProvider {
    fn name(&self) -> &'static str {
        if cfg!(feature = "llama-cpp") {
            "llama.cpp-cpu"
        } else {
            "llama.cpp-cpu-unlinked"
        }
    }

    fn capabilities(&self) -> ProviderCapabilities {
        ProviderCapabilities::default()
    }

    fn load(&mut self, _model: &ModelDescriptor) -> Result<(), InferenceError> {
        Err(InferenceError::NotAvailable(Self::REASON))
    }

    fn unload(&mut self) -> Result<(), InferenceError> {
        Ok(())
    }

    fn is_loaded(&self) -> bool {
        false
    }

    fn tokenize_count(&self, _text: &str) -> Result<usize, InferenceError> {
        Err(InferenceError::NotAvailable(Self::REASON))
    }

    fn generate(
        &mut self,
        _request: &GenerationRequest,
        _on_chunk: &mut dyn FnMut(GenerationChunk),
    ) -> Result<(), InferenceError> {
        Err(InferenceError::NotAvailable(Self::REASON))
    }

    fn cancel(&mut self) {}

    fn memory_report(&self) -> MemoryReport {
        MemoryReport::default()
    }
}

/// Windows CPU-only provider. It is the only provider intended for `Poki.exe` on a real Windows
/// machine: CPU inference only, no GPU offload, no server, no cloud. Until llama.cpp is linked it
/// reports all capabilities false and every real call returns `NotAvailable` with the reason.
#[derive(Debug, Default)]
pub struct WindowsCpuProvider {
    inner: LlamaCppCpuProvider,
}

impl WindowsCpuProvider {
    pub const REASON: &'static str = LlamaCppCpuProvider::REASON;

    pub fn new() -> Self {
        Self { inner: LlamaCppCpuProvider::new() }
    }

    /// The only acceleration path this provider is designed for.
    pub fn intended_acceleration() -> &'static str {
        "cpu_only"
    }

    /// GPU offload is not part of the CPU provider and is never reported.
    pub fn gpu_offload_supported() -> bool {
        false
    }
}

impl InferenceProvider for WindowsCpuProvider {
    fn name(&self) -> &'static str {
        if cfg!(feature = "llama-cpp") { "poki-windows-cpu" } else { "poki-windows-cpu-unlinked" }
    }

    fn capabilities(&self) -> ProviderCapabilities {
        // Honest while unlinked: no capability is claimed until a real backend passes tests.
        ProviderCapabilities::default()
    }

    fn load(&mut self, model: &ModelDescriptor) -> Result<(), InferenceError> {
        self.inner.load(model)
    }

    fn unload(&mut self) -> Result<(), InferenceError> {
        self.inner.unload()
    }

    fn is_loaded(&self) -> bool {
        self.inner.is_loaded()
    }

    fn tokenize_count(&self, text: &str) -> Result<usize, InferenceError> {
        self.inner.tokenize_count(text)
    }

    fn generate(
        &mut self,
        request: &GenerationRequest,
        on_chunk: &mut dyn FnMut(GenerationChunk),
    ) -> Result<(), InferenceError> {
        self.inner.generate(request, on_chunk)
    }

    fn cancel(&mut self) {
        self.inner.cancel();
    }

    fn memory_report(&self) -> MemoryReport {
        self.inner.memory_report()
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
    fn llama_cpp_cpu_stub_reports_not_available_and_honest_capabilities() {
        let mut provider = LlamaCppCpuProvider::new();
        assert!(!provider.is_linked());
        assert!(!provider.is_loaded());
        let expected_name = if cfg!(feature = "llama-cpp") { "llama.cpp-cpu" } else { "llama.cpp-cpu-unlinked" };
        assert_eq!(provider.name(), expected_name);
        assert_eq!(LlamaCppCpuProvider::FEATURE_ENABLED, cfg!(feature = "llama-cpp"));
        assert!(LlamaCppCpuProvider::REASON.contains("not linked"));
        let capabilities = provider.capabilities();
        assert!(!capabilities.cpu);
        assert!(!capabilities.streaming);
        assert!(!capabilities.gpu_offload);
        assert_eq!(
            provider.load(&model()),
            Err(InferenceError::NotAvailable(LlamaCppCpuProvider::REASON))
        );
        assert_eq!(
            provider.tokenize_count("hello"),
            Err(InferenceError::NotAvailable(LlamaCppCpuProvider::REASON))
        );
        let mut chunks = Vec::new();
        let error = provider.generate(&request(8), &mut |c| chunks.push(c)).unwrap_err();
        assert_eq!(error.code(), "backend_not_available");
        assert_eq!(error.error_class(), ErrorClass::BackendInitializationFailure);
        assert!(chunks.is_empty());
        assert_eq!(provider.memory_report(), MemoryReport::default());
    }

    #[test]
    fn windows_cpu_provider_reports_honest_capabilities_and_unavailable() {
        let mut provider = WindowsCpuProvider::new();
        let expected_name = if cfg!(feature = "llama-cpp") { "poki-windows-cpu" } else { "poki-windows-cpu-unlinked" };
        assert_eq!(provider.name(), expected_name);
        assert_eq!(WindowsCpuProvider::intended_acceleration(), "cpu_only");
        assert!(!WindowsCpuProvider::gpu_offload_supported());
        let capabilities = provider.capabilities();
        // Unlinked: every capability stays false. No GPU offload, no CPU claim, no streaming claim.
        assert_eq!(capabilities, ProviderCapabilities::default());
        assert!(!capabilities.cpu);
        assert!(!capabilities.gpu_offload);
        assert!(!provider.is_loaded());
        assert_eq!(provider.load(&model()), Err(InferenceError::NotAvailable(WindowsCpuProvider::REASON)));
        assert!(WindowsCpuProvider::REASON.contains("not linked"));
        assert_eq!(provider.tokenize_count("hello"), Err(InferenceError::NotAvailable(WindowsCpuProvider::REASON)));
        let mut chunks = Vec::new();
        let error = provider.generate(&request(8), &mut |c| chunks.push(c)).unwrap_err();
        assert_eq!(error.code(), "backend_not_available");
        assert!(chunks.is_empty());
        assert_eq!(provider.memory_report(), MemoryReport::default());
        assert_eq!(provider.unload(), Ok(()));
    }

    #[test]
    fn mock_provider_streams_chunks_and_reports_state() {
        let mut provider = MockProvider::with_chunks(&["2", " is", " the", " answer"]);
        assert!(matches!(provider.generate(&request(8), &mut |_| {}), Err(InferenceError::ModelNotLoaded)));
        let not_loaded = provider.tokenize_count("hi").unwrap_err();
        assert_eq!(not_loaded.code(), "model_not_loaded");
        assert_eq!(not_loaded.error_class(), ErrorClass::ModelMissing);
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
        let cancelled = provider.generate(&request(4), &mut |_| {}).unwrap_err();
        assert_eq!(cancelled, InferenceError::Cancelled);
        assert_eq!(cancelled.code(), "caller_cancelled");
        let invalid = provider.generate(&request(0), &mut |_| {}).unwrap_err();
        assert!(matches!(invalid, InferenceError::InvalidRequest(_)));
        assert_eq!(invalid.code(), "invalid_request");
        assert_eq!(invalid.error_class(), ErrorClass::PromptProcessingFailure);
    }
}
