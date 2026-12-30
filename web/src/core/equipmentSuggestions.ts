import type { Equipment } from './types';
import { compareEquipment, matchesSearch, normalizeEquipmentCode } from './vietnamese.ts';

export type SmartEquipmentItemState =
  | { kind: 'selected_for_current' }
  | { kind: 'available' }
  | { kind: 'selected_in_draft_other'; workerId: string; workerName: string }
  | { kind: 'occupied_today'; holderName: string; sessionId: string }
  | { kind: 'archived_restorable' };

export interface SmartEquipmentMatch {
  equipment: Equipment;
  state: SmartEquipmentItemState;
}

export interface SmartEquipmentCreationSuggestion {
  canonicalCode: string;
  derivedPrefix: string | null;
  displayTitle: string;
}

export interface SmartEquipmentPickerResult {
  normalizedQuery: string;
  detectedPrefixes: string[];
  matches: SmartEquipmentMatch[];
  creationSuggestions: SmartEquipmentCreationSuggestion[];
  showCustomCodeAction: true;
  customCodePrefill: string;
}

const LETTER_RE = /\p{L}/u;
const PREFIX_RE = /^(\p{L}+[-_]?)(?=\d)/u;

export function extractLeadingEquipmentPrefix(canonicalCode: string): string | null {
  const m = PREFIX_RE.exec(canonicalCode);
  return m ? m[1] : null;
}

/**
 * Dynamically extracts unique uppercase prefixes used by the selected Site's equipment codes
 * (sorted by frequency desc, then alphabetically). NEVER hardcodes IL or EX.
 */
export function extractSiteEquipmentPrefixes(siteEquipment: Equipment[]): string[] {
  const activeCodes = siteEquipment.filter((e) => !e.deletedAt && e.isActive).map((e) => normalizeEquipmentCode(e.code));
  const pool = activeCodes.length > 0 ? activeCodes : siteEquipment.map((e) => normalizeEquipmentCode(e.code));

  const counts = new Map<string, number>();
  for (const code of pool) {
    const prefix = extractLeadingEquipmentPrefix(code);
    if (!prefix) continue;
    counts.set(prefix, (counts.get(prefix) || 0) + 1);
  }
  return Array.from(counts.keys()).sort((a, b) => {
    const diff = (counts.get(b) || 0) - (counts.get(a) || 0);
    if (diff !== 0) return diff;
    return a.localeCompare(b, 'en');
  });
}

export function validateNewEquipmentCode(raw: string): { ok: true; canonicalCode: string } | { ok: false; error: string } {
  const canonicalCode = normalizeEquipmentCode(raw);
  if (!canonicalCode) {
    return { ok: false, error: 'Mã máy không được để trống.' };
  }
  if (!LETTER_RE.test(canonicalCode)) {
    return { ok: false, error: 'Mã máy cần có tiền tố chữ (VD: IL36, EX05). Không tạo mã máy chỉ gồm chữ số.' };
  }
  return { ok: true, canonicalCode };
}

function stateRank(state: SmartEquipmentItemState): number {
  switch (state.kind) {
    case 'selected_for_current': return 0;
    case 'available': return 1;
    case 'selected_in_draft_other': return 2;
    case 'occupied_today': return 3;
    case 'archived_restorable': return 4;
  }
}

export function evaluateSmartEquipmentPicker(input: {
  query: string;
  siteEquipment: Equipment[];
  occupiedTodayByEqId: Map<string, { holderName: string; sessionId: string }>;
  draftSelectedByEqId: Map<string, { workerId: string; workerName: string }>;
  currentWorkerId: string | null;
  currentEquipmentId: string | null;
}): SmartEquipmentPickerResult {
  const trimmed = input.query.trim();
  const normalizedQuery = normalizeEquipmentCode(trimmed);
  const detectedPrefixes = extractSiteEquipmentPrefixes(input.siteEquipment);
  const existingCanonicals = new Set(input.siteEquipment.map((e) => normalizeEquipmentCode(e.code)));

  const matches: SmartEquipmentMatch[] = [];
  const sortedSiteEq = [...input.siteEquipment].sort(compareEquipment);

  for (const eq of sortedSiteEq) {
    const occ = input.occupiedTodayByEqId.get(eq.id);
    if (trimmed) {
      const codeMatch = matchesSearch(trimmed, eq.code);
      const noteMatch = Boolean(eq.notes) && matchesSearch(trimmed, eq.notes);
      const holderMatch = Boolean(occ) && matchesSearch(trimmed, occ!.holderName);
      if (!codeMatch && !noteMatch && !holderMatch) continue;
    }

    let state: SmartEquipmentItemState;
    if (eq.deletedAt) {
      if (!trimmed) continue;
      state = { kind: 'archived_restorable' };
    } else if (!eq.isActive) {
      continue;
    } else if (eq.id === input.currentEquipmentId) {
      state = { kind: 'selected_for_current' };
    } else if (occ) {
      state = { kind: 'occupied_today', holderName: occ.holderName, sessionId: occ.sessionId };
    } else {
      const draftHolder = input.draftSelectedByEqId.get(eq.id);
      if (draftHolder && draftHolder.workerId !== input.currentWorkerId) {
        state = { kind: 'selected_in_draft_other', workerId: draftHolder.workerId, workerName: draftHolder.workerName };
      } else {
        state = { kind: 'available' };
      }
    }
    matches.push({ equipment: eq, state });
  }

  matches.sort((a, b) => {
    const r = stateRank(a.state) - stateRank(b.state);
    if (r !== 0) return r;
    return compareEquipment(a.equipment, b.equipment);
  });

  const creationSuggestions: SmartEquipmentCreationSuggestion[] = [];
  if (normalizedQuery) {
    const isPureDigits = /^\d+$/.test(normalizedQuery);
    if (isPureDigits) {
      for (const prefix of detectedPrefixes) {
        const candidate = normalizeEquipmentCode(`${prefix}${normalizedQuery}`);
        if (existingCanonicals.has(candidate)) continue;
        if (!creationSuggestions.some((s) => s.canonicalCode === candidate)) {
          creationSuggestions.push({
            canonicalCode: candidate,
            derivedPrefix: prefix,
            displayTitle: `Thêm ${candidate}`
          });
        }
      }
    } else if (LETTER_RE.test(normalizedQuery)) {
      if (!existingCanonicals.has(normalizedQuery)) {
        creationSuggestions.push({
          canonicalCode: normalizedQuery,
          derivedPrefix: extractLeadingEquipmentPrefix(normalizedQuery),
          displayTitle: `Thêm ${normalizedQuery}`
        });
      }
    }
  }

  return {
    normalizedQuery,
    detectedPrefixes,
    matches,
    creationSuggestions,
    showCustomCodeAction: true,
    customCodePrefill: normalizedQuery
  };
}

export interface EquipmentPickerAttendanceContext {
  workDate: string;
  today: string;
  effectiveStartMinute: number;
  effectiveEndMinute: number | null;
  isToday: boolean;
  hasInvalidInterval: boolean;
  isEffectiveActive: boolean;
  isEffectiveScheduledFuture: boolean;
  requiresLiveCustody: boolean;
  allowTransferOccupied: boolean;
  allowSelectingOccupied: boolean;
}

/**
 * Resolves effective equipment-picker eligibility & transfer permission for a specific attendance entry
 * (v2.11.4 / v2.11.6). Accounts for workDate, individual vs shared hours (distinguishing absent override vs
 * explicit null active override), invalid intermediate intervals (start >= end), and same-day future scheduled
 * checkout semantics.
 */
export function resolveEquipmentPickerContext(input: {
  workDate: string;
  today: string;
  effectiveStartMinute: number;
  effectiveEndMinute: number | null;
  nowMinute: number;
  supportsActiveTransfer?: boolean;
}): EquipmentPickerAttendanceContext {
  const supportsActiveTransfer = input.supportsActiveTransfer ?? true;
  const isToday = input.workDate === input.today;
  const hasInvalidInterval =
    input.effectiveEndMinute !== null && input.effectiveEndMinute <= input.effectiveStartMinute;
  const isEffectiveActive = !hasInvalidInterval && isToday && input.effectiveEndMinute === null;
  const isEffectiveScheduledFuture =
    !hasInvalidInterval && isToday && input.effectiveEndMinute !== null && input.effectiveEndMinute > input.nowMinute;
  const requiresLiveCustody = isEffectiveActive || isEffectiveScheduledFuture;

  return {
    workDate: input.workDate,
    today: input.today,
    effectiveStartMinute: input.effectiveStartMinute,
    effectiveEndMinute: input.effectiveEndMinute,
    isToday,
    hasInvalidInterval,
    isEffectiveActive,
    isEffectiveScheduledFuture,
    requiresLiveCustody,
    allowTransferOccupied: supportsActiveTransfer && isEffectiveActive,
    allowSelectingOccupied: !hasInvalidInterval && !requiresLiveCustody
  };
}

export function resolveDraftWorkerEquipmentPickerContext(input: {
  workerId: string;
  workDate: string;
  today: string;
  sharedStartMinute: number;
  sharedEndMinute: number | null;
  customStartMap: Record<string, number>;
  customEndMap: Record<string, number | null>;
  nowMinute: number;
  supportsActiveTransfer?: boolean;
}): EquipmentPickerAttendanceContext {
  const effectiveStartMinute =
    input.workerId in input.customStartMap ? input.customStartMap[input.workerId] : input.sharedStartMinute;
  const effectiveEndMinute =
    input.workerId in input.customEndMap ? input.customEndMap[input.workerId] : input.sharedEndMinute;
  return resolveEquipmentPickerContext({
    workDate: input.workDate,
    today: input.today,
    effectiveStartMinute,
    effectiveEndMinute,
    nowMinute: input.nowMinute,
    supportsActiveTransfer: input.supportsActiveTransfer
  });
}
