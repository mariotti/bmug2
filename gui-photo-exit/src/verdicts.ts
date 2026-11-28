// Interpretive layer on top of the raw Report. The scanner produces
// descriptive statistics; verdicts turn those into opinionated prose
// about what the user is actually looking at. Pure function - no DOM.
//
// Tone values drive CSS styling:
//   good    - green, "✓ shape": things that passed a sanity check
//   warn    - amber, "worth checking": things the user should investigate
//   neutral - gray, narrator voice: context without a judgement
//
// Verdicts are intentionally opinionated. They encode the project's
// stance: "scanning a Takeout export with lots of no_exif is normal;
// scanning a Photos library with lots of no_exif is a red flag."

import type { Report } from "./report";

export type Tone = "good" | "warn" | "neutral";

export type Verdicts = {
  overview: { text: string; tone: Tone };
  classification: { text: string; tone: Tone };
  parseStatus: { text: string; tone: Tone };
  formats: { text: string; tone: Tone };
  cameras: { text: string; tone: Tone };
  chronology: { text: string; tone: Tone };
  gpsTakeout: { text: string; tone: Tone };
  issues: { text: string; tone: Tone };
};

export function computeVerdicts(report: Report): Verdicts {
  return {
    overview: overviewVerdict(report),
    classification: classificationVerdict(report),
    parseStatus: parseStatusVerdict(report),
    formats: formatsVerdict(report),
    cameras: camerasVerdict(report),
    chronology: chronologyVerdict(report),
    gpsTakeout: gpsTakeoutVerdict(report),
    issues: issuesVerdict(report),
  };
}

function overviewVerdict(r: Report): { text: string; tone: Tone } {
  if (r.totalCount === 0) {
    return {
      text: "No photos found. Make sure the directory contains actual image files (not iCloud or OneDrive placeholders).",
      tone: "warn",
    };
  }
  const tier =
    r.totalCount < 500 ? "small"
    : r.totalCount < 5_000 ? "modest"
    : r.totalCount < 25_000 ? "typical iPhone-user bulk"
    : r.totalCount < 100_000 ? "heavy"
    : "huge archive";
  return { text: `Library size: ${tier}.`, tone: "neutral" };
}

function classificationVerdict(r: Report): { text: string; tone: Tone } {
  if (r.totalCount === 0) return { text: "", tone: "neutral" };
  const { original, derivative, screenshot, unknown } = r.byClass;
  const originalPct = (original / r.totalCount) * 100;
  const derivPct = (derivative / r.totalCount) * 100;

  // The migration-confidence question: "do I actually have my
  // originals?" If the library is mostly originals, that's the
  // signal they want. If it's mostly derivatives, they've already
  // lost full-fidelity captures somewhere upstream.
  if (originalPct >= 80) {
    return {
      text: `${Math.round(originalPct)}% are originals — this looks like a library of first-hand captures.`,
      tone: "good",
    };
  }
  if (originalPct >= 40) {
    return {
      text: `${Math.round(originalPct)}% originals, ${Math.round(derivPct)}% derivatives. Some capture metadata was stripped along the way.`,
      tone: "neutral",
    };
  }
  if (original === 0 && derivative + screenshot > 0) {
    return {
      text: `No originals in the library — everything is derivatives or screenshots. Either the originals live elsewhere or they went through a lossy export.`,
      tone: "warn",
    };
  }
  const parts: string[] = [`Mostly derivatives (${Math.round(derivPct)}%) — originals may be elsewhere.`];
  if (screenshot > 0) parts.push(`${screenshot} screenshot${screenshot === 1 ? "" : "s"}.`);
  if (unknown > 0) parts.push(`${unknown} unclassifiable.`);
  return { text: parts.join(" "), tone: "warn" };
}

function parseStatusVerdict(r: Report): { text: string; tone: Tone } {
  const { ok, no_exif, parse_error } = r.byParseStatus;
  if (parse_error > 0) {
    return {
      text: `${parse_error} file${parse_error === 1 ? "" : "s"} failed to parse — investigate before migrating (list under Issues below).`,
      tone: "warn",
    };
  }
  const total = ok + no_exif + parse_error;
  if (total === 0) return { text: "", tone: "neutral" };
  const noExifPct = (no_exif / total) * 100;
  if (noExifPct > 30 && r.takeoutSidecarCount > 0) {
    return {
      text: `${Math.round(noExifPct)}% of files have no EXIF — expected for Google Takeout, which strips EXIF on export. Sidecars recovered the metadata.`,
      tone: "neutral",
    };
  }
  if (noExifPct > 30) {
    return {
      text: `${Math.round(noExifPct)}% of files have no EXIF — the library has been through a lossy export at some point (social media download, re-encoded JPEGs). Usable but you've lost the capture metadata.`,
      tone: "warn",
    };
  }
  return { text: "Every file parsed cleanly.", tone: "good" };
}

function formatsVerdict(r: Report): { text: string; tone: Tone } {
  const entries = Object.entries(r.byFormat);
  if (entries.length === 0) return { text: "", tone: "neutral" };
  entries.sort((a, b) => b[1] - a[1]);
  const [topFmt, topCount] = entries[0];
  const total = entries.reduce((sum, [, n]) => sum + n, 0);
  const topPct = (topCount / total) * 100;
  const notes: string[] = [];
  if (topPct > 80) {
    notes.push(`Mostly ${topFmt} (${Math.round(topPct)}%).`);
  } else {
    notes.push(`Mixed formats; ${topFmt} leads.`);
  }
  if (r.byFormat.HEIC && r.byFormat.HEIC > total * 0.25) {
    notes.push("HEIC-heavy — may need JPEG conversion for older software.");
  }
  if (r.byFormat.RAW) {
    notes.push("Includes RAW originals.");
  }
  return { text: notes.join(" "), tone: "neutral" };
}

function camerasVerdict(r: Report): { text: string; tone: Tone } {
  const entries = Object.entries(r.cameras);
  if (entries.length === 0) {
    return {
      text: "No camera EXIF on any file — the library is predominantly screenshots, social-media exports, or re-encoded derivatives (not originals).",
      tone: "warn",
    };
  }
  entries.sort((a, b) => b[1] - a[1]);
  if (entries.length === 1) {
    return {
      text: `Single capture device (${entries[0][0]}).`,
      tone: "neutral",
    };
  }
  return {
    text: `${entries.length} capture devices — typical for a library spanning multiple phones or a photographer with a dedicated camera.`,
    tone: "neutral",
  };
}

function chronologyVerdict(r: Report): { text: string; tone: Tone } {
  if (!r.dateRange) {
    return {
      text: "No photo carries a date-taken tag. Chronology can't be verified.",
      tone: "warn",
    };
  }
  const total = r.dateRange.withDate + r.dateRange.withoutDate;
  const withoutPct = total > 0 ? (r.dateRange.withoutDate / total) * 100 : 0;
  const yearSpan = spanYears(r.dateRange.earliest, r.dateRange.latest);
  const base =
    yearSpan >= 1
      ? `Spans ${yearSpan} year${yearSpan === 1 ? "" : "s"}.`
      : "Spans less than a year.";
  if (withoutPct > 15) {
    return {
      text: `${base} ${Math.round(withoutPct)}% of files have no date-taken — manual tagging needed if chronology matters.`,
      tone: "warn",
    };
  }
  return { text: `${base} Chronology is coherent.`, tone: "good" };
}

function gpsTakeoutVerdict(r: Report): { text: string; tone: Tone } {
  if (r.totalCount === 0) return { text: "", tone: "neutral" };
  const gpsPct = (r.gpsCount / r.totalCount) * 100;
  const notes: string[] = [];
  if (gpsPct > 70) {
    notes.push(`${Math.round(gpsPct)}% carry GPS — if you upload these anywhere, location is attached.`);
  } else if (gpsPct > 0) {
    notes.push(`${Math.round(gpsPct)}% carry GPS.`);
  } else {
    notes.push("No GPS tags — location was stripped or never captured.");
  }
  if (r.takeoutSidecarCount > 0) {
    notes.push(`${r.takeoutSidecarCount} file${r.takeoutSidecarCount === 1 ? "" : "s"} came from a Google Takeout export.`);
  }
  return { text: notes.join(" "), tone: "neutral" };
}

function issuesVerdict(r: Report): { text: string; tone: Tone } {
  if (r.parseErrors.length === 0) {
    return { text: "Nothing to investigate.", tone: "good" };
  }
  return {
    text: `${r.parseErrors.length} file${r.parseErrors.length === 1 ? "" : "s"} need${r.parseErrors.length === 1 ? "s" : ""} manual review before you trust this migration.`,
    tone: "warn",
  };
}

function spanYears(earliest: string, latest: string): number {
  // Both strings are "YYYY:MM:DD HH:MM:SS" in canonical EXIF format.
  const yearE = parseInt(earliest.slice(0, 4), 10);
  const yearL = parseInt(latest.slice(0, 4), 10);
  if (Number.isNaN(yearE) || Number.isNaN(yearL)) return 0;
  return Math.max(0, yearL - yearE);
}
