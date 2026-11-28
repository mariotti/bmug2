use std::fs;
use std::path::PathBuf;

/// Write `content` to `path`. The TS side already prompted the user
/// via the save dialog, so a direct write here is honest - we don't
/// second-guess the destination. Returns a user-facing message on
/// failure (file-system error, permission denied).
#[tauri::command]
pub fn export_file(path: String, content: String) -> Result<(), String> {
    if path.is_empty() {
        return Err("empty destination path".into());
    }
    let p = PathBuf::from(&path);
    fs::write(&p, content).map_err(|e| format!("could not write {}: {}", path, e))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_path_errors() {
        let err = export_file(String::new(), "x".into()).unwrap_err();
        assert!(err.contains("empty"), "unexpected error: {}", err);
    }

    #[test]
    fn writes_content_to_path() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("out.json");
        export_file(path.to_string_lossy().into_owned(), "hello world".into()).unwrap();
        let read = fs::read_to_string(&path).unwrap();
        assert_eq!(read, "hello world");
    }

    #[test]
    fn overwrites_an_existing_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("out.json");
        fs::write(&path, "old").unwrap();
        export_file(path.to_string_lossy().into_owned(), "new".into()).unwrap();
        assert_eq!(fs::read_to_string(&path).unwrap(), "new");
    }

    #[test]
    fn surfaces_write_error_with_the_path_included() {
        // /nonexistent/dir/file.json has no parent directory - fs::write
        // returns ENOENT, which we wrap with the destination name so the
        // user can see WHICH write failed.
        let err = export_file(
            "/nonexistent-dir-definitely-not-there/out.json".into(),
            "x".into(),
        )
        .unwrap_err();
        assert!(err.contains("/nonexistent-dir"), "err: {}", err);
    }
}
