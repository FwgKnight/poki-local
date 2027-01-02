//! File-backed model store: install (write files + manifest), list, verify by size and SHA-256,
//! and remove. No network, no model downloads. Names are validated against path traversal.

use crate::traits::{validate_model_id, ModelStore, StoreError, StoredModel};
use std::fs;
use std::path::{Path, PathBuf};

/// Small self-contained SHA-256 (FIPS 180-4) so the core needs no external crate.
pub fn sha256_hex(data: &[u8]) -> String {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64).wrapping_mul(8);
    let mut message = data.to_vec();
    message.push(0x80);
    while message.len() % 64 != 56 {
        message.push(0);
    }
    message.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in message.chunks(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([chunk[i * 4], chunk[i * 4 + 1], chunk[i * 4 + 2], chunk[i * 4 + 3]]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16]
                .wrapping_add(s0)
                .wrapping_add(w[i - 7])
                .wrapping_add(s1);
        }
        let (mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh) =
            (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]);
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let temp1 = hh
                .wrapping_add(s1)
                .wrapping_add(ch)
                .wrapping_add(K[i])
                .wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let temp2 = s0.wrapping_add(maj);
            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(temp1);
            d = c;
            c = b;
            b = a;
            a = temp1.wrapping_add(temp2);
        }
        h[0] = h[0].wrapping_add(a);
        h[1] = h[1].wrapping_add(b);
        h[2] = h[2].wrapping_add(c);
        h[3] = h[3].wrapping_add(d);
        h[4] = h[4].wrapping_add(e);
        h[5] = h[5].wrapping_add(f);
        h[6] = h[6].wrapping_add(g);
        h[7] = h[7].wrapping_add(hh);
    }
    h.iter().map(|word| format!("{word:08x}")).collect()
}

fn validate_file_name(name: &str) -> Result<(), StoreError> {
    if name.is_empty() || name.contains('/') || name.contains('\\') || name.contains("..")
        || name.contains('\0') || name.contains('|') || name.contains('\n') || name.contains('\r')
    {
        return Err(StoreError::InvalidName("file name must be a plain name"));
    }
    Ok(())
}

/// A model on disk is a directory with the model files and a `manifest.txt`:
/// `id=...`, `revision=...`, `file=name|size|sha256` lines.
pub struct FileModelStore {
    root: PathBuf,
}

impl FileModelStore {
    pub fn new(root: impl Into<PathBuf>) -> Self {
        Self { root: root.into() }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    fn model_dir(&self, id: &str) -> Result<PathBuf, StoreError> {
        validate_model_id(id)?;
        Ok(self.root.join(id))
    }

    /// Writes every file plus the manifest after verifying names and the manifest itself.
    pub fn install(&self, id: &str, revision: &str, files: &[(String, Vec<u8>)]) -> Result<StoredModel, StoreError> {
        validate_model_id(id)?;
        if files.is_empty() {
            return Err(StoreError::Storage("no files"));
        }
        let dir = self.model_dir(id)?;
        fs::create_dir_all(&dir).map_err(|_| StoreError::Storage("cannot create model folder"))?;
        let mut manifest = String::new();
        manifest.push_str(&format!("id={id}\nrevision={revision}\n"));
        let mut total: u64 = 0;
        let mut seen = std::collections::HashSet::new();
        for (name, bytes) in files {
            validate_file_name(name)?;
            if !seen.insert(name.clone()) {
                let _ = fs::remove_dir_all(&dir);
                return Err(StoreError::InvalidName("duplicate file name"));
            }
            let hash = sha256_hex(bytes);
            let path = dir.join(name);
            if fs::write(&path, bytes).is_err() {
                let _ = fs::remove_dir_all(&dir);
                return Err(StoreError::Storage("cannot write model file"));
            }
            total += bytes.len() as u64;
            manifest.push_str(&format!("file={name}|{}|{hash}\n", bytes.len()));
        }
        if fs::write(dir.join("manifest.txt"), manifest).is_err() {
            let _ = fs::remove_dir_all(&dir);
            return Err(StoreError::Storage("cannot write manifest"));
        }
        // Immediately verify what was written.
        let ok = self.verify(id)?;
        if !ok {
            let _ = fs::remove_dir_all(&dir);
            return Err(StoreError::Storage("verification failed after install"));
        }
        Ok(StoredModel {
            id: id.to_string(),
            revision: revision.to_string(),
            size_bytes: total,
            verified: true,
        })
    }

    fn read_manifest(&self, id: &str) -> Result<(String, Vec<(String, u64, String)>), StoreError> {
        let dir = self.model_dir(id)?;
        let text = fs::read_to_string(dir.join("manifest.txt"))
            .map_err(|_| StoreError::NotFound(id.to_string()))?;
        let mut revision = String::new();
        let mut files = Vec::new();
        for line in text.lines() {
            if let Some(value) = line.strip_prefix("revision=") {
                revision = value.to_string();
            } else if let Some(value) = line.strip_prefix("file=") {
                let parts: Vec<&str> = value.split('|').collect();
                if parts.len() != 3 {
                    return Err(StoreError::Storage("malformed manifest line"));
                }
                let size: u64 = parts[1].parse().map_err(|_| StoreError::Storage("malformed size"))?;
                files.push((parts[0].to_string(), size, parts[2].to_string()));
            }
        }
        if files.is_empty() {
            return Err(StoreError::Storage("manifest has no files"));
        }
        Ok((revision, files))
    }

    /// Recomputes size and SHA-256 for every manifest entry.
    pub fn verify(&self, id: &str) -> Result<bool, StoreError> {
        let dir = self.model_dir(id)?;
        let (_, files) = self.read_manifest(id)?;
        for (name, size, expected_hash) in files {
            validate_file_name(&name)?;
            let path = dir.join(&name);
            let bytes = match fs::read(&path) {
                Ok(bytes) => bytes,
                Err(_) => return Ok(false),
            };
            if bytes.len() as u64 != size {
                return Ok(false);
            }
            if sha256_hex(&bytes) != expected_hash {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// Hash of one installed file, for diagnostics and manifests.
    pub fn file_hash(&self, id: &str, name: &str) -> Result<Option<String>, StoreError> {
        validate_file_name(name)?;
        let dir = self.model_dir(id)?;
        match fs::read(dir.join(name)) {
            Ok(bytes) => Ok(Some(sha256_hex(&bytes))),
            Err(_) => Ok(None),
        }
    }
}

impl ModelStore for FileModelStore {
    fn list(&self) -> Vec<StoredModel> {
        let mut models: Vec<StoredModel> = Vec::new();
        let entries = match fs::read_dir(&self.root) {
            Ok(entries) => entries,
            Err(_) => return models,
        };
        for entry in entries.flatten() {
            let id = match entry.file_name().into_string() {
                Ok(name) if validate_model_id(&name).is_ok() => name,
                _ => continue,
            };
            if let Ok((revision, files)) = self.read_manifest(&id) {
                let size_bytes: u64 = files.iter().map(|(_, size, _)| *size).sum();
                let verified = self.verify(&id).unwrap_or(false);
                models.push(StoredModel { id, revision, size_bytes, verified });
            }
        }
        models.sort_by(|a, b| a.id.cmp(&b.id));
        models
    }

    fn inspect(&self, id: &str) -> Result<StoredModel, StoreError> {
        let (revision, files) = self.read_manifest(id)?;
        let size_bytes: u64 = files.iter().map(|(_, size, _)| *size).sum();
        let verified = self.verify(id)?;
        Ok(StoredModel { id: id.to_string(), revision, size_bytes, verified })
    }

    fn install(&mut self, model: StoredModel, files: &[(String, u64)]) -> Result<(), StoreError> {
        // Trait-level install takes precomputed sizes only; use `FileModelStore::install` for data.
        let _ = (model, files);
        Err(StoreError::Storage("use FileModelStore::install with file data"))
    }

    fn remove(&mut self, id: &str) -> Result<(), StoreError> {
        let dir = self.model_dir(id)?;
        if !dir.exists() {
            return Err(StoreError::NotFound(id.to_string()));
        }
        fs::remove_dir_all(&dir).map_err(|_| StoreError::Storage("cannot remove model folder"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    fn temp_root(label: &str) -> PathBuf {
        let n = COUNTER.fetch_add(1, Ordering::SeqCst);
        let dir = std::env::temp_dir().join(format!("poki-store-{}-{}-{}", std::process::id(), label, n));
        let _ = fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn sha256_matches_known_vectors() {
        assert_eq!(sha256_hex(b""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
        assert_eq!(sha256_hex(b"abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(
            sha256_hex(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        );
    }

    #[test]
    fn install_list_verify_and_remove_model() {
        let root = temp_root("crud");
        let mut store = FileModelStore::new(&root);
        assert!(store.list().is_empty());
        let files = vec![
            ("config.json".to_string(), b"{\"model_type\":\"qwen3\"}".to_vec()),
            ("model.safetensors".to_string(), vec![1u8, 2, 3, 4]),
        ];
        let stored = store.install("qwen3", "rev-abc", &files).unwrap();
        assert_eq!(stored.size_bytes, 26);
        assert!(stored.verified);
        let listed = store.list();
        assert_eq!(listed.len(), 1);
        assert_eq!(listed[0].id, "qwen3");
        assert_eq!(listed[0].revision, "rev-abc");
        assert!(listed[0].verified);
        assert_eq!(store.inspect("qwen3").unwrap().size_bytes, 26);
        assert_eq!(store.verify("qwen3").unwrap(), true);
        assert_eq!(
            store.file_hash("qwen3", "config.json").unwrap(),
            Some(sha256_hex(b"{\"model_type\":\"qwen3\"}"))
        );
        // Corrupt one byte: verification must fail.
        let weights = root.join("qwen3").join("model.safetensors");
        fs::write(&weights, vec![9u8, 2, 3, 4]).unwrap();
        assert_eq!(store.verify("qwen3").unwrap(), false);
        assert_eq!(store.inspect("qwen3").unwrap().verified, false);
        // Wrong size is also rejected.
        fs::write(&weights, vec![9u8, 2, 3, 4, 5]).unwrap();
        assert_eq!(store.verify("qwen3").unwrap(), false);
        store.remove("qwen3").unwrap();
        assert!(store.list().is_empty());
        assert!(matches!(store.remove("qwen3"), Err(StoreError::NotFound(_))));
        assert!(matches!(store.inspect("qwen3"), Err(StoreError::NotFound(_))));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn store_rejects_traversal_duplicates_and_empty_installs() {
        let root = temp_root("reject");
        let store = FileModelStore::new(&root);
        assert!(matches!(store.install("../evil", "r", &[("a".into(), vec![1])]), Err(StoreError::InvalidName(_))));
        assert!(matches!(store.install("qwen3", "r", &[]), Err(StoreError::Storage(_))));
        assert!(matches!(
            store.install("qwen3", "r", &[("../a".into(), vec![1])]),
            Err(StoreError::InvalidName(_))
        ));
        assert!(matches!(
            store.install("qwen3", "r", &[("a".into(), vec![1]), ("a".into(), vec![2])]),
            Err(StoreError::InvalidName(_))
        ));
        assert!(matches!(store.verify("../x"), Err(StoreError::InvalidName(_))));
        assert!(matches!(store.file_hash("qwen3", "a/b"), Err(StoreError::InvalidName(_))));
        let _ = fs::remove_dir_all(&root);
    }
}
