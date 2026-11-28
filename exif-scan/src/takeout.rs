//! Google Takeout sidecar reader.
//!
//! Each photo in a Takeout export may be accompanied by a sidecar JSON
//! file carrying fields Google strips from the file itself — notably
//! `photoTakenTime` and `geoData`. Without the sidecar we'd wrongly
//! report "no date" and "no GPS" on photos that actually have both.
//!
//! Two filename conventions are supported, both relative to the photo:
//!
//!   old: IMG_1234.jpg.json
//!   new: IMG_1234.jpg.supplemental-metadata.json  (2024+)
//!
//! Only the fields Phase 1 needs are decoded; everything else is ignored.

use std::path::{Path, PathBuf};

use serde::Deserialize;
use time::macros::format_description;
use time::OffsetDateTime;

#[derive(Debug, Default, PartialEq)]
pub struct SidecarData {
    pub date_taken: Option<String>,
    pub gps_present: bool,
}

/// Locate and parse a Takeout sidecar for `photo_path`, if one exists.
/// Returns `None` if neither sidecar variant is present. Sidecars that
/// exist but can't be read or parsed return an empty `SidecarData`
/// (not an error) — we treat an unreadable sidecar as "no useful
/// supplementary data" rather than failing the scan.
pub fn read_sidecar(photo_path: &Path) -> Option<SidecarData> {
    let sidecar_path = find_sidecar(photo_path)?;
    let Ok(bytes) = std::fs::read(&sidecar_path) else {
        return Some(SidecarData::default());
    };
    let parsed: RawSidecar = match serde_json::from_slice(&bytes) {
        Ok(p) => p,
        Err(_) => return Some(SidecarData::default()),
    };
    Some(SidecarData {
        date_taken: parsed
            .photo_taken_time
            .as_ref()
            .and_then(|t| t.timestamp.as_deref())
            .and_then(parse_unix_timestamp),
        gps_present: parsed.geo_data.as_ref().is_some_and(has_real_coords),
    })
}

fn find_sidecar(photo_path: &Path) -> Option<PathBuf> {
    let mut candidates = Vec::with_capacity(2);
    let file_name = photo_path.file_name()?.to_str()?;
    let parent = photo_path.parent()?;

    // New (2024+) format: <name>.<ext>.supplemental-metadata.json
    candidates.push(parent.join(format!("{}.supplemental-metadata.json", file_name)));
    // Old format: <name>.<ext>.json
    candidates.push(parent.join(format!("{}.json", file_name)));

    candidates.into_iter().find(|p| p.is_file())
}

#[derive(Deserialize)]
struct RawSidecar {
    #[serde(rename = "photoTakenTime")]
    photo_taken_time: Option<RawTime>,
    #[serde(rename = "geoData")]
    geo_data: Option<RawGeo>,
}

#[derive(Deserialize)]
struct RawTime {
    timestamp: Option<String>,
}

#[derive(Deserialize)]
struct RawGeo {
    #[serde(default)]
    latitude: f64,
    #[serde(default)]
    longitude: f64,
}

fn has_real_coords(geo: &RawGeo) -> bool {
    // Takeout writes 0.0/0.0 for photos with no GPS — not Null Island, no
    // tag at all. Treat both-zero as "no GPS" to avoid false positives on
    // the gps_count.
    geo.latitude != 0.0 || geo.longitude != 0.0
}

fn parse_unix_timestamp(raw: &str) -> Option<String> {
    let secs: i64 = raw.parse().ok()?;
    let dt = OffsetDateTime::from_unix_timestamp(secs).ok()?;
    let fmt = format_description!(
        "[year]:[month]:[day] [hour]:[minute]:[second]"
    );
    dt.format(&fmt).ok()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn tempdir() -> tempfile::TempDir {
        tempfile::tempdir().unwrap()
    }

    fn write(path: &Path, bytes: &[u8]) {
        let mut f = std::fs::File::create(path).unwrap();
        f.write_all(bytes).unwrap();
    }

    #[test]
    fn returns_none_when_no_sidecar_exists() {
        let dir = tempdir();
        let photo = dir.path().join("IMG_0001.jpg");
        write(&photo, b"fake");
        assert!(read_sidecar(&photo).is_none());
    }

    #[test]
    fn reads_old_style_sidecar_filename() {
        let dir = tempdir();
        let photo = dir.path().join("IMG_0001.jpg");
        write(&photo, b"fake");
        let sidecar = dir.path().join("IMG_0001.jpg.json");
        write(
            &sidecar,
            br#"{"photoTakenTime":{"timestamp":"1619812345"}}"#,
        );
        let got = read_sidecar(&photo).unwrap();
        // 1619812345 = 2021-04-30 19:52:25 UTC
        assert_eq!(got.date_taken.as_deref(), Some("2021:04:30 19:52:25"));
        assert!(!got.gps_present);
    }

    #[test]
    fn reads_new_style_supplemental_metadata_sidecar() {
        let dir = tempdir();
        let photo = dir.path().join("IMG_0001.heic");
        write(&photo, b"fake");
        let sidecar = dir
            .path()
            .join("IMG_0001.heic.supplemental-metadata.json");
        write(
            &sidecar,
            br#"{"photoTakenTime":{"timestamp":"1700000000"},"geoData":{"latitude":45.0,"longitude":9.0}}"#,
        );
        let got = read_sidecar(&photo).unwrap();
        assert_eq!(got.date_taken.as_deref(), Some("2023:11:14 22:13:20"));
        assert!(got.gps_present);
    }

    #[test]
    fn prefers_new_style_over_old_when_both_present() {
        let dir = tempdir();
        let photo = dir.path().join("IMG_0001.jpg");
        write(&photo, b"fake");
        // Old-style sidecar has one timestamp
        write(
            &dir.path().join("IMG_0001.jpg.json"),
            br#"{"photoTakenTime":{"timestamp":"1"}}"#,
        );
        // New-style sidecar has a different timestamp
        write(
            &dir.path().join("IMG_0001.jpg.supplemental-metadata.json"),
            br#"{"photoTakenTime":{"timestamp":"1700000000"}}"#,
        );
        let got = read_sidecar(&photo).unwrap();
        // New wins
        assert_eq!(got.date_taken.as_deref(), Some("2023:11:14 22:13:20"));
    }

    #[test]
    fn treats_zero_zero_geo_as_no_gps() {
        let dir = tempdir();
        let photo = dir.path().join("IMG_0001.jpg");
        write(&photo, b"fake");
        write(
            &dir.path().join("IMG_0001.jpg.json"),
            br#"{"geoData":{"latitude":0.0,"longitude":0.0}}"#,
        );
        let got = read_sidecar(&photo).unwrap();
        assert!(!got.gps_present, "0.0/0.0 is Takeout's 'no GPS' sentinel");
    }

    #[test]
    fn malformed_sidecar_returns_empty_data_not_error() {
        let dir = tempdir();
        let photo = dir.path().join("IMG_0001.jpg");
        write(&photo, b"fake");
        write(&dir.path().join("IMG_0001.jpg.json"), b"not json at all");
        let got = read_sidecar(&photo).unwrap();
        assert_eq!(got, SidecarData::default());
    }

    #[test]
    fn missing_photo_taken_time_yields_none_date() {
        let dir = tempdir();
        let photo = dir.path().join("IMG_0001.jpg");
        write(&photo, b"fake");
        write(
            &dir.path().join("IMG_0001.jpg.json"),
            br#"{"geoData":{"latitude":1.0,"longitude":2.0}}"#,
        );
        let got = read_sidecar(&photo).unwrap();
        assert!(got.date_taken.is_none());
        assert!(got.gps_present);
    }
}
