// Export formats for the Phase 1 confidence report.
//
// Pure functions - no DOM, no Tauri, trivially unit-testable. The
// UI layer in main.ts handles the save dialog + the Tauri command
// that writes the file.

import type { PhotoRecord, Report } from "./report";

/// Full report bundled as JSON. Includes the aggregated summary, the
/// per-photo records, and a tiny envelope (source_directory,
/// generated_at) so the file is self-describing when a user looks
/// at it months later.
export function toReportJson(
  report: Report,
  records: PhotoRecord[],
  sourceDirectory: string,
  generatedAt: Date = new Date()
): string {
  return JSON.stringify(
    {
      generated_at: generatedAt.toISOString(),
      source_directory: sourceDirectory,
      report,
      records,
    },
    null,
    2
  );
}

const CSV_COLUMNS = [
  "path",
  "size_bytes",
  "format",
  "parse_status",
  "takeout_sidecar_present",
  "date_taken",
  "camera_make",
  "camera_model",
  "width",
  "height",
  "gps_present",
  "orientation",
  "error",
] as const;

/// Per-photo CSV. RFC 4180 quoting: wrap any cell containing a
/// comma / quote / CR / LF in double quotes, escape embedded quotes
/// by doubling. Numbers and booleans are emitted as bare literals.
/// Missing optional fields are blank cells (not "null" or "undefined").
export function toRecordsCsv(records: PhotoRecord[]): string {
  const header = CSV_COLUMNS.join(",");
  const rows = records.map((r) =>
    CSV_COLUMNS.map((col) => csvEscape(cellFor(r, col))).join(",")
  );
  return [header, ...rows].join("\n") + "\n";
}

type Col = (typeof CSV_COLUMNS)[number];

function cellFor(r: PhotoRecord, col: Col): string | number | boolean | undefined {
  switch (col) {
    case "path":
      return r.path;
    case "size_bytes":
      return r.size_bytes;
    case "format":
      return r.format;
    case "parse_status":
      return r.parse_status;
    case "takeout_sidecar_present":
      return r.takeout_sidecar_present;
    case "date_taken":
      return r.exif?.date_taken;
    case "camera_make":
      return r.exif?.camera_make;
    case "camera_model":
      return r.exif?.camera_model;
    case "width":
      return r.exif?.width;
    case "height":
      return r.exif?.height;
    case "gps_present":
      return r.exif?.gps_present;
    case "orientation":
      return r.exif?.orientation;
    case "error":
      return r.error;
  }
}

function csvEscape(v: string | number | boolean | undefined): string {
  if (v === undefined || v === null) return "";
  const s = typeof v === "string" ? v : String(v);
  if (/[",\r\n]/.test(s)) {
    return `"${s.replace(/"/g, '""')}"`;
  }
  return s;
}
