import type { Equipment, Worker, WorkSite } from './types';

const viCollator = new Intl.Collator('vi-VN', { sensitivity: 'variant', numeric: true });

export function foldVietnamese(input: string): string {
  return String(input || '')
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'd')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .trim()
    .replace(/\s+/g, ' ');
}

export function matchesSearch(query: string, target: string): boolean {
  const q = foldVietnamese(query);
  if (!q) return true;
  const t = foldVietnamese(target);
  if (t.includes(q)) return true;
  return q.split(' ').every((tok) => t.includes(tok));
}

export function capitalizeWorkerNameWords(input: string): string {
  let out = '';
  let atStart = true;
  for (const ch of input) {
    if (/\s/.test(ch)) {
      out += ch;
      atStart = true;
    } else if (atStart) {
      out += ch.toLocaleUpperCase('vi-VN');
      atStart = false;
    } else {
      out += ch;
    }
  }
  return out;
}

export function normalizeWorkerNameOnSave(raw: string): string {
  const trimmed = raw.trim().replace(/\s+/g, ' ');
  if (!trimmed) return '';
  if (trimmed === trimmed.toLocaleLowerCase('vi-VN')) {
    return capitalizeWorkerNameWords(trimmed);
  }
  return trimmed;
}

export function vietnameseNameParts(fullName: string): { given: string; middle: string; family: string } {
  const words = String(fullName || '').trim().split(/\s+/).filter(Boolean);
  if (words.length === 0) return { given: '', middle: '', family: '' };
  if (words.length === 1) return { given: words[0], middle: '', family: '' };
  return {
    given: words[words.length - 1],
    middle: words.length > 2 ? words.slice(1, -1).join(' ') : '',
    family: words[0]
  };
}

/**
 * Vietnamese personal-name sorting: Given name (Tên) -> Middle name (Tên đệm) -> Family name (Họ) -> birthYear -> UUID.
 */
export function compareWorkers(a: Worker, b: Worker): number {
  const ap = vietnameseNameParts(a.fullName);
  const bp = vietnameseNameParts(b.fullName);
  for (const [x, y] of [
    [ap.given, bp.given],
    [ap.middle, bp.middle],
    [ap.family, bp.family],
    [a.fullName, b.fullName]
  ]) {
    const cmp = viCollator.compare(x, y);
    if (cmp !== 0) return cmp;
  }
  const ay = a.birthYear ?? Number.MAX_SAFE_INTEGER;
  const by = b.birthYear ?? Number.MAX_SAFE_INTEGER;
  if (ay !== by) return ay - by;
  return a.id.localeCompare(b.id);
}

/**
 * Natural ascending alphanumeric sorting for equipment codes (IL04 < IL09 < IL13 < IL43 < IL116 < IL148).
 */
export function compareEquipmentCodes(a: string, b: string): number {
  const cmp = viCollator.compare(a, b);
  if (cmp !== 0) return cmp;
  return a.localeCompare(b);
}

export function compareEquipment(a: Equipment, b: Equipment): number {
  return compareEquipmentCodes(a.code, b.code);
}

export function compareSites(a: WorkSite, b: WorkSite): number {
  return viCollator.compare(a.name, b.name);
}

export function normalizeEquipmentCode(raw: string): string {
  return String(raw || '').trim().replace(/\s+/g, ' ').toLocaleUpperCase('vi-VN');
}

export type ParsedWorkerIdentifier =
  | { kind: 'empty' }
  | { kind: 'birthYear'; birthYear: number }
  | { kind: 'cccd'; cccd: string };

export function parseWorkerIdentifier(
  raw: string
): { ok: true; value: ParsedWorkerIdentifier } | { ok: false; error: string } {
  const trimmed = String(raw || '').trim();
  if (!trimmed) return { ok: true, value: { kind: 'empty' } };
  if (!/^\d+$/.test(trimmed)) {
    return { ok: false, error: 'Năm sinh / CCCD chỉ gồm chữ số: nhập 4 chữ số năm sinh hoặc 12 chữ số CCCD.' };
  }
  if (trimmed.length === 4) {
    const year = Number(trimmed);
    if (year < 1920 || year > 2026) {
      return { ok: false, error: `Năm sinh không hợp lệ (${year}).` };
    }
    return { ok: true, value: { kind: 'birthYear', birthYear: year } };
  }
  if (trimmed.length === 12) {
    return { ok: true, value: { kind: 'cccd', cccd: trimmed } };
  }
  return { ok: false, error: 'Nhập năm sinh (4 chữ số) hoặc số CCCD (12 chữ số), hoặc để trống.' };
}

export function maskCCCD(cccd: string | null | undefined): string | null {
  if (!cccd) return null;
  const trimmed = cccd.trim();
  if (!trimmed) return null;
  if (trimmed.length < 4) return '••••';
  return `••••••••${trimmed.slice(-4)}`;
}

export function workerDisplayIdentifier(worker: Pick<Worker, 'birthYear' | 'cccd'>): string | null {
  const masked = maskCCCD(worker.cccd);
  if (worker.birthYear != null && masked) return `${worker.birthYear} · CCCD ${masked}`;
  if (worker.birthYear != null) return String(worker.birthYear);
  if (masked) return `CCCD ${masked}`;
  return null;
}

export function workerDisplayName(worker: Pick<Worker, 'fullName' | 'birthYear' | 'cccd'>): string {
  const id = workerDisplayIdentifier(worker);
  return id ? `${worker.fullName} · ${id}` : worker.fullName;
}

export function workerSearchableText(worker: Worker): string {
  return [worker.fullName, worker.birthYear != null ? String(worker.birthYear) : '', worker.cccd || '', worker.notes || ''].join(' ');
}

export function potentialDuplicateWorkers(
  fullName: string,
  birthYear: number | null,
  cccd: string | null,
  workers: Worker[],
  excludingId?: string,
  siteId?: string | null
): Worker[] {
  const folded = foldVietnamese(fullName);
  if (!folded) return [];
  return workers.filter((w) => {
    if (w.deletedAt || w.id === excludingId) return false;
    if (siteId && w.siteId !== siteId) return false;
    if (foldVietnamese(w.fullName) !== folded) return false;
    if (cccd && w.cccd && cccd !== w.cccd) return false;
    if (birthYear != null && w.birthYear != null) return birthYear === w.birthYear;
    return true;
  });
}
