import { describe, it, expect, vi, beforeEach } from "vitest";

vi.mock("@tauri-apps/api/core", () => ({
  invoke: vi.fn(),
}));
vi.mock("@tauri-apps/plugin-dialog", () => ({
  open: vi.fn(),
  save: vi.fn(),
}));

import { invoke } from "@tauri-apps/api/core";
import { open, save } from "@tauri-apps/plugin-dialog";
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
          class: "derivative",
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
          class: "derivative",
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
          class: "derivative",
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
          class: "derivative",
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
          class: "derivative",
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
          class: "derivative",
        parse_status: "ok",
        takeout_sidecar_present: true,
        exif: { gps_present: true },
      },
      {
        path: "/b.jpg",
        size_bytes: 1,
        format: "JPEG",
          class: "derivative",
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
          class: "derivative",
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
    vi.mocked(save).mockReset();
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
          class: "derivative",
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

describe("export buttons", () => {
  let root: HTMLElement;

  async function runScan(records: PhotoRecord[]): Promise<void> {
    vi.mocked(open).mockResolvedValue("/tmp/photos");
    vi.mocked(invoke).mockResolvedValue({ records, total: records.length });
    root.querySelector<HTMLButtonElement>("#pick-dir")!.click();
    await new Promise((r) => setTimeout(r, 0));
  }

  beforeEach(() => {
    root = document.createElement("div");
    renderInitial(root);
    wireUp(root);
    vi.mocked(invoke).mockReset();
    vi.mocked(open).mockReset();
    vi.mocked(save).mockReset();
  });

  it("appear in the report section after a scan and not before", async () => {
    // Before scan: no export buttons
    expect(root.querySelector("#export-json")).toBeNull();
    await runScan([
      {
        path: "/a.jpg",
        size_bytes: 1,
        format: "JPEG",
          class: "derivative",
        parse_status: "ok",
        takeout_sidecar_present: false,
      },
    ]);
    expect(root.querySelector("#export-json")).not.toBeNull();
    expect(root.querySelector("#export-csv")).not.toBeNull();
  });

  it("JSON button opens the save dialog with a .json filter and calls export_file", async () => {
    await runScan([
      {
        path: "/a.jpg",
        size_bytes: 10,
        format: "JPEG",
          class: "derivative",
        parse_status: "ok",
        takeout_sidecar_present: false,
      },
    ]);
    vi.mocked(invoke).mockClear(); // scan_directory already recorded
    vi.mocked(save).mockResolvedValue("/tmp/out.json");
    vi.mocked(invoke).mockResolvedValue(undefined);

    root.querySelector<HTMLButtonElement>("#export-json")!.click();
    await new Promise((r) => setTimeout(r, 0));

    expect(vi.mocked(save)).toHaveBeenCalledWith({
      defaultPath: "photo-exit-report.json",
      filters: [{ name: "JSON", extensions: ["json"] }],
    });
    expect(vi.mocked(invoke)).toHaveBeenCalledWith(
      "export_file",
      expect.objectContaining({ path: "/tmp/out.json" })
    );
    const call = vi.mocked(invoke).mock.calls[0];
    const payload = call[1] as { content: string };
    const parsed = JSON.parse(payload.content);
    expect(parsed.report.totalCount).toBe(1);
    expect(parsed.records[0].path).toBe("/a.jpg");
  });

  it("CSV button invokes export_file with a CSV body", async () => {
    await runScan([
      {
        path: "/a.jpg",
        size_bytes: 10,
        format: "JPEG",
          class: "derivative",
        parse_status: "ok",
        takeout_sidecar_present: false,
      },
    ]);
    vi.mocked(invoke).mockClear();
    vi.mocked(save).mockResolvedValue("/tmp/out.csv");
    vi.mocked(invoke).mockResolvedValue(undefined);

    root.querySelector<HTMLButtonElement>("#export-csv")!.click();
    await new Promise((r) => setTimeout(r, 0));

    expect(vi.mocked(save)).toHaveBeenCalledWith({
      defaultPath: "photo-exit-photos.csv",
      filters: [{ name: "CSV", extensions: ["csv"] }],
    });
    const payload = vi.mocked(invoke).mock.calls[0][1] as { content: string };
    expect(payload.content.split("\n")[0]).toMatch(/^path,size_bytes,format/);
  });

  it("shows 'Cancelled.' and does not call export_file when the save dialog is dismissed", async () => {
    await runScan([
      {
        path: "/a.jpg",
        size_bytes: 1,
        format: "JPEG",
          class: "derivative",
        parse_status: "ok",
        takeout_sidecar_present: false,
      },
    ]);
    vi.mocked(invoke).mockClear();
    vi.mocked(save).mockResolvedValue(null);

    root.querySelector<HTMLButtonElement>("#export-json")!.click();
    await new Promise((r) => setTimeout(r, 0));

    expect(vi.mocked(invoke)).not.toHaveBeenCalled();
    expect(root.querySelector("#export-status")?.textContent).toContain("Cancelled");
  });

  it("surfaces a write error without crashing", async () => {
    await runScan([
      {
        path: "/a.jpg",
        size_bytes: 1,
        format: "JPEG",
          class: "derivative",
        parse_status: "ok",
        takeout_sidecar_present: false,
      },
    ]);
    vi.mocked(invoke).mockClear();
    vi.mocked(save).mockResolvedValue("/root/out.json");
    vi.mocked(invoke).mockRejectedValue("permission denied");

    root.querySelector<HTMLButtonElement>("#export-json")!.click();
    await new Promise((r) => setTimeout(r, 0));

    const statusEl = root.querySelector<HTMLElement>("#export-status")!;
    expect(statusEl.className).toBe("error");
    expect(statusEl.textContent).toContain("permission denied");
  });
});
