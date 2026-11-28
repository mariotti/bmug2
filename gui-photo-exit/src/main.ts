import { invoke } from "@tauri-apps/api/core";
import { open, save } from "@tauri-apps/plugin-dialog";
import { aggregate, formatBytes, type PhotoRecord, type Report } from "./report";
import { toReportJson, toRecordsCsv } from "./export";
import { computeVerdicts, type Tone } from "./verdicts";

type ScanResponse = {
  records: PhotoRecord[];
  total: number;
};

/// Last scan's inputs, retained so the export buttons can regenerate
/// the chosen format on demand. Kept module-scoped; one window, one
/// active report at a time.
let lastScan: {
  records: PhotoRecord[];
  report: Report;
  dir: string;
} | null = null;

export function renderInitial(root: HTMLElement): void {
  root.innerHTML = `
    <h1>bmug2 photo-exit</h1>
    <p class="subtitle">Point me at your photo library. I'll tell you what's actually there.</p>
    <button id="pick-dir">Pick a directory</button>
    <div id="status" class="status"></div>
    <section id="report" class="report" hidden></section>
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

function escape(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

function renderCountList(entries: [string, number][]): string {
  if (entries.length === 0) return `<p class="empty">(none)</p>`;
  const rows = entries
    .sort((a, b) => b[1] - a[1])
    .map(([k, v]) => `<li><span class="k">${escape(k)}</span><span class="v">${v}</span></li>`)
    .join("");
  return `<ul class="count-list">${rows}</ul>`;
}

function renderVerdict(v: { text: string; tone: Tone }): string {
  if (!v.text) return "";
  return `<p class="verdict verdict-${v.tone}">${escape(v.text)}</p>`;
}

export function renderReport(report: Report, dir: string): string {
  const verdicts = computeVerdicts(report);
  const fmtEntries = Object.entries(report.byFormat);
  const camEntries = Object.entries(report.cameras);
  const parseStatusEntries: [string, number][] = [
    ["ok", report.byParseStatus.ok],
    ["no_exif", report.byParseStatus.no_exif],
    ["parse_error", report.byParseStatus.parse_error],
  ].filter(([_, v]) => (v as number) > 0) as [string, number][];

  const dateBlock = report.dateRange
    ? `
      <p class="range">
        <span class="k">Earliest:</span> ${escape(report.dateRange.earliest)}<br/>
        <span class="k">Latest:</span> ${escape(report.dateRange.latest)}
      </p>
      <p>${report.dateRange.withDate} with a date-taken, ${report.dateRange.withoutDate} without.</p>`
    : `<p class="empty">No photo in this library carries a date-taken tag.</p>`;

  const errorBlock =
    report.parseErrors.length === 0
      ? `<p class="empty">No parse errors.</p>`
      : `<ul class="error-list">${report.parseErrors
          .map(
            (e) =>
              `<li><code>${escape(e.path)}</code>${
                e.error ? ` — ${escape(e.error)}` : ""
              }</li>`
          )
          .join("")}</ul>`;

  return `
    <h2>Report for <code>${escape(dir)}</code></h2>

    <div class="export-row">
      <button id="export-json" type="button">Save report (JSON)</button>
      <button id="export-csv" type="button">Save photos (CSV)</button>
      <span id="export-status" class="status"></span>
    </div>

    <section class="section overview">
      <h3>Overview</h3>
      <p><strong>${report.totalCount}</strong> photo${
    report.totalCount === 1 ? "" : "s"
  }, <strong>${formatBytes(report.totalBytes)}</strong> total.</p>
      ${renderVerdict(verdicts.overview)}
    </section>

    <section class="section">
      <h3>Originals vs derivatives</h3>
      ${renderVerdict(verdicts.classification)}
      ${renderCountList(
        (["original", "derivative", "screenshot", "unknown"] as const)
          .map((k) => [k, report.byClass[k]] as [string, number])
          .filter(([, n]) => n > 0)
      )}
    </section>

    <section class="section">
      <h3>Can every photo be read?</h3>
      ${renderVerdict(verdicts.parseStatus)}
      ${renderCountList(parseStatusEntries)}
    </section>

    <section class="section">
      <h3>Formats</h3>
      ${renderVerdict(verdicts.formats)}
      ${renderCountList(fmtEntries)}
    </section>

    <section class="section">
      <h3>Cameras</h3>
      ${renderVerdict(verdicts.cameras)}
      ${renderCountList(camEntries)}
    </section>

    <section class="section">
      <h3>Chronology</h3>
      ${renderVerdict(verdicts.chronology)}
      ${dateBlock}
    </section>

    <section class="section">
      <h3>GPS &amp; Takeout</h3>
      ${renderVerdict(verdicts.gpsTakeout)}
      <p>${report.gpsCount} of ${report.totalCount} photo${
    report.totalCount === 1 ? "" : "s"
  } ${report.gpsCount === 1 ? "is" : "are"} GPS-tagged.</p>
      <p>${report.takeoutSidecarCount} ${
    report.takeoutSidecarCount === 1 ? "has" : "have"
  } a Google Takeout sidecar.</p>
    </section>

    <section class="section">
      <h3>Issues</h3>
      ${renderVerdict(verdicts.issues)}
      ${errorBlock}
    </section>
  `;
}

async function handleExport(
  format: "json" | "csv",
  statusEl: HTMLElement
): Promise<void> {
  if (!lastScan) return; // defensive; button only exists after a scan
  const defaultName =
    format === "json" ? "photo-exit-report.json" : "photo-exit-photos.csv";
  const filter =
    format === "json"
      ? { name: "JSON", extensions: ["json"] }
      : { name: "CSV", extensions: ["csv"] };
  setStatus(statusEl, "");
  const path = await save({ defaultPath: defaultName, filters: [filter] });
  if (!path) {
    setStatus(statusEl, "Cancelled.");
    return;
  }
  const content =
    format === "json"
      ? toReportJson(lastScan.report, lastScan.records, lastScan.dir)
      : toRecordsCsv(lastScan.records);
  try {
    await invoke("export_file", { path, content });
    setStatus(statusEl, `Saved to ${path}.`);
  } catch (e) {
    setStatus(statusEl, `Save failed: ${e}`, true);
  }
}

function wireExportButtons(reportEl: HTMLElement): void {
  const jsonBtn = reportEl.querySelector<HTMLButtonElement>("#export-json");
  const csvBtn = reportEl.querySelector<HTMLButtonElement>("#export-csv");
  const exportStatus = reportEl.querySelector<HTMLElement>("#export-status");
  if (!jsonBtn || !csvBtn || !exportStatus) return;
  jsonBtn.addEventListener("click", () => handleExport("json", exportStatus));
  csvBtn.addEventListener("click", () => handleExport("csv", exportStatus));
}

export function wireUp(root: HTMLElement): void {
  const picker = root.querySelector<HTMLButtonElement>("#pick-dir");
  const status = root.querySelector<HTMLElement>("#status");
  const reportEl = root.querySelector<HTMLElement>("#report");
  if (!picker || !status || !reportEl) return;

  picker.addEventListener("click", async () => {
    picker.disabled = true;
    setStatus(status, "Opening directory picker…");
    reportEl.hidden = true;
    reportEl.innerHTML = "";
    lastScan = null;
    try {
      const dir = await pickDirectory();
      if (!dir) {
        setStatus(status, "Cancelled.");
        return;
      }
      setStatus(status, `Scanning ${dir} …`);
      const response = await runScan(dir);
      const report = aggregate(response.records);
      lastScan = { records: response.records, report, dir };
      setStatus(
        status,
        `Scanned ${response.total} photo${response.total === 1 ? "" : "s"}.`
      );
      reportEl.innerHTML = renderReport(report, dir);
      reportEl.hidden = false;
      wireExportButtons(reportEl);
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
