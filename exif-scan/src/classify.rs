//! Photo classification: originals vs derivatives vs screenshots.
//!
//! Phase 2 of photo-exit (docs/PROJECT_photo-exit.md). The question
//! "do I have my ORIGINALS" is the heart of the migration — someone
//! leaving iCloud or Google Photos wants to know they have the
//! full-fidelity captures, not re-encoded JPEGs or screenshots.
//!
//! Classifier rules (deliberately simple; EXIF-only, no pixel
//! inspection; false positives expected on the edges):
//!
//! - **Original** — the file has a camera_make in EXIF. That's the
//!   strongest signal that something physical actually captured it.
//!
//! - **Screenshot** — no camera_make AND one of:
//!     * filename matches a screenshot convention
//!       (Screen Shot ..., Screenshot_..., etc.)
//!     * format is PNG (iOS/Android/macOS screenshots are PNGs)
//!
//! - **Derivative** — fallback for "no camera_make, not a screenshot".
//!   Covers re-encoded JPEGs (WhatsApp, social media), Takeout-
//!   stripped files that lost their EXIF, scanned documents saved as
//!   JPEG, and anything else that passed through a lossy exporter.
//!
//! - **Unknown** — the scanner couldn't read EXIF at all
//!   (`parse_status == ParseError`). We refuse to guess for these.
//!
//! The classification lives on the scan's PhotoRecord so downstream
//! consumers (shell report, GUI report, future analysis) don't each
//! reimplement the policy.

use serde::Serialize;

use crate::exif::ExifData;
use crate::scan::ParseStatus;

#[derive(Debug, Serialize, PartialEq, Eq, Clone, Copy)]
#[serde(rename_all = "snake_case")]
pub enum PhotoClass {
    Original,
    Derivative,
    Screenshot,
    Unknown,
}

/// Classify a scan record given its parsed EXIF (or None if there
/// was no EXIF), its format, and the file path (needed for the
/// screenshot-filename heuristic).
pub fn classify(
    exif: &Option<ExifData>,
    format: &str,
    path: &str,
    parse_status: &ParseStatus,
) -> PhotoClass {
    if *parse_status == ParseStatus::ParseError {
        return PhotoClass::Unknown;
    }

    let has_camera = exif
        .as_ref()
        .and_then(|e| e.camera_make.as_ref())
        .is_some();

    if has_camera {
        return PhotoClass::Original;
    }

    if filename_suggests_screenshot(path) || format == "PNG" {
        return PhotoClass::Screenshot;
    }

    PhotoClass::Derivative
}

fn filename_suggests_screenshot(path: &str) -> bool {
    // Basename only; case-insensitive prefix match against the
    // conventional labels used by iOS / Android / macOS / Windows
    // screenshot features and the common third-party capture tools.
    let basename = path
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(path)
        .to_ascii_lowercase();
    const PREFIXES: &[&str] = &[
        "screen shot",
        "screenshot",
        "screen-shot",
        "screencap",
        "snipaste_",
        "cleanshot",
    ];
    PREFIXES.iter().any(|p| basename.starts_with(p))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn exif_with_make(make: &str) -> Option<ExifData> {
        Some(ExifData {
            date_taken: None,
            camera_make: Some(make.into()),
            camera_model: None,
            width: None,
            height: None,
            gps_present: false,
            orientation: None,
        })
    }

    #[test]
    fn exif_with_camera_make_classifies_as_original() {
        let c = classify(
            &exif_with_make("Apple"),
            "JPEG",
            "/photos/IMG_0001.jpg",
            &ParseStatus::Ok,
        );
        assert_eq!(c, PhotoClass::Original);
    }

    #[test]
    fn png_without_camera_classifies_as_screenshot() {
        let c = classify(&None, "PNG", "/x/IMG_0001.png", &ParseStatus::NoExif);
        assert_eq!(c, PhotoClass::Screenshot);
    }

    #[test]
    fn jpeg_without_camera_classifies_as_derivative() {
        let c = classify(
            &Some(ExifData::default()),
            "JPEG",
            "/socials/download_12345.jpg",
            &ParseStatus::Ok,
        );
        assert_eq!(c, PhotoClass::Derivative);
    }

    #[test]
    fn screenshot_filename_wins_even_over_jpeg_format() {
        let c = classify(
            &Some(ExifData::default()),
            "JPEG",
            "/caps/Screenshot 2024-11-28 at 10.11.12.jpg",
            &ParseStatus::Ok,
        );
        assert_eq!(c, PhotoClass::Screenshot);
    }

    #[test]
    fn apple_screen_shot_filename_matches() {
        for name in [
            "Screen Shot 2024-11-28 at 10.00.00 AM.png",
            "screen shot alt.png",
            "Screenshot_20241128-101112.jpg",
            "Screenshot 2024-11-28.jpg",
            "screencap_1.png",
            "Snipaste_2024-11-28_10-11-12.png",
            "CleanShot 2024-11-28.png",
        ] {
            let c = classify(&None, "JPEG", &format!("/x/{}", name), &ParseStatus::NoExif);
            assert_eq!(c, PhotoClass::Screenshot, "filename {}", name);
        }
    }

    #[test]
    fn normal_photo_names_do_not_match_screenshot_rule() {
        for name in [
            "IMG_0001.jpg",
            "DSC_00123.jpg",
            "PXL_20241128_101112.jpg",
            "my_vacation.jpg",
        ] {
            // Format JPEG + no camera_make + non-screenshot filename
            // is Derivative, not Screenshot.
            let c = classify(
                &Some(ExifData::default()),
                "JPEG",
                &format!("/x/{}", name),
                &ParseStatus::Ok,
            );
            assert_eq!(c, PhotoClass::Derivative, "filename {}", name);
        }
    }

    #[test]
    fn parse_error_classifies_as_unknown() {
        let c = classify(
            &exif_with_make("Apple"),
            "JPEG",
            "/x.jpg",
            &ParseStatus::ParseError,
        );
        // Even with a would-be camera_make — if parse failed we don't
        // trust the exif struct enough to call it an original.
        assert_eq!(c, PhotoClass::Unknown);
    }

    #[test]
    fn no_exif_jpeg_without_screenshot_filename_is_derivative() {
        let c = classify(&None, "JPEG", "/exports/photo.jpg", &ParseStatus::NoExif);
        assert_eq!(c, PhotoClass::Derivative);
    }

    #[test]
    fn exif_data_present_but_camera_make_missing_still_counts_as_derivative() {
        // Some converters preserve partial EXIF (dates, dimensions)
        // but lose the Make/Model tags. Without a camera identity we
        // can't honestly call it an original.
        let partial = Some(ExifData {
            date_taken: Some("2024:03:15 10:00:00".into()),
            camera_make: None,
            camera_model: None,
            width: Some(1920),
            height: Some(1080),
            gps_present: false,
            orientation: None,
        });
        let c = classify(&partial, "JPEG", "/x/converted.jpg", &ParseStatus::Ok);
        assert_eq!(c, PhotoClass::Derivative);
    }

    #[test]
    fn classification_serializes_as_snake_case() {
        assert_eq!(
            serde_json::to_string(&PhotoClass::Original).unwrap(),
            "\"original\""
        );
        assert_eq!(
            serde_json::to_string(&PhotoClass::Derivative).unwrap(),
            "\"derivative\""
        );
        assert_eq!(
            serde_json::to_string(&PhotoClass::Screenshot).unwrap(),
            "\"screenshot\""
        );
        assert_eq!(
            serde_json::to_string(&PhotoClass::Unknown).unwrap(),
            "\"unknown\""
        );
    }
}
