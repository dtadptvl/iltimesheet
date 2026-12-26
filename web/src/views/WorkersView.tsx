import React, { useMemo, useState } from 'react';
import {
  ArrowLeftRight,
  Camera,
  Eye,
  EyeOff,
  MapPin,
  Pencil,
  Plus,
  RotateCcw,
  Search,
  Trash2,
  UserPlus
} from 'lucide-react';
import type { AppDataset, Equipment, SyncPushOperation, Worker } from '../core/types';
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
  activeSessionForWorker,
  buildCreateSiteOps,
  buildCreateWorkerOps,
  buildFindOrCreateEquipmentOps,
  buildRestoreEquipmentOps,
  buildRestoreWorkerOps,
  buildSoftDeleteEquipmentOps,
  buildSoftDeleteWorkerOps,
  buildTransferEquipmentSiteOps,
  buildTransferWorkerSiteOps,
  buildUpdateWorkerOps,
  DomainValidationError
} from '../core/operations';
import { Modal } from '../components/Modal';

interface WorkersViewProps {
  dataset: AppDataset;
  selectedSiteId: string | null;
  onSelectSite: (siteId: string) => void;
  onCommit: (ops: SyncPushOperation[], toastMessage?: string) => Promise<boolean>;
}

type SubTab = 'workers' | 'equipment' | 'sites';

export const WorkersView: React.FC<WorkersViewProps> = ({ dataset, selectedSiteId, onSelectSite, onCommit }) => {
  const [subTab, setSubTab] = useState<SubTab>('workers');
  const [search, setSearch] = useState('');
  const [showDeleted, setShowDeleted] = useState(false);

  // Worker modal state
  const [editingWorker, setEditingWorker] = useState<Worker | 'new' | null>(null);
  const [viewingWorker, setViewingWorker] = useState<Worker | null>(null);
  const [revealCCCD, setRevealCCCD] = useState(false);

  // Site transfer modal state
  const [transferTarget, setTransferTarget] = useState<
    { kind: 'worker'; item: Worker } | { kind: 'equipment'; item: Equipment } | null
  >(null);
  const [transferDestSiteId, setTransferDestSiteId] = useState('');
  const [transferError, setTransferError] = useState<string | null>(null);
  const [crossSiteConflict, setCrossSiteConflict] = useState<
    { kind: 'worker' | 'equipment'; id: string; label: string; fromSite: string } | null
  >(null);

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

  const openTransferModal = (target: { kind: 'worker'; item: Worker } | { kind: 'equipment'; item: Equipment }) => {
    const curSite = target.item.siteId || null;
    const firstOther = activeSites.find((s) => s.id !== curSite);
    setTransferTarget(target);
    setTransferDestSiteId(firstOther?.id || '');
    setTransferError(null);
  };

  const handleConfirmTransfer = async () => {
    if (!transferTarget || !transferDestSiteId) return;
    setTransferError(null);
    try {
      const destName = activeSites.find((s) => s.id === transferDestSiteId)?.name || 'Site mới';
      const ops =
        transferTarget.kind === 'worker'
          ? buildTransferWorkerSiteOps(dataset, transferTarget.item, transferDestSiteId)
          : buildTransferEquipmentSiteOps(dataset, transferTarget.item, transferDestSiteId);
      setSaving(true);
      const label = transferTarget.kind === 'worker' ? transferTarget.item.fullName : `mã máy ${transferTarget.item.code}`;
      const ok = await onCommit(ops, `Đã chuyển ${label} sang ${destName}`);
      if (ok) setTransferTarget(null);
    } catch (e) {
      setTransferError(e instanceof Error ? e.message : 'Không thể chuyển Site.');
    } finally {
      setSaving(false);
    }
  };

  const handleConfirmCrossSiteConflict = async () => {
    if (!crossSiteConflict || !selectedSiteId) return;
    setInlineError(null);
    setFormError(null);
    try {
      setSaving(true);
      if (crossSiteConflict.kind === 'worker') {
        const w = dataset.workers.find((x) => x.id === crossSiteConflict.id);
        if (!w) return;
        const ops = buildTransferWorkerSiteOps(dataset, w, selectedSiteId);
        const ok = await onCommit(ops, `Đã chuyển ${w.fullName} sang ${currentSiteName}`);
        if (ok) {
          setCrossSiteConflict(null);
          setEditingWorker(null);
        }
      } else {
        const eq = dataset.equipment.find((x) => x.id === crossSiteConflict.id);
        if (!eq) return;
        const ops = buildTransferEquipmentSiteOps(dataset, eq, selectedSiteId);
        const ok = await onCommit(ops, `Đã chuyển mã máy ${eq.code} sang ${currentSiteName}`);
        if (ok) {
          setCrossSiteConflict(null);
          setNewEqCode('');
        }
      }
    } catch (e) {
      const msg = e instanceof Error ? e.message : 'Không thể chuyển Site.';
      if (editingWorker) setFormError(msg);
      else setInlineError(msg);
    } finally {
      setSaving(false);
    }
  };

  const openWorkerModal = (w: Worker | 'new') => {
    setFormError(null);
    setDupConfirm(null);
    setCrossSiteConflict(null);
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
    setCrossSiteConflict(null);
    try {
      if (editingWorker === 'new') {
        const { worker, ops } = buildCreateWorkerOps(dataset, {
          fullName: formName,
          identifierText: formIdent,
          notes: formNotes,
          siteId: selectedSiteId
        });
        if (!forceDup) {
          const dups = potentialDuplicateWorkers(worker.fullName, worker.birthYear, worker.cccd, dataset.workers);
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
            editingWorker.id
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
      if (e instanceof DomainValidationError && e.code === 'worker_in_other_site' && e.meta) {
        setCrossSiteConflict({
          kind: 'worker',
          id: String(e.meta.workerId),
          label: String(e.meta.workerName),
          fromSite: String(e.meta.siteName)
        });
      } else {
        setFormError(e instanceof Error ? e.message : 'Không thể lưu nhân công.');
      }
    } finally {
      setSaving(false);
    }
  };

  const visibleWorkers = useMemo(
    () =>
      dataset.workers
        .filter((w) => (showDeleted ? Boolean(w.deletedAt) : !w.deletedAt && (!selectedSiteId || w.siteId === selectedSiteId)))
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
        .filter((e) => (showDeleted ? Boolean(e.deletedAt) : !e.deletedAt && (!selectedSiteId || e.siteId === selectedSiteId)))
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

  const visibleSites = useMemo(
    () =>
      dataset.sites
        .filter((s) => !s.deletedAt)
        .filter((s) => !search.trim() || matchesSearch(search, s.name))
        .sort(compareSites),
    [dataset.sites, search]
  );

  const activeWorkerCount = dataset.workers.filter((w) => !w.deletedAt && (!selectedSiteId || w.siteId === selectedSiteId)).length;
  const activeEquipmentCount = dataset.equipment.filter((e) => !e.deletedAt && (!selectedSiteId || e.siteId === selectedSiteId)).length;

  return (
    <div className="space-y-4 pb-20 md:pb-6">
      {/* Sub-tabs + Primary Action */}
      <div className="flex flex-col sm:flex-row sm:items-center justify-between gap-3 bg-white dark:bg-slate-900 p-3.5 rounded-2xl border border-slate-200 dark:border-slate-800">
        <div className="flex items-center gap-1.5 bg-slate-100 dark:bg-slate-950 p-1 rounded-xl">
          {(
            [
              ['workers', `Nhân công (${activeWorkerCount})`],
              ['equipment', `Mã máy (${activeEquipmentCount})`],
              ['sites', `Site (${visibleSites.length})`]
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
                  ? 'bg-white dark:bg-slate-800 text-blue-600 dark:text-blue-400 shadow-xs'
                  : 'text-slate-600 dark:text-slate-400 hover:text-slate-900 dark:hover:text-slate-200'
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
                setCrossSiteConflict(null);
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
                  if (e instanceof DomainValidationError && e.code === 'equipment_in_other_site' && e.meta) {
                    setCrossSiteConflict({
                      kind: 'equipment',
                      id: String(e.meta.equipmentId),
                      label: String(e.meta.equipmentCode),
                      fromSite: String(e.meta.siteName)
                    });
                  } else {
                    setInlineError(e instanceof Error ? e.message : 'Không thể thêm mã máy.');
                  }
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

      {crossSiteConflict && !editingWorker && (
        <div className="p-3 rounded-xl bg-blue-50 dark:bg-blue-950/40 border border-blue-200 dark:border-blue-800 text-xs text-blue-900 dark:text-blue-200 flex flex-wrap items-center justify-between gap-2">
          <span>
            Mã máy <strong>{crossSiteConflict.label}</strong> hiện thuộc Site <strong>{crossSiteConflict.fromSite}</strong>. Chuyển sang <strong>{currentSiteName}</strong>?
          </span>
          <div className="flex gap-2">
            <button
              type="button"
              disabled={saving}
              onClick={handleConfirmCrossSiteConflict}
              className="px-3 py-1.5 rounded-lg bg-blue-600 hover:bg-blue-700 text-white font-semibold cursor-pointer"
            >
              Chuyển Site
            </button>
            <button
              type="button"
              onClick={() => setCrossSiteConflict(null)}
              className="px-3 py-1.5 rounded-lg border border-blue-300 bg-white dark:bg-slate-800 cursor-pointer"
            >
              Hủy
            </button>
          </div>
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
                            {activeSites.length > 1 && (
                              <button
                                type="button"
                                disabled={Boolean(activeSessionForWorker(dataset, w.id))}
                                onClick={() => openTransferModal({ kind: 'worker', item: w })}
                                title={
                                  activeSessionForWorker(dataset, w.id)
                                    ? 'Không thể chuyển Site khi đang làm việc'
                                    : 'Chuyển Site'
                                }
                                aria-label={`Chuyển Site cho ${w.fullName}`}
                                className="w-9 h-9 rounded-lg hover:bg-blue-50 dark:hover:bg-blue-950/40 disabled:opacity-30 inline-flex items-center justify-center text-blue-600 dark:text-blue-400 cursor-pointer"
                              >
                                <ArrowLeftRight className="w-4 h-4" />
                              </button>
                            )}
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

          {/* Mobile Cards */}
          <div className="md:hidden space-y-2">
            {visibleWorkers.map((w) => (
              <div key={w.id} className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-3.5 flex items-center justify-between gap-2">
                <button
                  type="button"
                  onClick={() => {
                    setViewingWorker(w);
                    setRevealCCCD(false);
                  }}
                  className="text-left min-w-0 flex-1 space-y-0.5 cursor-pointer"
                >
                  <p className="text-sm font-bold text-slate-900 dark:text-slate-100 break-words">{w.fullName}</p>
                  <p className="text-xs text-slate-500 tabular-nums">{workerDisplayIdentifier(w) || 'Chưa có năm sinh / CCCD'}</p>
                </button>
                <div className="flex items-center gap-1 shrink-0">
                  {w.deletedAt ? (
                    <button
                      type="button"
                      onClick={() => onCommit(buildRestoreWorkerOps(w), `Đã khôi phục ${w.fullName}`)}
                      className="min-h-10 px-3 rounded-xl bg-blue-50 text-blue-700 text-xs font-semibold cursor-pointer"
                    >
                      Khôi phục
                    </button>
                  ) : (
                    <>
                      {activeSites.length > 1 && (
                        <button
                          type="button"
                          disabled={Boolean(activeSessionForWorker(dataset, w.id))}
                          onClick={() => openTransferModal({ kind: 'worker', item: w })}
                          aria-label={`Chuyển Site cho ${w.fullName}`}
                          className="min-h-11 min-w-11 rounded-xl bg-blue-50 dark:bg-blue-950/40 text-blue-600 dark:text-blue-400 disabled:opacity-30 inline-flex items-center justify-center cursor-pointer"
                        >
                          <ArrowLeftRight className="w-4 h-4" />
                        </button>
                      )}
                      <button
                        type="button"
                        onClick={() => openWorkerModal(w)}
                        aria-label={`Sửa ${w.fullName}`}
                        className="min-h-11 min-w-11 rounded-xl bg-slate-100 dark:bg-slate-800 inline-flex items-center justify-center cursor-pointer"
                      >
                        <Pencil className="w-4 h-4" />
                      </button>
                      <button
                        type="button"
                        onClick={() => {
                          if (window.confirm(`Xóa nhân công ${workerDisplayName(w)}?`)) {
                            onCommit(buildSoftDeleteWorkerOps(dataset, w), `Đã xóa ${w.fullName}`);
                          }
                        }}
                        aria-label={`Xóa ${w.fullName}`}
                        className="min-h-11 min-w-11 rounded-xl bg-red-50 dark:bg-red-950/40 text-red-600 inline-flex items-center justify-center cursor-pointer"
                      >
                        <Trash2 className="w-4 h-4" />
                      </button>
                    </>
                  )}
                </div>
              </div>
            ))}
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
                        onCommit(buildTransferWorkerSiteOps(dataset, w, selectedSiteId), `Đã gán ${w.fullName} vào ${currentSiteName}`)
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
                      {activeSites.length > 1 && (
                        <button
                          type="button"
                          disabled={Boolean(holder)}
                          onClick={() => openTransferModal({ kind: 'equipment', item: eq })}
                          title={holder ? 'Không thể chuyển Site khi máy đang sử dụng' : 'Chuyển Site'}
                          aria-label={`Chuyển Site mã máy ${eq.code}`}
                          className="min-h-10 min-w-10 rounded-xl text-blue-600 dark:text-blue-400 hover:bg-blue-50 dark:hover:bg-blue-950/40 disabled:opacity-30 inline-flex items-center justify-center cursor-pointer"
                        >
                          <ArrowLeftRight className="w-4 h-4" />
                        </button>
                      )}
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
                      onCommit(buildTransferEquipmentSiteOps(dataset, eq, selectedSiteId), `Đã gán máy ${eq.code} vào ${currentSiteName}`)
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

      {/* SITES LIST */}
      {subTab === 'sites' && (
        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2.5">
          {visibleSites.map((site) => {
            const isCurrent = site.id === selectedSiteId;
            const wCount = dataset.workers.filter((w) => !w.deletedAt && w.isActive && w.siteId === site.id).length;
            const eCount = dataset.equipment.filter((e) => !e.deletedAt && e.isActive && e.siteId === site.id).length;
            return (
              <div
                key={site.id}
                className={`bg-white dark:bg-slate-900 rounded-2xl border p-3.5 flex items-center justify-between gap-2.5 ${
                  isCurrent ? 'border-blue-400 dark:border-blue-700' : 'border-slate-200 dark:border-slate-800'
                }`}
              >
                <div className="flex items-center gap-2.5 min-w-0">
                  <MapPin className="w-4 h-4 text-blue-600 shrink-0" />
                  <div className="min-w-0">
                    <p className="font-semibold text-sm text-slate-900 dark:text-slate-100 truncate">{site.name}</p>
                    <p className="text-xs text-slate-500 tabular-nums">{wCount} nhân công · {eCount} mã máy</p>
                  </div>
                </div>
                {isCurrent ? (
                  <span className="px-2.5 py-1 rounded-full bg-blue-100 dark:bg-blue-950/60 text-blue-700 dark:text-blue-300 text-[11px] font-semibold shrink-0">
                    Đang chọn
                  </span>
                ) : (
                  <button
                    type="button"
                    onClick={() => onSelectSite(site.id)}
                    className="px-2.5 py-1.5 rounded-lg bg-slate-100 hover:bg-blue-50 dark:bg-slate-800 text-xs font-semibold text-blue-600 dark:text-blue-400 shrink-0 cursor-pointer"
                  >
                    Chuyển sang
                  </button>
                )}
              </div>
            );
          })}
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

          {crossSiteConflict && editingWorker && (
            <div className="p-3 rounded-xl bg-blue-50 dark:bg-blue-950/40 border border-blue-300 text-xs text-blue-900 dark:text-blue-200 space-y-2">
              <p>
                Nhân công <strong>{crossSiteConflict.label}</strong> (cùng CCCD) hiện thuộc Site <strong>{crossSiteConflict.fromSite}</strong>. Chuyển sang <strong>{currentSiteName}</strong> thay vì tạo trùng?
              </p>
              <div className="flex gap-2">
                <button
                  type="button"
                  disabled={saving}
                  onClick={handleConfirmCrossSiteConflict}
                  className="px-3 py-1.5 rounded-lg bg-blue-600 text-white font-semibold cursor-pointer"
                >
                  Chuyển sang {currentSiteName}
                </button>
                <button
                  type="button"
                  onClick={() => setCrossSiteConflict(null)}
                  className="px-3 py-1.5 rounded-lg border border-blue-300 bg-white dark:bg-slate-800 cursor-pointer"
                >
                  Hủy
                </button>
              </div>
            </div>
          )}

          {formError && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{formError}</p>}
        </div>
      </Modal>

      {/* Transfer Site Modal (Worker or Equipment) */}
      <Modal
        open={Boolean(transferTarget)}
        title="Chuyển Site"
        subtitle={
          transferTarget
            ? transferTarget.kind === 'worker'
              ? workerDisplayName(transferTarget.item)
              : `Mã máy ${transferTarget.item.code}`
            : ''
        }
        onClose={() => setTransferTarget(null)}
        maxWidthClass="max-w-sm"
        footer={
          <div className="flex justify-end gap-2">
            <button
              type="button"
              onClick={() => setTransferTarget(null)}
              className="min-h-10 px-4 rounded-xl border border-slate-300 dark:border-slate-700 text-sm cursor-pointer"
            >
              Hủy
            </button>
            <button
              type="button"
              disabled={saving || !transferDestSiteId}
              onClick={handleConfirmTransfer}
              className="min-h-10 px-4 rounded-xl bg-blue-600 hover:bg-blue-700 disabled:opacity-40 text-white text-sm font-semibold cursor-pointer"
            >
              {saving ? 'Đang chuyển...' : 'Xác nhận chuyển'}
            </button>
          </div>
        }
      >
        <div className="space-y-3">
          <div className="space-y-1">
            <label className="text-xs font-semibold text-slate-700 dark:text-slate-300">Site đích</label>
            <select
              value={transferDestSiteId}
              onChange={(e) => setTransferDestSiteId(e.target.value)}
              className="w-full min-h-11 px-3 rounded-xl border border-slate-300 dark:border-slate-700 bg-white dark:bg-slate-950 text-sm"
            >
              {activeSites
                .filter((s) => s.id !== (transferTarget?.item.siteId || null))
                .map((s) => (
                  <option key={s.id} value={s.id}>
                    {s.name}
                  </option>
                ))}
            </select>
          </div>
          <p className="text-xs text-slate-500">
            Giữ nguyên mã định danh và toàn bộ lịch sử chấm công, trả lương tại Site cũ.
          </p>
          {transferError && <p className="text-xs text-red-600 dark:text-red-400 font-medium">{transferError}</p>}
        </div>
      </Modal>

      {/* Authorized Worker Detail Modal (supports viewing full CCCD on demand) */}
      <Modal
        open={Boolean(viewingWorker)}
        title={viewingWorker?.fullName || ''}
        subtitle="Hồ sơ nhân công"
        onClose={() => setViewingWorker(null)}
        maxWidthClass="max-w-md"
        footer={
          viewingWorker && !viewingWorker.deletedAt ? (
            <div className="flex justify-end gap-2">
              <button
                type="button"
                onClick={() => {
                  const target = viewingWorker;
                  setViewingWorker(null);
                  openWorkerModal(target);
                }}
                className="min-h-10 px-4 rounded-xl bg-blue-600 hover:bg-blue-700 text-white text-xs font-semibold cursor-pointer"
              >
                Chỉnh sửa hồ sơ
              </button>
            </div>
          ) : undefined
        }
      >
        {viewingWorker && (
          <div className="space-y-3 text-sm">
            <div className="p-3 rounded-xl bg-slate-50 dark:bg-slate-950 border border-slate-200 dark:border-slate-800 space-y-2">
              <div className="flex items-center justify-between">
                <span className="text-xs text-slate-500">Năm sinh</span>
                <span className="font-semibold tabular-nums">{viewingWorker.birthYear ?? '—'}</span>
              </div>
              <div className="flex items-center justify-between gap-2">
                <span className="text-xs text-slate-500">Số CCCD</span>
                {viewingWorker.cccd ? (
                  <div className="flex items-center gap-2">
                    <span className="font-semibold font-mono tabular-nums">
                      {revealCCCD ? viewingWorker.cccd : maskCCCD(viewingWorker.cccd)}
                    </span>
                    <button
                      type="button"
                      onClick={() => setRevealCCCD((v) => !v)}
                      aria-label={revealCCCD ? 'Ẩn CCCD' : 'Xem CCCD đầy đủ'}
                      className="p-1.5 rounded-lg hover:bg-slate-200 dark:hover:bg-slate-800 text-blue-600 dark:text-blue-400 cursor-pointer"
                    >
                      {revealCCCD ? <EyeOff className="w-4 h-4" /> : <Eye className="w-4 h-4" />}
                    </button>
                  </div>
                ) : (
                  <span className="text-slate-400">—</span>
                )}
              </div>
              {viewingWorker.notes && (
                <div className="pt-2 border-t border-slate-200 dark:border-slate-800">
                  <span className="text-xs text-slate-500 block">Ghi chú</span>
                  <p className="text-slate-800 dark:text-slate-200 mt-0.5">{viewingWorker.notes}</p>
                </div>
              )}
            </div>
          </div>
        )}
      </Modal>
    </div>
  );
};
