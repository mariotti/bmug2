import { invoke } from "@tauri-apps/api/core";
import { open } from "@tauri-apps/plugin-dialog";

type PhotoRecord = {
  path: string;
  size_bytes: number;
  format: string;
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

type ScanResponse = {
  records: PhotoRecord[];
  total: number;
};

export function renderInitial(root: HTMLElement): void {
  root.innerHTML = `
    <h1>bmug2 photo-exit</h1>
    <p class="subtitle">Point me at your photo library. I'll tell you what's actually there.</p>
    <button id="pick-dir">Pick a directory</button>
    <div id="status" class="status"></div>
    <pre id="raw-output" class="raw-output" hidden></pre>
  `;
}

async function pickDirectory(): Promise<string | null> {
  const picked = await open({ directory: true, multiple: false });
  if (typeof picked === "string") return picked;
  return null;
}

async function runScan(dir: string): Promise<ScanResponse> {
  return (await invoke("scan_directory", { path: dir })) as ScanResponse;
}

function setStatus(el: HTMLElement, text: string, isError = false): void {
  el.textContent = text;
  el.className = isError ? "error" : "status";
}

export function wireUp(root: HTMLElement): void {
  const picker = root.querySelector<HTMLButtonElement>("#pick-dir");
  const status = root.querySelector<HTMLElement>("#status");
  const rawOutput = root.querySelector<HTMLPreElement>("#raw-output");
  if (!picker || !status || !rawOutput) return;

  picker.addEventListener("click", async () => {
    picker.disabled = true;
    setStatus(status, "Opening directory picker…");
    rawOutput.hidden = true;
    rawOutput.textContent = "";
    try {
      const dir = await pickDirectory();
      if (!dir) {
        setStatus(status, "Cancelled.");
        return;
      }
      setStatus(status, `Scanning ${dir} …`);
      const response = await runScan(dir);
      setStatus(
        status,
        `Scanned ${response.total} photo${response.total === 1 ? "" : "s"} in ${dir}.`
      );
      rawOutput.hidden = false;
      rawOutput.textContent = JSON.stringify(response.records, null, 2);
    } catch (e) {
      setStatus(status, `Scan failed: ${e}`, true);
    } finally {
      picker.disabled = false;
    }
  });
}

const app = document.querySelector<HTMLElement>("#app");
if (app) {
  renderInitial(app);
  wireUp(app);
}
