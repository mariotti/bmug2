import { describe, it, expect, vi, beforeEach } from "vitest";

vi.mock("@tauri-apps/api/core", () => ({
  invoke: vi.fn(),
}));
vi.mock("@tauri-apps/plugin-dialog", () => ({
  open: vi.fn(),
}));

import { invoke } from "@tauri-apps/api/core";
import { open } from "@tauri-apps/plugin-dialog";
import { renderInitial, renderReport, wireUp } from "./main";
import { aggregate, type PhotoRecord } from "./report";

describe("renderInitial", () => {
  it("renders the welcome heading, the picker button, and a hidden report section", () => {
    const root = document.createElement("div");
    renderInitial(root);
    expect(root.querySelector("h1")?.textContent).toBe("bmug2 photo-exit");
    expect(root.querySelector<HTMLButtonElement>("#pick-dir")).not.toBeNull();
    expect(root.querySelector<HTMLElement>("#report")?.hidden).toBe(true);
  });
});

describe("renderReport", () => {
  const sample: PhotoRecord[] = [
    {
      path: "/a.jpg",
      size_bytes: 1024 * 1024,
      format: "JPEG",
      parse_status: "ok",
      takeout_sidecar_present: false,
      exif: {
        date_taken: "2024:03:15 10:00:00",
        camera_make: "Apple",
        gps_present: true,
      },
    },
    {
      path: "/b.heic",
      size_bytes: 2 * 1024 * 1024,
      format: "HEIC",
      parse_status: "ok",
      takeout_sidecar_present: true,
      exif: {
        date_taken: "2024:01:01 08:00:00",
        camera_make: "Apple",
        gps_present: false,
      },
    },
    {
      path: "/bad.png",
      size_bytes: 10,
      format: "PNG",
      parse_status: "parse_error",
      takeout_sidecar_present: false,
      error: "bad header",
    },
  ];

  it("includes total count, bytes, format breakdown, cameras, date range, issues", () => {
    const report = aggregate(sample);
    const html = renderReport(report, "/tmp/photos");
    expect(html).toMatch(/Report for <code>\/tmp\/photos<\/code>/);
    expect(html).toMatch(/<strong>3<\/strong> photos/);
    expect(html).toMatch(/<strong>3\.0 MB<\/strong>/);
    expect(html).toMatch(/JPEG/);
    expect(html).toMatch(/HEIC/);
    expect(html).toMatch(/PNG/);
    expect(html).toMatch(/Apple/);
    expect(html).toMatch(/2024:01:01 08:00:00/);
    expect(html).toMatch(/2024:03:15 10:00:00/);
    expect(html).toMatch(/bad\.png/);
    expect(html).toMatch(/bad header/);
  });

  it("uses the empty-state copy when no date-taken was ever found", () => {
    const report = aggregate([
      {
        path: "/x.jpg",
        size_bytes: 1,
        format: "JPEG",
        parse_status: "no_exif",
        takeout_sidecar_present: false,
      },
    ]);
    const html = renderReport(report, "/empty");
    expect(html).toMatch(/No photo in this library carries a date-taken tag/);
  });

  it("uses singular copy for a count of one and plural otherwise", () => {
    const one = aggregate([
      {
        path: "/x.jpg",
        size_bytes: 1,
        format: "JPEG",
        parse_status: "ok",
        takeout_sidecar_present: true,
        exif: { gps_present: true },
      },
    ]);
    const html1 = renderReport(one, "/x");
    expect(html1).toMatch(/<strong>1<\/strong> photo,/);
    expect(html1).toMatch(/1 of 1 photo is GPS-tagged/);
    expect(html1).toMatch(/1 has a Google Takeout sidecar/);

    const two = aggregate([
      {
        path: "/a.jpg",
        size_bytes: 1,
        format: "JPEG",
        parse_status: "ok",
        takeout_sidecar_present: true,
        exif: { gps_present: true },
      },
      {
        path: "/b.jpg",
        size_bytes: 1,
        format: "JPEG",
        parse_status: "ok",
        takeout_sidecar_present: true,
        exif: { gps_present: true },
      },
    ]);
    const html2 = renderReport(two, "/y");
    expect(html2).toMatch(/<strong>2<\/strong> photos,/);
    expect(html2).toMatch(/2 of 2 photos are GPS-tagged/);
    expect(html2).toMatch(/2 have a Google Takeout sidecar/);
  });

  it("escapes HTML in paths and error messages", () => {
    const report = aggregate([
      {
        path: "/<script>alert(1)</script>.jpg",
        size_bytes: 1,
        format: "JPEG",
        parse_status: "parse_error",
        takeout_sidecar_present: false,
        error: "oh <no>",
      },
    ]);
    const html = renderReport(report, "/safe");
    expect(html).not.toContain("<script>alert(1)</script>");
    expect(html).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
    expect(html).toContain("&lt;no&gt;");
  });
});

describe("wireUp", () => {
  let root: HTMLElement;

  beforeEach(() => {
    root = document.createElement("div");
    renderInitial(root);
    wireUp(root);
    vi.mocked(invoke).mockReset();
    vi.mocked(open).mockReset();
  });

  it("leaves the report hidden and shows 'Cancelled.' when the user dismisses the picker", async () => {
    vi.mocked(open).mockResolvedValue(null);
    root.querySelector<HTMLButtonElement>("#pick-dir")!.click();
    await new Promise((r) => setTimeout(r, 0));
    expect(root.querySelector("#status")?.textContent).toContain("Cancelled");
    expect(vi.mocked(invoke)).not.toHaveBeenCalled();
    expect(root.querySelector<HTMLElement>("#report")?.hidden).toBe(true);
  });

  it("invokes scan_directory, aggregates the records, and renders the report", async () => {
    vi.mocked(open).mockResolvedValue("/tmp/photos");
    vi.mocked(invoke).mockResolvedValue({
      records: [
        {
          path: "/tmp/photos/a.jpg",
          size_bytes: 1024,
          format: "JPEG",
          parse_status: "ok",
          takeout_sidecar_present: false,
          exif: { camera_make: "Apple", gps_present: false },
        },
      ],
      total: 1,
    });
    root.querySelector<HTMLButtonElement>("#pick-dir")!.click();
    await new Promise((r) => setTimeout(r, 0));
    expect(vi.mocked(invoke)).toHaveBeenCalledWith("scan_directory", {
      path: "/tmp/photos",
    });
    const reportEl = root.querySelector<HTMLElement>("#report");
    expect(reportEl?.hidden).toBe(false);
    expect(reportEl?.textContent).toContain("Report for");
    expect(reportEl?.textContent).toContain("Apple");
    expect(reportEl?.textContent).toContain("1.0 KB");
  });

  it("surfaces a scan error in the status area and leaves the report hidden", async () => {
    vi.mocked(open).mockResolvedValue("/tmp/p");
    vi.mocked(invoke).mockRejectedValue("permission denied");
    const btn = root.querySelector<HTMLButtonElement>("#pick-dir")!;
    btn.click();
    await new Promise((r) => setTimeout(r, 0));
    expect(root.querySelector("#status")?.className).toBe("error");
    expect(root.querySelector("#status")?.textContent).toContain("permission denied");
    expect(root.querySelector<HTMLElement>("#report")?.hidden).toBe(true);
    expect(btn.disabled).toBe(false);
  });
});
