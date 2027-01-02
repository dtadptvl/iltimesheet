import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  BarChart3,
  CheckCircle2,
  Clock,
  LogOut,
  MapPin,
  Moon,
  RefreshCw,
  Settings,
  ShieldCheck,
  Sun,
  Users,
  Wallet,
  XCircle
} from 'lucide-react';
import type { AppDataset, CommitOptions, GroupedCommitOutcome, SiteShiftConfig, SyncPushOperation, WorkShiftId } from './core/types';
import {
  ApiError,
  applyPullToDataset,
  hasUnrecognizedPullEntity,
  checkWebConnectionReadiness,
  checkWebSession,
  logoutWeb,
  pullWebDataset,
  pushWebOperations,
  type WebConnectionCheckReport
} from './core/api';
import { Modal } from './components/Modal';
import { CombinedTimePicker } from './components/TimePickerControl';
import { buildUpdateSiteShiftConfigOps, findDefaultSiteId } from './core/operations';
import {
  countUnresolvedDraftsAcrossSites,
  restoreAndReconcileVaultedUnresolvedOps,
  vaultUnresolvedWebOperationsOnLogout
} from './core/checkInDraft';
import {
  countUnresolvedCheckOutDraftsAcrossSites,
  restoreAndReconcileVaultedCheckOutOps,
  vaultUnresolvedWebCheckOutOperationsOnLogout
} from './core/checkoutDraft';
import { compareSites } from './core/vietnamese';
import {
  nowMinuteOfDayVN,
  resolveSiteShiftConfig,
  SHIFT_LABELS_VN,
  todayVN,
  validateSiteShiftConfig,
  WORK_SHIFT_ORDER
} from './core/time';
import { LoginScreen } from './components/LoginScreen';
import { AttendanceView } from './views/AttendanceView';
import { WorkersView } from './views/WorkersView';
import { PayrollView } from './views/PayrollView';
import { ReportsView } from './views/ReportsView';

type NavTab = 'attendance' | 'workers' | 'payroll' | 'reports';

export const App: React.FC = () => {
  const [authChecked, setAuthChecked] = useState(false);
  const [authenticated, setAuthenticated] = useState(false);
  const [csrfToken, setCsrfToken] = useState('');
  const [operatorScopeId, setOperatorScopeId] = useState<string | null>(null);
  const [recoveryKey, setRecoveryKey] = useState<string | null>(null);
  const [vaultReconcileRev, setVaultReconcileRev] = useState(0);
  const [loginNotice, setLoginNotice] = useState<string | null>(null);
  const operatorScopeIdRef = useRef<string | null>(null);
  const recoveryKeyRef = useRef<string | null>(null);
  operatorScopeIdRef.current = operatorScopeId;
  recoveryKeyRef.current = recoveryKey;

  const [activeTab, setActiveTab] = useState<NavTab>('attendance');
  const [workersInitialSubTab, setWorkersInitialSubTab] = useState<'workers' | 'equipment' | 'sites'>('workers');
  const [showSettingsModal, setShowSettingsModal] = useState(false);
  const [checkingConn, setCheckingConn] = useState(false);
  const [connReport, setConnReport] = useState<WebConnectionCheckReport | null>(null);
  const [shiftConfigDraft, setShiftConfigDraft] = useState<SiteShiftConfig | null>(null);
  const [savingShiftConfig, setSavingShiftConfig] = useState(false);
  const [shiftConfigError, setShiftConfigError] = useState<string | null>(null);
  const [selectedDate, setSelectedDate] = useState<string>(() => todayVN());
  const [selectedSiteId, setSelectedSiteId] = useState<string>(() => {
    if (typeof window === 'undefined') return '';
    return window.localStorage.getItem('il_selected_site_id') || '';
  });
  const [dataset, setDataset] = useState<AppDataset | null>(null);
  const [syncing, setSyncing] = useState(false);
  const [toast, setToast] = useState<string | null>(null);
  const [bannerError, setBannerError] = useState<string | null>(null);

  const activeSites = useMemo(
    () => (dataset ? dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites) : []),
    [dataset]
  );

  const resolvedSiteId = useMemo(() => {
    if (!dataset) return selectedSiteId || null;
    if (selectedSiteId && activeSites.some((s) => s.id === selectedSiteId)) {
      return selectedSiteId;
    }
    return findDefaultSiteId(dataset);
  }, [dataset, selectedSiteId, activeSites]);

  const currentSiteObj = useMemo(
    () => (dataset && resolvedSiteId ? dataset.sites.find((s) => s.id === resolvedSiteId && !s.deletedAt) ?? null : null),
    [dataset, resolvedSiteId]
  );

  const openSettingsModal = useCallback(() => {
    setConnReport(null);
    setShiftConfigError(null);
    setShiftConfigDraft(resolveSiteShiftConfig(currentSiteObj));
    setShowSettingsModal(true);
  }, [currentSiteObj]);

  const handleSaveShiftConfig = async () => {
    if (!dataset || !currentSiteObj || !shiftConfigDraft || savingShiftConfig) return;
    const err = validateSiteShiftConfig(shiftConfigDraft);
    if (err) {
      setShiftConfigError(err);
      return;
    }
    setShiftConfigError(null);
    setSavingShiftConfig(true);
    try {
      const ops = buildUpdateSiteShiftConfigOps(dataset, currentSiteObj, shiftConfigDraft);
      const ok = await handleCommit(ops, `Đã lưu giờ làm việc theo ca (${currentSiteObj.name})`);
      if (ok) {
        setShiftConfigError(null);
      }
    } catch (e) {
      setShiftConfigError(e instanceof Error ? e.message : 'Không thể lưu giờ làm việc theo ca.');
    } finally {
      setSavingShiftConfig(false);
    }
  };

  // Safely reconcile stored browser-local site selection if empty or if another device archived/deleted it
  useEffect(() => {
    if (!dataset) return;
    if (!selectedSiteId && resolvedSiteId) {
      setSelectedSiteId(resolvedSiteId);
      if (typeof window !== 'undefined') {
        window.localStorage.setItem('il_selected_site_id', resolvedSiteId);
      }
      return;
    }
    if (selectedSiteId && !activeSites.some((s) => s.id === selectedSiteId) && resolvedSiteId && resolvedSiteId !== selectedSiteId) {
      setSelectedSiteId(resolvedSiteId);
      if (typeof window !== 'undefined') {
        window.localStorage.setItem('il_selected_site_id', resolvedSiteId);
      }
      const nextName = activeSites.find((s) => s.id === resolvedSiteId)?.name;
      if (nextName) {
        setToast(`Site trước đó không còn hoạt động · Đã chuyển sang ${nextName}`);
      }
    }
  }, [dataset, selectedSiteId, activeSites, resolvedSiteId]);

  const handleRunConnectionCheck = useCallback(async () => {
    if (checkingConn) return;
    setCheckingConn(true);
    try {
      const report = await checkWebConnectionReadiness();
      setConnReport(report);
    } finally {
      setCheckingConn(false);
    }
  }, [checkingConn]);

  const openSiteManagement = useCallback(() => {
    setShowSettingsModal(false);
    setWorkersInitialSubTab('sites');
    setActiveTab('workers');
  }, []);

  const handleSelectSite = useCallback((siteId: string) => {
    setSelectedSiteId(siteId);
    if (typeof window !== 'undefined') {
      if (siteId) window.localStorage.setItem('il_selected_site_id', siteId);
      else window.localStorage.removeItem('il_selected_site_id');
    }
  }, []);

  const [darkMode, setDarkMode] = useState<boolean>(() => {
    if (typeof window === 'undefined') return false;
    const saved = window.localStorage.getItem('il_theme');
    if (saved === 'dark') return true;
    if (saved === 'light') return false;
    return window.matchMedia?.('(prefers-color-scheme: dark)').matches ?? false;
  });

  const latestSeqRef = useRef<number>(0);
  const datasetRef = useRef<AppDataset | null>(null);

  useEffect(() => {
    datasetRef.current = dataset;
  }, [dataset]);

  useEffect(() => {
    document.documentElement.classList.toggle('dark', darkMode);
    window.localStorage.setItem('il_theme', darkMode ? 'dark' : 'light');
    // Keep Safari Liquid Glass chrome edge-tinting synchronized with the opaque mobile bottom bar surface
    const meta = document.querySelector('meta[name="theme-color"]');
    if (meta) {
      meta.setAttribute('content', darkMode ? '#121C20' : '#FFFFFF');
    }
  }, [darkMode]);

  const showToast = useCallback((msg: string) => {
    setToast(msg);
    window.setTimeout(() => setToast((cur) => (cur === msg ? null : cur)), 2800);
  }, []);

  const handleSessionExpired = useCallback(async () => {
    const scope = operatorScopeIdRef.current;
    const key = recoveryKeyRef.current;
    // Always respect the expired session immediately — never retain authenticated access on vault failure.
    // Vault safely under `scope` only; if storage fails, retain strictly `scope`-isolated data and surface a generic notice.
    const vaultRes = scope
      ? await vaultUnresolvedWebOperationsOnLogout(scope, key, undefined, { mode: 'session_expired' })
      : null;
    const checkoutVaultRes = scope
      ? await vaultUnresolvedWebCheckOutOperationsOnLogout(scope, key, undefined, { mode: 'session_expired' })
      : null;
    setAuthenticated(false);
    setCsrfToken('');
    setOperatorScopeId(null);
    setRecoveryKey(null);
    setShowSettingsModal(false);
    setConnReport(null);
    datasetRef.current = null;
    setDataset(null);
    latestSeqRef.current = 0;
    if (vaultRes && !vaultRes.ok) {
      setLoginNotice(vaultRes.error);
    } else if (checkoutVaultRes && !checkoutVaultRes.ok) {
      setLoginNotice(checkoutVaultRes.error);
    } else {
      setLoginNotice('Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại để tiếp tục.');
    }
  }, []);

  const refreshData = useCallback(async (full = false): Promise<AppDataset | null> => {
    setSyncing(true);
    try {
      const since = full ? 0 : latestSeqRef.current;
      let pull = await pullWebDataset(since);
      if (!full && hasUnrecognizedPullEntity(pull)) {
        // Defensive recovery: never silently skip unrecognized sync entities while advancing cursor.
        pull = await pullWebDataset(0);
      }
      latestSeqRef.current = pull.latestSeq;
      const next = applyPullToDataset(full || pull.fullSnapshot ? null : datasetRef.current, pull);
      datasetRef.current = next;
      setDataset(next);
      setBannerError(null);
      return next;
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) {
        await handleSessionExpired();
      } else {
        setBannerError(err instanceof Error ? err.message : 'Không thể đồng bộ dữ liệu.');
      }
      return null;
    } finally {
      setSyncing(false);
    }
  }, [handleSessionExpired]);

  useEffect(() => {
    let active = true;
    checkWebSession()
      .then((res) => {
        if (!active) return;
        if (res.authenticated && res.csrfToken) {
          setCsrfToken(res.csrfToken);
          setOperatorScopeId(res.operatorScopeId ?? null);
          setRecoveryKey(res.recoveryKey ?? null);
          setAuthenticated(true);
        }
        setAuthChecked(true);
      })
      .catch(() => {
        if (active) setAuthChecked(true);
      });
    return () => {
      active = false;
    };
  }, []);

  const lastObservedDayRef = useRef<string>(todayVN());

  useEffect(() => {
    if (!authenticated) return;
    lastObservedDayRef.current = todayVN();
    let cancelled = false;
    refreshData(true).then(async (freshDataset) => {
      if (cancelled || !freshDataset) return;
      const scope = operatorScopeIdRef.current;
      const key = recoveryKeyRef.current;
      if (!scope || !key) return;
      const res = await restoreAndReconcileVaultedUnresolvedOps(scope, key, freshDataset);
      const coRes = await restoreAndReconcileVaultedCheckOutOps(scope, key, freshDataset);
      if (cancelled) return;
      const totalReconciled = res.reconciledCount + coRes.reconciledCount;
      const totalPending = res.restoredPendingCount + coRes.restoredPendingCount;
      if (
        res.touchedSiteIds.length > 0 ||
        coRes.touchedSiteIds.length > 0 ||
        totalReconciled > 0 ||
        totalPending > 0
      ) {
        setVaultReconcileRev((v) => v + 1);
      }
      const combinedErr = [res.error, coRes.error].filter(Boolean).join(' ');
      if (combinedErr) {
        setBannerError(combinedErr);
      }
      if (totalReconciled > 0 || totalPending > 0) {
        if (totalPending > 0 && totalReconciled > 0) {
          showToast(
            `Đã tự đối chiếu ${totalReconciled} thao tác; còn ${totalPending} thao tác chưa rõ kết quả cần kiểm tra.`
          );
        } else if (totalPending > 0) {
          showToast(`Đã khôi phục ${totalPending} thao tác đã gửi chưa rõ kết quả để bạn đối chiếu/thử lại.`);
        } else {
          showToast(`Đã tự đối chiếu an toàn ${totalReconciled} thao tác đã gửi trước khi đăng xuất.`);
        }
      }
    });
    const handleResumeOrRollover = () => {
      const currentDay = todayVN();
      if (currentDay !== lastObservedDayRef.current) {
        const prevDay = lastObservedDayRef.current;
        lastObservedDayRef.current = currentDay;
        setSelectedDate((cur) => (cur === prevDay ? currentDay : cur));
      }
      refreshData(false);
    };
    const onVisibility = () => {
      if (document.visibilityState === 'visible') handleResumeOrRollover();
    };
    window.addEventListener('focus', handleResumeOrRollover);
    document.addEventListener('visibilitychange', onVisibility);
    const timer = window.setInterval(handleResumeOrRollover, 30_000);
    return () => {
      window.removeEventListener('focus', handleResumeOrRollover);
      document.removeEventListener('visibilitychange', onVisibility);
      window.clearInterval(timer);
    };
  }, [authenticated, refreshData]);

  // Targeted auto-refresh ONLY when at least one active session has a pending scheduled checkout:
  // waits until the earliest scheduled minute arrives (+2s buffer) or 3s if already due/overdue,
  // avoiding constant fast polling when no scheduled checkouts exist.
  useEffect(() => {
    if (!authenticated || !dataset) return;
    const today = todayVN();
    const nowMin = nowMinuteOfDayVN();
    let earliestDelayMs: number | null = null;
    for (const s of dataset.sessions) {
      if (s.deletedAt || s.state !== 'active' || s.scheduledEndMinute == null) continue;
      if (s.workDate < today || (s.workDate === today && s.scheduledEndMinute <= nowMin)) {
        earliestDelayMs = 3_000;
        break;
      }
      if (s.workDate === today) {
        const diffMin = s.scheduledEndMinute - nowMin;
        const delayMs = Math.max(3_000, diffMin * 60_000 + 2_000);
        if (earliestDelayMs == null || delayMs < earliestDelayMs) {
          earliestDelayMs = delayMs;
        }
      }
    }
    if (earliestDelayMs == null) return;
    const boundedDelay = Math.min(earliestDelayMs, 60_000);
    const id = window.setTimeout(() => {
      refreshData(false);
    }, boundedDelay);
    return () => window.clearTimeout(id);
  }, [authenticated, dataset, refreshData]);

  const handleCommit = useCallback(
    async (
      ops: SyncPushOperation[],
      toastMessage?: string,
      options?: CommitOptions
    ): Promise<boolean> => {
      if (!options?.groups && ops.length === 0) return true;
      if (options?.groups && options.groups.length === 0) return true;
      setBannerError(null);
      try {
        const resp = await pushWebOperations(csrfToken, ops, {
          atomic: true,
          workerDayBaseline: options?.workerDayBaseline,
          groups: options?.groups
        });
        // Always pull authoritative state after every push so iOS/Web stay converged
        await refreshData(false);

        if (resp.groupResults) {
          const totalCount = resp.groupResults.length;
          const succeededCount = resp.groupResults.filter((g) => g.ok).length;
          const failedGroups = resp.groupResults.filter((g) => !g.ok);
          const failedCount = failedGroups.length;
          const outcome: GroupedCommitOutcome = {
            allSucceeded: failedCount === 0,
            groupResults: resp.groupResults,
            succeededCount,
            failedCount,
            totalCount,
            networkError: null
          };
          options?.onGroupOutcome?.(outcome);

          if (failedCount > 0) {
            if (options?.onGroupOutcome) {
              if (succeededCount > 0) {
                showToast(`Đã lưu ${succeededCount}/${totalCount} nhân công. Còn ${failedCount} nhân công cần xử lý.`);
              }
            } else {
              const detail = failedGroups
                .map((g) => `${g.label ? `${g.label}: ` : ''}${g.reason || 'Xung đột dữ liệu'}`)
                .join(' | ');
              setBannerError(
                succeededCount > 0
                  ? `Đã lưu ${succeededCount}/${totalCount} nhân công. Còn ${failedCount} nhân công cần xử lý. ${detail}`
                  : detail
              );
            }
            return false;
          }
          if (toastMessage) showToast(toastMessage);
          return true;
        }

        const conflicts = resp.results.filter((r) => r.status === 'conflict');
        if (conflicts.length > 0 || resp.rolledBack) {
          const reasons = conflicts.map((c) => c.reason || 'Dữ liệu đã thay đổi trên thiết bị khác.').join(' ');
          options?.onSingleOutcome?.({
            ok: false,
            networkError: null,
            conflictReason: reasons || 'Thao tác đã được hoàn tác do xung đột dữ liệu.'
          });
          setBannerError(reasons || 'Thao tác đã được hoàn tác do xung đột dữ liệu.');
          return false;
        }
        options?.onSingleOutcome?.({ ok: true, networkError: null, conflictReason: null });
        if (toastMessage) showToast(toastMessage);
        return true;
      } catch (err) {
        if (err instanceof ApiError && err.status === 401) {
          await handleSessionExpired();
          return false;
        }
        const errMsg = err instanceof Error ? err.message : 'Không thể lưu thay đổi.';
        // Best-effort refresh in case the server committed before the response dropped
        refreshData(false).catch(() => {});
        if (options?.groups && options?.onGroupOutcome) {
          options.onGroupOutcome({
            allSucceeded: false,
            groupResults: [],
            succeededCount: 0,
            failedCount: options.groups.length,
            totalCount: options.groups.length,
            networkError: `${errMsg} Dữ liệu đã chọn vẫn được giữ nguyên — bạn có thể thử lại an toàn.`
          });
        } else if (options?.onSingleOutcome) {
          options.onSingleOutcome({ ok: false, networkError: errMsg, conflictReason: null });
        } else {
          setBannerError(errMsg);
        }
        return false;
      }
    },
    [csrfToken, refreshData, showToast]
  );

  const handleLogout = async () => {
    const scope = operatorScopeIdRef.current;
    const unresolvedCount =
      countUnresolvedDraftsAcrossSites(undefined, scope) +
      countUnresolvedCheckOutDraftsAcrossSites(undefined, scope);
    if (unresolvedCount > 0) {
      const proceed = window.confirm(
        'Đang có thao tác đã gửi chưa rõ kết quả. Các thao tác này sẽ được lưu mã hóa để tự đối chiếu khi bạn đăng nhập lại (phần chọn nháp chưa gửi sẽ bị xóa). Tiếp tục đăng xuất?'
      );
      if (!proceed) return;
    }
    const vaultRes = await vaultUnresolvedWebOperationsOnLogout(scope, recoveryKeyRef.current, undefined, {
      mode: 'explicit_logout'
    });
    if (!vaultRes.ok) {
      setBannerError(vaultRes.error);
      return;
    }
    const checkoutVaultRes = await vaultUnresolvedWebCheckOutOperationsOnLogout(scope, recoveryKeyRef.current, undefined, {
      mode: 'explicit_logout'
    });
    if (!checkoutVaultRes.ok) {
      setBannerError(checkoutVaultRes.error);
      return;
    }
    try {
      if (csrfToken) await logoutWeb(csrfToken);
    } finally {
      setLoginNotice(null);
      setAuthenticated(false);
      setCsrfToken('');
      setOperatorScopeId(null);
      setRecoveryKey(null);
      setShowSettingsModal(false);
      setConnReport(null);
      datasetRef.current = null;
      setDataset(null);
      latestSeqRef.current = 0;
    }
  };

  if (!authChecked) {
    return (
      <div className="min-h-[100dvh] flex items-center justify-center il-canvas text-sm text-[var(--color-ink-secondary)]">
        Đang tải IL Timesheet…
      </div>
    );
  }

  if (!authenticated) {
    return (
      <LoginScreen
        notice={loginNotice}
        onSuccess={({ csrfToken: token, operatorScopeId: scope, recoveryKey: key }) => {
          setLoginNotice(null);
          setCsrfToken(token);
          setOperatorScopeId(scope ?? null);
          setRecoveryKey(key ?? null);
          setAuthenticated(true);
        }}
      />
    );
  }

  const navItems: Array<{ id: NavTab; label: string; icon: React.ComponentType<{ className?: string }> }> = [
    { id: 'attendance', label: 'Chấm công', icon: Clock },
    { id: 'workers', label: 'Nhân công', icon: Users },
    { id: 'payroll', label: 'Bảng lương', icon: Wallet },
    { id: 'reports', label: 'Báo cáo', icon: BarChart3 }
  ];

  const tabTitle = navItems.find((n) => n.id === activeTab)?.label || 'IL Timesheet';

  return (
    <div className="min-h-[100dvh] flex flex-col il-canvas">
      {/* Desktop Single-Line Console Top Navigation Bar */}
      <header className="hidden md:block sticky top-0 z-30 bg-[var(--color-surface)] border-b border-[var(--color-border)]">
        <div className="max-w-6xl mx-auto px-5 h-16 flex items-center justify-between gap-4">
          {/* Brand Masthead + Quiet Site Selector */}
          <div className="flex items-center gap-3.5 min-w-0">
            <div className="flex items-center gap-2.5 shrink-0">
              <div className="w-8 h-8 rounded-[6px] bg-[var(--color-contrast-fill)] flex items-center justify-center shrink-0">
                <svg viewBox="0 0 64 64" className="w-5 h-5" aria-hidden="true">
                  <circle cx="30" cy="32" r="18" fill="none" stroke="var(--color-contrast-ink)" strokeWidth="5" />
                  <path d="M30 21v11l7 4" fill="none" stroke="var(--color-contrast-ink)" strokeWidth="5" strokeLinecap="round" strokeLinejoin="round" />
                  <circle cx="47" cy="46" r="10" fill="var(--color-accent)" />
                  <path d="M42.5 46l3 3 6-6.5" fill="none" stroke="var(--color-accent-ink)" strokeWidth="3.2" strokeLinecap="round" strokeLinejoin="round" />
                </svg>
              </div>
              <span className="text-[1.0625rem] font-semibold tracking-[-0.02em] text-[var(--color-ink-primary)] whitespace-nowrap">
                IL Timesheet
              </span>
            </div>

            {activeSites.length > 0 && (
              <div className="flex items-center gap-1.5 pl-3 pr-2.5 h-8 rounded-full bg-[var(--color-surface-muted)] border border-[var(--color-border)] min-w-0">
                <MapPin className="w-3.5 h-3.5 text-[var(--color-primary)] shrink-0" />
                <select
                  value={resolvedSiteId || ''}
                  onChange={(e) => handleSelectSite(e.target.value)}
                  aria-label="Chọn Site đang làm việc"
                  className="max-w-[160px] bg-transparent text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] truncate cursor-pointer focus:outline-none"
                >
                  {activeSites.map((s) => (
                    <option key={s.id} value={s.id}>
                      {s.name}
                    </option>
                  ))}
                </select>
              </div>
            )}
          </div>

          {/* Connected Segmented Primary Navigation */}
          <nav aria-label="Điều hướng chính" className="il-segmented shrink-0">
            {navItems.map((item) => {
              const Icon = item.icon;
              const active = activeTab === item.id;
              return (
                <button
                  key={item.id}
                  type="button"
                  onClick={() => {
                    if (item.id === 'workers') setWorkersInitialSubTab('workers');
                    setActiveTab(item.id);
                  }}
                  className={`h-9 px-3.5 rounded-[8px] inline-flex items-center gap-2 text-[0.875rem] font-semibold whitespace-nowrap il-transition cursor-pointer ${
                    active
                      ? 'il-segmented-active'
                      : 'text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)]'
                  }`}
                >
                  <Icon className="w-4 h-4 shrink-0" />
                  <span>{item.label}</span>
                </button>
              );
            })}
          </nav>

          {/* Compact Circular Utility Cluster */}
          <div className="flex items-center gap-1.5 shrink-0">
            <button
              type="button"
              onClick={() => refreshData(false)}
              title={syncing ? 'Đang đồng bộ...' : 'Làm mới dữ liệu'}
              aria-label="Làm mới dữ liệu"
              className="h-9 w-9 rounded-full bg-[var(--color-surface-muted)]/70 hover:bg-[var(--color-surface-muted)] inline-flex items-center justify-center text-[var(--color-active)] il-transition cursor-pointer"
            >
              <RefreshCw className={`w-4 h-4 ${syncing ? 'animate-spin text-[var(--color-primary-text)]' : ''}`} />
            </button>
            <button
              type="button"
              onClick={() => setDarkMode((v) => !v)}
              title={darkMode ? 'Giao diện sáng' : 'Giao diện tối'}
              aria-label="Đổi giao diện sáng tối"
              className="h-9 w-9 rounded-full bg-[var(--color-surface-muted)]/70 hover:bg-[var(--color-surface-muted)] inline-flex items-center justify-center text-[var(--color-ink-secondary)] hover:text-[var(--color-ink-primary)] il-transition cursor-pointer"
            >
              {darkMode ? <Sun className="w-4 h-4" /> : <Moon className="w-4 h-4" />}
            </button>
            <button
              type="button"
              onClick={openSettingsModal}
              aria-label="Cài đặt và kiểm tra kết nối"
              className="h-9 px-3 rounded-full bg-[var(--color-surface-muted)]/70 hover:bg-[var(--color-surface-muted)] inline-flex items-center gap-1.5 text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] il-transition cursor-pointer"
            >
              <Settings className="w-4 h-4 text-[var(--color-ink-secondary)]" />
              <span>Cài đặt</span>
            </button>
          </div>
        </div>
      </header>

      {/* Main Content Area */}
      <div className="flex-1 min-w-0 flex flex-col">
        {/* Calm Mobile Native Header (Matches Approved iOS Prototype — Zero Title Truncation on 390px) */}
        <header className="md:hidden sticky top-0 z-30 bg-[var(--color-canvas)]/92 backdrop-blur-xl px-4 pt-3 pb-2 flex items-center justify-between gap-2">
          <h1 className="text-[1.4375rem] leading-tight font-bold tracking-[-0.025em] whitespace-nowrap shrink-0 text-[var(--color-ink-primary)]">
            {tabTitle}
          </h1>
          <div className="flex items-center gap-1.5 min-w-0">
            {activeSites.length > 0 && (
              <div className="inline-flex items-center gap-1 pl-2.5 pr-2 h-8.5 rounded-full bg-[var(--color-surface)] border border-[var(--color-border)] max-w-[126px] min-w-0">
                <MapPin className="w-3 h-3 text-[var(--color-primary)] shrink-0" />
                <select
                  value={resolvedSiteId || ''}
                  onChange={(e) => handleSelectSite(e.target.value)}
                  aria-label="Site đang làm việc"
                  className="bg-transparent text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] truncate focus:outline-none min-w-0"
                >
                  {activeSites.map((s) => (
                    <option key={s.id} value={s.id}>
                      {s.name}
                    </option>
                  ))}
                </select>
              </div>
            )}
            <button
              type="button"
              onClick={() => refreshData(false)}
              aria-label="Làm mới dữ liệu"
              className="h-8.5 w-8.5 rounded-full bg-[var(--color-surface)] border border-[var(--color-border)] inline-flex items-center justify-center text-[var(--color-active)] shrink-0 cursor-pointer"
            >
              <RefreshCw className={`w-3.5 h-3.5 ${syncing ? 'animate-spin text-[var(--color-primary-text)]' : ''}`} />
            </button>
            <button
              type="button"
              onClick={openSettingsModal}
              aria-label="Cài đặt và kiểm tra kết nối"
              className="h-8.5 w-8.5 rounded-full bg-[var(--color-surface)] border border-[var(--color-border)] inline-flex items-center justify-center text-[var(--color-ink-secondary)] shrink-0 cursor-pointer"
            >
              <Settings className="w-3.5 h-3.5" />
            </button>
          </div>
        </header>

        <main className="flex-1 w-full max-w-6xl mx-auto px-4 sm:px-5 pt-2 md:py-5 pb-[calc(3.5rem+env(safe-area-inset-bottom,0px))] md:pb-6 space-y-3.5">
          {bannerError && (
            <div className="p-3 rounded-[10px] bg-[var(--color-destructive-bg)] border border-[var(--color-destructive-border)] text-[0.8125rem] text-[var(--color-destructive)] flex items-center justify-between gap-2">
              <span>{bannerError}</span>
              <button
                type="button"
                onClick={() => setBannerError(null)}
                className="font-semibold underline shrink-0 cursor-pointer"
              >
                Đóng
              </button>
            </div>
          )}

          {!dataset ? (
            <div className="il-card p-8 text-center text-[0.9375rem] text-[var(--color-ink-secondary)]">
              Đang tải dữ liệu từ máy chủ…
            </div>
          ) : (
            <>
              {activeTab === 'attendance' && (
                <AttendanceView
                  key={`att-${resolvedSiteId || 'none'}`}
                  dataset={dataset}
                  selectedDate={selectedDate}
                  selectedSiteId={resolvedSiteId}
                  operatorScopeId={operatorScopeId}
                  vaultReconcileRev={vaultReconcileRev}
                  onChangeDate={setSelectedDate}
                  onCommit={handleCommit}
                  onRefresh={() => refreshData(false)}
                />
              )}
              {activeTab === 'workers' && (
                <WorkersView
                  key={`wrk-${resolvedSiteId || 'none'}-${workersInitialSubTab}`}
                  dataset={dataset}
                  selectedSiteId={resolvedSiteId}
                  initialSubTab={workersInitialSubTab}
                  onSelectSite={handleSelectSite}
                  onCommit={handleCommit}
                  onRefresh={() => refreshData(false)}
                />
              )}
              {activeTab === 'payroll' && (
                <PayrollView
                  key={`pay-${resolvedSiteId || 'none'}`}
                  dataset={dataset}
                  selectedSiteId={resolvedSiteId}
                  onCommit={handleCommit}
                  onToast={showToast}
                />
              )}
              {activeTab === 'reports' && (
                <ReportsView
                  key={`rep-${resolvedSiteId || 'none'}`}
                  dataset={dataset}
                  selectedSiteId={resolvedSiteId}
                />
              )}
            </>
          )}
        </main>
      </div>

      {/* Compact Aligned Opaque Mobile Bottom Tab Bar (v2.12.1 — seamless Safari Liquid Glass edge tinting) */}
      <nav
        aria-label="Điều hướng chính"
        data-testid="mobile-bottom-nav"
        style={{ paddingBottom: 'env(safe-area-inset-bottom, 0px)' }}
        className="md:hidden fixed bottom-0 inset-x-0 z-30 bg-[var(--color-surface)] border-t border-[var(--color-border)]"
      >
        <div className="grid grid-cols-4 h-[48px]">
          {navItems.map((item) => {
            const Icon = item.icon;
            const active = activeTab === item.id;
            return (
              <button
                key={item.id}
                type="button"
                aria-current={active ? 'page' : undefined}
                onClick={() => {
                  if (item.id === 'workers') setWorkersInitialSubTab('workers');
                  setActiveTab(item.id);
                }}
                className={`relative h-full px-1 pt-[5px] pb-[4px] flex flex-col items-center justify-center gap-[3px] il-transition cursor-pointer ${
                  active ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-secondary)]'
                }`}
              >
                {active && (
                  <span
                    aria-hidden="true"
                    className="absolute top-0 left-1/2 -translate-x-1/2 w-6 h-[2px] rounded-full bg-[var(--color-primary)]"
                  />
                )}
                <Icon className={`w-[18px] h-[18px] shrink-0 ${active ? 'stroke-[2.25]' : 'stroke-[1.8]'}`} />
                <span className="text-[11px] leading-none font-semibold whitespace-nowrap">{item.label}</span>
              </button>
            );
          })}
        </div>
      </nav>

      {/* Settings & Prominent Connection Check Modal */}
      <Modal
        open={showSettingsModal}
        title="Cài đặt & Kết nối"
        onClose={() => setShowSettingsModal(false)}
        maxWidthClass="max-w-md"
      >
        <div className="space-y-4">
          <div className="flex items-center justify-between gap-3 pb-4 border-b border-[var(--color-border)]">
            <div>
              <p className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">Giao diện hiển thị</p>
              <p className="text-[0.8125rem] text-[var(--color-ink-secondary)]">
                {darkMode ? 'Đang dùng chế độ tối (Dark Mode)' : 'Đang dùng chế độ sáng (Light Mode)'}
              </p>
            </div>
            <button
              type="button"
              onClick={() => setDarkMode((v) => !v)}
              className="min-h-10 px-3.5 rounded-full il-btn-secondary text-[0.8125rem] font-semibold inline-flex items-center gap-1.5 il-transition cursor-pointer shrink-0"
            >
              {darkMode ? <Sun className="w-4 h-4" /> : <Moon className="w-4 h-4" />}
              <span>{darkMode ? 'Chế độ sáng' : 'Chế độ tối'}</span>
            </button>
          </div>

          {currentSiteObj && shiftConfigDraft && (
            <div className="space-y-2.5 pb-4 border-b border-[var(--color-border)]">
              <div className="flex items-center justify-between gap-2">
                <div>
                  <p className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">
                    Giờ làm việc theo ca
                  </p>
                  <p className="text-[0.75rem] text-[var(--color-ink-secondary)]">
                    Site {currentSiteObj.name} · Áp dụng cho chấm công mới, không sửa lịch sử
                  </p>
                </div>
              </div>
              <div className="rounded-[10px] border border-[var(--color-border)] divide-y divide-[var(--color-hairline)] bg-[var(--color-surface-subtle)]">
                {WORK_SHIFT_ORDER.map((shiftKey: WorkShiftId) => {
                  const range = shiftConfigDraft[shiftKey];
                  return (
                    <div
                      key={shiftKey}
                      data-testid={`shift-config-row-${shiftKey}`}
                      className="px-3 py-2 flex items-center justify-between gap-2"
                    >
                      <span className="text-[0.8125rem] font-semibold text-[var(--color-ink-primary)] shrink-0">
                        {SHIFT_LABELS_VN[shiftKey]}
                      </span>
                      <div className="flex items-center gap-1.5">
                        <CombinedTimePicker
                          value={range.startMinute}
                          onChange={(m: number | null) => {
                            if (m == null) return;
                            setShiftConfigError(null);
                            setShiftConfigDraft((prev) =>
                              prev ? { ...prev, [shiftKey]: { ...prev[shiftKey], startMinute: m } } : prev
                            );
                          }}
                          ariaLabel={`Giờ bắt đầu ${SHIFT_LABELS_VN[shiftKey]}`}
                          size="sm"
                          testId={`shift-cfg-${shiftKey}-start`}
                        />
                        <span className="text-[0.75rem] text-[var(--color-ink-muted)]">–</span>
                        <CombinedTimePicker
                          value={range.endMinute}
                          onChange={(m: number | null) => {
                            if (m == null) return;
                            setShiftConfigError(null);
                            setShiftConfigDraft((prev) =>
                              prev ? { ...prev, [shiftKey]: { ...prev[shiftKey], endMinute: m } } : prev
                            );
                          }}
                          ariaLabel={`Giờ kết thúc ${SHIFT_LABELS_VN[shiftKey]}`}
                          size="sm"
                          testId={`shift-cfg-${shiftKey}-end`}
                        />
                      </div>
                    </div>
                  );
                })}
              </div>
              {shiftConfigError && (
                <p className="text-[0.75rem] font-medium text-[var(--color-destructive)]">
                  {shiftConfigError}
                </p>
              )}
              <button
                type="button"
                data-testid="save-shift-config-btn"
                disabled={savingShiftConfig}
                onClick={handleSaveShiftConfig}
                className="w-full min-h-10 px-3.5 rounded-[10px] il-btn-primary disabled:opacity-50 text-[0.8125rem] font-semibold cursor-pointer"
              >
                {savingShiftConfig ? 'Đang lưu giờ ca…' : 'Lưu giờ làm việc theo ca'}
              </button>
            </div>
          )}

          <div className="flex items-center justify-between gap-3 pb-4 border-b border-[var(--color-border)]">
            <div>
              <p className="text-[0.9375rem] font-semibold text-[var(--color-ink-primary)]">Quản lý Site</p>
              <p className="text-[0.8125rem] text-[var(--color-ink-secondary)]">
                {activeSites.length} Site đang hoạt động · Tạo, đổi tên, lưu trữ
              </p>
            </div>
            <button
              type="button"
              onClick={openSiteManagement}
              className="min-h-10 px-3.5 rounded-[10px] il-btn-secondary text-[0.8125rem] font-semibold il-transition cursor-pointer shrink-0"
            >
              Mở quản lý
            </button>
          </div>

          <div className="space-y-2.5">
            <p className="text-[0.8125rem] font-semibold text-[var(--color-ink-secondary)]">
              Đồng bộ & Kiểm tra kết nối
            </p>
            <div className="grid grid-cols-2 gap-2">
              <button
                type="button"
                disabled={syncing}
                onClick={() => refreshData(false)}
                className="min-h-11 px-3 rounded-[10px] il-btn-primary disabled:opacity-50 text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 il-transition cursor-pointer"
              >
                <RefreshCw className={`w-4 h-4 ${syncing ? 'animate-spin' : ''}`} />
                <span>{syncing ? 'Đang đồng bộ...' : 'Đồng bộ ngay'}</span>
              </button>
              <button
                type="button"
                disabled={checkingConn}
                onClick={handleRunConnectionCheck}
                className="min-h-11 px-3 rounded-[10px] il-btn-contrast disabled:opacity-50 text-[0.8125rem] font-semibold inline-flex items-center justify-center gap-1.5 il-transition cursor-pointer"
              >
                <ShieldCheck className="w-4 h-4" />
                <span>{checkingConn ? 'Đang kiểm tra...' : 'Kiểm tra kết nối'}</span>
              </button>
            </div>

            {connReport && (
              <div
                className="p-3 rounded-[10px] flex items-start gap-2.5"
                style={{
                  backgroundColor: connReport.isSuccess ? 'var(--color-active-bg)' : 'var(--color-destructive-bg)'
                }}
              >
                {connReport.isSuccess ? (
                  <CheckCircle2 className="w-4 h-4 shrink-0 mt-0.5 text-[var(--color-active)]" />
                ) : (
                  <XCircle className="w-4 h-4 shrink-0 mt-0.5 text-[var(--color-destructive)]" />
                )}
                <div className="min-w-0">
                  <p
                    className="text-[0.8125rem] font-bold"
                    style={{
                      color: connReport.isSuccess ? 'var(--color-active)' : 'var(--color-destructive)'
                    }}
                  >
                    {connReport.title}
                  </p>
                  <p className="text-[0.8125rem] text-[var(--color-ink-secondary)] mt-0.5">{connReport.message}</p>
                </div>
              </div>
            )}
          </div>

          <div className="pt-3 border-t border-[var(--color-border)] flex items-center justify-between">
            <span className="text-[0.8125rem] text-[var(--color-ink-muted)]">IL Timesheet v2.12.4 Web</span>
            <button
              type="button"
              onClick={handleLogout}
              className="text-[0.8125rem] font-semibold text-[var(--color-destructive)] hover:underline inline-flex items-center gap-1.5 cursor-pointer"
            >
              <LogOut className="w-3.5 h-3.5" />
              <span>Đăng xuất</span>
            </button>
          </div>
        </div>
      </Modal>

      {/* Toast */}
      {toast && (
        <div className="fixed top-4 right-4 z-50 px-4 py-2.5 rounded-[10px] il-btn-contrast text-[0.8125rem] font-semibold shadow-lg">
          {toast}
        </div>
      )}
    </div>
  );
};
