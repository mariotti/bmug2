import { describe, it, expect } from "vitest";
import { aggregate, formatBytes, type PhotoRecord } from "./report";

const base = (overrides: Partial<PhotoRecord>): PhotoRecord => ({
  path: "/x.jpg",
  size_bytes: 100,
  format: "JPEG",
  class: "derivative",
  parse_status: "ok",
  takeout_sidecar_present: false,
  ...overrides,
});

describe("aggregate", () => {
  it("returns zeros + null date range for an empty library", () => {
    const r = aggregate([]);
    expect(r.totalCount).toBe(0);
    expect(r.totalBytes).toBe(0);
    expect(r.byParseStatus).toEqual({ ok: 0, no_exif: 0, parse_error: 0 });
    expect(r.byFormat).toEqual({});
    expect(r.cameras).toEqual({});
    expect(r.dateRange).toBeNull();
    expect(r.gpsCount).toBe(0);
    expect(r.takeoutSidecarCount).toBe(0);
    expect(r.parseErrors).toEqual([]);
  });

  it("counts parse statuses and formats and sums bytes", () => {
    const r = aggregate([
      base({ size_bytes: 100, format: "JPEG", parse_status: "ok" }),
      base({ size_bytes: 200, format: "HEIC", parse_status: "ok" }),
      base({ size_bytes: 50, format: "JPEG", parse_status: "no_exif" }),
      base({ size_bytes: 25, format: "PNG", parse_status: "parse_error", error: "bad header" }),
    ]);
    expect(r.totalCount).toBe(4);
    expect(r.totalBytes).toBe(375);
    expect(r.byParseStatus).toEqual({ ok: 2, no_exif: 1, parse_error: 1 });
    expect(r.byFormat).toEqual({ JPEG: 2, HEIC: 1, PNG: 1 });
  });

  it("derives date range from exif.date_taken + counts without-date records", () => {
    const r = aggregate([
      base({ exif: { date_taken: "2024:03:15 10:00:00", gps_present: false } }),
      base({ exif: { date_taken: "2024:01:01 08:00:00", gps_present: false } }),
      base({ exif: { date_taken: "2024:05:20 18:00:00", gps_present: false } }),
      base({}), // no exif at all
    ]);
    expect(r.dateRange).toEqual({
      earliest: "2024:01:01 08:00:00",
      latest: "2024:05:20 18:00:00",
      withDate: 3,
      withoutDate: 1,
    });
  });

  it("counts gps_present + takeout_sidecar_present independently", () => {
    const r = aggregate([
      base({ exif: { gps_present: true }, takeout_sidecar_present: false }),
      base({ exif: { gps_present: true }, takeout_sidecar_present: true }),
      base({ exif: { gps_present: false }, takeout_sidecar_present: true }),
      base({}),
    ]);
    expect(r.gpsCount).toBe(2);
    expect(r.takeoutSidecarCount).toBe(2);
  });

  it("tallies cameras by camera_make, skipping records without one", () => {
    const r = aggregate([
      base({ exif: { camera_make: "Apple", gps_present: false } }),
      base({ exif: { camera_make: "Apple", gps_present: false } }),
      base({ exif: { camera_make: "Canon", gps_present: false } }),
      base({}),
    ]);
    expect(r.cameras).toEqual({ Apple: 2, Canon: 1 });
  });

  it("collects parse errors with their path and message", () => {
    const r = aggregate([
      base({ path: "/good.jpg" }),
      base({ path: "/bad1.jpg", parse_status: "parse_error", error: "truncated" }),
      base({ path: "/bad2.jpg", parse_status: "parse_error" }),
    ]);
    expect(r.parseErrors).toEqual([
      { path: "/bad1.jpg", error: "truncated" },
      { path: "/bad2.jpg", error: undefined },
    ]);
  });
});

describe("formatBytes", () => {
  it("renders bytes under 1024 with the B suffix and no decimals", () => {
    expect(formatBytes(0)).toBe("0 B");
    expect(formatBytes(512)).toBe("512 B");
    expect(formatBytes(1023)).toBe("1023 B");
  });

  it("switches units at each 1024 boundary", () => {
    expect(formatBytes(1024)).toBe("1.0 KB");
    expect(formatBytes(1024 * 1024)).toBe("1.0 MB");
    expect(formatBytes(1024 * 1024 * 1024)).toBe("1.0 GB");
  });

  it("caps at TB — for terabyte-plus libraries we stop climbing", () => {
    expect(formatBytes(1024 ** 4)).toBe("1.0 TB");
    expect(formatBytes(2 * 1024 ** 5)).toBe("2048.0 TB");
  });

  it("rounds to one decimal for non-round values", () => {
    expect(formatBytes(1536)).toBe("1.5 KB");
    expect(formatBytes(1024 * 1024 * 2 + 1024 * 512)).toBe("2.5 MB");
  });
});
