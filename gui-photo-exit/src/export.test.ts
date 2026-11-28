import { describe, it, expect } from "vitest";
import { toReportJson, toRecordsCsv } from "./export";
import { aggregate, type PhotoRecord } from "./report";

const base = (overrides: Partial<PhotoRecord>): PhotoRecord => ({
  path: "/x.jpg",
  size_bytes: 100,
  format: "JPEG",
  class: "derivative",
  parse_status: "ok",
  takeout_sidecar_present: false,
  ...overrides,
});

describe("toReportJson", () => {
  it("wraps report + records + envelope in a parseable JSON document", () => {
    const records = [base({ path: "/a.jpg" })];
    const report = aggregate(records);
    const json = toReportJson(report, records, "/tmp", new Date("2026-11-28T18:00:00Z"));
    const parsed = JSON.parse(json);
    expect(parsed.generated_at).toBe("2026-11-28T18:00:00.000Z");
    expect(parsed.source_directory).toBe("/tmp");
    expect(parsed.report.totalCount).toBe(1);
    expect(parsed.records[0].path).toBe("/a.jpg");
  });

  it("is pretty-printed (two-space indent) so a human can read it", () => {
    const json = toReportJson(aggregate([]), [], "/tmp", new Date());
    expect(json).toContain("\n  "); // at least one line starts with two spaces
  });
});

describe("toRecordsCsv", () => {
  it("emits a header row and one row per record", () => {
    const csv = toRecordsCsv([
      base({ path: "/a.jpg" }),
      base({ path: "/b.heic", format: "HEIC" }),
    ]);
    const lines = csv.trim().split("\n");
    expect(lines).toHaveLength(3); // header + 2 records
    expect(lines[0]).toMatch(/^path,size_bytes,format/);
  });

  it("emits numbers + booleans as bare literals", () => {
    const csv = toRecordsCsv([
      base({ size_bytes: 12345, exif: { gps_present: true, width: 4032 } }),
    ]);
    expect(csv).toContain(",12345,"); // size_bytes bare
    expect(csv).toContain(",true,"); // gps_present bare
    expect(csv).toContain(",4032,"); // width bare
  });

  it("quotes cells containing commas or quotes per RFC 4180", () => {
    const csv = toRecordsCsv([
      base({ path: "/my photos, 2024/a.jpg" }),
      base({ path: '/weird "name".jpg' }),
    ]);
    expect(csv).toContain('"/my photos, 2024/a.jpg"');
    expect(csv).toContain('"/weird ""name"".jpg"');
  });

  it("leaves optional fields blank instead of writing 'undefined'", () => {
    const csv = toRecordsCsv([base({ path: "/x.jpg" })]);
    const row = csv.trim().split("\n")[1];
    // date_taken, camera_make, camera_model, width, height, gps_present,
    // orientation, error are all undefined on a bare base record
    expect(row).not.toContain("undefined");
    expect(row).not.toContain("null");
  });

  it("round-trips a parse-error record's error message with the correct column", () => {
    const csv = toRecordsCsv([
      base({
        path: "/bad.jpg",
        parse_status: "parse_error",
        error: "unexpected EOF, byte 42",
      }),
    ]);
    const row = csv.trim().split("\n")[1];
    expect(row).toContain("parse_error");
    // the comma in the error message means it MUST be quoted
    expect(row).toContain('"unexpected EOF, byte 42"');
  });

  it("ends with a trailing newline so appending another row is clean", () => {
    expect(toRecordsCsv([])).toBe("path,size_bytes,format,parse_status,takeout_sidecar_present,date_taken,camera_make,camera_model,width,height,gps_present,orientation,error\n");
    expect(toRecordsCsv([base({})]).endsWith("\n")).toBe(true);
  });
});
