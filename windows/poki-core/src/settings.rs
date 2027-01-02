//! File-backed settings store. Simple `key=value` lines with a type prefix:
//! `b:` bool, `i:` integer, `t:` text. Validates keys and types against the allowed set.

use crate::traits::{SettingsError, SettingsStore, SettingValue, DEFAULT_SETTING_KEYS};
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};

pub struct FileSettingsStore {
    path: PathBuf,
    values: HashMap<String, SettingValue>,
}

impl FileSettingsStore {
    pub fn open(path: impl Into<PathBuf>) -> Result<Self, SettingsError> {
        let path = path.into();
        let mut store = Self { path, values: HashMap::new() };
        store.reload()?;
        Ok(store)
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    fn reload(&mut self) -> Result<(), SettingsError> {
        self.values.clear();
        let text = match fs::read_to_string(&self.path) {
            Ok(text) => text,
            Err(_) => return Ok(()),
        };
        for line in text.lines() {
            let (key, raw) = match line.split_once('=') {
                Some(parts) => parts,
                None => continue,
            };
            if !self.allowed_keys().contains(&key) {
                continue;
            }
            let value = if let Some(rest) = raw.strip_prefix("b:") {
                SettingValue::Bool(rest == "true")
            } else if let Some(rest) = raw.strip_prefix("i:") {
                match rest.parse::<i64>() {
                    Ok(n) => SettingValue::Integer(n),
                    Err(_) => continue,
                }
            } else if let Some(rest) = raw.strip_prefix("t:") {
                SettingValue::Text(rest.to_string())
            } else {
                continue;
            };
            self.values.insert(key.to_string(), value);
        }
        Ok(())
    }

    fn save(&self) -> Result<(), SettingsError> {
        let mut keys: Vec<&String> = self.values.keys().collect();
        keys.sort();
        let mut out = String::new();
        for key in keys {
            let encoded = match &self.values[key] {
                SettingValue::Bool(value) => format!("b:{value}"),
                SettingValue::Integer(value) => format!("i:{value}"),
                SettingValue::Text(value) => format!("t:{value}"),
            };
            out.push_str(&format!("{key}={encoded}\n"));
        }
        if let Some(parent) = self.path.parent() {
            fs::create_dir_all(parent).map_err(|_| SettingsError::Storage("cannot create folder"))?;
        }
        let temp = self.path.with_extension("tmp");
        fs::write(&temp, out).map_err(|_| SettingsError::Storage("cannot write settings"))?;
        fs::rename(&temp, &self.path).map_err(|_| SettingsError::Storage("cannot replace settings"))?;
        Ok(())
    }

    pub fn validate(key: &str, value: &SettingValue) -> Result<(), SettingsError> {
        if !DEFAULT_SETTING_KEYS.contains(&key) {
            return Err(SettingsError::UnknownKey(key.to_string()));
        }
        match (key, value) {
            ("local_only", SettingValue::Bool(_)) => Ok(()),
            ("diagnostics_enabled", SettingValue::Bool(_)) => Ok(()),
            ("context_profile", SettingValue::Text(text))
                if ["minimal", "conservative", "balanced", "extended"].contains(&text.as_str()) => Ok(()),
            ("max_output_tokens", SettingValue::Integer(n)) if (1..=4096).contains(n) => Ok(()),
            _ => Err(SettingsError::WrongType("value does not match setting type")),
        }
    }
}

impl SettingsStore for FileSettingsStore {
    fn allowed_keys(&self) -> &'static [&'static str] {
        DEFAULT_SETTING_KEYS
    }

    fn get(&self, key: &str) -> Result<Option<SettingValue>, SettingsError> {
        if !self.allowed_keys().contains(&key) {
            return Err(SettingsError::UnknownKey(key.to_string()));
        }
        Ok(self.values.get(key).cloned())
    }

    fn set(&mut self, key: &str, value: SettingValue) -> Result<(), SettingsError> {
        Self::validate(key, &value)?;
        self.values.insert(key.to_string(), value);
        self.save()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_file(label: &str) -> PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        std::env::temp_dir()
            .join(format!("poki-settings-{}-{}-{}", std::process::id(), label, n))
            .join("settings.txt")
    }

    #[test]
    fn settings_persist_and_reload() {
        let path = temp_file("persist");
        {
            let mut store = FileSettingsStore::open(&path).unwrap();
            assert_eq!(store.get("local_only").unwrap(), None);
            store.set("local_only", SettingValue::Bool(true)).unwrap();
            store.set("context_profile", SettingValue::Text("minimal".into())).unwrap();
            store.set("max_output_tokens", SettingValue::Integer(256)).unwrap();
        }
        let reopened = FileSettingsStore::open(&path).unwrap();
        assert_eq!(reopened.get("local_only").unwrap(), Some(SettingValue::Bool(true)));
        assert_eq!(reopened.get("context_profile").unwrap(), Some(SettingValue::Text("minimal".into())));
        assert_eq!(reopened.get("max_output_tokens").unwrap(), Some(SettingValue::Integer(256)));
        assert_eq!(reopened.get("diagnostics_enabled").unwrap(), None);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn settings_reject_unknown_keys_and_bad_types_without_writing() {
        let path = temp_file("reject");
        let mut store = FileSettingsStore::open(&path).unwrap();
        assert!(matches!(store.set("cloud_fallback", SettingValue::Bool(true)),
                         Err(SettingsError::UnknownKey(_))));
        assert!(matches!(store.set("local_only", SettingValue::Text("yes".into())),
                         Err(SettingsError::WrongType(_))));
        assert!(matches!(store.set("context_profile", SettingValue::Text("huge".into())),
                         Err(SettingsError::WrongType(_))));
        assert!(matches!(store.set("max_output_tokens", SettingValue::Integer(0)),
                         Err(SettingsError::WrongType(_))));
        assert!(matches!(store.get("cloud_fallback"), Err(SettingsError::UnknownKey(_))));
        assert!(!path.exists(), "Rejected settings must not be written");
        store.set("diagnostics_enabled", SettingValue::Bool(false)).unwrap();
        assert!(path.exists());
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }

    #[test]
    fn settings_ignore_unknown_lines_from_disk() {
        let path = temp_file("disk");
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, "unknown_key=t:x\nlocal_only=b:true\nbrokenline\nmax_output_tokens=i:abc\n").unwrap();
        let store = FileSettingsStore::open(&path).unwrap();
        assert_eq!(store.get("local_only").unwrap(), Some(SettingValue::Bool(true)));
        assert_eq!(store.get("max_output_tokens").unwrap(), None);
        assert_eq!(store.allowed_keys(), DEFAULT_SETTING_KEYS);
        let _ = fs::remove_dir_all(path.parent().unwrap());
    }
}
