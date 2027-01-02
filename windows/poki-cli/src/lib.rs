//! Headless Project Poki command path. It needs no Tauri UI, no window and no backend.
//! Commands: `list-models`, `diagnostics`, `help`. It never pretends that inference works.

use poki_core::catalog::BUILTIN_CATALOG;
use poki_core::settings_file::SettingsFile;
use poki_core::store::FileModelStore;
use poki_core::traits::ModelStore;
use poki_inference::{InferenceProvider, WindowsCpuProvider};

pub const USAGE: &str = "poki-cli commands:\n  list-models [--store DIR]   list installed models with real size and verification state\n  diagnostics [--store DIR] [--settings FILE]   print metadata-only diagnostics\n  help                        show this text";

fn option(args: &[String], name: &str) -> Option<String> {
    args.iter()
        .position(|arg| arg == name)
        .and_then(|index| args.get(index + 1))
        .cloned()
}

fn store_dir(args: &[String]) -> String {
    option(args, "--store")
        .or_else(|| std::env::var("POKI_STORE_DIR").ok())
        .unwrap_or_else(|| "poki-data/models".to_string())
}

/// Runs one command and returns `(exit_code, output)`. Errors return a non-zero exit code and a
/// clear message; they never report success.
pub fn run(args: &[String]) -> (i32, String) {
    let command = args.first().map(String::as_str).unwrap_or("help");
    match command {
        "help" | "--help" | "-h" => (0, USAGE.to_string()),
        "list-models" => list_models(&args[1..]),
        "diagnostics" => diagnostics(&args[1..]),
        other => (2, format!("error: unknown command '{other}'\n{USAGE}")),
    }
}

fn list_models(args: &[String]) -> (i32, String) {
    let dir = store_dir(args);
    let store = FileModelStore::new(&dir);
    let models = store.list();
    if models.is_empty() {
        return (0, format!("no models installed in {dir}"));
    }
    let mut lines = Vec::new();
    for model in models {
        lines.push(format!(
            "{} revision={} bytes={} state={}",
            model.id,
            model.revision,
            model.size_bytes,
            if model.verified { "verified" } else { "unverified" }
        ));
    }
    (0, lines.join("\n"))
}

fn diagnostics(args: &[String]) -> (i32, String) {
    let dir = store_dir(args);
    let store = FileModelStore::new(&dir);
    let models = store.list();
    let verified = models.iter().filter(|model| model.verified).count();
    let total_bytes: u64 = models.iter().map(|model| model.size_bytes).sum();
    let provider = WindowsCpuProvider::new();
    let mut lines = vec![
        "Poki Windows headless diagnostics (source build, not a Windows runtime test)".to_string(),
        format!("provider: {}", provider.name()),
        format!("provider_loaded: {}", provider.is_loaded()),
        format!("backend: {}", WindowsCpuProvider::REASON),
        format!("acceleration: {}", WindowsCpuProvider::intended_acceleration()),
        format!("gpu_offload: {}", WindowsCpuProvider::gpu_offload_supported()),
        format!("catalog_version: {}", BUILTIN_CATALOG.version),
        format!("catalog_models: {}", BUILTIN_CATALOG.entries.iter().map(|entry| entry.id).collect::<Vec<_>>().join(",")),
        format!("store_dir: {dir}"),
        format!("installed_models: {}", models.len()),
        format!("verified_models: {verified}"),
        format!("installed_bytes: {total_bytes}"),
    ];
    if let Some(path) = option(args, "--settings") {
        match std::fs::read_to_string(&path) {
            Ok(text) => match SettingsFile::parse(&text) {
                Ok(settings) => lines.push(format!("settings: {}", settings.to_json())),
                Err(error) => return (1, format!("error: cannot read settings file {path}: {error}")),
            },
            Err(error) => return (1, format!("error: cannot open settings file {path}: {error}")),
        }
    } else {
        lines.push(format!("settings: defaults {}", SettingsFile::default().to_json()));
    }
    (0, lines.join("\n"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_dir(label: &str) -> String {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!("poki-cli-{}-{}-{}", std::process::id(), label, n));
        let _ = fs::remove_dir_all(&dir);
        dir.to_string_lossy().to_string()
    }

    fn args(values: &[&str]) -> Vec<String> {
        values.iter().map(|value| value.to_string()).collect()
    }

    #[test]
    fn list_models_reports_empty_store_and_installed_models() {
        let dir = temp_dir("list");
        let (code, output) = run(&args(&["list-models", "--store", &dir]));
        assert_eq!(code, 0);
        assert!(output.contains("no models installed"));

        let mut store = FileModelStore::new(&dir);
        store
            .install("qwen3-1.7b", "rev-1", &[("model.safetensors".to_string(), vec![1, 2, 3, 4])])
            .unwrap();
        let (code, output) = run(&args(&["list-models", "--store", &dir]));
        assert_eq!(code, 0);
        assert!(output.contains("qwen3-1.7b revision=rev-1 bytes=4 state=verified"), "{output}");
        // A tampered file is reported as unverified, not as installed and healthy.
        fs::write(std::path::Path::new(&dir).join("qwen3-1.7b").join("model.safetensors"), [9u8, 9]).unwrap();
        let (code, output) = run(&args(&["list-models", "--store", &dir]));
        assert_eq!(code, 0);
        assert!(output.contains("state=unverified"), "{output}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn diagnostics_prints_provider_catalog_store_and_settings() {
        let dir = temp_dir("diag");
        let mut store = FileModelStore::new(&dir);
        store
            .install("tiny", "rev-1", &[("weights.bin".to_string(), vec![1, 2, 3])])
            .unwrap();
        let (code, output) = run(&args(&["diagnostics", "--store", &dir]));
        assert_eq!(code, 0);
        assert!(output.contains("provider_loaded: false"));
        assert!(output.contains("backend: llama.cpp library is not linked"));
        assert!(output.contains("acceleration: cpu_only"));
        assert!(output.contains("gpu_offload: false"));
        assert!(output.contains("catalog_version: 2027-01-02.1"));
        assert!(output.contains("installed_models: 1"));
        assert!(output.contains("verified_models: 1"));
        assert!(output.contains("installed_bytes: 3"));
        assert!(output.contains("settings: defaults"));

        // A valid shared-format settings file is read and shown.
        let settings_path = std::path::Path::new(&dir).join("settings.json");
        fs::write(
            &settings_path,
            "{\"schemaVersion\":1,\"localOnly\":true,\"contextProfile\":\"minimal\",\"maxOutputTokens\":256,\"diagnosticsEnabled\":true}",
        )
        .unwrap();
        let settings_str = settings_path.to_string_lossy().to_string();
        let (code, output) = run(&args(&["diagnostics", "--store", &dir, "--settings", &settings_str]));
        assert_eq!(code, 0);
        assert!(output.contains("\"maxOutputTokens\":256"));
        assert!(output.contains("\"diagnosticsEnabled\":true"));

        // An invalid settings file fails loudly with exit code 1.
        fs::write(&settings_path, "{\"schemaVersion\":2}").unwrap();
        let (code, output) = run(&args(&["diagnostics", "--store", &dir, "--settings", &settings_str]));
        assert_eq!(code, 1);
        assert!(output.contains("error: cannot read settings file"));
        let (code, output) = run(&args(&["diagnostics", "--store", &dir, "--settings", "/nonexistent/settings.json"]));
        assert_eq!(code, 1);
        assert!(output.contains("error: cannot open settings file"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn unknown_command_fails_and_help_succeeds() {
        let (code, output) = run(&args(&["infer", "hello"]));
        assert_eq!(code, 2);
        assert!(output.contains("unknown command 'infer'"));
        assert!(output.contains("list-models"));
        let (code, output) = run(&[]);
        assert_eq!(code, 0);
        assert!(output.contains("diagnostics"));
    }
}
