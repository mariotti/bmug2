// Confidence-report aggregation. Mirrors the shape produced by
// bin/backmeup.photo-report.sh so the two surfaces answer the same
// five questions from docs/PROJECT_photo-exit.md. Pure function —
// no DOM, trivially unit-testable.

export type PhotoClass = "original" | "derivative" | "screenshot" | "unknown";

export type PhotoRecord = {
  path: string;
  size_bytes: number;
  format: string;
  class: PhotoClass;
  exif?: {
    date_taken?: string;
    camera_make?: string;
    camera_model?: string;
    width?: number;
    height?: number;
    gps_present: boolean;
    orientation?: number;
  };
  parse_status: "ok" | "no_exif" | "parse_error";
  takeout_sidecar_present: boolean;
  error?: string;
};

export type Report = {
  totalCount: number;
  totalBytes: number;
  byParseStatus: { ok: number; no_exif: number; parse_error: number };
  byClass: Record<PhotoClass, number>;
  byFormat: Record<string, number>;
  cameras: Record<string, number>;
  dateRange: {
    earliest: string;
    latest: string;
    withDate: number;
    withoutDate: number;
  } | null;
  gpsCount: number;
  takeoutSidecarCount: number;
  parseErrors: { path: string; error?: string }[];
};

export function aggregate(records: PhotoRecord[]): Report {
  const byParseStatus = { ok: 0, no_exif: 0, parse_error: 0 };
  const byClass: Record<PhotoClass, number> = {
    original: 0,
    derivative: 0,
    screenshot: 0,
    unknown: 0,
  };
  const byFormat: Record<string, number> = {};
  const cameras: Record<string, number> = {};
  const parseErrors: { path: string; error?: string }[] = [];
  let totalBytes = 0;
  let gpsCount = 0;
  let takeoutSidecarCount = 0;
  let withDate = 0;
  let earliest: string | null = null;
  let latest: string | null = null;

  for (const r of records) {
    totalBytes += r.size_bytes;
    byParseStatus[r.parse_status]++;
    // Defensive on `class`: older scanner outputs (pre-#PR_B) didn't
    // emit the field. Fall back to "unknown" so a stale backend
    // doesn't crash the renderer.
    byClass[r.class ?? "unknown"]++;
    byFormat[r.format] = (byFormat[r.format] ?? 0) + 1;
    if (r.exif?.camera_make) {
      cameras[r.exif.camera_make] = (cameras[r.exif.camera_make] ?? 0) + 1;
    }
    if (r.exif?.gps_present) gpsCount++;
    if (r.takeout_sidecar_present) takeoutSidecarCount++;
    if (r.parse_status === "parse_error") {
      parseErrors.push({ path: r.path, error: r.error });
    }
    const d = r.exif?.date_taken;
    if (d) {
      withDate++;
      // EXIF date format is "YYYY:MM:DD HH:MM:SS" — lexicographic sort
      // is chronological sort. Same for the Takeout sidecar's formatted
      // date which we emit in the same shape.
      if (earliest === null || d < earliest) earliest = d;
      if (latest === null || d > latest) latest = d;
    }
  }

  return {
    totalCount: records.length,
    totalBytes,
    byParseStatus,
    byClass,
    byFormat,
    cameras,
    dateRange:
      earliest !== null && latest !== null
        ? {
            earliest,
            latest,
            withDate,
            withoutDate: records.length - withDate,
          }
        : null,
    gpsCount,
    takeoutSidecarCount,
    parseErrors,
  };
}

const UNITS = ["B", "KB", "MB", "GB", "TB"];
export function formatBytes(n: number): string {
  if (n < 1024) return `${n} B`;
  let v = n;
  let i = 0;
  while (v >= 1024 && i < UNITS.length - 1) {
    v /= 1024;
    i++;
  }
  // 1 decimal place for anything above KB; feels honest for sizes
  // that aren't round numbers.
  return `${v.toFixed(1)} ${UNITS[i]}`;
}
