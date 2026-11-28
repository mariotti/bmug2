use exif_scan::{scan_dir_to_records, PhotoRecord};
use serde::Serialize;

/// Response shape sent back to the frontend. Mirrors what
/// `bmug2-exif-scan` emits to NDJSON, but as one envelope so the TS
/// side doesn't have to parse line-by-line. Phase 1 returns every
/// record at once; Phase 2 will stream progress via Tauri events.
#[derive(Debug, Serialize)]
pub struct ScanResponse {
    pub records: Vec<PhotoRecord>,
    /// Convenience total so the UI can show "N photos" without
    /// counting records after deserialization.
    pub total: usize,
}

#[tauri::command]
pub fn scan_directory(path: String) -> Result<ScanResponse, String> {
    if path.is_empty() {
        return Err("empty directory path".into());
    }
    let records = scan_dir_to_records(&path);
    let total = records.len();
    Ok(ScanResponse { records, total })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn empty_path_errors() {
        let err = scan_directory(String::new()).unwrap_err();
        assert!(err.contains("empty"), "unexpected error: {}", err);
    }

    #[test]
    fn scan_of_empty_dir_returns_empty_response() {
        let dir = tempfile::tempdir().unwrap();
        let out = scan_directory(dir.path().to_string_lossy().into_owned()).unwrap();
        assert_eq!(out.total, 0);
        assert!(out.records.is_empty());
    }

    #[test]
    fn scan_counts_photo_records_and_skips_non_photos() {
        let dir = tempfile::tempdir().unwrap();
        for (name, body) in [
            ("a.jpg", &b"fake"[..]),
            ("b.heic", &b"fake"[..]),
            ("c.txt", &b"not a photo"[..]),
        ] {
            let mut f = std::fs::File::create(dir.path().join(name)).unwrap();
            f.write_all(body).unwrap();
        }
        let out = scan_directory(dir.path().to_string_lossy().into_owned()).unwrap();
        assert_eq!(out.total, 2);
        assert_eq!(out.records.len(), 2);
    }

    #[test]
    fn scan_of_missing_dir_returns_empty_not_error() {
        // Same tolerance as the library: a missing root is "empty tree",
        // not an error. GUI surfaces "0 photos" which the user can read.
        let out = scan_directory("/definitely/not/a/path/at/all".to_string()).unwrap();
        assert_eq!(out.total, 0);
    }
}
