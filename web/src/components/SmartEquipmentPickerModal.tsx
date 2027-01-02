import React, { useEffect, useMemo, useRef, useState } from 'react';
import { Camera, Check, Pencil, Plus, RotateCcw, Search, X } from 'lucide-react';
import type { Equipment } from '../core/types';
import {
  evaluateSmartEquipmentPicker,
  validateNewEquipmentCode
} from '../core/equipmentSuggestions';
import { Modal } from './Modal';

export interface SmartEquipmentPickerModalProps {
  open: boolean;
  workerName: string;
  currentWorkerId: string | null;
  currentEquipmentId: string | null;
  siteEquipment: Equipment[];
  occupiedTodayByEqId: Map<string, { holderName: string; sessionId: string; holderWorkerId?: string }>;
  draftSelectedByEqId: Map<string, { workerId: string; workerName: string; isUnresolved?: boolean }>;
  allowTransferOccupied: boolean;
  allowSelectingOccupied?: boolean;
  initialSearchText?: string;
  initialCustomCodeInput?: string;
  initialCustomExpanded?: boolean;
  onDraftInputChange?: (searchText: string, customCodeInput: string, isCustomExpanded: boolean) => void;
  onSelect: (equipmentId: string | null) => void;
  onCreateOrRestoreCode: (canonicalCode: string) => Promise<{ ok: true; equipment: Equipment } | { ok: false; error: string }>;
  onRequestTransfer?: (equipment: Equipment, holderName: string) => void;
  onClose: () => void;
}

export const SmartEquipmentPickerModal: React.FC<SmartEquipmentPickerModalProps> = ({
  open,
  workerName,
  currentWorkerId,
  currentEquipmentId,
  siteEquipment,
  occupiedTodayByEqId,
  draftSelectedByEqId,
  allowTransferOccupied,
  allowSelectingOccupied = false,
  initialSearchText = '',
  initialCustomCodeInput = '',
  initialCustomExpanded = false,
  onDraftInputChange,
  onSelect,
  onCreateOrRestoreCode,
  onRequestTransfer,
  onClose
}) => {
  const [searchText, setSearchText] = useState(initialSearchText);
  const [customCodeInput, setCustomCodeInput] = useState(initialCustomCodeInput);
  const [isCustomExpanded, setIsCustomExpanded] = useState(initialCustomExpanded);
  const [actionError, setActionError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const searchInputRef = useRef<HTMLInputElement | null>(null);

  // Auto-focus search ONLY on desktop fine pointers; on mobile touch devices avoid forcing the
  // virtual keyboard open and jumping the viewport before the operator taps an available machine.
  useEffect(() => {
    if (!open || typeof window === 'undefined') return;
    const isFinePointer = window.matchMedia?.('(pointer: fine)').matches && window.innerWidth >= 768;
    if (isFinePointer) {
      searchInputRef.current?.focus({ preventScroll: true });
    }
  }, [open]);

  const pickerResult = useMemo(
    () =>
      evaluateSmartEquipmentPicker({
        query: searchText,
        siteEquipment,
        occupiedTodayByEqId,
        draftSelectedByEqId,
        currentWorkerId,
        currentEquipmentId
      }),
    [searchText, siteEquipment, occupiedTodayByEqId, draftSelectedByEqId, currentWorkerId, currentEquipmentId]
  );

  const availableMatches = useMemo(
    () => pickerResult.matches.filter((m) => m.state.kind === 'selected_for_current' || m.state.kind === 'available'),
    [pickerResult.matches]
  );

  const unavailableMatches = useMemo(
    () =>
      pickerResult.matches.filter(
        (m) =>
          m.state.kind === 'selected_in_draft_other' ||
          m.state.kind === 'occupied_today' ||
          m.state.kind === 'archived_restorable'
      ),
    [pickerResult.matches]
  );

  const emitInput = (nextSearch: string, nextCustom: string, nextExp: boolean) => {
    onDraftInputChange?.(nextSearch, nextCustom, nextExp);
  };

  const handleCreateOrRestore = async (rawCode: string) => {
    setActionError(null);
    const validated = validateNewEquipmentCode(rawCode);
    if (!validated.ok) {
      setActionError(validated.error);
      return;
    }
    setBusy(true);
    try {
      const res = await onCreateOrRestoreCode(validated.canonicalCode);
      if (!res.ok) {
        setActionError(res.error);
        return;
      }
      onDraftInputChange?.('', '', false);
      onSelect(res.equipment.id);
      onClose();
    } finally {
      setBusy(false);
    }
  };

  const stickySearchBar = (
    <div className="px-3.5 sm:px-4 py-2 border-b border-[var(--color-border)] bg-[var(--color-surface-elevated)]">
      <div className="relative">
        <Search className="w-4 h-4 text-[var(--color-ink-muted)] absolute left-3 top-1/2 -translate-y-1/2 pointer-events-none" />
        <input
          ref={searchInputRef}
          type="text"
          data-testid="smart-equipment-search"
          placeholder="Tìm mã máy hoặc nhập số (VD: 36, IL98)..."
          value={searchText}
          onChange={(e) => {
            const val = e.target.value;
            setSearchText(val);
            setActionError(null);
            emitInput(val, customCodeInput, isCustomExpanded);
          }}
          className="w-full min-h-10 pl-9 pr-8 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] text-[16px] sm:text-[0.875rem] text-[var(--color-ink-primary)]"
        />
        {searchText && (
          <button
            type="button"
            onClick={() => {
              setSearchText('');
              setActionError(null);
              emitInput('', customCodeInput, isCustomExpanded);
            }}
            aria-label="Xóa từ khóa tìm mã máy"
            className="absolute right-2.5 top-1/2 -translate-y-1/2 text-[var(--color-ink-muted)] hover:text-[var(--color-ink-primary)] cursor-pointer"
          >
            <X className="w-4 h-4" />
          </button>
        )}
      </div>
    </div>
  );

  return (
    <Modal
      open={open}
      title={`Chọn máy · ${workerName}`}
      onClose={onClose}
      maxWidthClass="max-w-md"
      mobileFullScreen
      compactHeader
      stickySubheader={stickySearchBar}
    >

      {actionError && (
        <div
          data-testid="smart-equipment-error"
          className="p-2.5 rounded-[10px] border border-[var(--color-destructive-border)] bg-[var(--color-destructive-bg)] text-[0.8125rem] font-medium text-[var(--color-destructive)]"
        >
          {actionError}
        </div>
      )}

      {currentEquipmentId && (
        <button
          type="button"
          onClick={() => {
            onDraftInputChange?.('', '', false);
            onSelect(null);
            onClose();
          }}
          className="w-full min-h-9 px-3 rounded-[10px] border border-[var(--color-destructive-border)] text-[0.8125rem] font-semibold text-[var(--color-destructive)] hover:bg-[var(--color-destructive-bg)] text-left cursor-pointer"
        >
          Bỏ chọn mã máy hiện tại
        </button>
      )}

      {/* 1. Smart Creation Suggestions + Always-Available Custom Code Action */}
      <div className="space-y-1.5" data-testid="smart-equipment-creation-section">
        <p className="text-[0.75rem] font-semibold text-[var(--color-ink-secondary)]">
          {pickerResult.creationSuggestions.length > 0 ? 'Gợi ý tạo nhanh & gán ngay' : 'Thêm mã máy mới'}
        </p>

        {pickerResult.creationSuggestions.map((s) => (
          <button
            key={s.canonicalCode}
            type="button"
            disabled={busy}
            data-testid={`suggest-create-${s.canonicalCode}`}
            onClick={() => handleCreateOrRestore(s.canonicalCode)}
            className="w-full min-h-11 px-3 py-2 rounded-[10px] border border-[var(--color-primary-border)] bg-[var(--color-primary-soft)] hover:opacity-90 flex items-center gap-2.5 text-left cursor-pointer"
          >
            <Plus className="w-4 h-4 text-[var(--color-primary-text)] shrink-0" />
            <div className="min-w-0 flex-1">
              <p className="text-[0.875rem] font-semibold tabular-nums text-[var(--color-primary-text)]">
                {s.displayTitle}
              </p>
              <p className="text-[0.75rem] text-[var(--color-ink-secondary)] truncate">
                Tạo mới & gán ngay cho {workerName}
              </p>
            </div>
          </button>
        ))}

        {isCustomExpanded ? (
          <div className="p-2.5 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-subtle)] space-y-2">
            <label className="text-[0.75rem] font-semibold text-[var(--color-ink-secondary)] block">
              Nhập mã máy tuỳ chỉnh (VD: IL36, EX05, CAM12...)
            </label>
            <div className="flex gap-2">
              <input
                type="text"
                data-testid="custom-equipment-input"
                value={customCodeInput}
                onChange={(e) => {
                  const upper = e.target.value.toUpperCase();
                  setCustomCodeInput(upper);
                  setActionError(null);
                  emitInput(searchText, upper, true);
                }}
                onKeyDown={(e) => {
                  if (e.key === 'Enter' && customCodeInput.trim()) {
                    e.preventDefault();
                    handleCreateOrRestore(customCodeInput);
                  }
                }}
                placeholder="VD: CAM12"
                className="flex-1 min-h-10 px-3 rounded-[9px] border border-[var(--color-border-strong)] bg-[var(--color-surface)] text-[0.875rem] font-semibold tabular-nums text-[var(--color-ink-primary)]"
              />
              <button
                type="button"
                disabled={busy || !customCodeInput.trim()}
                data-testid="custom-equipment-submit"
                onClick={() => handleCreateOrRestore(customCodeInput)}
                className="min-h-10 px-3.5 rounded-[9px] il-btn-primary text-[0.8125rem] font-semibold whitespace-nowrap cursor-pointer disabled:opacity-40"
              >
                Tạo & chọn
              </button>
            </div>
          </div>
        ) : (
          <button
            type="button"
            data-testid="open-custom-equipment-btn"
            onClick={() => {
              const prefill = customCodeInput.trim() ? customCodeInput : pickerResult.customCodePrefill;
              setCustomCodeInput(prefill);
              setIsCustomExpanded(true);
              emitInput(searchText, prefill, true);
            }}
            className="w-full min-h-11 px-3 py-2 rounded-[10px] border border-[var(--color-border)] bg-[var(--color-surface)] hover:bg-[var(--color-surface-subtle)] flex items-center gap-2.5 text-left cursor-pointer"
          >
            <Pencil className="w-4 h-4 text-[var(--color-ink-secondary)] shrink-0" />
            <div className="min-w-0 flex-1">
              <p className="text-[0.875rem] font-semibold text-[var(--color-ink-primary)] whitespace-nowrap">
                Thêm mã máy tuỳ chỉnh
              </p>
            </div>
          </button>
        )}
      </div>

      {/* 2. Available & Currently Selected Equipment */}
      <div className="space-y-1.5">
        <p className="text-[0.75rem] font-semibold text-[var(--color-ink-secondary)]">
          Mã máy sẵn sàng ({availableMatches.length})
        </p>
        {availableMatches.length === 0 ? (
          <p className="text-[0.8125rem] text-[var(--color-ink-muted)] py-2">
            {searchText.trim()
              ? `Không có mã máy trống khớp "${searchText.trim()}".`
              : 'Không còn mã máy trống.'}
          </p>
        ) : (
          <div
            data-testid="smart-equipment-available-list"
            className="rounded-[10px] border border-[var(--color-border)] divide-y divide-[var(--color-border)] bg-[var(--color-surface)]"
          >
            {availableMatches.map((item) => {
              const isChosen = item.state.kind === 'selected_for_current';
              return (
                <button
                  key={item.equipment.id}
                  type="button"
                  data-testid={`equip-available-${item.equipment.code}`}
                  onClick={() => {
                    onDraftInputChange?.('', '', false);
                    onSelect(item.equipment.id);
                    onClose();
                  }}
                  className="w-full min-h-10 px-3 py-2 flex items-center justify-between gap-2 hover:bg-[var(--color-surface-subtle)] text-left cursor-pointer"
                >
                  <span className="inline-flex items-center gap-2 font-semibold text-[0.875rem] tabular-nums text-[var(--color-ink-primary)]">
                    <Camera className={`w-3.5 h-3.5 ${isChosen ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-secondary)]'}`} />
                    {item.equipment.code}
                  </span>
                  {isChosen ? (
                    <span className="inline-flex items-center gap-1 text-[0.75rem] font-semibold text-[var(--color-primary-text)]">
                      Đang chọn <Check className="w-3.5 h-3.5" />
                    </span>
                  ) : (
                    <span className="text-[0.75rem] font-medium text-[var(--color-active)]">Sẵn sàng</span>
                  )}
                </button>
              );
            })}
          </div>
        )}
      </div>

      {/* 3. Occupied Today, Draft-Selected, or Archived (Restorable) */}
      {unavailableMatches.length > 0 && (
        <div className="space-y-1.5" data-testid="smart-equipment-unavailable-section">
          <p className="text-[0.75rem] font-semibold text-[var(--color-ink-secondary)]">
            Đang sử dụng / đã chọn / đã xóa ({unavailableMatches.length})
          </p>
          <div
            data-testid="smart-equipment-unavailable-list"
            className="rounded-[10px] border border-[var(--color-border)] divide-y divide-[var(--color-border)] bg-[var(--color-surface)]"
          >
            {unavailableMatches.map((item) => {
              if (item.state.kind === 'selected_in_draft_other') {
                return (
                  <div
                    key={item.equipment.id}
                    data-testid={`equip-draft-other-${item.equipment.code}`}
                    className="px-3 py-2 flex items-center justify-between gap-2 text-[0.8125rem]"
                  >
                    <div className="min-w-0">
                      <p className="font-semibold tabular-nums text-[var(--color-ink-secondary)]">{item.equipment.code}</p>
                      <p className="text-[0.75rem] text-[var(--color-warning)] truncate">
                        {item.state.isUnresolved
                          ? `Thao tác chưa đối chiếu của ${item.state.workerName}`
                          : `Đã chọn trong bản nháp cho ${item.state.workerName}`}
                      </p>
                    </div>
                  </div>
                );
              }
              if (item.state.kind === 'occupied_today') {
                const holderName = item.state.holderName;
                if (allowSelectingOccupied) {
                  return (
                    <button
                      key={item.equipment.id}
                      type="button"
                      data-testid={`equip-occupied-selectable-${item.equipment.code}`}
                      onClick={() => {
                        onDraftInputChange?.('', '', false);
                        onSelect(item.equipment.id);
                        onClose();
                      }}
                      className="w-full px-3 py-2 flex items-center justify-between gap-2 text-[0.8125rem] hover:bg-[var(--color-surface-subtle)] text-left cursor-pointer"
                    >
                      <div className="min-w-0">
                        <p className="font-semibold tabular-nums text-[var(--color-ink-primary)]">{item.equipment.code}</p>
                        <p className="text-[0.75rem] text-[var(--color-ink-secondary)] truncate">
                          Đang do {holderName} giữ hôm nay · Vẫn chọn cho phiên đã hoàn tất
                        </p>
                      </div>
                      <span className="text-[0.75rem] font-semibold text-[var(--color-primary-text)] shrink-0">Chọn</span>
                    </button>
                  );
                }
                return (
                  <div
                    key={item.equipment.id}
                    data-testid={`equip-occupied-${item.equipment.code}`}
                    className="px-3 py-2 flex items-center justify-between gap-2 text-[0.8125rem]"
                  >
                    <div className="min-w-0">
                      <p className="font-semibold tabular-nums text-[var(--color-ink-primary)]">{item.equipment.code}</p>
                      <p className="text-[0.75rem] text-[var(--color-warning)] truncate">
                        Đang do {holderName} sử dụng
                      </p>
                    </div>
                    {allowTransferOccupied && onRequestTransfer && (
                      <button
                        type="button"
                        onClick={() => {
                          onClose();
                          onRequestTransfer(item.equipment, holderName);
                        }}
                        className="min-h-8 px-2.5 rounded-[8px] border border-[var(--color-warning)]/40 text-[0.75rem] font-semibold text-[var(--color-warning)] hover:bg-[var(--color-warning-bg)] shrink-0 cursor-pointer"
                      >
                        Chuyển máy
                      </button>
                    )}
                  </div>
                );
              }
              if (item.state.kind === 'archived_restorable') {
                return (
                  <div
                    key={item.equipment.id}
                    data-testid={`equip-archived-${item.equipment.code}`}
                    className="px-3 py-2 flex items-center justify-between gap-2 text-[0.8125rem]"
                  >
                    <div className="min-w-0">
                      <p className="font-semibold tabular-nums text-[var(--color-ink-primary)]">{item.equipment.code}</p>
                      <p className="text-[0.75rem] text-[var(--color-ink-secondary)]">Mã máy đã xóa · Khôi phục & gán ngay</p>
                    </div>
                    <button
                      type="button"
                      disabled={busy}
                      onClick={() => handleCreateOrRestore(item.equipment.code)}
                      className="min-h-8 px-2.5 rounded-[8px] il-btn-primary text-[0.75rem] font-semibold inline-flex items-center gap-1 shrink-0 cursor-pointer"
                    >
                      <RotateCcw className="w-3 h-3" />
                      Khôi phục
                    </button>
                  </div>
                );
              }
              return null;
            })}
          </div>
        </div>
      )}
    </Modal>
  );
};
