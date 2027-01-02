//! Headless Project Poki command path. It needs no Tauri UI, no window and no backend.
//! Commands: `list-models`, `diagnostics`, `math`, `help`. It never pretends that inference works.

use poki_core::catalog::BUILTIN_CATALOG;
use poki_core::knowledge::{KnowledgeQuery, KnowledgeStore, LocalMemoryKind, MemoryRecord};
use poki_core::knowledge_archive::{export_archive, restore_archive};
use poki_core::modes::{ModeStore, OperatingMode};
use poki_core::settings_file::SettingsFile;
use poki_core::store::FileModelStore;
use poki_core::traits::ModelStore;
use poki_inference::{InferenceProvider, WindowsCpuProvider};
use std::path::Path;

pub const USAGE: &str = "poki-cli commands:\n  list-models [--store DIR]   list installed models with real size and verification state\n  diagnostics [--store DIR] [--settings FILE]   print metadata-only diagnostics\n  cloud-diagnostics [--code CODE]   print metadata-only cloud inference diagnostics\n  math EXPRESSION             answer a calculation with the offline math engine\n  knowledge add --title T --text X [--data DIR] [--kind KIND] [--profile ID] [--tag TAG]\n  knowledge list [--data DIR] [--profile ID]\n  knowledge use-profile PROFILE [--data DIR]\n  knowledge export --out FILE [--data DIR] [--build NAME]\n  knowledge import FILE [--data DIR] [--replace] [--allow-profile-mismatch]\n  mode set MODE [--data DIR]   set operating mode (for example local-only)\n  mode show [--data DIR]       show mode policy and cloud gate\n  help                        show this text";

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

fn data_dir(args: &[String]) -> String {
    if let Some(dir) = option(args, "--data") { return dir; }
    poki_core::paths::AppPaths::discover(None).root().to_string_lossy().to_string()
}

fn positional(args: &[String]) -> Option<String> {
    let value_options = ["--data", "--out", "--title", "--text", "--kind", "--profile", "--tag", "--build"];
    let mut index = 0;
    while index < args.len() {
        let arg = &args[index];
        if arg == "--replace" || arg == "--allow-profile-mismatch" { index += 1; continue; }
        if value_options.contains(&arg.as_str()) { index += 2; continue; }
        if !arg.starts_with("--") { return Some(arg.clone()); }
        index += 1;
    }
    None
}

fn knowledge_path(args: &[String]) -> std::path::PathBuf {
    Path::new(&data_dir(args)).join("knowledge.json")
}

/// Runs one command and returns `(exit_code, output)`. Errors return a non-zero exit code and a
/// clear message; they never report success.
pub fn run(args: &[String]) -> (i32, String) {
    let command = args.first().map(String::as_str).unwrap_or("help");
    match command {
        "help" | "--help" | "-h" => (0, USAGE.to_string()),
        "list-models" => list_models(&args[1..]),
        "diagnostics" => diagnostics(&args[1..]),
        "cloud-diagnostics" => cloud_diagnostics(&args[1..]),
        "math" => math(&args[1..]),
        "knowledge" => knowledge(&args[1..]),
        "mode" => mode_command(&args[1..]),
        other => (2, format!("error: unknown command '{other}'\n{USAGE}")),
    }
}

fn math(args: &[String]) -> (i32, String) {
    let request = args.join(" ");
    if request.trim().is_empty() {
        return (2, "error: math needs an expression".to_string());
    }
    match poki_core::math_engine::route(&request) {
        poki_core::math_engine::MathRoute::Math(result) => (0, poki_core::math_engine::answer(&result)),
        poki_core::math_engine::MathRoute::Automation => {
            (0, "Automation request: not a calculation; the app should use the automation route.".to_string())
        }
        poki_core::math_engine::MathRoute::Chat => (1, "Not a calculation.".to_string()),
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

/// Renders rows as a plain-text table: `Field | Value` with a separator line.
fn table(rows: &[(&str, String)]) -> String {
    let width = rows.iter().map(|(key, _)| key.len()).max().unwrap_or(0).max("Field".len());
    let mut out = String::new();
    out.push_str(&format!("{:<width$} | {}\n", "Field", "Value", width = width));
    out.push_str(&format!("{}|{}\n", "-".repeat(width + 1), "-".repeat(20)));
    for (key, value) in rows {
        out.push_str(&format!("{:<width$} | {}\n", key, value, width = width));
    }
    out.trim_end().to_string()
}

fn diagnostics(args: &[String]) -> (i32, String) {
    let dir = store_dir(args);
    let store = FileModelStore::new(&dir);
    let models = store.list();
    let verified = models.iter().filter(|model| model.verified).count();
    let total_bytes: u64 = models.iter().map(|model| model.size_bytes).sum();
    let provider = WindowsCpuProvider::new();
    let mut rows: Vec<(&str, String)> = vec![
        ("provider", provider.name().to_string()),
        ("provider_loaded", provider.is_loaded().to_string()),
        ("backend", WindowsCpuProvider::REASON.to_string()),
        ("acceleration", WindowsCpuProvider::intended_acceleration().to_string()),
        ("gpu_offload", WindowsCpuProvider::gpu_offload_supported().to_string()),
        ("catalog_version", BUILTIN_CATALOG.version.to_string()),
        ("catalog_models", BUILTIN_CATALOG.entries.iter().map(|entry| entry.id).collect::<Vec<_>>().join(",")),
        ("store_dir", dir),
        ("installed_models", models.len().to_string()),
        ("verified_models", verified.to_string()),
        ("installed_bytes", total_bytes.to_string()),
    ];
    if let Some(path) = option(args, "--settings") {
        match std::fs::read_to_string(&path) {
            Ok(text) => match SettingsFile::parse(&text) {
                Ok(settings) => rows.push(("settings", settings.to_json())),
                Err(error) => return (1, format!("error: cannot read settings file {path}: {error}")),
            },
            Err(error) => return (1, format!("error: cannot open settings file {path}: {error}")),
        }
    } else {
        rows.push(("settings", format!("defaults {}", SettingsFile::default().to_json())));
    }
    let mut lines = vec!["Poki Windows headless diagnostics (source build, not a Windows runtime test)".to_string()];
    lines.push(table(&rows));
    (0, lines.join("\n\n"))
}

fn cloud_diagnostics(args: &[String]) -> (i32, String) {
    if let Some(code) = option(args, "--code") {
        return (0, format!("{code}: {}", poki_core::cloud_diagnostics::subscription_error_guidance(&code)));
    }
    let report = poki_core::cloud_diagnostics::CloudDiagnosticsReport::windows_unavailable();
    let mut lines = vec!["Poki Windows cloud inference diagnostics (metadata only, no network)".to_string()];
    lines.extend(report.lines());
    lines.push(format!("json={}", report.to_json_string()));
    (0, lines.join("\n"))
}

fn knowledge(args: &[String]) -> (i32, String) {
    let sub = args.first().map(String::as_str).unwrap_or("");
    let rest = if args.is_empty() { args } else { &args[1..] };
    let path = knowledge_path(rest);
    match sub {
        "add" => {
            let title = match option(rest, "--title") { Some(v) if !v.trim().is_empty() => v, _ => return (2, "error: knowledge add needs --title".into()) };
            let text = match option(rest, "--text") { Some(v) if !v.trim().is_empty() => v, _ => return (2, "error: knowledge add needs --text".into()) };
            let kind_raw = option(rest, "--kind").unwrap_or_else(|| "user_note".into());
            let kind = match LocalMemoryKind::parse(&kind_raw) { Some(k) => k, None => return (1, format!("error: unknown knowledge kind {kind_raw}")) };
            let mut store = match KnowledgeStore::open(&path) { Ok(s) => s, Err(e) => return (1, format!("error: {e}")) };
            let profile = option(rest, "--profile").unwrap_or_else(|| store.active_profile().to_string());
            let mut record = MemoryRecord::new(format!("rec-{}", std::process::id()), kind, &title, &text, &profile);
            if let Some(tag) = option(rest, "--tag") { record.tags = tag.split(',').map(|t| t.trim().to_string()).filter(|t| !t.is_empty()).collect(); }
            match store.add_record(record) {
                Ok(saved) => (0, format!("Added record {} in profile {}.", saved.id, saved.profile)),
                Err(e) => (1, format!("error: {e}")),
            }
        }
        "list" => {
            let store = match KnowledgeStore::open(&path) { Ok(s) => s, Err(e) => return (1, format!("error: {e}")) };
            let query = KnowledgeQuery {
                text: option(rest, "--query"), kinds: option(rest, "--kind").and_then(|k| LocalMemoryKind::parse(&k)).map(|k| vec![k]),
                tag: option(rest, "--tag"), app_bundle_id: option(rest, "--app"),
                profile: option(rest, "--profile").or_else(|| Some(store.active_profile().to_string())),
                include_disabled: false, limit: None,
            };
            let results = store.search(&query);
            if results.is_empty() { return (0, format!("no knowledge records in profile {}", query.profile.unwrap_or_default())); }
            let lines: Vec<String> = results.iter().map(|(_, r)| format!("{} kind={} profile={} title={}", r.id, r.kind.as_str(), r.profile, r.title)).collect();
            (0, format!("{} records\n{}", results.len(), lines.join("\n")))
        }
        "use-profile" => {
            let target = match positional(rest) { Some(v) => v, None => return (2, "error: knowledge use-profile needs a profile".into()) };
            let mut store = match KnowledgeStore::open(&path) { Ok(s) => s, Err(e) => return (1, format!("error: {e}")) };
            match store.set_active_profile(&target) {
                Ok(()) => (0, format!("Active profile set to {target}.")),
                Err(e) => (1, format!("error: {e}")),
            }
        }
        "export" => {
            let out = match option(rest, "--out") { Some(v) => v, None => return (2, "error: knowledge export needs --out FILE".into()) };
            let store = match KnowledgeStore::open(&path) { Ok(s) => s, Err(e) => return (1, format!("error: {e}")) };
            let build = option(rest, "--build").unwrap_or_else(|| "poki-cli".into());
            match export_archive(&store, &build, "windows", "2027-01-02T00:00:00Z") {
                Ok(bytes) => {
                    if let Some(parent) = Path::new(&out).parent() { if !parent.as_os_str().is_empty() { let _ = std::fs::create_dir_all(parent); } }
                    match std::fs::write(&out, bytes) {
                        Ok(()) => (0, format!("Exported {} records from profile {} to {}.", store.records().len(), store.active_profile(), out)),
                        Err(e) => (1, format!("error: cannot write {out}: {e}")),
                    }
                }
                Err(e) => (1, format!("error: {e}")),
            }
        }
        "import" => {
            let input = match positional(rest) { Some(v) => v, None => return (2, "error: knowledge import needs FILE".into()) };
            let bytes = match std::fs::read(&input) { Ok(b) => b, Err(e) => return (1, format!("error: cannot read {input}: {e}")) };
            let mut store = match KnowledgeStore::open(&path) { Ok(s) => s, Err(e) => return (1, format!("error: {e}")) };
            let replace = rest.iter().any(|a| a == "--replace");
            let allow = rest.iter().any(|a| a == "--allow-profile-mismatch");
            match restore_archive(&mut store, &bytes, replace, allow) {
                Ok(report) => (0, format!("Imported {} records (added {}, replaced {}).", report.imported, report.added, report.replaced)),
                Err(e) => (1, format!("error: {e}")),
            }
        }
        _ => (2, "error: knowledge needs a subcommand: add, list, use-profile, export or import".into()),
    }
}

fn mode_command(args: &[String]) -> (i32, String) {
    let sub = args.first().map(String::as_str).unwrap_or("");
    let rest = if args.is_empty() { args } else { &args[1..] };
    let path = Path::new(&data_dir(rest)).join("mode.json");
    let mut store = match ModeStore::open(&path) { Ok(s) => s, Err(e) => return (1, format!("error: {e}")) };
    match sub {
        "set" => {
            let raw = match positional(rest) { Some(v) => v, None => return (2, "error: mode set needs a mode name".into()) };
            let mode = match OperatingMode::parse(&raw) { Some(m) => m, None => return (1, format!("error: unknown mode {raw}")) };
            match store.set_mode(mode) {
                Ok(()) => (0, format!("Mode set to {}.\n{}", mode.display_name(), store.policy().lines().join("\n"))),
                Err(e) => (1, format!("error: {e}")),
            }
        }
        "show" => {
            let policy = store.policy();
            let mut lines = vec![format!("Mode: {}", policy.mode.display_name())];
            lines.extend(policy.lines());
            lines.push(match policy.cloud_decision("openai") {
                Ok(()) => "cloud_gate: allowed".to_string(),
                Err(reason) => format!("cloud_gate: {reason}"),
            });
            (0, lines.join("\n"))
        }
        _ => (2, "error: mode needs a subcommand: set or show".into()),
    }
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
        assert!(output.contains("Field") && output.contains("Value") && output.contains("|"), "{output}");
        assert!(output.contains("provider_loaded") && output.contains("| false"), "{output}");
        assert!(output.contains("backend") && output.contains("llama.cpp library is not linked"));
        assert!(output.contains("acceleration") && output.contains("| cpu_only"));
        assert!(output.contains("gpu_offload") && output.contains("| false"));
        assert!(output.contains("catalog_version") && output.contains("| 2027-01-02.1"));
        assert!(output.contains("installed_models") && output.contains("| 1"));
        assert!(output.contains("verified_models") && output.contains("| 1"));
        assert!(output.contains("installed_bytes") && output.contains("| 3"));
        assert!(output.contains("settings") && output.contains("defaults"));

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
    fn math_command_prints_1302_with_check_in_ios_words() {
        let (code, output) = run(&args(&["math", "14 x 93?"]));
        assert_eq!(code, 0, "{output}");
        assert!(output.starts_with("1302\n"), "{output}");
        assert!(output.contains("Working:"), "{output}");
        assert!(output.contains("Checked: yes"), "{output}");
        assert!(output.contains("Source: built-in math engine (no model arithmetic, no network)."), "{output}");
        // Explicit automation stays automation, not a calculation.
        let (code, output) = run(&args(&["math", "Open Calculator"]));
        assert_eq!(code, 0);
        assert!(output.contains("Automation request"), "{output}");
        // Plain chat text is not a calculation.
        let (code, output) = run(&args(&["math", "hello"]));
        assert_eq!(code, 1);
        assert!(output.contains("Not a calculation"), "{output}");
        // Missing expression fails loudly.
        let (code, output) = run(&args(&["math"]));
        assert_eq!(code, 2);
        assert!(output.contains("math needs an expression"), "{output}");
    }

    #[test]
    fn knowledge_commands_export_import_and_plain_output() {
        let source_dir = temp_dir("knowledge-source");
        let target_dir = temp_dir("knowledge-target");
        let _ = fs::remove_dir_all(&source_dir);
        let _ = fs::remove_dir_all(&target_dir);
        let (code, output) = run(&args(&["knowledge", "add", "--title", "Station exit", "--text", "use exit B", "--kind", "navigation_knowledge", "--tag", "travel", "--data", &source_dir]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Added record") && output.contains("profile production"), "{output}");
        let (code, output) = run(&args(&["knowledge", "list", "--data", &source_dir]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("1 records") && output.contains("Station exit"), "{output}");
        let archive = std::path::Path::new(&source_dir).join("Poki-Knowledge-Backup.zip");
        let archive_str = archive.to_string_lossy().to_string();
        let (code, output) = run(&args(&["knowledge", "export", "--out", &archive_str, "--data", &source_dir, "--build", "cli-test"]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Exported 1 records from profile production"), "{output}");
        assert!(archive.exists());
        let (code, output) = run(&args(&["knowledge", "import", &archive_str, "--data", &target_dir]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Imported 1 records (added 1, replaced 0)."), "{output}");
        let (code, output) = run(&args(&["knowledge", "import", &archive_str, "--data", &target_dir]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Imported 1 records (added 0, replaced 1)."), "{output}");
        let _ = fs::remove_dir_all(&source_dir);
        let _ = fs::remove_dir_all(&target_dir);
    }

    #[test]
    fn knowledge_import_refuses_profile_mismatch_with_plain_message() {
        let source_dir = temp_dir("knowledge-mismatch-source");
        let target_dir = temp_dir("knowledge-mismatch-target");
        let _ = fs::remove_dir_all(&source_dir);
        let _ = fs::remove_dir_all(&target_dir);
        assert_eq!(run(&args(&["knowledge", "add", "--title", "Experiment", "--text", "try this", "--profile", "experimental", "--data", &source_dir])).0, 0);
        assert_eq!(run(&args(&["knowledge", "use-profile", "experimental", "--data", &source_dir])).0, 0);
        let archive = std::path::Path::new(&source_dir).join("exp.zip");
        let archive_str = archive.to_string_lossy().to_string();
        assert_eq!(run(&args(&["knowledge", "export", "--out", &archive_str, "--data", &source_dir])).0, 0);
        let (code, output) = run(&args(&["knowledge", "import", &archive_str, "--data", &target_dir]));
        assert_eq!(code, 1, "{output}");
        assert!(output.contains("profile mismatch") && output.contains("experimental") && output.contains("production"), "{output}");
        assert!(output.contains("nothing was imported"), "{output}");
        let (code, output) = run(&args(&["knowledge", "import", &archive_str, "--data", &target_dir, "--allow-profile-mismatch"]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Imported 1 records"), "{output}");
        let _ = fs::remove_dir_all(&source_dir);
        let _ = fs::remove_dir_all(&target_dir);
    }

    #[test]
    fn mode_commands_set_local_only_and_refuse_cloud() {
        let dir = temp_dir("mode-cli");
        let _ = fs::remove_dir_all(&dir);
        let (code, output) = run(&args(&["mode", "show", "--data", &dir]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Mode: Automatic"), "{output}");
        assert!(output.contains("cloud_gate: allowed"), "{output}");
        let (code, output) = run(&args(&["mode", "set", "local-only", "--data", &dir]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Mode set to Local Only."), "{output}");
        assert!(output.contains("cloud_allowed: false"), "{output}");
        let (code, output) = run(&args(&["mode", "show", "--data", &dir]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("Mode: Local Only"), "{output}");
        assert!(output.contains("Local Only does not allow cloud models. Cloud path openai was refused. Nothing was sent."), "{output}");
        let (code, output) = run(&args(&["mode", "set", "unknown-mode", "--data", &dir]));
        assert_eq!(code, 1, "{output}");
        assert!(output.contains("error: unknown mode unknown-mode"), "{output}");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn cloud_diagnostics_is_honest_about_no_windows_cloud_client() {
        let (code, output) = run(&args(&["cloud-diagnostics"]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("servedModelVerified=no"), "{output}");
        assert!(output.contains("confirmedReasoningEffortVerified=no"), "{output}");
        assert!(output.contains("metering=not verified"), "{output}");
        assert!(output.contains("not implemented on Windows"), "{output}");
        assert!(output.contains("\"inferredOrUnavailableFields\""), "{output}");
        let lower = output.to_lowercase();
        assert!(!lower.contains("unlimited") && !lower.contains("unmetered"), "{output}");
        let (code, output) = run(&args(&["cloud-diagnostics", "--code", "subscription_sharing_unsupported_capability"]));
        assert_eq!(code, 0, "{output}");
        assert!(output.contains("400") && output.contains("error.param"), "{output}");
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
