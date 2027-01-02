//! Versioned local model catalog and integration with `FileModelStore`.
//!
//! Built-in entries use the documented revisions and approximate weight sizes. No SHA-256 hash
//! is invented: entries with `sha256: None` get a size check only until a trusted hash is added.
//! A catalog entry never claims runtime or hardware evidence.

use crate::store::{sha256_hex, FileModelStore};
use crate::traits::{StoreError, StoredModel};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CatalogFile {
    pub name: &'static str,
    pub size_bytes: u64,
    pub sha256: Option<&'static str>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CatalogEntry {
    pub schema_version: u32,
    pub id: &'static str,
    pub family: &'static str,
    pub revision: &'static str,
    pub format: &'static str,
    pub quantization: &'static str,
    pub size_bytes: u64,
    pub context_limit: u32,
    pub compatibility: &'static str,
    pub measured: bool,
    pub files: &'static [CatalogFile],
}

impl CatalogEntry {
    /// Returns human-readable problems. Empty means the entry is internally consistent.
    pub fn validate(&self) -> Vec<String> {
        let mut errors = Vec::new();
        if self.schema_version != 1 {
            errors.push(format!("unsupported entry schemaVersion {}", self.schema_version));
        }
        if self.format != "mlx" && self.format != "gguf" {
            errors.push(format!("unsupported format {}", self.format));
        }
        if self.context_limit == 0 {
            errors.push("context_limit must be positive".into());
        }
        if self.compatibility == "tested_on_device" && !self.measured {
            errors.push("tested_on_device requires measured evidence".into());
        }
        if self.files.is_empty() {
            errors.push("entry has no files".into());
        }
        let total: u64 = self.files.iter().map(|file| file.size_bytes).sum();
        if !self.files.is_empty() && total != self.size_bytes {
            errors.push(format!("size_bytes {} does not match file total {}", self.size_bytes, total));
        }
        for (index, file) in self.files.iter().enumerate() {
            if file.name.is_empty() || file.name.contains('/') || file.name.contains('\\') || file.name.contains("..") {
                errors.push(format!("unsafe file name: {}", file.name));
            }
            if let Some(hash) = file.sha256 {
                if hash.len() != 64 || !hash.chars().all(|c| c.is_ascii_hexdigit()) {
                    errors.push(format!("malformed sha256 for {}", file.name));
                }
            }
            if self.files[..index].iter().any(|other| other.name == file.name) {
                errors.push(format!("duplicate file name {}", file.name));
            }
        }
        errors
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Catalog {
    pub schema_version: u32,
    pub version: &'static str,
    pub generated_at: &'static str,
    pub entries: &'static [CatalogEntry],
}

impl Catalog {
    pub fn entry(&self, id: &str) -> Option<&'static CatalogEntry> {
        self.entries.iter().find(|entry| entry.id == id)
    }

    pub fn validate(&self) -> Vec<String> {
        let mut errors = Vec::new();
        if self.schema_version != 1 {
            errors.push(format!("unsupported catalog schemaVersion {}", self.schema_version));
        }
        if self.version.is_empty() {
            errors.push("catalog version is empty".into());
        }
        for (index, entry) in self.entries.iter().enumerate() {
            errors.extend(entry.validate().into_iter().map(|error| format!("{}: {}", entry.id, error)));
            if self.entries[..index].iter().any(|other| other.id == entry.id) {
                errors.push(format!("duplicate model id {}", entry.id));
            }
        }
        errors
    }
}

/// Built-in catalog. Revisions are pinned to the same revisions as the iOS catalog.
pub static BUILTIN_FILES_QWEN3: [CatalogFile; 2] = [
    CatalogFile { name: "config.json", size_bytes: 0, sha256: None },
    CatalogFile { name: "model.safetensors", size_bytes: 968_000_000, sha256: None },
];

pub static BUILTIN_FILES_QWEN35: [CatalogFile; 2] = [
    CatalogFile { name: "config.json", size_bytes: 0, sha256: None },
    CatalogFile { name: "model.safetensors", size_bytes: 1_720_000_000, sha256: None },
];

pub static BUILTIN_ENTRIES: [CatalogEntry; 2] = [
    CatalogEntry {
        schema_version: 1,
        id: "qwen3-1.7b",
        family: "Qwen 3",
        revision: "3b1b1768f8f8cf8351c712464f906e86c2b8269e",
        format: "mlx",
        quantization: "4bit",
        size_bytes: 968_000_000,
        context_limit: 4_096,
        compatibility: "likely",
        measured: false,
        files: &BUILTIN_FILES_QWEN3,
    },
    CatalogEntry {
        schema_version: 1,
        id: "qwen35-2b",
        family: "Qwen 3.5",
        revision: "674aaa7240b91e8012fcad5d791b7dfe5ba90207",
        format: "mlx",
        quantization: "4bit",
        size_bytes: 1_720_000_000,
        context_limit: 4_096,
        compatibility: "likely",
        measured: false,
        files: &BUILTIN_FILES_QWEN35,
    },
];

pub static BUILTIN_CATALOG: Catalog = Catalog {
    schema_version: 1,
    version: "2027-01-02.1",
    generated_at: "2027-01-02",
    entries: &BUILTIN_ENTRIES,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CatalogInstallError {
    UnknownModel(String),
    InvalidEntry(String),
    RevisionMismatch { expected: String, got: String },
    FileNotInCatalog(String),
    MissingFile(String),
    SizeMismatch { file: String, expected: u64, got: u64 },
    HashMismatch { file: String },
    InvalidName(String),
    Store(StoreError),
}

impl std::fmt::Display for CatalogInstallError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            CatalogInstallError::UnknownModel(id) => write!(f, "unknown catalog model: {id}"),
            CatalogInstallError::InvalidEntry(why) => write!(f, "invalid catalog entry: {why}"),
            CatalogInstallError::RevisionMismatch { expected, got } => {
                write!(f, "revision is pinned to {expected}, got {got}")
            }
            CatalogInstallError::FileNotInCatalog(name) => write!(f, "file is not in the catalog entry: {name}"),
            CatalogInstallError::MissingFile(name) => write!(f, "catalog file is missing: {name}"),
            CatalogInstallError::SizeMismatch { file, expected, got } => {
                write!(f, "size mismatch for {file}: expected {expected}, got {got}")
            }
            CatalogInstallError::HashMismatch { file } => write!(f, "sha256 mismatch for {file}"),
            CatalogInstallError::InvalidName(name) => write!(f, "unsafe name: {name}"),
            CatalogInstallError::Store(error) => write!(f, "model store error: {error}"),
        }
    }
}

impl std::error::Error for CatalogInstallError {}

/// Installs one catalog entry into a `FileModelStore`. Verifies the pinned revision, the file
/// list, every size, and every SHA-256 that the catalog provides before writing the manifest.
/// The model is not installed if any check fails.
pub fn install_catalog_model(
    catalog: &Catalog,
    store: &FileModelStore,
    id: &str,
    revision: &str,
    files: &[(String, Vec<u8>)],
) -> Result<StoredModel, CatalogInstallError> {
    let entry = catalog.entry(id).ok_or_else(|| CatalogInstallError::UnknownModel(id.to_string()))?;
    let entry_errors = entry.validate();
    if !entry_errors.is_empty() {
        return Err(CatalogInstallError::InvalidEntry(entry_errors.join("; ")));
    }
    if entry.revision != revision {
        return Err(CatalogInstallError::RevisionMismatch {
            expected: entry.revision.to_string(),
            got: revision.to_string(),
        });
    }
    if files.is_empty() {
        return Err(CatalogInstallError::MissingFile("all".into()));
    }
    for (name, _) in files {
        if !entry.files.iter().any(|file| file.name == name) {
            return Err(CatalogInstallError::FileNotInCatalog(name.clone()));
        }
    }
    for expected in entry.files {
        let Some((_, data)) = files.iter().find(|(name, _)| name == expected.name) else {
            return Err(CatalogInstallError::MissingFile(expected.name.to_string()));
        };
        if data.len() as u64 != expected.size_bytes {
            return Err(CatalogInstallError::SizeMismatch {
                file: expected.name.to_string(),
                expected: expected.size_bytes,
                got: data.len() as u64,
            });
        }
        if let Some(hash) = expected.sha256 {
            if sha256_hex(data) != hash {
                return Err(CatalogInstallError::HashMismatch { file: expected.name.to_string() });
            }
        }
    }
    store.install(id, revision, files).map_err(CatalogInstallError::Store)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::traits::ModelStore;
    use std::fs;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_root(label: &str) -> std::path::PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!("poki-catalog-{}-{}-{}", std::process::id(), label, n));
        let _ = fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn builtin_catalog_is_valid_and_pins_revisions() {
        assert_eq!(BUILTIN_CATALOG.validate(), Vec::<String>::new());
        assert_eq!(BUILTIN_CATALOG.entries.len(), 2);
        assert_eq!(
            BUILTIN_CATALOG.entry("qwen3-1.7b").unwrap().revision,
            "3b1b1768f8f8cf8351c712464f906e86c2b8269e"
        );
        assert_eq!(
            BUILTIN_CATALOG.entry("qwen35-2b").unwrap().revision,
            "674aaa7240b91e8012fcad5d791b7dfe5ba90207"
        );
        for entry in BUILTIN_CATALOG.entries {
            assert_ne!(entry.compatibility, "tested_on_device");
            assert!(!entry.measured);
            for file in entry.files {
                assert!(file.sha256.is_none(), "no invented hashes in the built-in catalog");
            }
        }
        let broken = CatalogEntry { schema_version: 2, format: "bin", context_limit: 0, measured: false,
            compatibility: "tested_on_device", size_bytes: 5,
            files: &[CatalogFile { name: "a", size_bytes: 1, sha256: Some("zz") }], ..BUILTIN_ENTRIES[0] };
        let errors = broken.validate();
        assert!(errors.iter().any(|e| e.contains("schemaVersion")));
        assert!(errors.iter().any(|e| e.contains("format")));
        assert!(errors.iter().any(|e| e.contains("context_limit")));
        assert!(errors.iter().any(|e| e.contains("tested_on_device")));
        assert!(errors.iter().any(|e| e.contains("malformed sha256")));
        assert!(errors.iter().any(|e| e.contains("does not match file total")));
    }

    #[test]
    fn install_catalog_model_verifies_revision_sizes_and_hashes() {
        let catalog = Catalog {
            schema_version: 1,
            version: "test-1",
            generated_at: "2027-01-02",
            entries: &[CatalogEntry {
                schema_version: 1, id: "tiny", family: "Test", revision: "rev-1", format: "gguf",
                quantization: "q4", size_bytes: 8, context_limit: 512, compatibility: "likely",
                measured: false,
                files: &[
                    CatalogFile { name: "config.json", size_bytes: 3, sha256: Some("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") },
                    CatalogFile { name: "weights.bin", size_bytes: 5, sha256: None },
                ],
            }],
        };
        let root = temp_root("install");
        let store = FileModelStore::new(&root);
        // Unknown model and wrong revision are refused.
        assert!(matches!(
            install_catalog_model(&catalog, &store, "missing", "rev-1", &[]),
            Err(CatalogInstallError::UnknownModel(_))
        ));
        let files = vec![
            ("config.json".to_string(), b"abc".to_vec()),
            ("weights.bin".to_string(), vec![1u8, 2, 3, 4, 5]),
        ];
        assert!(matches!(
            install_catalog_model(&catalog, &store, "tiny", "rev-2", &files),
            Err(CatalogInstallError::RevisionMismatch { .. })
        ));
        // Wrong size is refused and nothing is installed.
        let short = vec![("config.json".to_string(), b"abc".to_vec()), ("weights.bin".to_string(), vec![1u8, 2])];
        assert!(matches!(
            install_catalog_model(&catalog, &store, "tiny", "rev-1", &short),
            Err(CatalogInstallError::SizeMismatch { .. })
        ));
        // Wrong hash is refused and nothing is installed.
        let bad_hash = vec![
            ("config.json".to_string(), b"abd".to_vec()),
            ("weights.bin".to_string(), vec![1u8, 2, 3, 4, 5]),
        ];
        assert!(matches!(
            install_catalog_model(&catalog, &store, "tiny", "rev-1", &bad_hash),
            Err(CatalogInstallError::HashMismatch { .. })
        ));
        // Unexpected and missing files are refused.
        let extra = vec![
            ("config.json".to_string(), b"abc".to_vec()),
            ("weights.bin".to_string(), vec![1u8, 2, 3, 4, 5]),
            ("other.bin".to_string(), vec![0u8]),
        ];
        assert!(matches!(
            install_catalog_model(&catalog, &store, "tiny", "rev-1", &extra),
            Err(CatalogInstallError::FileNotInCatalog(_))
        ));
        assert!(matches!(
            install_catalog_model(&catalog, &store, "tiny", "rev-1", &[("config.json".to_string(), b"abc".to_vec())]),
            Err(CatalogInstallError::MissingFile(_))
        ));
        assert!(store.list().is_empty());
        // The valid install succeeds and the store lists it as verified.
        let stored = install_catalog_model(&catalog, &store, "tiny", "rev-1", &files).unwrap();
        assert_eq!(stored.id, "tiny");
        assert_eq!(stored.revision, "rev-1");
        assert_eq!(stored.size_bytes, 8);
        assert!(stored.verified);
        let listed = store.list();
        assert_eq!(listed.len(), 1);
        assert!(listed[0].verified);
        assert_eq!(store.verify("tiny").unwrap(), true);
        let _ = fs::remove_dir_all(&root);
    }
}
