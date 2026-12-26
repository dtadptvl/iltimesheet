import React, { useMemo, useState } from 'react';
import {
  Archive,
  ArchiveRestore,
  Camera,
  Check,
  ChevronLeft,
  ChevronRight,
  Clock,
  Eye,
  EyeOff,
  MapPin,
  MoreHorizontal,
  Pencil,
  Play,
  Plus,
  RotateCcw,
  Search,
  Square,
  Trash2,
  UserPlus
} from 'lucide-react';
import type { AppDataset, CommitFn, Worker, WorkSite } from '../core/types';
import {
  compareEquipment,
  compareSites,
  compareWorkers,
  maskCCCD,
  matchesSearch,
  normalizeEquipmentCode,
  potentialDuplicateWorkers,
  workerDisplayIdentifier,
  workerDisplayName,
  workerSearchableText
} from '../core/vietnamese';
import {
  activeSessionForEquipment,
  buildArchiveSiteOps,
  buildAssignUnassignedEquipmentSiteOps,
  buildAssignUnassignedWorkerSiteOps,
  buildCreateSiteOps,
  buildCreateWorkerOps,
  buildDeleteEmptySiteOps,
  buildFindOrCreateEquipmentOps,
  buildRenameSiteOps,
  buildRestoreEquipmentOps,
  buildRestoreSiteOps,
  buildRestoreWorkerOps,
  buildSoftDeleteEquipmentOps,
  buildSoftDeleteWorkerOps,
  buildUpdateWorkerOps,
  canonicalLegacyDefaultSiteId,
  getSiteUsageStats,
  sessionMatchesSite
} from '../core/operations';
import { weeklyPayrollForWorker } from '../core/payroll';
import {
  addDaysISO,
  cycleEndISO,
  defaultPayrollCycleStartISO,
  displayDDMM,
  displayDDMMYYYY,
  formatClockColon,
  formatDurationShortVietnamese,
  formatVND,
  todayVN,
  weekdayVietnamese
} from '../core/time';
import { Modal } from '../components/Modal';
import { BulkCheckInModal, CheckoutModal, DayDetailModal } from '../components/AttendanceModals';

interface WorkersViewProps {
  dataset: AppDataset;
  selectedSiteId: string | null;
  initialSubTab?: SubTab;
  onSelectSite: (siteId: string) => void;
  onCommit: CommitFn;
  onRefresh?: () => Promise<AppDataset | null>;
}

type SubTab = 'workers' | 'equipment' | 'sites';

export const WorkersView: React.FC<WorkersViewProps> = ({
  dataset,
  selectedSiteId,
  initialSubTab = 'workers',
  onSelectSite,
  onCommit,
  onRefresh
}) => {
  const [subTab, setSubTab] = useState<SubTab>(initialSubTab);
  const [search, setSearch] = useState('');
  const [showDeleted, setShowDeleted] = useState(false);

  // Worker modal & quick-action state
  const [editingWorker, setEditingWorker] = useState<Worker | 'new' | null>(null);
  const [viewingWorker, setViewingWorker] = useState<Worker | null>(null);
  const [revealCCCD, setRevealCCCD] = useState(false);
  const [openWorkerMenuId, setOpenWorkerMenuId] = useState<string | null>(null);
  const [quickCheckInWorker, setQuickCheckInWorker] = useState<Worker | null>(null);
  const [checkoutTarget, setCheckoutTarget] = useState<{ worker: Worker; session: AppDataset['sessions'][number] } | null>(null);
  const [editTodayWorker, setEditTodayWorker] = useState<Worker | null>(null);

  // Site management modal state
  const [renamingSite, setRenamingSite] = useState<WorkSite | null>(null);
  const [renameSiteInput, setRenameSiteInput] = useState('');
  const [renameSiteError, setRenameSiteError] = useState<string | null>(null);
  const [archivedHistorySite, setArchivedHistorySite] = useState<WorkSite | null>(null);
  const [archivedHistoryCycleStart, setArchivedHistoryCycleStart] = useState<string>(() =>
    defaultPayrollCycleStartISO(todayVN())
  );

  // Worker editor fields
  const [formName, setFormName] = useState('');
  const [formIdent, setFormIdent] = useState('');
  const [formNotes, setFormNotes] = useState('');
  const [formActive, setFormActive] = useState(true);
  const [formError, setFormError] = useState<string | null>(null);
  const [dupConfirm, setDupConfirm] = useState<Worker[] | null>(null);

  // Equipment & Site inline inputs
  const [newEqCode, setNewEqCode] = useState('');
  const [newSiteName, setNewSiteName] = useState('');
  const [inlineError, setInlineError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);

  const activeSites = useMemo(
    () => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites),
    [dataset.sites]
  );
  const currentSiteName = activeSites.find((s) => s.id === selectedSiteId)?.name || 'Site hiện tại';

  const openWorkerModal = (w: Worker | 'new') => {
    setFormError(null);
    setDupConfirm(null);
    if (w === 'new') {
      setFormName('');
      setFormIdent('');
      setFormNotes('');
      setFormActive(true);
    } else {
      setFormName(w.fullName);
      setFormIdent(w.cccd || (w.birthYear != null ? String(w.birthYear) : ''));
      setFormNotes(w.notes || '');
      setFormActive(w.isActive);
    }
    setEditingWorker(w);
  };

  const handleSaveWorker = async (forceDup = false) => {
    setFormError(null);
    setDupConfirm(null);
    try {
      if (editingWorker === 'new') {
        const { worker, ops } = buildCreateWorkerOps(dataset, {
          fullName: formName,
          identifierText: formIdent,
          notes: formNotes,
          siteId: selectedSiteId
        });
        if (!forceDup) {
          const dups = potentialDuplicateWorkers(worker.fullName, worker.birthYear, worker.cccd, dataset.workers, worker.id, selectedSiteId);
          if (dups.length > 0) {
            setDupConfirm(dups);
            return;
          }
        }
        setSaving(true);
        const ok = await onCommit(ops, `Đã thêm nhân công ${worker.fullName}`);
        if (ok) setEditingWorker(null);
      } else if (editingWorker) {
        const { worker, ops } = buildUpdateWorkerOps(dataset, editingWorker, {
          fullName: formName,
          identifierText: formIdent,
          notes: formNotes,
          isActive: formActive
        });
        if (!forceDup) {
          const dups = potentialDuplicateWorkers(
            worker.fullName,
            worker.birthYear,
            worker.cccd,
            dataset.workers,
            editingWorker.id,
            editingWorker.siteId ?? selectedSiteId
          );
          if (dups.length > 0) {
            setDupConfirm(dups);
            return;
          }
        }
        setSaving(true);
        const ok = await onCommit(ops, 'Đã cập nhật nhân công');
        if (ok) setEditingWorker(null);
      }
    } catch (e) {
      setFormError(e instanceof Error ? e.message : 'Không thể lưu nhân công.');
    } finally {
      setSaving(false);
    }
  };

  const visibleWorkers = useMemo(
    () =>
      dataset.workers
        .filter((w) =>
          showDeleted
            ? Boolean(w.deletedAt) && (!selectedSiteId || w.siteId === selectedSiteId)
            : !w.deletedAt && (!selectedSiteId || w.siteId === selectedSiteId)
        )
        .filter((w) => !search.trim() || matchesSearch(search, workerSearchableText(w)))
        .sort(compareWorkers),
    [dataset.workers, showDeleted, search, selectedSiteId]
  );

  const unassignedWorkers = useMemo(
    () =>
      !showDeleted && selectedSiteId
        ? dataset.workers
            .filter((w) => !w.deletedAt && !w.siteId)
            .filter((w) => !search.trim() || matchesSearch(search, workerSearchableText(w)))
            .sort(compareWorkers)
        : [],
    [dataset.workers, showDeleted, selectedSiteId, search]
  );

  const visibleEquipment = useMemo(
    () =>
      dataset.equipment
        .filter((e) =>
          showDeleted
            ? Boolean(e.deletedAt) && (!selectedSiteId || e.siteId === selectedSiteId)
            : !e.deletedAt && (!selectedSiteId || e.siteId === selectedSiteId)
        )
        .filter((e) => !search.trim() || matchesSearch(search, `${e.code} ${e.notes || ''}`))
        .sort(compareEquipment),
    [dataset.equipment, showDeleted, search, selectedSiteId]
  );

  const unassignedEquipment = useMemo(
    () =>
      !showDeleted && selectedSiteId
        ? dataset.equipment
            .filter((e) => !e.deletedAt && !e.siteId)
            .filter((e) => !search.trim() || matchesSearch(search, `${e.code} ${e.notes || ''}`))
            .sort(compareEquipment)
        : [],
    [dataset.equipment, showDeleted, selectedSiteId, search]
  );

  const visibleActiveSites = useMemo(
    () =>
      dataset.sites
        .filter((s) => !s.deletedAt && s.isActive)
        .filter((s) => !search.trim() || matchesSearch(search, s.name))
        .sort(compareSites),
    [dataset.sites, search]
  );

  const visibleArchivedSites = useMemo(
    () =>
      dataset.sites
        .filter((s) => !s.deletedAt && !s.isActive)
        .filter((s) => !search.trim() || matchesSearch(search, s.name))
        .sort(compareSites),
    [dataset.sites, search]
  );

  const visibleSitesCount = visibleActiveSites.length + visibleArchivedSites.length;

  const eqCodeById = useMemo(() => new Map(dataset.equipment.map((e) => [e.id, e.code])), [dataset.equipment]);

  const activeSessionByWorkerId = useMemo(() => {
    const m = new Map<string, AppDataset['sessions'][number]>();
    for (const s of dataset.sessions) {
      if (!s.deletedAt && s.state === 'active') m.set(s.workerId, s);
    }
    return m;
  }, [dataset.sessions]);

  const recentEqCodeByWorkerId = useMemo(() => {
    const latest = new Map<string, { ts: string; code: string }>();
    for (const s of dataset.sessions) {
      if (s.deletedAt || !s.equipmentId) continue;
      const code = eqCodeById.get(s.equipmentId);
      if (!code) continue;
      const ts = `${s.workDate}|${String(s.startMinute ?? 0).padStart(4, '0')}`;
      const prev = latest.get(s.workerId);
      if (!prev || ts > prev.ts) latest.set(s.workerId, { ts, code });
    }
    const out = new Map<string, string>();
    for (const [wid, v] of latest.entries()) out.set(wid, v.code);
    return out;
  }, [dataset.sessions, eqCodeById]);

  const legacyDefaultSiteId = useMemo(() => canonicalLegacyDefaultSiteId(dataset), [dataset]);

  const archivedSiteHistory = useMemo(() => {
    if (!archivedHistorySite) return { payrolls: [], recentDates: [] as Array<{ date: string; count: number }> };
    const siteSessions = dataset.sessions.filter(
      (s) => !s.deletedAt && sessionMatchesSite(s, archivedHistorySite.id, legacyDefaultSiteId)
    );
    const byDate = new Map<string, Set<string>>();
    for (const s of siteSessions) {
      if (!byDate.has(s.workDate)) byDate.set(s.workDate, new Set());
      byDate.get(s.workDate)!.add(s.workerId);
    }
    const recentDates = Array.from(byDate.entries())
      .map(([date, set]) => ({ date, count: set.size }))
      .sort((a, b) => (a.date < b.date ? 1 : -1));

    const payrolls = dataset.workers
      .map((w) =>
        weeklyPayrollForWorker(
          w,
          archivedHistoryCycleStart,
          dataset.sessions,
          dataset.payments,
          dataset.payrollRules,
          archivedHistorySite.id,
          legacyDefaultSiteId
        )
      )
      .filter(
        (p) => p.scopedAttendanceDayCount > 0 || (p.worker.siteId === archivedHistorySite.id && p.totalPaidVND > 0)
      )
      .sort((a, b) => compareWorkers(a.worker, b.worker));

    return { payrolls, recentDates };
  }, [archivedHistorySite, archivedHistoryCycleStart, dataset, legacyDefaultSiteId]);

  const activeWorkerCount = dataset.workers.filter((w) => !w.deletedAt && (!selectedSiteId || w.siteId === selectedSiteId)).length;
  const activeEquipmentCount = dataset.equipment.filter((e) => !e.deletedAt && (!selectedSiteId || e.siteId === selectedSiteId)).length;

  return (
    <div className="space-y-4 pb-20 md:pb-6">
      {/* Sub-tabs + Primary Action */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3 il-card p-3.5">
        <div className="flex items-center gap-1 bg-[var(--color-surface-muted)] p-1 rounded-[10px]">
          {(
            [
              ['workers', `Nhân công (${activeWorkerCount})`],
              ['equipment', `Mã máy (${activeEquipmentCount})`],
              ['sites', `Site (${visibleSitesCount})`]
            ] as const
          ).map(([key, label]) => (
            <button
              key={key}
              type="button"
              onClick={() => {
                setSubTab(key);
                setShowDeleted(false);
                setInlineError(null);
              }}
              className={`min-h-9 px-3 rounded-lg text-xs font-semibold transition-colors cursor-pointer ${
                subTab === key
                  ? 'bg-[var(--color-surface-elevated)] text-[var(--color-ink-primary)] shadow-xs'
                  : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
              }`}
            >
              {label}
            </button>
          ))}
        </div>

        <div className="flex items-center gap-2">
          {subTab !== 'sites' && (
            <button
              type="button"
              onClick={() => setShowDeleted((v) => !v)}
              className={`min-h-10 px-3 rounded-xl border text-xs font-semibold cursor-pointer ${
                showDeleted
                  ? 'border-amber-400 bg-amber-50 text-amber-800 dark:bg-amber-950/40 dark:text-amber-300'
                  : 'border-slate-200 dark:border-slate-700 text-slate-600 dark:text-slate-300'
              }`}
            >
              {showDeleted ? 'Đang xem đã xóa' : 'Đã xóa'}
            </button>
          )}
          {subTab === 'workers' && (
            <button
              type="button"
              onClick={() => openWorkerModal('new')}
              className="min-h-10 px-3.5 rounded-xl bg-blue-600 hover:bg-blue-700 text-white text-xs font-semibold inline-flex items-center gap-1.5 cursor-pointer"
            >
              <UserPlus className="w-4 h-4" />
              Thêm nhân công
            </button>
          )}
        </div>
      </div>

      {/* Search + Inline Add for Equipment/Sites */}
      <div className="flex flex-col sm:flex-row gap-2.5">
        <div className="relative flex-1 max-w-md">
          <Search className="w-4 h-4 text-slate-400 absolute left-3 top-1/2 -translate-y-1/2" />
          <input
            type="text"
            placeholder={
              subTab === 'workers'
                ? 'Tìm tên, năm sinh hoặc CCCD...'
                : subTab === 'equipment'
                  ? 'Tìm mã máy...'
                  : 'Tìm Site...'
            }
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            className="w-full min-h-10 pl-9 pr-3 rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900 text-sm"
          />
        </div>

        {subTab === 'equipment' && !showDeleted && (
          <div className="flex gap-2">
            <input
              type="text"
              placeholder="Thêm mã máy (VD: IL43)"
              value={newEqCode}
              onChange={(e) => {
                setNewEqCode(normalizeEquipmentCode(e.target.value));
                setInlineError(null);
              }}
              className="min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900 text-sm uppercase font-medium w-48"
            />
            <button
              type="button"
              disabled={saving || !newEqCode.trim()}
              onClick={async () => {
                setInlineError(null);
                try {
                  const { equipment, ops, reused } = buildFindOrCreateEquipmentOps(dataset, newEqCode, selectedSiteId);
                  if (ops.length > 0) {
                    setSaving(true);
                    await onCommit(ops, reused ? `Đã khôi phục mã máy ${equipment.code}` : `Đã thêm mã máy ${equipment.code}`);
                  } else {
                    setInlineError(`Mã máy ${equipment.code} đã tồn tại trong Site hiện tại.`);
                  }
                  setNewEqCode('');
                } catch (e) {
                  setInlineError(e instanceof Error ? e.message : 'Không thể thêm mã máy.');
                } finally {
                  setSaving(false);
                }
              }}
              className="min-h-10 px-3.5 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-xs font-semibold inline-flex items-center gap-1 cursor-pointer"
            >
              <Plus className="w-4 h-4" />
              Thêm
            </button>
          </div>
        )}

        {subTab === 'sites' && (
          <div className="flex gap-2">
            <input
              type="text"
              placeholder="Tên Site mới..."
              value={newSiteName}
              onChange={(e) => setNewSiteName(e.target.value)}
              className="min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-800 bg-white dark:bg-slate-900 text-sm w-48"
            />
            <button
              type="button"
              disabled={saving || !newSiteName.trim()}
              onClick={async () => {
                setInlineError(null);
                try {
                  const { site, ops } = buildCreateSiteOps(dataset, newSiteName);
                  if (ops.length > 0) {
                    setSaving(true);
                    await onCommit(ops, `Đã thêm Site ${site.name}`);
                  }
                  setNewSiteName('');
                } catch (e) {
                  setInlineError(e instanceof Error ? e.message : 'Không thể thêm Site.');
                } finally {
                  setSaving(false);
                }
              }}
              className="min-h-10 px-3.5 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-xs font-semibold inline-flex items-center gap-1 cursor-pointer"
            >
              <Plus className="w-4 h-4" />
              Thêm Site
            </button>
          </div>
        )}
      </div>

      {inlineError && (
        <div className="p-3 rounded-xl bg-red-50 dark:bg-red-950/40 border border-red-200 dark:border-red-900 text-xs text-red-700 dark:text-red-300">
          {inlineError}
        </div>
      )}

      {/* WORKERS LIST */}
      {subTab === 'workers' && (
        <>
          {/* Desktop Table */}
          <div className="hidden md:block bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 overflow-hidden">
            <table className="w-full text-left border-collapse">
              <thead>
                <tr className="border-b border-slate-200 dark:border-slate-800 bg-slate-50/80 dark:bg-slate-950/60 text-[11px] font-semibold uppercase tracking-wider text-slate-500">
                  <th className="py-2.5 px-4">Họ và tên</th>
                  <th className="py-2.5 px-3">Năm sinh / CCCD</th>
                  <th className="py-2.5 px-3">Ghi chú</th>
                  <th className="py-2.5 px-3">Trạng thái</th>
                  <th className="py-2.5 px-4 text-right">Thao tác</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-slate-100 dark:divide-slate-800 text-sm">
                {visibleWorkers.map((w) => (
                  <tr key={w.id} className="hover:bg-slate-50/80 dark:hover:bg-slate-800/40">
                    <td className="py-2.5 px-4 font-semibold text-slate-900 dark:text-slate-100">
                      <button
                        type="button"
                        onClick={() => {
                          setViewingWorker(w);
                          setRevealCCCD(false);
                        }}
                        className="hover:text-blue-600 dark:hover:text-blue-400 text-left cursor-pointer"
                      >
                        {w.fullName}
                      </button>
                    </td>
                    <td className="py-2.5 px-3 text-xs tabular-nums text-slate-600 dark:text-slate-300">
                      {workerDisplayIdentifier(w) || '—'}
                    </td>
                    <td className="py-2.5 px-3 text-xs text-slate-500 max-w-xs truncate">{w.notes || '—'}</td>
                    <td className="py-2.5 px-3">
                      {w.deletedAt ? (
                        <span className="px-2 py-0.5 rounded-full text-xs font-semibold bg-red-100 text-red-700 dark:bg-red-950/50 dark:text-red-300">
                          Đã xóa
                        </span>
                      ) : w.isActive ? (
                        <span className="px-2 py-0.5 rounded-full text-xs font-semibold bg-emerald-100 text-emerald-700 dark:bg-emerald-950/50 dark:text-emerald-300">
                          Hoạt động
                        </span>
                      ) : (
                        <span className="px-2 py-0.5 rounded-full text-xs font-semibold bg-slate-100 text-slate-600 dark:bg-slate-800 dark:text-slate-400">
                          Tạm ngừng
                        </span>
                      )}
                    </td>
                    <td className="py-2.5 px-4">
                      <div className="flex items-center justify-end gap-1">
                        {w.deletedAt ? (
                          <button
                            type="button"
                            onClick={() => onCommit(buildRestoreWorkerOps(w), `Đã khôi phục ${w.fullName}`)}
                            className="px-2.5 py-1.5 rounded-lg bg-blue-50 text-blue-700 dark:bg-blue-950/60 dark:text-blue-300 text-xs font-semibold inline-flex items-center gap-1 cursor-pointer"
                          >
                            <RotateCcw className="w-3.5 h-3.5" />
                            Khôi phục
                          </button>
                        ) : (
                          <>
                            <button
                              type="button"
                              onClick={() => openWorkerModal(w)}
                              aria-label={`Sửa ${w.fullName}`}
                              className="w-9 h-9 rounded-lg hover:bg-slate-100 dark:hover:bg-slate-800 inline-flex items-center justify-center text-slate-600 dark:text-slate-300 cursor-pointer"
                            >
                              <Pencil className="w-4 h-4" />
                            </button>
                            <button
                              type="button"
                              onClick={() => {
                                if (window.confirm(`Xóa nhân công ${workerDisplayName(w)}? Lịch sử công và lương vẫn được giữ nguyên.`)) {
                                  onCommit(buildSoftDeleteWorkerOps(dataset, w), `Đã xóa ${w.fullName}`);
                                }
                              }}
                              aria-label={`Xóa ${w.fullName}`}
                              className="w-9 h-9 rounded-lg hover:bg-red-50 dark:hover:bg-red-950/40 inline-flex items-center justify-center text-red-600 cursor-pointer"
                            >
                              <Trash2 className="w-4 h-4" />
                            </button>
                          </>
                        )}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          {/* Compact 2-Line Mobile Worker Cards (Section 4) */}
          <div className="md:hidden space-y-2">
            {visibleWorkers.map((w) => {
              const activeSession = activeSessionByWorkerId.get(w.id);
              const activeEqCode = activeSession?.equipmentId ? eqCodeById.get(activeSession.equipmentId) : null;
              const recentEqCode = recentEqCodeByWorkerId.get(w.id) || null;
              const menuOpen = openWorkerMenuId === w.id;

              if (w.deletedAt) {
                return (
                  <div key={w.id} className="il-card p-3 flex items-center justify-between gap-2">
                    <div className="min-w-0">
                      <p className="text-sm font-semibold text-[var(--color-ink-secondary)] break-words">{workerDisplayName(w)}</p>
                      <p className="text-xs text-[var(--color-ink-muted)]">Đã ẩn khỏi chấm công mới</p>
                    </div>
                    <button
                      type="button"
                      onClick={() => onCommit(buildRestoreWorkerOps(w), `Đã khôi phục ${w.fullName}`)}
                      className="min-h-10 px-3 rounded-[10px] il-btn-soft-primary text-xs font-semibold shrink-0 cursor-pointer"
                    >
                      Khôi phục
                    </button>
                  </div>
                );
              }

              if (activeSession) {
                return (
                  <div key={w.id} className="il-card p-3 flex items-center justify-between gap-2.5">
                    <button
                      type="button"
                      onClick={() => {
                        setViewingWorker(w);
                        setRevealCCCD(false);
                      }}
                      className="text-left min-w-0 flex-1 space-y-1 cursor-pointer"
                    >
                      <div className="flex items-center gap-1.5">
                        <span className="w-2 h-2 rounded-full bg-[var(--color-active)] shrink-0" />
                        <p className="text-sm font-bold text-[var(--color-ink-primary)] break-words">{workerDisplayName(w)}</p>
                      </div>
                      <div className="flex items-center gap-2 pl-3.5 text-xs text-[var(--color-ink-secondary)] tabular-nums">
                        {activeEqCode ? (
                          <span className="inline-flex items-center gap-1 font-semibold">
                            <Camera className="w-3 h-3" /> {activeEqCode}
                          </span>
                        ) : (
                          <span className="text-[var(--color-warning)] font-semibold">Thiếu máy</span>
                        )}
                        <span className="text-[var(--color-ink-muted)]">·</span>
                        <span>Từ {formatClockColon(activeSession.startMinute ?? 0)}</span>
                      </div>
                    </button>
                    <button
                      type="button"
                      onClick={() => setCheckoutTarget({ worker: w, session: activeSession })}
                      aria-label={`Ra ca cho ${w.fullName}`}
                      className="min-h-11 min-w-11 rounded-[10px] il-btn-destructive-soft inline-flex items-center justify-center shrink-0 cursor-pointer"
                    >
                      <Square className="w-3.5 h-3.5 fill-current" />
                    </button>
                  </div>
                );
              }

              return (
                <div key={w.id} className="il-card px-3 py-2.5 space-y-1">
                  <div className="flex items-center justify-between gap-2">
                    <button
                      type="button"
                      onClick={() => {
                        setViewingWorker(w);
                        setRevealCCCD(false);
                      }}
                      className="text-left min-w-0 flex-1 py-1 cursor-pointer"
                    >
                      <p className="text-sm font-bold text-[var(--color-ink-primary)] break-words">
                        {workerDisplayName(w)}
                      </p>
                    </button>
                    <div className="flex items-center gap-1.5 shrink-0 relative">
                      {w.isActive && (
                        <button
                          type="button"
                          onClick={() => setQuickCheckInWorker(w)}
                          className="min-h-10 px-3 rounded-lg il-btn-soft-primary text-xs font-semibold cursor-pointer"
                        >
                          Vào ca
                        </button>
                      )}
                      <button
                        type="button"
                        onClick={() => setOpenWorkerMenuId(menuOpen ? null : w.id)}
                        aria-label={`Thao tác khác cho ${w.fullName}`}
                        className="min-h-10 min-w-10 rounded-lg il-surface-muted text-[var(--color-ink-secondary)] inline-flex items-center justify-center cursor-pointer"
                      >
                        <MoreHorizontal className="w-4 h-4" />
                      </button>
                      {menuOpen && (
                        <div className="absolute right-0 top-11 w-44 rounded-xl il-surface-elevated shadow-xl p-1.5 z-30 space-y-1">
                          <button
                            type="button"
                            onClick={() => {
                              setOpenWorkerMenuId(null);
                              openWorkerModal(w);
                            }}
                            className="w-full min-h-9 px-2.5 rounded-lg hover:bg-[var(--color-surface-muted)] text-left text-xs font-semibold text-[var(--color-ink-primary)] inline-flex items-center gap-2 cursor-pointer"
                          >
                            <Pencil className="w-3.5 h-3.5" /> Sửa thông tin
                          </button>
                          <button
                            type="button"
                            onClick={() => {
                              setOpenWorkerMenuId(null);
                              if (window.confirm(`Xóa nhân công ${workerDisplayName(w)}? Lịch sử công và lương vẫn được giữ nguyên.`)) {
                                onCommit(buildSoftDeleteWorkerOps(dataset, w), `Đã xóa ${w.fullName}`);
                              }
                            }}
                            className="w-full min-h-9 px-2.5 rounded-lg hover:bg-[var(--color-destructive-bg)] text-left text-xs font-semibold text-[var(--color-destructive)] inline-flex items-center gap-2 cursor-pointer"
                          >
                            <Trash2 className="w-3.5 h-3.5" /> Xóa nhân công
                          </button>
                        </div>
                      )}
                    </div>
                  </div>
                  {recentEqCode && (
                    <div className="flex items-center gap-1.5 text-xs text-[var(--color-ink-secondary)] tabular-nums">
                      <Camera className="w-3.5 h-3.5 shrink-0" />
                      <span>Gần đây: {recentEqCode}</span>
                    </div>
                  )}
                </div>
              );
            })}
          </div>

          {unassignedWorkers.length > 0 && selectedSiteId && (
            <div className="bg-amber-50/70 dark:bg-amber-950/20 rounded-2xl border border-amber-200 dark:border-amber-900 p-3.5 space-y-2">
              <p className="text-xs font-semibold text-amber-900 dark:text-amber-200">
                Nhân công chưa gán Site ({unassignedWorkers.length})
              </p>
              <div className="space-y-1.5">
                {unassignedWorkers.map((w) => (
                  <div key={w.id} className="flex items-center justify-between gap-2 text-sm">
                    <span className="font-medium">{workerDisplayName(w)}</span>
                    <button
                      type="button"
                      onClick={() =>
                        onCommit(buildAssignUnassignedWorkerSiteOps(dataset, w, selectedSiteId), `Đã gán ${w.fullName} vào ${currentSiteName}`)
                      }
                      className="px-2.5 py-1 rounded-lg bg-blue-600 text-white text-xs font-semibold cursor-pointer"
                    >
                      Gán vào {currentSiteName}
                    </button>
                  </div>
                ))}
              </div>
            </div>
          )}
        </>
      )}

      {/* EQUIPMENT LIST */}
      {subTab === 'equipment' && (
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2.5">
          {visibleEquipment.map((eq) => {
            const holderSession = activeSessionForEquipment(dataset, eq.id);
            const holder = holderSession ? dataset.workers.find((w) => w.id === holderSession.workerId) : null;
            return (
              <div
                key={eq.id}
                className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-3.5 flex items-center justify-between gap-2"
              >
                <div className="min-w-0 space-y-1">
                  <div className="flex items-center gap-1.5">
                    <Camera className="w-4 h-4 text-blue-600 dark:text-blue-400 shrink-0" />
                    <span className="font-bold text-sm text-slate-900 dark:text-slate-100">{eq.code}</span>
                  </div>
                  {eq.deletedAt ? (
                    <span className="inline-block text-[11px] font-semibold px-2 py-0.5 rounded-full bg-red-100 text-red-700">
                      Đã xóa
                    </span>
                  ) : holder ? (
                    <span className="inline-block text-[11px] font-semibold px-2 py-0.5 rounded-full bg-amber-100 text-amber-800 dark:bg-amber-950/60 dark:text-amber-300">
                      Đang giữ · {holder.fullName}
                    </span>
                  ) : (
                    <span className="inline-block text-[11px] font-semibold px-2 py-0.5 rounded-full bg-emerald-100 text-emerald-700 dark:bg-emerald-950/60 dark:text-emerald-300">
                      Sẵn sàng
                    </span>
                  )}
                </div>
                <div>
                  {eq.deletedAt ? (
                    <button
                      type="button"
                      onClick={async () => {
                        setInlineError(null);
                        try {
                          await onCommit(buildRestoreEquipmentOps(dataset, eq), `Đã khôi phục mã máy ${eq.code}`);
                        } catch (e) {
                          setInlineError(e instanceof Error ? e.message : 'Không thể khôi phục.');
                        }
                      }}
                      className="min-h-10 px-3 rounded-xl bg-blue-50 text-blue-700 text-xs font-semibold cursor-pointer"
                    >
                      Khôi phục
                    </button>
                  ) : (
                    <div className="flex items-center gap-1">
                      <button
                        type="button"
                        disabled={Boolean(holder)}
                        onClick={async () => {
                          setInlineError(null);
                          if (!window.confirm(`Xóa mã máy ${eq.code}? Lịch sử sử dụng vẫn được giữ nguyên.`)) return;
                          try {
                            await onCommit(buildSoftDeleteEquipmentOps(dataset, eq), `Đã xóa mã máy ${eq.code}`);
                          } catch (e) {
                            setInlineError(e instanceof Error ? e.message : 'Không thể xóa mã máy.');
                          }
                        }}
                        aria-label={`Xóa mã máy ${eq.code}`}
                        className="min-h-10 min-w-10 rounded-xl text-red-600 hover:bg-red-50 dark:hover:bg-red-950/40 disabled:opacity-30 inline-flex items-center justify-center cursor-pointer"
                      >
                        <Trash2 className="w-4 h-4" />
                      </button>
                    </div>
                  )}
                </div>
              </div>
            );
          })}
          {unassignedEquipment.length > 0 && selectedSiteId && (
            <div className="sm:col-span-2 lg:col-span-3 bg-amber-50/70 dark:bg-amber-950/20 rounded-2xl border border-amber-200 dark:border-amber-900 p-3.5 space-y-2">
              <p className="text-xs font-semibold text-amber-900 dark:text-amber-200">
                Mã máy chưa gán Site ({unassignedEquipment.length})
              </p>
              <div className="flex flex-wrap gap-2">
                {unassignedEquipment.map((eq) => (
                  <button
                    key={eq.id}
                    type="button"
                    onClick={() =>
                      onCommit(buildAssignUnassignedEquipmentSiteOps(dataset, eq, selectedSiteId), `Đã gán máy ${eq.code} vào ${currentSiteName}`)
                    }
                    className="px-3 py-1.5 rounded-xl bg-white dark:bg-slate-900 border border-amber-300 text-xs font-semibold inline-flex items-center gap-1.5 cursor-pointer"
                  >
                    <Camera className="w-3.5 h-3.5 text-blue-600" />
                    <span>{eq.code}</span>
                    <span className="text-blue-600">→ {currentSiteName}</span>
                  </button>
                ))}
              </div>
            </div>
          )}
        </div>
      )}

      {/* FULL SITE MANAGEMENT (Section 7: Create, Rename, Select, Archive, Restore, Delete Empty, Counts & Archived History) */}
      {subTab === 'sites' && (
        <div className="space-y-4">
          <div className="space-y-2">
            <div className="flex items-center justify-between px-1">
              <h3 className="text-xs font-semibold uppercase tracking-wider text-[var(--color-ink-muted)]">
                Site đang hoạt động ({visibleActiveSites.length})
              </h3>
            </div>
            <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-2.5">
              {visibleActiveSites.map((site) => {
                const isCurrent = site.id === selectedSiteId;
                const stats = getSiteUsageStats(dataset, site.id);
                return (
                  <div
                    key={site.id}
                    className={`il-card p-3.5 space-y-2.5 ${
                      isCurrent ? 'ring-1 ring-[var(--color-primary-border)]' : ''
                    }`}
                  >
                    <div className="flex items-start justify-between gap-2">
                      <div className="flex items-center gap-2 min-w-0">
                        <MapPin className="w-4 h-4 text-[var(--color-ink-secondary)] shrink-0" />
                        <div className="min-w-0">
                          <div className="flex items-center gap-1.5 flex-wrap">
                            <p className="font-semibold text-sm text-[var(--color-ink-primary)] truncate">{site.name}</p>
                            {isCurrent && (
                              <span className="px-2 py-0.5 rounded-md bg-[var(--color-primary-soft)] text-[var(--color-primary-text)] text-[11px] font-semibold inline-flex items-center gap-1">
                                <Check className="w-3 h-3" /> Đang chọn
                              </span>
                            )}
                          </div>
                          <p className="text-xs text-[var(--color-ink-secondary)] tabular-nums mt-0.5">
                            {stats.activeWorkersCount} nhân công · {stats.activeEquipmentCount} mã máy
                          </p>
                        </div>
                      </div>
                      {!isCurrent && (
                        <button
                          type="button"
                          onClick={() => onSelectSite(site.id)}
                          className="min-h-9 px-2.5 rounded-lg il-btn-soft-primary text-xs font-semibold shrink-0 cursor-pointer"
                        >
                          Chọn
                        </button>
                      )}
                    </div>

                    {stats.hasActiveBlockers && (
                      <p className="text-[11px] text-[var(--color-warning)] flex items-center gap-1">
                        <Clock className="w-3.5 h-3.5 shrink-0" />
                        <span>
                          Còn {stats.activeSessionsCount} phiên mở / {stats.activeCustodyCount} máy đang giao — chốt ca trước khi lưu trữ.
                        </span>
                      </p>
                    )}

                    <div className="flex items-center gap-1.5 pt-1 border-t border-[var(--color-border)] flex-wrap">
                      <button
                        type="button"
                        onClick={() => {
                          setRenameSiteInput(site.name);
                          setRenameSiteError(null);
                          setRenamingSite(site);
                        }}
                        className="min-h-9 px-2.5 rounded-lg il-surface-muted text-xs font-semibold text-[var(--color-ink-primary)] inline-flex items-center gap-1 cursor-pointer"
                      >
                        <Pencil className="w-3.5 h-3.5" /> Đổi tên
                      </button>

                      <button
                        type="button"
                        disabled={!stats.canArchive}
                        onClick={async () => {
                          setInlineError(null);
                          if (
                            !window.confirm(
                              `Lưu trữ Site "${site.name}"? Site sẽ bị ẩn khỏi danh sách chấm công mới nhưng toàn bộ lịch sử công và lương vẫn được giữ nguyên.`
                            )
                          )
                            return;
                          try {
                            const ops = buildArchiveSiteOps(dataset, site);
                            await onCommit(ops, `Đã lưu trữ Site ${site.name}`);
                          } catch (e) {
                            setInlineError(e instanceof Error ? e.message : 'Không thể lưu trữ Site.');
                          }
                        }}
                        className="min-h-9 px-2.5 rounded-lg il-surface-muted disabled:opacity-40 text-xs font-semibold text-[var(--color-ink-secondary)] inline-flex items-center gap-1 cursor-pointer"
                      >
                        <Archive className="w-3.5 h-3.5" /> Lưu trữ
                      </button>

                      {stats.isGenuinelyEmpty && (
                        <button
                          type="button"
                          disabled={!stats.canDeleteEmpty}
                          onClick={async () => {
                            setInlineError(null);
                            if (!window.confirm(`Xóa vĩnh viễn Site trống "${site.name}"?`)) return;
                            try {
                              const ops = buildDeleteEmptySiteOps(dataset, site);
                              await onCommit(ops, `Đã xóa Site trống ${site.name}`);
                            } catch (e) {
                              setInlineError(e instanceof Error ? e.message : 'Không thể xóa Site.');
                            }
                          }}
                          className="min-h-9 px-2.5 rounded-lg il-btn-destructive-soft disabled:opacity-40 text-xs font-semibold inline-flex items-center gap-1 cursor-pointer"
                        >
                          <Trash2 className="w-3.5 h-3.5" /> Xóa trống
                        </button>
                      )}
                    </div>
                  </div>
                );
              })}
            </div>
          </div>

          {visibleArchivedSites.length > 0 && (
            <div className="space-y-2">
              <div className="px-1">
                <h3 className="text-xs font-semibold uppercase tracking-wider text-[var(--color-ink-muted)]">
                  Site đã lưu trữ ({visibleArchivedSites.length})
                </h3>
                <p className="text-xs text-[var(--color-ink-muted)] mt-0.5">
                  Ẩn khỏi danh sách chọn làm việc và chặn chấm công mới cho đến khi khôi phục. Lịch sử lương & công vẫn xem được bình thường.
                </p>
              </div>
              <div className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-2.5">
                {visibleArchivedSites.map((site) => {
                  const stats = getSiteUsageStats(dataset, site.id);
                  return (
                    <div key={site.id} className="il-card p-3.5 space-y-2.5 opacity-95">
                      <div className="flex items-start justify-between gap-2">
                        <div className="min-w-0">
                          <div className="flex items-center gap-1.5 flex-wrap">
                            <p className="font-semibold text-sm text-[var(--color-ink-secondary)] truncate">{site.name}</p>
                            <span className="px-2 py-0.5 rounded-md il-surface-muted text-[var(--color-ink-muted)] text-[11px] font-semibold">
                              Đã lưu trữ
                            </span>
                          </div>
                          <p className="text-xs text-[var(--color-ink-muted)] tabular-nums mt-0.5">
                            {stats.activeWorkersCount} nhân công · {stats.activeEquipmentCount} mã máy
                          </p>
                        </div>
                        <button
                          type="button"
                          onClick={async () => {
                            setInlineError(null);
                            try {
                              const ops = buildRestoreSiteOps(dataset, site);
                              await onCommit(ops, `Đã khôi phục Site ${site.name}`);
                            } catch (e) {
                              setInlineError(e instanceof Error ? e.message : 'Không thể khôi phục Site.');
                            }
                          }}
                          className="min-h-9 px-2.5 rounded-lg il-btn-soft-primary text-xs font-semibold inline-flex items-center gap-1 shrink-0 cursor-pointer"
                        >
                          <ArchiveRestore className="w-3.5 h-3.5" /> Khôi phục
                        </button>
                      </div>

                      <div className="flex items-center gap-1.5 pt-1 border-t border-[var(--color-border)] flex-wrap">
                        <button
                          type="button"
                          onClick={() => {
                            setArchivedHistoryCycleStart(defaultPayrollCycleStartISO(todayVN()));
                            setArchivedHistorySite(site);
                          }}
                          className="min-h-9 px-2.5 rounded-lg il-surface-muted text-xs font-semibold text-[var(--color-primary-text)] cursor-pointer"
                        >
                          Xem lịch sử & lương
                        </button>
                        <button
                          type="button"
                          onClick={() => {
                            setRenameSiteInput(site.name);
                            setRenameSiteError(null);
                            setRenamingSite(site);
                          }}
                          className="min-h-9 px-2.5 rounded-lg il-surface-muted text-xs font-semibold text-[var(--color-ink-secondary)] inline-flex items-center gap-1 cursor-pointer"
                        >
                          <Pencil className="w-3.5 h-3.5" /> Đổi tên
                        </button>
                        {stats.isGenuinelyEmpty && (
                          <button
                            type="button"
                            onClick={async () => {
                              setInlineError(null);
                              if (!window.confirm(`Xóa vĩnh viễn Site trống "${site.name}"?`)) return;
                              try {
                                const ops = buildDeleteEmptySiteOps(dataset, site);
                                await onCommit(ops, `Đã xóa Site trống ${site.name}`);
                              } catch (e) {
                                setInlineError(e instanceof Error ? e.message : 'Không thể xóa Site.');
                              }
                            }}
                            className="min-h-9 px-2.5 rounded-lg il-btn-destructive-soft text-xs font-semibold inline-flex items-center gap-1 cursor-pointer"
                          >
                            <Trash2 className="w-3.5 h-3.5" /> Xóa trống
                          </button>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>
          )}
        </div>
      )}

      {/* Worker Add / Edit Modal ("Năm sinh / CCCD" single input) */}
      <Modal
        open={editingWorker !== null}
        title={editingWorker === 'new' ? 'Thêm nhân công' : 'Sửa nhân công'}
        onClose={() => setEditingWorker(null)}
        maxWidthClass="max-w-md"
        footer={
          <div className="flex justify-end gap-2">
            <button
              type="button"
              onClick={() => setEditingWorker(null)}
              className="min-h-11 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm cursor-pointer"
            >
              Hủy
            </button>
            <button
              type="button"
              disabled={saving || !formName.trim()}
              onClick={() => handleSaveWorker(false)}
              className="min-h-11 px-5 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-50 text-white text-sm font-semibold cursor-pointer"
            >
              {saving ? 'Đang lưu...' : 'Lưu'}
            </button>
          </div>
        }
      >
        <div className="space-y-3">
          <div className="space-y-1">
            <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Họ và tên</label>
            <input
              type="text"
              value={formName}
              onChange={(e) => setFormName(e.target.value)}
              placeholder="Nguyễn Văn A"
              className="w-full min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
            />
          </div>

          <div className="space-y-1">
            <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Năm sinh / CCCD</label>
            <input
              type="text"
              inputMode="numeric"
              value={formIdent}
              onChange={(e) => {
                setFormIdent(e.target.value);
                if (formError) setFormError(null);
              }}
              placeholder="4 chữ số năm sinh hoặc 12 chữ số CCCD"
              className="w-full min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm tabular-nums"
            />
            {editingWorker !== 'new' && editingWorker?.birthYear && editingWorker?.cccd && (
              <p className="text-[11px] text-slate-500">Năm sinh đang lưu: {editingWorker.birthYear}</p>
            )}
          </div>

          <div className="space-y-1">
            <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Ghi chú (tùy chọn)</label>
            <input
              type="text"
              value={formNotes}
              onChange={(e) => setFormNotes(e.target.value)}
              className="w-full min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
            />
          </div>

          {editingWorker !== 'new' && (
            <label className="flex items-center gap-2 text-sm font-medium cursor-pointer">
              <input
                type="checkbox"
                checked={formActive}
                onChange={(e) => setFormActive(e.target.checked)}
                className="w-4 h-4 accent-blue-600"
              />
              <span>Đang hoạt động</span>
            </label>
          )}

          {dupConfirm && (
            <div className="p-3 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-300 text-xs text-amber-900 dark:text-amber-200 space-y-2">
              <p>
                Trong danh bạ đã có hồ sơ tương tự: <strong>{dupConfirm.map((w) => workerDisplayName(w)).join(', ')}</strong>. Nếu đây là người khác, bạn vẫn có thể lưu.
              </p>
              <div className="flex gap-2">
                <button
                  type="button"
                  onClick={() => handleSaveWorker(true)}
                  className="px-3 py-1.5 rounded-lg bg-amber-600 text-white font-semibold cursor-pointer"
                >
                  Vẫn lưu
                </button>
                <button
                  type="button"
                  onClick={() => setDupConfirm(null)}
                  className="px-3 py-1.5 rounded-lg border border-amber-300 bg-white dark:bg-slate-800 cursor-pointer"
                >
                  Kiểm tra lại
                </button>
              </div>
            </div>
          )}

          {formError && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{formError}</p>}
        </div>
      </Modal>

      {/* Authorized Worker Detail Modal (supports balanced Vào ca / Sửa hôm nay + viewing full CCCD on demand) */}
      <Modal
        open={Boolean(viewingWorker)}
        title={viewingWorker?.fullName || ''}
        subtitle="Hồ sơ nhân công"
        onClose={() => setViewingWorker(null)}
        maxWidthClass="max-w-md"
        footer={
          viewingWorker && !viewingWorker.deletedAt ? (
            <div className="grid grid-cols-2 gap-2">
              {(() => {
                const active = activeSessionByWorkerId.get(viewingWorker.id);
                if (active) {
                  return (
                    <button
                      type="button"
                      onClick={() => {
                        const target = viewingWorker;
                        setViewingWorker(null);
                        setCheckoutTarget({ worker: target, session: active });
                      }}
                      className="min-h-11 px-3 rounded-[10px] il-btn-destructive-soft text-xs font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
                    >
                      <Square className="w-3.5 h-3.5 fill-current" />
                      <span>Ra ca</span>
                    </button>
                  );
                }
                return (
                  <button
                    type="button"
                    disabled={!viewingWorker.isActive}
                    onClick={() => {
                      const target = viewingWorker;
                      setViewingWorker(null);
                      setQuickCheckInWorker(target);
                    }}
                    className="min-h-11 px-3 rounded-[10px] il-btn-primary disabled:opacity-45 text-xs font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
                  >
                    <Play className="w-3.5 h-3.5 fill-current" />
                    <span>Vào ca</span>
                  </button>
                );
              })()}
              <button
                type="button"
                onClick={() => {
                  const target = viewingWorker;
                  setViewingWorker(null);
                  setEditTodayWorker(target);
                }}
                className="min-h-11 px-3 rounded-[10px] il-btn-secondary text-xs font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
              >
                <Pencil className="w-3.5 h-3.5" />
                <span>Sửa hôm nay</span>
              </button>
            </div>
          ) : undefined
        }
      >
        {viewingWorker && (
          <div className="space-y-3 text-sm">
            <div className="p-3 rounded-xl il-surface-subtle border border-[var(--color-border)] space-y-2">
              <div className="flex items-center justify-between">
                <span className="text-xs text-[var(--color-ink-muted)]">Năm sinh</span>
                <span className="font-semibold tabular-nums">{viewingWorker.birthYear ?? '—'}</span>
              </div>
              <div className="flex items-center justify-between gap-2">
                <span className="text-xs text-[var(--color-ink-muted)]">Số CCCD</span>
                {viewingWorker.cccd ? (
                  <div className="flex items-center gap-2">
                    <span className="font-semibold font-mono tabular-nums">
                      {revealCCCD ? viewingWorker.cccd : maskCCCD(viewingWorker.cccd)}
                    </span>
                    <button
                      type="button"
                      onClick={() => setRevealCCCD((v) => !v)}
                      aria-label={revealCCCD ? 'Ẩn CCCD' : 'Xem CCCD đầy đủ'}
                      className="p-1.5 rounded-lg hover:bg-[var(--color-surface-muted)] text-[var(--color-primary-text)] cursor-pointer"
                    >
                      {revealCCCD ? <EyeOff className="w-4 h-4" /> : <Eye className="w-4 h-4" />}
                    </button>
                  </div>
                ) : (
                  <span className="text-[var(--color-ink-muted)]">—</span>
                )}
              </div>
              {viewingWorker.notes && (
                <div className="pt-2 border-t border-[var(--color-border)]">
                  <span className="text-xs text-[var(--color-ink-muted)] block">Ghi chú</span>
                  <p className="text-[var(--color-ink-primary)] mt-0.5">{viewingWorker.notes}</p>
                </div>
              )}
              {!viewingWorker.deletedAt && (
                <div className="pt-2 border-t border-[var(--color-border)] flex justify-end">
                  <button
                    type="button"
                    onClick={() => {
                      const target = viewingWorker;
                      setViewingWorker(null);
                      openWorkerModal(target);
                    }}
                    className="text-xs font-semibold text-[var(--color-primary-text)] hover:underline cursor-pointer"
                  >
                    Sửa thông tin hồ sơ
                  </button>
                </div>
              )}
            </div>
          </div>
        )}
      </Modal>

      {/* Rename Site Modal */}
      <Modal
        open={Boolean(renamingSite)}
        title="Đổi tên Site"
        onClose={() => setRenamingSite(null)}
        maxWidthClass="max-w-md"
        footer={
          <div className="flex justify-end gap-2">
            <button
              type="button"
              onClick={() => setRenamingSite(null)}
              className="min-h-10 px-4 rounded-[10px] il-btn-secondary text-xs font-semibold cursor-pointer"
            >
              Hủy
            </button>
            <button
              type="button"
              disabled={!renameSiteInput.trim() || saving}
              onClick={async () => {
                if (!renamingSite) return;
                setRenameSiteError(null);
                try {
                  const { site: updated, ops } = buildRenameSiteOps(dataset, renamingSite, renameSiteInput);
                  if (ops.length === 0) {
                    setRenamingSite(null);
                    return;
                  }
                  setSaving(true);
                  const ok = await onCommit(ops, `Đã đổi tên Site thành ${updated.name}`);
                  if (ok) setRenamingSite(null);
                } catch (e) {
                  setRenameSiteError(e instanceof Error ? e.message : 'Không thể đổi tên Site.');
                } finally {
                  setSaving(false);
                }
              }}
              className="min-h-10 px-4 rounded-[10px] il-btn-primary disabled:opacity-45 text-xs font-semibold cursor-pointer"
            >
              Lưu tên mới
            </button>
          </div>
        }
      >
        <div className="space-y-3">
          <input
            type="text"
            value={renameSiteInput}
            onChange={(e) => {
              setRenameSiteInput(e.target.value);
              setRenameSiteError(null);
            }}
            placeholder="Nhập tên Site mới"
            className="w-full min-h-11 px-3 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-sm"
          />
          <p className="text-xs text-[var(--color-ink-secondary)]">
            Đổi tên giữ nguyên mã định danh và toàn bộ nhân công, mã máy, chấm công, trả lương của Site này.
          </p>
          {renameSiteError && <p className="text-xs font-medium text-[var(--color-destructive)]">{renameSiteError}</p>}
        </div>
      </Modal>

      {/* Read-Only Archived Site Historical Payroll & Attendance Modal */}
      <Modal
        open={Boolean(archivedHistorySite)}
        title={archivedHistorySite ? `Lịch sử · ${archivedHistorySite.name}` : 'Lịch sử Site'}
        subtitle="Site đã lưu trữ (chỉ đọc · bảo toàn dữ liệu)"
        onClose={() => setArchivedHistorySite(null)}
        maxWidthClass="max-w-xl"
      >
        {archivedHistorySite && (
          <div className="space-y-3.5">
            <div className="flex items-center justify-between gap-2 p-2.5 rounded-[10px] il-surface-subtle border border-[var(--color-border)]">
              <button
                type="button"
                onClick={() => setArchivedHistoryCycleStart(addDaysISO(archivedHistoryCycleStart, -7))}
                className="min-h-9 min-w-9 rounded-lg il-surface-muted inline-flex items-center justify-center cursor-pointer"
                aria-label="Kỳ trước"
              >
                <ChevronLeft className="w-4 h-4" />
              </button>
              <span className="text-xs font-semibold tabular-nums">
                Kỳ {displayDDMM(archivedHistoryCycleStart)} – {displayDDMMYYYY(cycleEndISO(archivedHistoryCycleStart))}
              </span>
              <button
                type="button"
                onClick={() => setArchivedHistoryCycleStart(addDaysISO(archivedHistoryCycleStart, 7))}
                className="min-h-9 min-w-9 rounded-lg il-surface-muted inline-flex items-center justify-center cursor-pointer"
                aria-label="Kỳ sau"
              >
                <ChevronRight className="w-4 h-4" />
              </button>
            </div>

            <div className="space-y-1.5">
              <p className="text-xs font-semibold uppercase tracking-wider text-[var(--color-ink-muted)]">
                Bảng lương kỳ ({archivedSiteHistory.payrolls.length} người)
              </p>
              {archivedSiteHistory.payrolls.length === 0 ? (
                <p className="text-xs text-[var(--color-ink-secondary)]">Không có dữ liệu chấm công trong kỳ này.</p>
              ) : (
                <div className="space-y-1.5">
                  {archivedSiteHistory.payrolls.map((p) => (
                    <div key={p.worker.id} className="p-2.5 rounded-[10px] il-surface-subtle border border-[var(--color-border)] flex items-center justify-between gap-2 text-xs">
                      <div>
                        <p className="font-semibold text-[var(--color-ink-primary)]">{workerDisplayName(p.worker)}</p>
                        <p className="text-[var(--color-ink-secondary)] tabular-nums">
                          {p.scopedAttendanceDayCount} ngày · {formatDurationShortVietnamese(p.scopedMinutes)}
                        </p>
                      </div>
                      <div className="text-right tabular-nums">
                        <p className="font-bold text-[var(--color-primary-text)]">{formatVND(p.scopedWageVND)}</p>
                        <p className="text-[var(--color-ink-secondary)]">Đã trả {formatVND(p.totalPaidVND)}</p>
                      </div>
                    </div>
                  ))}
                </div>
              )}
            </div>

            <div className="space-y-1.5">
              <p className="text-xs font-semibold uppercase tracking-wider text-[var(--color-ink-muted)]">
                Các ngày có chấm công ({archivedSiteHistory.recentDates.length})
              </p>
              {archivedSiteHistory.recentDates.length === 0 ? (
                <p className="text-xs text-[var(--color-ink-secondary)]">Chưa có ngày chấm công nào.</p>
              ) : (
                <div className="divide-y divide-[var(--color-border)] rounded-[10px] border border-[var(--color-border)]">
                  {archivedSiteHistory.recentDates.slice(0, 15).map((item) => (
                    <div key={item.date} className="px-3 py-2 flex items-center justify-between text-xs tabular-nums">
                      <span>{weekdayVietnamese(item.date)}, {displayDDMMYYYY(item.date)}</span>
                      <span className="text-[var(--color-ink-secondary)]">{item.count} nhân công</span>
                    </div>
                  ))}
                </div>
              )}
            </div>
          </div>
        )}
      </Modal>

      {/* Quick Attendance Modals triggered directly from compact worker cards & detail actions */}
      {quickCheckInWorker && (
        <BulkCheckInModal
          open={Boolean(quickCheckInWorker)}
          dataset={dataset}
          initialDate={todayVN()}
          selectedSiteId={selectedSiteId}
          preselectedWorkerId={quickCheckInWorker.id}
          onClose={() => setQuickCheckInWorker(null)}
          onCommit={onCommit}
          onRefresh={onRefresh}
        />
      )}
      {checkoutTarget && (
        <CheckoutModal
          open={Boolean(checkoutTarget)}
          dataset={dataset}
          worker={checkoutTarget.worker}
          session={checkoutTarget.session}
          onClose={() => setCheckoutTarget(null)}
          onCommit={onCommit}
        />
      )}
      {editTodayWorker && (
        <DayDetailModal
          open={Boolean(editTodayWorker)}
          dataset={dataset}
          worker={editTodayWorker}
          workDate={todayVN()}
          onClose={() => setEditTodayWorker(null)}
          onCommit={onCommit}
        />
      )}
    </div>
  );
};
