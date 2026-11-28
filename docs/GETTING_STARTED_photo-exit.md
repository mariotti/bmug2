# Getting started with bmug2 photo-exit

A one-page walkthrough for the "I want OUT of iCloud / Google
Photos" case. Point photo-exit at a local copy of your photo
library, read the confidence report, decide whether to cancel
your subscription. Read-only — photo-exit never modifies, moves,
or deletes a single file.

For the design goals + roadmap behind this tool, see
[PROJECT_photo-exit.md](PROJECT_photo-exit.md). For the main
bmug2 backup tool (different product), see
[../README.md](../README.md).

## Before you start: get a local copy of your library

photo-exit scans an existing folder on disk — it doesn't pull
from the cloud itself. First, make sure your library is actually
on this machine:

- **macOS Photos / iCloud**: System Settings → Apple Account →
  iCloud → Photos → **Download Originals to this Mac** (not
  "Optimize Mac Storage", which silently keeps downscaled JPEGs
  in place of the originals). Wait for the download to complete
  — can take hours on a large library.
- **Google Photos**: request a Google Takeout export at
  [takeout.google.com](https://takeout.google.com/), choose the
  Photos service, download, extract the ZIP(s). photo-exit reads
  the per-photo `.json` sidecars Takeout drops next to each file.
- **OneDrive / Dropbox / other sync tools**: ensure the sync is
  set to keep local copies (not "online only"), then point
  photo-exit at the sync folder.

## 1. Install (~2 minutes)

Grab the right package from
[Releases](https://github.com/mariotti/bmug2/releases)
(look for `photo-exit-vX.Y.Z` tags; artifact names start with
`bmug2-photo-exit_`):

- **macOS (Apple Silicon)**:
  `bmug2-photo-exit_<version>_aarch64.dmg` → open, drag to
  Applications. First open: right-click → Open to bypass
  Gatekeeper.
- **Ubuntu / Debian**:
  `sudo apt install ./bmug2-photo-exit_<version>_amd64.deb`
- **Fedora / RHEL**:
  `sudo dnf install ./bmug2-photo-exit-<version>-1.x86_64.rpm`
  (GPG-signed; uses the same key as bmug2 — see
  [bmug2-releases.asc](bmug2-releases.asc)).
- **Other Linux**: use the `.AppImage` — no install, `chmod +x`
  and run.

## 2. First scan (~1 minute)

Open **bmug2-photo-exit**. Click **Pick a directory**, navigate
to your library folder (the Takeout extraction, the Photos
library's `Masters/` directory, the OneDrive sync folder, etc.),
and confirm.

photo-exit walks the folder recursively, parses EXIF from every
photo it recognizes (JPEG, HEIC, PNG, TIFF, common RAW formats),
and reads any Google Takeout sidecars it finds. A status line
updates when the scan is done.

## 3. Read the report (~1 minute)

The scan produces one scrollable report answering the five
questions the project cares about:

- **Overview** — how many photos, how many bytes. The "did this
  all come through?" sanity check.
- **Can every photo be read?** — breakdown of `ok` / `no_exif`
  / `parse_error`. A healthy library is mostly `ok`. A small
  `parse_error` count usually means a few corrupted files worth
  investigating by hand (see Issues at the bottom). A large
  `no_exif` count on a Google Takeout export is normal — Google
  strips EXIF from the file and puts it in the sidecar, which
  photo-exit already read.
- **Formats** — JPEG / HEIC / PNG / TIFF / RAW counts. Quick
  sanity: do you have the mix you expected?
- **Cameras** — which devices actually produced these. A
  familiar list means "yes, these are my photos". A surprising
  name might indicate a photo someone else sent you.
- **Chronology** — earliest and latest date-taken + "without
  date" count. If your library spans 2007 to 2024, chronology
  should confirm that. A large "without date" count on a non-
  Takeout library is a red flag — something stripped the dates.
- **GPS & Takeout** — how many photos are GPS-tagged, how many
  had a Takeout sidecar. These are classifier signals for later
  phases.
- **Issues** — paths that failed to parse. If this list is
  empty, the library is fully readable.

## 4. Save a copy (optional)

Two buttons in the report header produce a self-describing
report file for later:

- **Save report (JSON)** — the full summary + every per-photo
  record. Useful as a "before snapshot" when migrating, or to
  diff against a second scan months later.
- **Save photos (CSV)** — one row per photo, opens cleanly in
  Excel / Numbers / pandas. Useful for filtering ("show me every
  photo without a date-taken, so I can tag them").

## Where to go from here

If the report looks healthy — every photo readable, chronology
coherent, formats you expect — you can cancel your cloud
subscription with evidence that nothing was lost. Keep the saved
JSON somewhere safe as a receipt.

If photo-exit surfaced issues, address them before cancelling:
re-download corrupted files from the cloud while you still have
it, re-tag photos that lost their dates, etc. Then re-scan.

## If something goes wrong

- **Scan says 0 photos but the folder has photos**: the folder
  contents might not be local (iCloud "Optimize Mac Storage",
  OneDrive "online only" placeholders). Make sure the files
  physically exist on disk before scanning.
- **Scan hangs on a very large library**: Phase 1 scans
  synchronously; a 100k-photo library may take a minute or two.
  The progress-streaming UX is a Phase 2 improvement.
- **Takeout sidecars not detected**: photo-exit looks for
  `<name>.<ext>.json` or `<name>.<ext>.supplemental-metadata.json`
  next to each photo. If Google's Takeout structure moved them
  elsewhere (some older exports used a different layout), the
  sidecars aren't wired through.
- **Anything else**: open a GitHub issue — the same bug-report
  template as bmug2 applies.
