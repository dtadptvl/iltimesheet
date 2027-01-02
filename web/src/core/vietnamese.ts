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

export type CheckOutSortOption = 'name' | 'equipment';

export const CHECKOUT_SORT_STORAGE_KEY = 'il_bulk_checkout_sort_v1';

export function loadCheckOutSortOption(storage?: Pick<Storage, 'getItem'> | null): CheckOutSortOption {
  try {
    const store = storage ?? (typeof window !== 'undefined' ? window.localStorage : null);
    const raw = store?.getItem(CHECKOUT_SORT_STORAGE_KEY);
    return raw === 'equipment' ? 'equipment' : 'name';
  } catch {
    return 'name';
  }
}

export function saveCheckOutSortOption(option: CheckOutSortOption, storage?: Pick<Storage, 'setItem'> | null): void {
  try {
    const store = storage ?? (typeof window !== 'undefined' ? window.localStorage : null);
    store?.setItem(CHECKOUT_SORT_STORAGE_KEY, option);
  } catch {
    // Best-effort local preference; never block checkout UI or mark draft dirty
  }
}

function compareWorkerLabels(a: string, b: string): number {
  const ap = vietnameseNameParts(a);
  const bp = vietnameseNameParts(b);
  for (const [x, y] of [
    [ap.given, bp.given],
    [ap.middle, bp.middle],
    [ap.family, bp.family],
    [a, b]
  ]) {
    const cmp = viCollator.compare(x, y);
    if (cmp !== 0) return cmp;
  }
  return 0;
}

export interface CheckOutSortableItem {
  sessionId: string;
  worker: Worker | null;
  label: string;
  equipmentCode: string | null;
}

/**
 * Deterministic display-only sorting for bulk checkout (`Ra ca`, v2.11.4).
 * - `'name'`: established Vietnamese personal-name order (`Tên -> Tên đệm -> Họ`) + `sessionId`.
 * - `'equipment'`: natural equipment-code order (`EX02 < EX09 < EX12 < IL02 < IL09 < IL10 < IL36`),
 *   sessions without equipment placed last, worker name + `sessionId` as deterministic tie-breakers.
 */
export function sortCheckOutItems<T extends CheckOutSortableItem>(items: T[], sortBy: CheckOutSortOption): T[] {
  if (items.length <= 1) return [...items];

  const compareByName = (a: T, b: T): number => {
    if (a.worker && b.worker) {
      if (a.worker.id !== b.worker.id) return compareWorkers(a.worker, b.worker);
      return a.sessionId.localeCompare(b.sessionId);
    }
    const cmp = compareWorkerLabels(a.worker?.fullName || a.label, b.worker?.fullName || b.label);
    if (cmp !== 0) return cmp;
    return a.sessionId.localeCompare(b.sessionId);
  };

  return [...items].sort((a, b) => {
    if (sortBy === 'name') return compareByName(a, b);
    const ac = (a.equipmentCode || '').trim();
    const bc = (b.equipmentCode || '').trim();
    const aHas = ac.length > 0;
    const bHas = bc.length > 0;
    if (aHas !== bHas) return aHas ? -1 : 1;
    if (aHas && bHas) {
      const eqCmp = compareEquipmentCodes(ac, bc);
      if (eqCmp !== 0) return eqCmp;
    }
    return compareByName(a, b);
  });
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

export function parseBirthYear(
  raw: string | null | undefined
): { ok: true; value: number | null } | { ok: false; error: string } {
  const trimmed = String(raw ?? '').trim();
  if (!trimmed) return { ok: true, value: null };
  if (!/^\d{4}$/.test(trimmed)) {
    return { ok: false, error: 'Năm sinh phải gồm đúng 4 chữ số (ví dụ: 1968), hoặc để trống.' };
  }
  const year = Number(trimmed);
  if (year < 1920 || year > 2026) {
    return { ok: false, error: `Năm sinh không hợp lệ (${year}).` };
  }
  return { ok: true, value: year };
}

export function parseCCCD(
  raw: string | null | undefined
): { ok: true; value: string | null } | { ok: false; error: string } {
  const trimmed = String(raw ?? '').trim();
  if (!trimmed) return { ok: true, value: null };
  if (!/^\d{12}$/.test(trimmed)) {
    return { ok: false, error: 'Số CCCD phải gồm đúng 12 chữ số (giữ nguyên số 0 đầu), hoặc để trống.' };
  }
  return { ok: true, value: trimmed };
}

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
  // v2.12.7: Ordinary operational interfaces display birth year ONLY — never CCCD (even masked).
  return worker.birthYear != null ? String(worker.birthYear) : null;
}

export function workerDisplayName(worker: Pick<Worker, 'fullName' | 'birthYear' | 'cccd'>): string {
  const id = workerDisplayIdentifier(worker);
  return id ? `${worker.fullName} · ${id}` : worker.fullName;
}

/** Authorized payroll-only identifier (`Bảng lương`): may include masked CCCD alongside birth year. */
export function workerPayrollIdentifier(worker: Pick<Worker, 'birthYear' | 'cccd'>): string | null {
  const masked = maskCCCD(worker.cccd);
  if (worker.birthYear != null && masked) return `${worker.birthYear} · CCCD ${masked}`;
  if (worker.birthYear != null) return String(worker.birthYear);
  if (masked) return `CCCD ${masked}`;
  return null;
}

/** Authorized payroll-only display name (`Bảng lương`). */
export function workerPayrollDisplayName(worker: Pick<Worker, 'fullName' | 'birthYear' | 'cccd'>): string {
  const id = workerPayrollIdentifier(worker);
  return id ? `${worker.fullName} · ${id}` : worker.fullName;
}

/** Identity-only search fields (name, birth year, CCCD) — excludes notes and equipment codes. */
export function workerIdentitySearchText(worker: Pick<Worker, 'fullName' | 'birthYear' | 'cccd'>): string {
  return [worker.fullName, worker.birthYear != null ? String(worker.birthYear) : '', worker.cccd || ''].join(' ');
}

export function checkOutSearchPlaceholder(sortBy: CheckOutSortOption): string {
  return sortBy === 'equipment' ? 'Tìm mã máy...' : 'Tìm tên, năm sinh, CCCD...';
}

/**
 * Context-sensitive bulk-checkout (`Ra ca`, v2.12.7) search strictly scoped to `sortBy`:
 * - `'name'`: matches ONLY worker name, birth year, or CCCD (never equipment codes or notes).
 * - `'equipment'`: matches ONLY the checkout session's equipment code (never worker identity or notes).
 */
export function filterCheckOutItems<T extends CheckOutSortableItem>(
  items: T[],
  query: string,
  sortBy: CheckOutSortOption
): T[] {
  const q = query.trim();
  if (!q) return items;
  if (sortBy === 'name') {
    return items.filter((item) => {
      if (item.worker) return matchesSearch(q, workerIdentitySearchText(item.worker));
      return matchesSearch(q, item.label);
    });
  }
  const normalizedQ = normalizeEquipmentCode(q);
  return items.filter((item) => {
    const eq = (item.equipmentCode || '').trim();
    if (!eq) return false;
    return normalizeEquipmentCode(eq).includes(normalizedQ) || matchesSearch(q, eq);
  });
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
