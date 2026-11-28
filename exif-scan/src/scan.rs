use std::fs;
use std::io::{self, Write};
use std::path::Path;

use serde::Serialize;
use walkdir::WalkDir;

use crate::classify::{classify, PhotoClass};
use crate::exif::{parse_exif, ExifData, ExifParseError};
use crate::takeout::{read_sidecar, SidecarData};

#[derive(Debug, Serialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ParseStatus {
    Ok,
    NoExif,
    ParseError,
}

#[derive(Debug, Serialize)]
pub struct PhotoRecord {
    pub path: String,
    pub size_bytes: u64,
    pub format: String,
    /// Phase 2 classifier output: original / derivative / screenshot /
    /// unknown. Always present (not Option) so downstream aggregators
    /// can bucket every record unconditionally.
    pub class: PhotoClass,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exif: Option<ExifData>,
    pub parse_status: ParseStatus,
    /// Always present (unlike other optional fields) so downstream
    /// aggregators can count "from-Takeout-export" photos without a
    /// conditional. True when a sidecar file was found next to this
    /// photo — regardless of whether its contents were useful.
    pub takeout_sidecar_present: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

pub fn scan_dir<W: Write>(dir: &str, out: &mut W) -> io::Result<()> {
    for record in scan_dir_to_records(dir) {
        let json = serde_json::to_string(&record)
            .expect("PhotoRecord is always JSON-serializable");
        writeln!(out, "{}", json)?;
    }
    Ok(())
}

/// Walks `dir` recursively and collects one PhotoRecord per photo.
/// Same filtering and merge semantics as `scan_dir`; returns in-memory
/// records instead of writing NDJSON. The GUI uses this directly to
/// avoid a serialize/parse round-trip through stdout.
pub fn scan_dir_to_records(dir: &str) -> Vec<PhotoRecord> {
    let mut records = Vec::new();
    for entry in WalkDir::new(dir)
        .follow_links(false)
        .into_iter()
        .filter_map(|e| e.ok())
    {
        if !entry.file_type().is_file() {
            continue;
        }
        let path = entry.path();
        let Some(format) = detect_format(path) else {
            continue;
        };
        let Ok(meta) = fs::metadata(path) else {
            continue;
        };
        records.push(build_record(path, &format, meta.len()));
    }
    records
}

fn detect_format(path: &Path) -> Option<String> {
    let ext = path.extension()?.to_str()?.to_ascii_lowercase();
    match ext.as_str() {
        "jpg" | "jpeg" => Some("JPEG".into()),
        "heic" | "heif" => Some("HEIC".into()),
        "png" => Some("PNG".into()),
        "tiff" | "tif" => Some("TIFF".into()),
        "dng" | "arw" | "cr2" | "cr3" | "nef" | "raf" | "orf" | "rw2" => Some("RAW".into()),
        _ => None,
    }
}

fn build_record(path: &Path, format: &str, size: u64) -> PhotoRecord {
    let (mut exif, status, error) = match parse_exif(path) {
        Ok(data) => (Some(data), ParseStatus::Ok, None),
        Err(ExifParseError::NotFound) => (None, ParseStatus::NoExif, None),
        Err(e) => (None, ParseStatus::ParseError, Some(e.to_string())),
    };

    let sidecar = read_sidecar(path);
    let sidecar_present = sidecar.is_some();
    if let Some(data) = sidecar {
        exif = Some(merge_sidecar_into_exif(exif, data));
    }

    let path_str = path.to_string_lossy().into_owned();
    let class = classify(&exif, format, &path_str, &status);

    PhotoRecord {
        path: path_str,
        size_bytes: size,
        format: format.to_string(),
        class,
        exif,
        parse_status: status,
        takeout_sidecar_present: sidecar_present,
        error,
    }
}

/// Merge policy: EXIF wins. The sidecar only fills fields EXIF didn't
/// provide. GPS is OR'd — a sidecar reporting GPS counts even if the
/// EXIF side didn't. `parse_status` is NOT modified by sidecar presence:
/// it reflects the state of the file's own EXIF segment. The aggregator
/// gets a separate `takeout_sidecar_present` boolean to count "would be
/// unreadable without the sidecar" cases independently.
fn merge_sidecar_into_exif(exif: Option<ExifData>, sidecar: SidecarData) -> ExifData {
    let mut merged = exif.unwrap_or_default();
    if merged.date_taken.is_none() {
        merged.date_taken = sidecar.date_taken;
    }
    if sidecar.gps_present {
        merged.gps_present = true;
    }
    merged
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    #[test]
    fn detect_format_covers_common_extensions() {
        for (ext, expect) in [
            ("JPG", "JPEG"),
            ("jpeg", "JPEG"),
            ("heic", "HEIC"),
            ("HEIF", "HEIC"),
            ("png", "PNG"),
            ("tiff", "TIFF"),
            ("tif", "TIFF"),
            ("DNG", "RAW"),
            ("cr2", "RAW"),
            ("nef", "RAW"),
        ] {
            let p = PathBuf::from(format!("/some/file.{}", ext));
            assert_eq!(
                detect_format(&p).as_deref(),
                Some(expect),
                "ext {} should map to {}",
                ext,
                expect
            );
        }
    }

    #[test]
    fn detect_format_rejects_non_photo_extensions() {
        for ext in ["txt", "mp4", "mov", "pdf", "md", "DS_Store", ""] {
            let p = PathBuf::from(format!("/some/file.{}", ext));
            assert_eq!(
                detect_format(&p),
                None,
                "ext {} must not be classified as a photo",
                ext
            );
        }
    }

    #[test]
    fn detect_format_rejects_no_extension() {
        assert_eq!(detect_format(Path::new("/some/file")), None);
    }

    #[test]
    fn build_record_corrupted_jpeg_marks_parse_error() {
        let tmp = tempfile::NamedTempFile::new().unwrap();
        std::fs::write(tmp.path(), b"not a real jpeg").unwrap();
        let record = build_record(tmp.path(), "JPEG", 15);
        assert_eq!(record.parse_status, ParseStatus::ParseError);
        assert!(record.exif.is_none());
        assert!(record.error.is_some(), "parse_error record must carry an error message");
    }

    #[test]
    fn scan_dir_emits_one_line_per_photo_and_skips_non_photos() {
        let tmp = tempfile::tempdir().unwrap();
        std::fs::write(tmp.path().join("a.jpg"), b"not a real jpeg").unwrap();
        std::fs::write(tmp.path().join("b.heic"), b"not a real heic").unwrap();
        std::fs::write(tmp.path().join("c.txt"), b"a text file").unwrap();
        std::fs::write(tmp.path().join("README.md"), b"# docs").unwrap();
        // nested directory with another photo and a non-photo
        std::fs::create_dir(tmp.path().join("nested")).unwrap();
        std::fs::write(tmp.path().join("nested/d.png"), b"not a real png").unwrap();
        std::fs::write(tmp.path().join("nested/e.mp4"), b"not a real video").unwrap();

        let mut out = Vec::new();
        scan_dir(tmp.path().to_str().unwrap(), &mut out).unwrap();
        let text = String::from_utf8(out).unwrap();
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(lines.len(), 3, "expected 3 photo records, got {:?}", lines);

        let mut formats = std::collections::HashSet::new();
        for line in lines {
            let v: serde_json::Value = serde_json::from_str(line).unwrap();
            formats.insert(v["format"].as_str().unwrap().to_string());
            assert_eq!(
                v["parse_status"].as_str().unwrap(),
                "parse_error",
                "fake payloads should all fail to parse: {}",
                line
            );
        }
        assert_eq!(
            formats,
            ["JPEG", "HEIC", "PNG"]
                .iter()
                .map(|s| s.to_string())
                .collect()
        );
    }

    #[test]
    fn scan_dir_on_empty_dir_emits_nothing() {
        let tmp = tempfile::tempdir().unwrap();
        let mut out = Vec::new();
        scan_dir(tmp.path().to_str().unwrap(), &mut out).unwrap();
        assert!(out.is_empty());
    }

    #[test]
    fn scan_dir_on_missing_dir_emits_nothing_and_does_not_error() {
        // walkdir surfaces the error as a filtered iterator item; filter_map(Ok)
        // means scan_dir treats a missing root as "empty tree". Confirming that
        // behavior is intentional and documented by the test.
        let mut out = Vec::new();
        scan_dir("/definitely/not/a/real/path/anywhere", &mut out).unwrap();
        assert!(out.is_empty());
    }

    #[test]
    fn build_record_merges_sidecar_when_exif_missing() {
        let dir = tempfile::tempdir().unwrap();
        let photo = dir.path().join("IMG_0001.jpg");
        std::fs::write(&photo, b"not a real jpeg either").unwrap();
        std::fs::write(
            dir.path().join("IMG_0001.jpg.json"),
            br#"{"photoTakenTime":{"timestamp":"1700000000"},"geoData":{"latitude":45.0,"longitude":9.0}}"#,
        )
        .unwrap();

        let record = build_record(&photo, "JPEG", 23);
        assert!(record.takeout_sidecar_present);
        // parse_status reflects the FILE'S exif, not the sidecar; garbage
        // bytes still mean parse_error at the file level.
        assert_eq!(record.parse_status, ParseStatus::ParseError);
        // But the sidecar's data still landed in the exif struct
        let exif = record.exif.expect("sidecar should have populated exif");
        assert_eq!(exif.date_taken.as_deref(), Some("2023:11:14 22:13:20"));
        assert!(exif.gps_present);
    }

    #[test]
    fn scan_dir_does_not_emit_sidecar_json_files_as_photos() {
        let tmp = tempfile::tempdir().unwrap();
        std::fs::write(tmp.path().join("IMG_0001.jpg"), b"fake").unwrap();
        std::fs::write(
            tmp.path().join("IMG_0001.jpg.json"),
            br#"{"photoTakenTime":{"timestamp":"1700000000"}}"#,
        )
        .unwrap();

        let mut out = Vec::new();
        scan_dir(tmp.path().to_str().unwrap(), &mut out).unwrap();
        let text = String::from_utf8(out).unwrap();
        let lines: Vec<&str> = text.lines().collect();
        // Exactly one record — the photo. The .json file has extension
        // "json", not a photo extension, so detect_format filters it out.
        assert_eq!(lines.len(), 1);
        let v: serde_json::Value = serde_json::from_str(lines[0]).unwrap();
        assert!(v["path"].as_str().unwrap().ends_with("IMG_0001.jpg"));
        assert_eq!(v["takeout_sidecar_present"], true);
    }

    #[test]
    fn scan_dir_sets_sidecar_present_false_when_no_sidecar() {
        let tmp = tempfile::tempdir().unwrap();
        std::fs::write(tmp.path().join("plain.jpg"), b"fake").unwrap();
        let mut out = Vec::new();
        scan_dir(tmp.path().to_str().unwrap(), &mut out).unwrap();
        let v: serde_json::Value =
            serde_json::from_str(String::from_utf8(out).unwrap().trim_end()).unwrap();
        assert_eq!(v["takeout_sidecar_present"], false);
    }

    // --- Real-EXIF integration test --------------------------------------
    //
    // Closes the "integration against a real EXIF file is deferred to a
    // follow-up PR" gap from the exif-scan crate's first merge (#245).
    //
    // Approach: hand-construct a minimal valid TIFF with an EXIF IFD0
    // carrying Make / Model / DateTime, write it to a tempdir with a
    // ".tiff" extension, scan, assert the scanner surfaces the exact
    // field values. TIFF (not JPEG) because a minimal TIFF is just a
    // header + IFD; a minimal parseable JPEG would also need SOF / DQT /
    // DHT / SOS / entropy-coded data, which is far more boilerplate for
    // no additional coverage. The EXIF-parsing path is identical.

    fn minimal_tiff_with_make_model_date() -> Vec<u8> {
        // Byte layout documented alongside each push_* call. All offsets
        // are from the start of the TIFF header (which in a bare TIFF
        // file is also the start of the file).
        let mut bytes = Vec::new();
        // TIFF header (8 bytes)
        bytes.extend_from_slice(b"II"); // little-endian
        bytes.extend_from_slice(&[0x2A, 0x00]); // magic 0x002A
        bytes.extend_from_slice(&[0x08, 0x00, 0x00, 0x00]); // IFD0 at offset 8

        // IFD0 at offset 8: entry count = 3 (2 bytes)
        bytes.extend_from_slice(&[0x03, 0x00]);

        // Each entry is 12 bytes: tag(2) type(2) count(4) value_or_offset(4).
        // Strings longer than 4 bytes live outside the entry and the
        // last 4 bytes hold the offset to where the string is.
        //
        // Make (tag 0x010F, ASCII, "Apple\0" = 6 bytes), string at offset 50
        bytes.extend_from_slice(&[0x0F, 0x01]); // tag
        bytes.extend_from_slice(&[0x02, 0x00]); // type ASCII
        bytes.extend_from_slice(&[0x06, 0x00, 0x00, 0x00]); // count
        bytes.extend_from_slice(&[0x32, 0x00, 0x00, 0x00]); // offset 50

        // Model (tag 0x0110, ASCII, "Test\0" = 5 bytes), string at offset 56
        bytes.extend_from_slice(&[0x10, 0x01]);
        bytes.extend_from_slice(&[0x02, 0x00]);
        bytes.extend_from_slice(&[0x05, 0x00, 0x00, 0x00]);
        bytes.extend_from_slice(&[0x38, 0x00, 0x00, 0x00]); // offset 56

        // DateTime (tag 0x0132, ASCII, "2024:03:15 10:00:00\0" = 20 bytes),
        // string at offset 61
        bytes.extend_from_slice(&[0x32, 0x01]);
        bytes.extend_from_slice(&[0x02, 0x00]);
        bytes.extend_from_slice(&[0x14, 0x00, 0x00, 0x00]);
        bytes.extend_from_slice(&[0x3D, 0x00, 0x00, 0x00]); // offset 61

        // Next IFD offset = 0 (4 bytes)
        bytes.extend_from_slice(&[0x00, 0x00, 0x00, 0x00]);

        // String values, in order, starting at offset 50
        bytes.extend_from_slice(b"Apple\0"); // 6 bytes
        bytes.extend_from_slice(b"Test\0"); // 5 bytes
        bytes.extend_from_slice(b"2024:03:15 10:00:00\0"); // 20 bytes

        debug_assert_eq!(bytes.len(), 81, "minimal TIFF fixture must be 81 bytes");
        bytes
    }

    #[test]
    fn scan_record_carries_class_field_set_by_classifier() {
        let dir = tempfile::tempdir().unwrap();
        // Garbage bytes under a PNG extension -> parse_error at
        // file level, but the classifier short-circuits
        // ParseError to Unknown before checking format.
        std::fs::write(dir.path().join("Screen Shot 2024.png"), b"not a png").unwrap();
        let mut out = Vec::new();
        scan_dir(dir.path().to_str().unwrap(), &mut out).unwrap();
        let text = String::from_utf8(out).unwrap();
        let v: serde_json::Value = serde_json::from_str(text.trim_end()).unwrap();
        assert_eq!(v["parse_status"], "parse_error");
        assert_eq!(v["class"], "unknown", "parse errors must classify as unknown");
    }

    #[test]
    fn scan_extracts_real_exif_make_model_and_date_from_a_minimal_tiff() {
        let tmp = tempfile::tempdir().unwrap();
        let photo = tmp.path().join("fixture.tiff");
        std::fs::write(&photo, minimal_tiff_with_make_model_date()).unwrap();

        let mut out = Vec::new();
        scan_dir(tmp.path().to_str().unwrap(), &mut out).unwrap();
        let text = String::from_utf8(out).unwrap();
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(lines.len(), 1, "expected exactly one record, got {:?}", lines);

        let v: serde_json::Value = serde_json::from_str(lines[0]).unwrap();
        assert_eq!(v["format"], "TIFF");
        assert_eq!(v["parse_status"], "ok");
        let exif = &v["exif"];
        assert_eq!(exif["camera_make"], "Apple", "camera_make: {}", lines[0]);
        assert_eq!(exif["camera_model"], "Test", "camera_model: {}", lines[0]);
        assert_eq!(
            exif["date_taken"], "2024:03:15 10:00:00",
            "date_taken: {}",
            lines[0]
        );
        assert_eq!(exif["gps_present"], false);
        // Full EXIF with camera_make -> Original classification
        assert_eq!(v["class"], "original");
    }
}
