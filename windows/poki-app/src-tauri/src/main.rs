#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

//! Project Poki native Windows shell (Tauri 2). Status: NOT_BUILT, never run on Windows.
//! The four screens (chat, models, diagnostics, settings) call these Rust commands.
//! No command fakes a reply: chat returns an explicit error until llama.cpp is linked.

use poki_core::catalog::BUILTIN_CATALOG;
use poki_core::settings_file::SettingsFile;
use poki_core::store::FileModelStore;
use poki_core::traits::ModelStore;
use poki_core::math_engine::{self, MathRoute};
use poki_core::ContextProfile;
use poki_inference::{InferenceProvider, ModelDescriptor, ModelFormat, WindowsCpuProvider};
use std::path::Path;

fn default_store_dir() -> String {
    std::env::var("POKI_STORE_DIR").unwrap_or_else(|_| "poki-data/models".to_string())
}

fn resolve_store_dir(store_dir: Option<String>) -> String {
    store_dir.filter(|value| !value.trim().is_empty()).unwrap_or_else(default_store_dir)
}

#[derive(serde::Serialize)]
struct ModelRow {
    id: String,
    revision: String,
    size_bytes: u64,
    verified: bool,
}

#[derive(serde::Serialize)]
struct ModelsResponse {
    store_dir: String,
    models: Vec<ModelRow>,
}

#[derive(serde::Serialize)]
struct SettingsView {
    schema_version: u32,
    local_only: bool,
    context_profile: String,
    max_output_tokens: i64,
    diagnostics_enabled: bool,
}

impl From<SettingsFile> for SettingsView {
    fn from(settings: SettingsFile) -> Self {
        Self {
            schema_version: settings.schema_version,
            local_only: settings.local_only,
            context_profile: settings.context_profile.as_str().to_string(),
            max_output_tokens: settings.max_output_tokens,
            diagnostics_enabled: settings.diagnostics_enabled,
        }
    }
}

#[derive(serde::Serialize)]
struct DiagnosticsResponse {
    provider: String,
    provider_loaded: bool,
    backend: String,
    acceleration: String,
    gpu_offload: bool,
    catalog_version: String,
    store_dir: String,
    installed_models: usize,
    verified_models: usize,
    installed_bytes: u64,
    settings: Option<SettingsView>,
    settings_error: Option<String>,
}

#[derive(serde::Serialize)]
struct MathResponse {
    route: String,
    answer: String,
    exact: Option<String>,
    decimal: Option<String>,
    verified: Option<bool>,
    kind: Option<String>,
}

/// Offline math route, same words as iOS LocalMathRouter.answer and poki-cli math.
/// Never calls a model or a network.
#[tauri::command]
fn math_answer(expression: String) -> Result<MathResponse, String> {
    if expression.trim().is_empty() {
        return Err("Enter a calculation first.".to_string());
    }
    match math_engine::route(&expression) {
        MathRoute::Math(result) => Ok(MathResponse {
            route: "math".to_string(),
            answer: math_engine::answer(&result),
            exact: Some(result.exact_value.clone()),
            decimal: Some(result.decimal_value.clone()),
            verified: Some(result.verified),
            kind: Some(result.kind.clone()),
        }),
        MathRoute::Automation => Err("Automation request: not a calculation; the app should use the automation route.".to_string()),
        MathRoute::Chat => Err("Not a calculation.".to_string()),
    }
}

#[tauri::command]
fn app_status() -> String {
    let provider = WindowsCpuProvider::new();
    format!(
        "Poki Windows shell (source build, NOT_BUILT on Windows). Provider: {} (loaded={}). Backend: {}. Profiles: {}. Local inference: NOT_AVAILABLE.",
        provider.name(),
        provider.is_loaded(),
        WindowsCpuProvider::REASON,
        ContextProfile::ALL
            .iter()
            .map(|p| format!("{}={}", p.as_str(), p.input_token_limit()))
            .collect::<Vec<_>>()
            .join(", ")
    )
}

/// Lists installed models from the real file-backed store. An empty store is an empty list, not
/// an error. Unverified or tampered files show `verified: false`.
#[tauri::command]
fn list_models(store_dir: Option<String>) -> Result<ModelsResponse, String> {
    let dir = resolve_store_dir(store_dir);
    let store = FileModelStore::new(&dir);
    let models = store
        .list()
        .into_iter()
        .map(|model| ModelRow {
            id: model.id,
            revision: model.revision,
            size_bytes: model.size_bytes,
            verified: model.verified,
        })
        .collect();
    Ok(ModelsResponse { store_dir: dir, models })
}

/// Chat is not available until llama.cpp is linked. This command asks the provider and returns
/// its explicit error. It never returns a fabricated reply.
#[tauri::command]
fn chat_send(prompt: String) -> Result<String, String> {
    if prompt.trim().is_empty() {
        return Err("Enter a message first.".to_string());
    }
    let mut provider = WindowsCpuProvider::new();
    let probe = ModelDescriptor {
        id: "unlinked".to_string(),
        revision: "none".to_string(),
        format: ModelFormat::Gguf,
        size_bytes: 0,
    };
    match provider.load(&probe) {
        Ok(()) => Err("Local inference is not available: provider reported loaded without a linked backend.".to_string()),
        Err(error) => Err(format!("Local inference is not available: {error}. No reply was generated and nothing was sent to a network.")),
    }
}

/// Metadata-only cloud inference diagnostics. Windows has no cloud client, so this reports that
/// plainly and sends nothing. No network call and no claim of Instant or unmetered inference.
#[tauri::command]
fn cloud_diagnostics() -> String {
    poki_core::cloud_diagnostics::CloudDiagnosticsReport::windows_unavailable().lines().join("\n")
}

/// Metadata-only diagnostics from the provider, catalog and model store. Optional settings path:
/// a missing or invalid settings file is reported in `settings_error`, not hidden.
#[tauri::command]
fn diagnostics(store_dir: Option<String>, settings_path: Option<String>) -> DiagnosticsResponse {
    let dir = resolve_store_dir(store_dir);
    let store = FileModelStore::new(&dir);
    let models = store.list();
    let provider = WindowsCpuProvider::new();
    let (settings, settings_error) = match settings_path.filter(|path| !path.trim().is_empty()) {
        Some(path) => match std::fs::read_to_string(&path) {
            Ok(text) => match SettingsFile::parse(&text) {
                Ok(parsed) => (Some(SettingsView::from(parsed)), None),
                Err(error) => (None, Some(format!("cannot read settings file {path}: {error}"))),
            },
            Err(error) => (None, Some(format!("cannot open settings file {path}: {error}"))),
        },
        None => (None, None),
    };
    DiagnosticsResponse {
        provider: provider.name().to_string(),
        provider_loaded: provider.is_loaded(),
        backend: WindowsCpuProvider::REASON.to_string(),
        acceleration: WindowsCpuProvider::intended_acceleration().to_string(),
        gpu_offload: WindowsCpuProvider::gpu_offload_supported(),
        catalog_version: BUILTIN_CATALOG.version.to_string(),
        store_dir: dir,
        installed_models: models.len(),
        verified_models: models.iter().filter(|model| model.verified).count(),
        installed_bytes: models.iter().map(|model| model.size_bytes).sum(),
        settings,
        settings_error,
    }
}

#[tauri::command]
fn get_settings(settings_path: String) -> Result<SettingsView, String> {
    let text = std::fs::read_to_string(&settings_path)
        .map_err(|error| format!("Cannot open settings file {settings_path}: {error}"))?;
    let settings = SettingsFile::parse(&text)
        .map_err(|error| format!("Invalid settings file {settings_path}: {error}"))?;
    Ok(SettingsView::from(settings))
}

/// Saves settings in the shared JSON format after strict validation. An invalid value returns an
/// error and writes nothing.
#[tauri::command]
fn save_settings(settings_path: String, json: String) -> Result<SettingsView, String> {
    let settings = SettingsFile::parse(&json)
        .map_err(|error| format!("Settings were not saved: {error}"))?;
    if let Some(parent) = Path::new(&settings_path).parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)
                .map_err(|error| format!("Cannot create settings folder: {error}"))?;
        }
    }
    std::fs::write(&settings_path, settings.to_json())
        .map_err(|error| format!("Cannot write settings file {settings_path}: {error}"))?;
    Ok(SettingsView::from(settings))
}

fn main() {
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            app_status,
            list_models,
            chat_send,
            diagnostics,
            cloud_diagnostics,
            math_answer,
            get_settings,
            save_settings
        ])
        .run(tauri::generate_context!())
        .expect("error while running Poki");
}
