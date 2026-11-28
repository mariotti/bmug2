# gui-photo-exit

Tauri GUI for [photo-exit](../docs/PROJECT_photo-exit.md) — the
"I want OUT of iCloud / Google Photos" migration tool. Separate
app from the main bmug2 backup GUI; shares the shell backend + the
[exif-scan](../exif-scan/) crate for scanning.

This directory is the **scaffold**: compiles, launches, exposes a
`scan_directory` Tauri command, shows the raw NDJSON output in a
`<pre>` block. The actual confidence-report UI lands in follow-up
PRs. Nothing on-disk is modified — read-only.

## Dev

```sh
# from this directory
npm install
npm run tauri dev
```

The scanner binary (`bmug2-exif-scan`) does not need to be built
or installed first — Phase 1's `gui-photo-exit/src-tauri` links
the scanner as a Rust library via a `path = "../../exif-scan"`
dependency, so `cargo build` is enough.

## Test

```sh
npm test                                              # vitest (TS)
cargo test --manifest-path src-tauri/Cargo.toml       # rust side
```

## Naming

"photo-exit" is a working label — not a product name. See decision #2
in `docs/PROJECT_photo-exit.md`.
