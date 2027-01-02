//! Real app data folder paths for Windows (turn 8). Status: IMPLEMENTED_UNVERIFIED on Windows;
//! tested on Linux with fake environment lookups only.
//!
//! The folder is chosen in this order:
//! 1. explicit override (CLI `--store` or caller),
//! 2. `POKI_APP_DATA`,
//! 3. `LOCALAPPDATA` (the normal Windows per-user app data folder) + `Poki`,
//! 4. `APPDATA` + `Poki`,
//! 5. a fallback base folder supplied by the caller (for tests or non-Windows development).

use std::path::{Path, PathBuf};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AppPaths {
    root: PathBuf,
}

impl AppPaths {
    /// Resolves the app data folder from an explicit override and an environment lookup.
    /// Kept pure so tests do not change process environment variables.
    pub fn resolve<F>(override_dir: Option<PathBuf>, env: F, fallback_base: PathBuf) -> Self
    where
        F: Fn(&str) -> Option<String>,
    {
        if let Some(dir) = override_dir {
            return Self { root: dir };
        }
        if let Some(value) = env("POKI_APP_DATA").filter(|v| !v.trim().is_empty()) {
            return Self { root: PathBuf::from(value) };
        }
        if let Some(value) = env("LOCALAPPDATA").filter(|v| !v.trim().is_empty()) {
            return Self { root: PathBuf::from(value).join("Poki") };
        }
        if let Some(value) = env("APPDATA").filter(|v| !v.trim().is_empty()) {
            return Self { root: PathBuf::from(value).join("Poki") };
        }
        Self { root: fallback_base.join("Poki") }
    }

    /// Resolves using the real process environment and the system temp folder as fallback.
    pub fn discover(override_dir: Option<PathBuf>) -> Self {
        Self::resolve(override_dir, |key| std::env::var(key).ok(), std::env::temp_dir())
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    pub fn models_dir(&self) -> PathBuf {
        self.root.join("models")
    }

    pub fn settings_file(&self) -> PathBuf {
        self.root.join("settings.json")
    }

    pub fn diagnostics_file(&self) -> PathBuf {
        self.root.join("diagnostics.log")
    }

    pub fn tasks_file(&self) -> PathBuf {
        self.root.join("tasks.json")
    }

    pub fn knowledge_file(&self) -> PathBuf {
        self.root.join("knowledge.json")
    }

    pub fn knowledge_archive_file(&self) -> PathBuf {
        self.root.join("Poki-Knowledge-Backup.zip")
    }

    pub fn mode_file(&self) -> PathBuf {
        self.root.join("mode.json")
    }

    /// Creates the root and models folders. Fails with the real IO error when it cannot.
    pub fn ensure_dir(&self) -> std::io::Result<()> {
        std::fs::create_dir_all(self.models_dir())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn no_env(_key: &str) -> Option<String> {
        None
    }

    #[test]
    fn override_wins_over_environment() {
        let paths = AppPaths::resolve(
            Some(PathBuf::from("/tmp/poki-explicit")),
            |key| if key == "LOCALAPPDATA" { Some("C:\\Users\\me\\AppData\\Local".into()) } else { None },
            PathBuf::from("/tmp/fallback"),
        );
        assert_eq!(paths.root(), Path::new("/tmp/poki-explicit"));
    }

    #[test]
    fn env_order_prefers_poki_app_data_then_localappdata_then_appdata() {
        let with_all = |key: &str| match key {
            "POKI_APP_DATA" => Some("/data/poki-custom".to_string()),
            "LOCALAPPDATA" => Some("C:\\Users\\me\\AppData\\Local".to_string()),
            "APPDATA" => Some("C:\\Users\\me\\AppData\\Roaming".to_string()),
            _ => None,
        };
        assert_eq!(AppPaths::resolve(None, with_all, "/fallback".into()).root(), Path::new("/data/poki-custom"));

        let without_custom = |key: &str| match key {
            "POKI_APP_DATA" => Some("   ".to_string()),
            "LOCALAPPDATA" => Some("/home/me/.local/share".to_string()),
            "APPDATA" => Some("/home/me/.config".to_string()),
            _ => None,
        };
        assert_eq!(AppPaths::resolve(None, without_custom, "/fallback".into()).root(), Path::new("/home/me/.local/share/Poki"));

        let roaming_only = |key: &str| match key {
            "APPDATA" => Some("/home/me/.config".to_string()),
            _ => None,
        };
        assert_eq!(AppPaths::resolve(None, roaming_only, "/fallback".into()).root(), Path::new("/home/me/.config/Poki"));

        assert_eq!(AppPaths::resolve(None, no_env, PathBuf::from("/tmp/fallback")).root(), Path::new("/tmp/fallback/Poki"));
    }

    #[test]
    fn store_paths_live_under_the_app_data_folder() {
        let base = std::env::temp_dir().join(format!("poki-paths-test-{}", std::process::id()));
        let paths = AppPaths::resolve(Some(base.clone()), no_env, PathBuf::from("/unused"));
        assert_eq!(paths.models_dir(), base.join("models"));
        assert_eq!(paths.settings_file(), base.join("settings.json"));
        assert_eq!(paths.diagnostics_file(), base.join("diagnostics.log"));
        assert_eq!(paths.tasks_file(), base.join("tasks.json"));
        assert_eq!(paths.knowledge_file(), base.join("knowledge.json"));
        assert_eq!(paths.knowledge_archive_file(), base.join("Poki-Knowledge-Backup.zip"));
        assert_eq!(paths.mode_file(), base.join("mode.json"));
        paths.ensure_dir().expect("app data folders must be creatable");
        assert!(paths.models_dir().is_dir());
        assert!(paths.root().is_dir());
        let _ = std::fs::remove_dir_all(&base);
    }
}
