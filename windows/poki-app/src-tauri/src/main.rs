#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

//! Project Poki native Windows shell skeleton (Tauri 2). Status: NOT_BUILT.
//! The window starts with no model, no network and no backend. Local inference is not connected.

use poki_core::ContextProfile;
use poki_inference::{UnavailableProvider, InferenceProvider};

#[tauri::command]
fn app_status() -> String {
    let provider = UnavailableProvider::new("llama.cpp backend is not linked in this skeleton");
    format!(
        "Poki Windows skeleton. Provider: {} (loaded={}). Profiles: {}. Local inference: NOT_STARTED.",
        provider.name(),
        provider.is_loaded(),
        ContextProfile::ALL
            .iter()
            .map(|p| format!("{}={}", p.as_str(), p.input_token_limit()))
            .collect::<Vec<_>>()
            .join(", ")
    )
}

fn main() {
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![app_status])
        .run(tauri::generate_context!())
        .expect("error while running Poki");
}
