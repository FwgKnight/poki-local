//! Windows hardware detection and recommended configuration (turn 9, Job 3).
//! Status: IMPLEMENTED_UNVERIFIED. The recommendation engine is pure and tested on Linux.
//! The real probe (CPU features, RAM, NVIDIA/AMD/Intel GPU, VRAM, drivers, backends) needs a real
//! Windows PC and is not linked here; `UnavailableHardwareProbe` returns an explicit error.

use std::fmt;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CpuInfo {
    pub name: String,
    pub physical_cores: u32,
    pub logical_cores: u32,
    pub avx: bool,
    pub avx2: bool,
    pub avx512: bool,
    pub fma: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GpuInfo {
    pub vendor: GpuVendor,
    pub name: String,
    pub vram_bytes: u64,
    pub driver_version: String,
    /// True when the driver is new enough for the chosen backend. Checked on Windows.
    pub driver_ok: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GpuVendor {
    Nvidia,
    Amd,
    Intel,
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HardwareReport {
    pub cpu: CpuInfo,
    pub ram_bytes: u64,
    pub gpus: Vec<GpuInfo>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InferenceBackend {
    LlamaCppCpu,
    LlamaCppCuda,
    LlamaCppVulkan,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RecommendedConfiguration {
    pub backend: InferenceBackend,
    pub gpu_offload: bool,
    pub threads: u32,
    pub context_capacity_tokens: u32,
    pub auto_capacity: bool,
    pub batch_size: u32,
    pub reason: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HardwareError(pub String);

impl fmt::Display for HardwareError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.0)
    }
}

pub trait HardwareProbe {
    fn detect(&self) -> Result<HardwareReport, HardwareError>;
}

/// Source-tree probe. Never pretends to read Windows hardware.
pub struct UnavailableHardwareProbe;

impl HardwareProbe for UnavailableHardwareProbe {
    fn detect(&self) -> Result<HardwareReport, HardwareError> {
        Err(HardwareError(
            "Hardware detection needs a real Windows PC (CPU features, RAM, GPU, VRAM and driver check are not linked in this source build).".into(),
        ))
    }
}

/// Pure selection rules. Automatic first; CPU-only is always the safe fallback.
pub fn recommend(report: &HardwareReport) -> RecommendedConfiguration {
    let threads = report.cpu.physical_cores.clamp(1, 32);
    let mut reason_parts: Vec<String> = Vec::new();
    let mut chosen: Option<(&GpuInfo, InferenceBackend)> = None;
    for gpu in &report.gpus {
        if gpu.vram_bytes < 4 * 1024 * 1024 * 1024 {
            reason_parts.push(format!("{} skipped: less than 4 GiB VRAM", gpu.name));
            continue;
        }
        if !gpu.driver_ok {
            reason_parts.push(format!("{} skipped: driver {} is below the supported version", gpu.name, gpu.driver_version));
            continue;
        }
        let backend = match gpu.vendor {
            GpuVendor::Nvidia => InferenceBackend::LlamaCppCuda,
            GpuVendor::Amd | GpuVendor::Intel => InferenceBackend::LlamaCppVulkan,
            GpuVendor::Other => continue,
        };
        chosen = Some((gpu, backend));
        break;
    }
    if let Some((gpu, backend)) = chosen {
        let vram_tokens = if gpu.vram_bytes >= 8 * 1024 * 1024 * 1024 { 16_384 } else { 8_192 };
        reason_parts.insert(0, format!("{} with {} GiB VRAM and a supported driver", gpu.name, gpu.vram_bytes / 1024 / 1024 / 1024));
        return RecommendedConfiguration {
            backend,
            gpu_offload: true,
            threads,
            context_capacity_tokens: vram_tokens,
            auto_capacity: true,
            batch_size: 512,
            reason: reason_parts.join("; "),
        };
    }
    let capacity = if report.ram_bytes >= 16 * 1024 * 1024 * 1024 {
        8_192
    } else {
        4_096
    };
    if report.cpu.avx2 && report.cpu.fma {
        reason_parts.push("AVX2 + FMA CPU features present".into());
    } else {
        reason_parts.push("AVX2/FMA missing: slower CPU fallback path only".into());
    }
    reason_parts.push("CPU-only fallback; no supported GPU with enough VRAM and a good driver".into());
    RecommendedConfiguration {
        backend: InferenceBackend::LlamaCppCpu,
        gpu_offload: false,
        threads,
        context_capacity_tokens: capacity,
        auto_capacity: true,
        batch_size: 256,
        reason: reason_parts.join("; "),
    }
}

impl HardwareReport {
    /// Convenience for tests and the CLI diagnostics line (no hardware is read).
    pub fn summary(&self) -> String {
        format!(
            "cpu={} cores={}/{} avx2={} ram_gib={} gpus={}",
            self.cpu.name,
            self.cpu.physical_cores,
            self.cpu.logical_cores,
            self.cpu.avx2,
            self.ram_bytes / 1024 / 1024 / 1024,
            self.gpus.len()
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cpu() -> CpuInfo {
        CpuInfo { name: "Test CPU".into(), physical_cores: 8, logical_cores: 16, avx: true, avx2: true, avx512: false, fma: true }
    }

    #[test]
    fn nvidia_with_vram_and_good_driver_gets_cuda_and_auto_capacity() {
        let report = HardwareReport {
            cpu: cpu(),
            ram_bytes: 32 * 1024 * 1024 * 1024,
            gpus: vec![GpuInfo { vendor: GpuVendor::Nvidia, name: "RTX 4070".into(), vram_bytes: 12 * 1024 * 1024 * 1024, driver_version: "560.0".into(), driver_ok: true }],
        };
        let config = recommend(&report);
        assert_eq!(config.backend, InferenceBackend::LlamaCppCuda);
        assert!(config.gpu_offload);
        assert!(config.auto_capacity);
        assert_eq!(config.threads, 8);
        assert_eq!(config.context_capacity_tokens, 16_384);
        assert!(config.reason.contains("RTX 4070"));
    }

    #[test]
    fn amd_and_intel_use_vulkan_and_low_vram_or_bad_driver_falls_back_to_cpu() {
        let amd = HardwareReport {
            cpu: cpu(),
            ram_bytes: 16 * 1024 * 1024 * 1024,
            gpus: vec![GpuInfo { vendor: GpuVendor::Amd, name: "RX 7600".into(), vram_bytes: 8 * 1024 * 1024 * 1024, driver_version: "24.1".into(), driver_ok: true }],
        };
        assert_eq!(recommend(&amd).backend, InferenceBackend::LlamaCppVulkan);

        let intel = HardwareReport {
            cpu: cpu(),
            ram_bytes: 16 * 1024 * 1024 * 1024,
            gpus: vec![GpuInfo { vendor: GpuVendor::Intel, name: "Arc A770".into(), vram_bytes: 16 * 1024 * 1024 * 1024, driver_version: "31.0".into(), driver_ok: true }],
        };
        assert_eq!(recommend(&intel).backend, InferenceBackend::LlamaCppVulkan);

        let bad_driver = HardwareReport {
            cpu: cpu(),
            ram_bytes: 16 * 1024 * 1024 * 1024,
            gpus: vec![GpuInfo { vendor: GpuVendor::Nvidia, name: "RTX 3050".into(), vram_bytes: 8 * 1024 * 1024 * 1024, driver_version: "old".into(), driver_ok: false }],
        };
        let fallback = recommend(&bad_driver);
        assert_eq!(fallback.backend, InferenceBackend::LlamaCppCpu);
        assert!(!fallback.gpu_offload);
        assert_eq!(fallback.context_capacity_tokens, 8_192);
        assert!(fallback.reason.contains("driver old is below the supported version"));
        assert!(fallback.reason.contains("CPU-only fallback"));
    }

    #[test]
    fn low_vram_and_low_ram_cpu_fallback_is_safe() {
        let low = HardwareReport {
            cpu: CpuInfo { name: "Old CPU".into(), physical_cores: 2, logical_cores: 4, avx: true, avx2: false, avx512: false, fma: false },
            ram_bytes: 8 * 1024 * 1024 * 1024,
            gpus: vec![GpuInfo { vendor: GpuVendor::Nvidia, name: "MX150".into(), vram_bytes: 2 * 1024 * 1024 * 1024, driver_version: "560".into(), driver_ok: true }],
        };
        let config = recommend(&low);
        assert_eq!(config.backend, InferenceBackend::LlamaCppCpu);
        assert_eq!(config.context_capacity_tokens, 4_096);
        assert!(config.reason.contains("less than 4 GiB VRAM"));
        assert!(config.reason.contains("AVX2/FMA missing"));
        assert!(low.summary().contains("cores=2/4"));
    }

    #[test]
    fn unavailable_probe_fails_explicitly_and_never_fakes_a_report() {
        let error = UnavailableHardwareProbe.detect().unwrap_err();
        assert!(error.0.contains("real Windows PC"));
    }

    #[test]
    fn recommend_never_requests_cloud() {
        let report = HardwareReport { cpu: cpu(), ram_bytes: 8 * 1024 * 1024 * 1024, gpus: vec![] };
        let config = recommend(&report);
        assert_eq!(config.backend, InferenceBackend::LlamaCppCpu);
    }
}
