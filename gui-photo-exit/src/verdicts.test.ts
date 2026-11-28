import { describe, it, expect } from "vitest";
import { computeVerdicts } from "./verdicts";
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

describe("overview verdict", () => {
  it("warns when no photos were found at all", () => {
    const v = computeVerdicts(aggregate([]));
    expect(v.overview.tone).toBe("warn");
    expect(v.overview.text).toMatch(/No photos found/);
  });

  it("buckets library size descriptively", () => {
    const small = computeVerdicts(aggregate(Array(10).fill(0).map(() => base({}))));
    expect(small.overview.text).toMatch(/small/);
    const bulk = computeVerdicts(aggregate(Array(10_000).fill(0).map(() => base({}))));
    expect(bulk.overview.text).toMatch(/typical iPhone-user bulk/);
    const huge = computeVerdicts(aggregate(Array(150_000).fill(0).map(() => base({}))));
    expect(huge.overview.text).toMatch(/huge archive/);
  });
});

describe("parseStatus verdict", () => {
  it("is 'good' when every file parsed cleanly", () => {
    const v = computeVerdicts(aggregate([
      base({ parse_status: "ok" }),
      base({ parse_status: "ok" }),
    ]));
    expect(v.parseStatus.tone).toBe("good");
    expect(v.parseStatus.text).toMatch(/Every file parsed cleanly/);
  });

  it("is 'warn' when any file failed to parse", () => {
    const v = computeVerdicts(aggregate([
      base({ parse_status: "ok" }),
      base({ parse_status: "parse_error", error: "bad" }),
    ]));
    expect(v.parseStatus.tone).toBe("warn");
    expect(v.parseStatus.text).toMatch(/1 file failed to parse/);
  });

  it("is 'neutral' for high no_exif when Takeout sidecars are present", () => {
    const records: PhotoRecord[] = [];
    for (let i = 0; i < 7; i++) records.push(base({ parse_status: "no_exif", takeout_sidecar_present: true }));
    for (let i = 0; i < 3; i++) records.push(base({ parse_status: "ok", takeout_sidecar_present: true }));
    const v = computeVerdicts(aggregate(records));
    expect(v.parseStatus.tone).toBe("neutral");
    expect(v.parseStatus.text).toMatch(/expected for Google Takeout/);
  });

  it("is 'warn' for high no_exif without Takeout sidecars", () => {
    const records: PhotoRecord[] = [];
    for (let i = 0; i < 7; i++) records.push(base({ parse_status: "no_exif" }));
    for (let i = 0; i < 3; i++) records.push(base({ parse_status: "ok" }));
    const v = computeVerdicts(aggregate(records));
    expect(v.parseStatus.tone).toBe("warn");
    expect(v.parseStatus.text).toMatch(/lossy export/);
  });
});

describe("formats verdict", () => {
  it("calls out a dominant format when one covers >80%", () => {
    const records: PhotoRecord[] = Array(9).fill(0).map(() => base({ format: "JPEG" }));
    records.push(base({ format: "HEIC" }));
    const v = computeVerdicts(aggregate(records));
    expect(v.formats.text).toMatch(/Mostly JPEG/);
  });

  it("flags HEIC-heavy libraries", () => {
    const records: PhotoRecord[] = Array(8).fill(0).map(() => base({ format: "HEIC" }));
    records.push(base({ format: "JPEG" }));
    records.push(base({ format: "JPEG" }));
    const v = computeVerdicts(aggregate(records));
    expect(v.formats.text).toMatch(/HEIC-heavy/);
  });

  it("notes the presence of RAW originals", () => {
    const v = computeVerdicts(aggregate([
      base({ format: "JPEG" }),
      base({ format: "RAW" }),
    ]));
    expect(v.formats.text).toMatch(/RAW originals/);
  });
});

describe("cameras verdict", () => {
  it("warns when no camera EXIF exists on any file", () => {
    const v = computeVerdicts(aggregate([base({}), base({})]));
    expect(v.cameras.tone).toBe("warn");
    expect(v.cameras.text).toMatch(/No camera EXIF/);
  });

  it("names the single device when there's just one", () => {
    const v = computeVerdicts(aggregate([
      base({ exif: { camera_make: "Apple", gps_present: false } }),
      base({ exif: { camera_make: "Apple", gps_present: false } }),
    ]));
    expect(v.cameras.text).toMatch(/Single capture device \(Apple\)/);
  });

  it("explains multi-device libraries", () => {
    const v = computeVerdicts(aggregate([
      base({ exif: { camera_make: "Apple", gps_present: false } }),
      base({ exif: { camera_make: "Canon", gps_present: false } }),
      base({ exif: { camera_make: "Nikon", gps_present: false } }),
    ]));
    expect(v.cameras.text).toMatch(/3 capture devices/);
  });
});

describe("chronology verdict", () => {
  it("warns when nothing is dated", () => {
    const v = computeVerdicts(aggregate([base({})]));
    expect(v.chronology.tone).toBe("warn");
    expect(v.chronology.text).toMatch(/can't be verified/);
  });

  it("is 'good' when span looks coherent and >85% have dates", () => {
    const v = computeVerdicts(aggregate([
      base({ exif: { date_taken: "2019:01:01 10:00:00", gps_present: false } }),
      base({ exif: { date_taken: "2024:12:31 10:00:00", gps_present: false } }),
    ]));
    expect(v.chronology.tone).toBe("good");
    expect(v.chronology.text).toMatch(/Spans 5 years/);
  });

  it("warns when >15% have no date-taken", () => {
    const records: PhotoRecord[] = [];
    for (let i = 0; i < 2; i++) {
      records.push(base({ exif: { date_taken: "2024:03:15 10:00:00", gps_present: false } }));
    }
    for (let i = 0; i < 3; i++) records.push(base({})); // no date
    const v = computeVerdicts(aggregate(records));
    expect(v.chronology.tone).toBe("warn");
    expect(v.chronology.text).toMatch(/have no date-taken/);
  });
});

describe("gpsTakeout verdict", () => {
  it("highlights majority-GPS libraries as privacy-relevant", () => {
    const records: PhotoRecord[] = [];
    for (let i = 0; i < 8; i++) records.push(base({ exif: { gps_present: true } }));
    for (let i = 0; i < 2; i++) records.push(base({}));
    const v = computeVerdicts(aggregate(records));
    expect(v.gpsTakeout.text).toMatch(/if you upload these anywhere/);
  });

  it("notes Takeout sidecars when any are present", () => {
    const v = computeVerdicts(aggregate([
      base({ takeout_sidecar_present: true }),
      base({}),
    ]));
    expect(v.gpsTakeout.text).toMatch(/Google Takeout export/);
  });
});

describe("classification verdict", () => {
  it("is 'good' when 80%+ are originals", () => {
    const records: PhotoRecord[] = [];
    for (let i = 0; i < 9; i++) records.push(base({ class: "original" }));
    records.push(base({ class: "derivative" }));
    const v = computeVerdicts(aggregate(records));
    expect(v.classification.tone).toBe("good");
    expect(v.classification.text).toMatch(/90% are originals/);
  });

  it("is 'neutral' for a mixed library (40-80% originals)", () => {
    const records: PhotoRecord[] = [];
    for (let i = 0; i < 6; i++) records.push(base({ class: "original" }));
    for (let i = 0; i < 4; i++) records.push(base({ class: "derivative" }));
    const v = computeVerdicts(aggregate(records));
    expect(v.classification.tone).toBe("neutral");
    expect(v.classification.text).toMatch(/60% originals, 40% derivatives/);
  });

  it("is 'warn' when there are NO originals in the library", () => {
    const v = computeVerdicts(aggregate([
      base({ class: "derivative" }),
      base({ class: "screenshot" }),
    ]));
    expect(v.classification.tone).toBe("warn");
    expect(v.classification.text).toMatch(/No originals/);
  });

  it("is 'warn' for a mostly-derivatives library and names screenshots + unknowns", () => {
    const records: PhotoRecord[] = [];
    for (let i = 0; i < 2; i++) records.push(base({ class: "original" }));
    for (let i = 0; i < 6; i++) records.push(base({ class: "derivative" }));
    records.push(base({ class: "screenshot" }));
    records.push(base({ class: "unknown" }));
    const v = computeVerdicts(aggregate(records));
    expect(v.classification.tone).toBe("warn");
    expect(v.classification.text).toMatch(/Mostly derivatives/);
    expect(v.classification.text).toMatch(/1 screenshot/);
    expect(v.classification.text).toMatch(/1 unclassifiable/);
  });

  it("returns an empty verdict for an empty library (overview handles that)", () => {
    const v = computeVerdicts(aggregate([]));
    expect(v.classification.text).toBe("");
  });
});

describe("issues verdict", () => {
  it("is 'good' when there are no parse errors", () => {
    const v = computeVerdicts(aggregate([base({})]));
    expect(v.issues.tone).toBe("good");
    expect(v.issues.text).toMatch(/Nothing to investigate/);
  });

  it("is 'warn' when there are parse errors", () => {
    const v = computeVerdicts(aggregate([
      base({ parse_status: "parse_error", error: "bad" }),
      base({ parse_status: "parse_error", error: "bad" }),
    ]));
    expect(v.issues.tone).toBe("warn");
    expect(v.issues.text).toMatch(/2 files need/);
  });
});
