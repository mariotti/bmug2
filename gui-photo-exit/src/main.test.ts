import { describe, it, expect, vi, beforeEach } from "vitest";

vi.mock("@tauri-apps/api/core", () => ({
  invoke: vi.fn(),
}));
vi.mock("@tauri-apps/plugin-dialog", () => ({
  open: vi.fn(),
}));

import { invoke } from "@tauri-apps/api/core";
import { open } from "@tauri-apps/plugin-dialog";
import { renderInitial, wireUp } from "./main";

describe("renderInitial", () => {
  it("renders the welcome heading and the directory-picker button", () => {
    const root = document.createElement("div");
    renderInitial(root);
    expect(root.querySelector("h1")?.textContent).toBe("bmug2 photo-exit");
    expect(root.querySelector<HTMLButtonElement>("#pick-dir")).not.toBeNull();
    expect(root.querySelector<HTMLPreElement>("#raw-output")?.hidden).toBe(true);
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

  it("shows 'Cancelled.' and leaves the output hidden when the user dismisses the picker", async () => {
    vi.mocked(open).mockResolvedValue(null);
    root.querySelector<HTMLButtonElement>("#pick-dir")!.click();
    await new Promise((r) => setTimeout(r, 0));
    expect(root.querySelector("#status")?.textContent).toContain("Cancelled");
    expect(vi.mocked(invoke)).not.toHaveBeenCalled();
    expect(root.querySelector<HTMLPreElement>("#raw-output")?.hidden).toBe(true);
  });

  it("invokes scan_directory with the picked path and renders the record count", async () => {
    vi.mocked(open).mockResolvedValue("/tmp/photos");
    vi.mocked(invoke).mockResolvedValue({
      records: [
        { path: "/tmp/photos/a.jpg", size_bytes: 1, format: "JPEG", parse_status: "ok", takeout_sidecar_present: false },
      ],
      total: 1,
    });
    root.querySelector<HTMLButtonElement>("#pick-dir")!.click();
    await new Promise((r) => setTimeout(r, 0));
    expect(vi.mocked(invoke)).toHaveBeenCalledWith("scan_directory", { path: "/tmp/photos" });
    const status = root.querySelector("#status")?.textContent ?? "";
    expect(status).toMatch(/Scanned 1 photo/);
    const raw = root.querySelector<HTMLPreElement>("#raw-output");
    expect(raw?.hidden).toBe(false);
    expect(raw?.textContent).toContain("/tmp/photos/a.jpg");
  });

  it("uses singular 'photo' for a count of one and plural for anything else", async () => {
    vi.mocked(open).mockResolvedValue("/tmp/p");
    vi.mocked(invoke).mockResolvedValue({ records: [], total: 3 });
    root.querySelector<HTMLButtonElement>("#pick-dir")!.click();
    await new Promise((r) => setTimeout(r, 0));
    expect(root.querySelector("#status")?.textContent).toMatch(/Scanned 3 photos/);
  });

  it("surfaces a scan error in the status area without hiding the picker forever", async () => {
    vi.mocked(open).mockResolvedValue("/tmp/p");
    vi.mocked(invoke).mockRejectedValue("permission denied");
    const btn = root.querySelector<HTMLButtonElement>("#pick-dir")!;
    btn.click();
    await new Promise((r) => setTimeout(r, 0));
    expect(root.querySelector("#status")?.className).toBe("error");
    expect(root.querySelector("#status")?.textContent).toContain("permission denied");
    expect(btn.disabled).toBe(false);
  });
});
