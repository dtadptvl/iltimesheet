import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  BarChart3,
  Building2,
  CheckCircle2,
  Clock,
  LogOut,
  Moon,
  RefreshCw,
  Settings,
  ShieldCheck,
  Sun,
  Users,
  Wallet,
  XCircle
} from 'lucide-react';
import type { AppDataset, CommitOptions, GroupedCommitOutcome, SyncPushOperation } from './core/types';
import {
  ApiError,
  applyPullToDataset,
  checkWebConnectionReadiness,
  checkWebSession,
  logoutWeb,
  pullWebDataset,
  pushWebOperations,
  type WebConnectionCheckReport
} from './core/api';
import { Modal } from './components/Modal';
import { findDefaultSiteId } from './core/operations';
import { compareSites } from './core/vietnamese';
import { todayVN } from './core/time';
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

  const [activeTab, setActiveTab] = useState<NavTab>('attendance');
  const [workersInitialSubTab, setWorkersInitialSubTab] = useState<'workers' | 'equipment' | 'sites'>('workers');
  const [showSettingsModal, setShowSettingsModal] = useState(false);
  const [checkingConn, setCheckingConn] = useState(false);
  const [connReport, setConnReport] = useState<WebConnectionCheckReport | null>(null);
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
  }, [darkMode]);

  const showToast = useCallback((msg: string) => {
    setToast(msg);
    window.setTimeout(() => setToast((cur) => (cur === msg ? null : cur)), 2800);
  }, []);

  const refreshData = useCallback(async (full = false): Promise<AppDataset | null> => {
    setSyncing(true);
    try {
      const since = full ? 0 : latestSeqRef.current;
      const pull = await pullWebDataset(since);
      latestSeqRef.current = pull.latestSeq;
      const next = applyPullToDataset(full ? null : datasetRef.current, pull);
      datasetRef.current = next;
      setDataset(next);
      setBannerError(null);
      return next;
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) {
        setAuthenticated(false);
        setCsrfToken('');
        datasetRef.current = null;
        setDataset(null);
        latestSeqRef.current = 0;
      } else {
        setBannerError(err instanceof Error ? err.message : 'Không thể đồng bộ dữ liệu.');
      }
      return null;
    } finally {
      setSyncing(false);
    }
  }, []);

  useEffect(() => {
    let active = true;
    checkWebSession()
      .then((res) => {
        if (!active) return;
        if (res.authenticated && res.csrfToken) {
          setCsrfToken(res.csrfToken);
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

  useEffect(() => {
    if (!authenticated) return;
    refreshData(true);
    const onFocus = () => refreshData(false);
    window.addEventListener('focus', onFocus);
    const timer = window.setInterval(() => refreshData(false), 30_000);
    return () => {
      window.removeEventListener('focus', onFocus);
      window.clearInterval(timer);
    };
  }, [authenticated, refreshData]);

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
          setBannerError(reasons || 'Thao tác đã được hoàn tác do xung đột dữ liệu.');
          return false;
        }
        if (toastMessage) showToast(toastMessage);
        return true;
      } catch (err) {
        if (err instanceof ApiError && err.status === 401) {
          setAuthenticated(false);
          setCsrfToken('');
          setDataset(null);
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
        } else {
          setBannerError(errMsg);
        }
        return false;
      }
    },
    [csrfToken, refreshData, showToast]
  );

  const handleLogout = async () => {
    try {
      if (csrfToken) await logoutWeb(csrfToken);
    } finally {
      setAuthenticated(false);
      setCsrfToken('');
      setDataset(null);
      latestSeqRef.current = 0;
    }
  };

  if (!authChecked) {
    return (
      <div className="min-h-[100dvh] flex items-center justify-center il-canvas text-sm text-[var(--color-ink-secondary)]">
        Đang tải IL Timesheet...
      </div>
    );
  }

  if (!authenticated) {
    return (
      <LoginScreen
        onSuccess={(token) => {
          setCsrfToken(token);
          setAuthenticated(true);
        }}
      />
    );
  }

  const navItems: Array<{ id: NavTab; label: string; icon: React.ComponentType<{ className?: string }> }> = [
    { id: 'attendance', label: 'Chấm công', icon: Clock },
    { id: 'workers', label: 'Nhân công', icon: Users },
    { id: 'payroll', label: 'Tiền lương', icon: Wallet },
    { id: 'reports', label: 'Báo cáo', icon: BarChart3 }
  ];

  const tabTitle = navItems.find((n) => n.id === activeTab)?.label || 'IL Timesheet';

  return (
    <div className="min-h-[100dvh] flex il-canvas">
      {/* Desktop Sidebar — Neutral Graphite */}
      <aside className="hidden md:flex md:flex-col md:w-56 shrink-0 bg-[var(--color-surface)] border-r border-[var(--color-border)] sticky top-0 h-screen">
        <div className="p-4 flex items-center gap-2.5 border-b border-[var(--color-border)]">
          <div className="w-9 h-9 rounded-xl bg-[#111318] dark:bg-[#24272D] flex items-center justify-center shrink-0">
            <svg viewBox="0 0 64 64" className="w-6 h-6" aria-hidden="true">
              <circle cx="30" cy="32" r="18" fill="none" stroke="#FFFFFF" strokeWidth="5" />
              <path d="M30 21v11l7 4" fill="none" stroke="#FFFFFF" strokeWidth="5" strokeLinecap="round" strokeLinejoin="round" />
              <circle cx="47" cy="46" r="10" fill="#2563EB" />
              <path d="M42.5 46l3 3 6-6.5" fill="none" stroke="#FFFFFF" strokeWidth="3.2" strokeLinecap="round" strokeLinejoin="round" />
            </svg>
          </div>
          <div className="min-w-0">
            <p className="text-sm font-bold leading-tight truncate text-[var(--color-ink-primary)]">IL Timesheet</p>
            <p className="text-[11px] text-[var(--color-ink-muted)]">v2.7.3 Web</p>
          </div>
        </div>

        {/* Desktop Site Selector (Local Per-Browser Operational Scope) */}
        {activeSites.length > 0 && (
          <div className="px-2.5 pt-2.5">
            <div className="flex items-center justify-between px-1 mb-1">
              <label className="text-[10px] font-semibold uppercase tracking-wider text-[var(--color-ink-muted)]">
                Site đang làm việc
              </label>
              <button
                type="button"
                onClick={openSiteManagement}
                className="text-[11px] font-semibold text-[var(--color-primary-text)] hover:underline cursor-pointer"
              >
                Quản lý
              </button>
            </div>
            <div className="relative flex items-center">
              <Building2 className="w-3.5 h-3.5 text-[var(--color-ink-secondary)] absolute left-2.5 pointer-events-none" />
              <select
                value={resolvedSiteId || ''}
                onChange={(e) => handleSelectSite(e.target.value)}
                aria-label="Chọn Site đang làm việc"
                className="w-full min-h-9 pl-8 pr-2.5 rounded-[10px] border border-[var(--color-border-strong)] bg-[var(--color-surface-muted)] text-xs font-semibold text-[var(--color-ink-primary)] truncate cursor-pointer"
              >
                {activeSites.map((s) => (
                  <option key={s.id} value={s.id}>
                    {s.name}
                  </option>
                ))}
              </select>
            </div>
          </div>
        )}

        <nav className="flex-1 p-2.5 space-y-1">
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
                className={`w-full min-h-10 px-3 rounded-[10px] flex items-center gap-2.5 text-sm font-semibold transition-colors cursor-pointer ${
                  active
                    ? 'il-btn-primary'
                    : 'text-[var(--color-ink-secondary)] hover:bg-[var(--color-surface-muted)] hover:text-[var(--color-ink-primary)]'
                }`}
              >
                <Icon className="w-4 h-4 shrink-0" />
                <span>{item.label}</span>
              </button>
            );
          })}
        </nav>

        <div className="p-2.5 border-t border-[var(--color-border)] space-y-1">
          <button
            type="button"
            onClick={() => {
              setConnReport(null);
              setShowSettingsModal(true);
            }}
            className="w-full min-h-9 px-3 rounded-[10px] text-xs font-semibold text-[var(--color-ink-primary)] hover:bg-[var(--color-surface-muted)] flex items-center gap-2 cursor-pointer"
          >
            <Settings className="w-3.5 h-3.5 text-[var(--color-ink-secondary)]" />
            <span>Cài đặt & Kết nối</span>
          </button>
          <button
            type="button"
            onClick={() => refreshData(false)}
            className="w-full min-h-9 px-3 rounded-[10px] text-xs font-medium text-[var(--color-ink-secondary)] hover:bg-[var(--color-surface-muted)] flex items-center gap-2 cursor-pointer"
          >
            <RefreshCw className={`w-3.5 h-3.5 ${syncing ? 'animate-spin text-[var(--color-primary-text)]' : ''}`} />
            <span>{syncing ? 'Đang đồng bộ...' : 'Làm mới dữ liệu'}</span>
          </button>
          <button
            type="button"
            onClick={() => setDarkMode((v) => !v)}
            className="w-full min-h-9 px-3 rounded-[10px] text-xs font-medium text-[var(--color-ink-secondary)] hover:bg-[var(--color-surface-muted)] flex items-center gap-2 cursor-pointer"
          >
            {darkMode ? <Sun className="w-3.5 h-3.5" /> : <Moon className="w-3.5 h-3.5" />}
            <span>{darkMode ? 'Giao diện sáng' : 'Giao diện tối'}</span>
          </button>
          <button
            type="button"
            onClick={handleLogout}
            className="w-full min-h-9 px-3 rounded-[10px] text-xs font-medium text-[var(--color-destructive)] hover:bg-[var(--color-destructive-bg)] flex items-center gap-2 cursor-pointer"
          >
            <LogOut className="w-3.5 h-3.5" />
            <span>Đăng xuất</span>
          </button>
        </div>
      </aside>

      {/* Main Content Area */}
      <div className="flex-1 min-w-0 flex flex-col">
        {/* Mobile Top Bar */}
        <header className="md:hidden sticky top-0 z-30 bg-[var(--color-surface)]/95 backdrop-blur border-b border-[var(--color-border)] px-4 py-2.5 flex items-center justify-between gap-2">
          <div className="flex items-center gap-2 min-w-0">
            <h1 className="text-base font-bold truncate text-[var(--color-ink-primary)]">{tabTitle}</h1>
            {activeSites.length > 0 && (
              <select
                value={resolvedSiteId || ''}
                onChange={(e) => handleSelectSite(e.target.value)}
                aria-label="Site đang làm việc"
                className="max-w-[130px] min-h-8 px-2 rounded-lg border border-[var(--color-border-strong)] bg-[var(--color-surface-muted)] text-xs font-semibold text-[var(--color-ink-primary)] truncate"
              >
                {activeSites.map((s) => (
                  <option key={s.id} value={s.id}>
                    {s.name}
                  </option>
                ))}
              </select>
            )}
          </div>
          <div className="flex items-center gap-1">
            <button
              type="button"
              onClick={() => refreshData(false)}
              aria-label="Làm mới dữ liệu"
              className="min-h-10 min-w-10 rounded-[10px] inline-flex items-center justify-center text-[var(--color-ink-secondary)] cursor-pointer"
            >
              <RefreshCw className={`w-4 h-4 ${syncing ? 'animate-spin text-[var(--color-primary-text)]' : ''}`} />
            </button>
            <button
              type="button"
              onClick={() => {
                setConnReport(null);
                setShowSettingsModal(true);
              }}
              aria-label="Cài đặt và kiểm tra kết nối"
              className="min-h-10 min-w-10 rounded-[10px] inline-flex items-center justify-center text-[var(--color-ink-secondary)] cursor-pointer"
            >
              <Settings className="w-4 h-4" />
            </button>
            <button
              type="button"
              onClick={() => setDarkMode((v) => !v)}
              aria-label="Đổi giao diện sáng tối"
              className="min-h-10 min-w-10 rounded-[10px] inline-flex items-center justify-center text-[var(--color-ink-secondary)] cursor-pointer"
            >
              {darkMode ? <Sun className="w-4 h-4" /> : <Moon className="w-4 h-4" />}
            </button>
          </div>
        </header>

        <main className="flex-1 w-full max-w-7xl mx-auto px-3 sm:px-5 py-4 space-y-3">
          {bannerError && (
            <div className="p-3 rounded-[10px] bg-[var(--color-destructive-bg)] border border-[var(--color-destructive-border)] text-xs text-[var(--color-destructive)] flex items-center justify-between gap-2">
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
            <div className="il-card p-8 text-center text-sm text-[var(--color-ink-secondary)] animate-pulse">
              Đang tải dữ liệu từ máy chủ...
            </div>
          ) : (
            <>
              {activeTab === 'attendance' && (
                <AttendanceView
                  key={`att-${resolvedSiteId || 'none'}`}
                  dataset={dataset}
                  selectedDate={selectedDate}
                  selectedSiteId={resolvedSiteId}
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

      {/* Mobile Bottom Tab Bar — Neutral Graphite */}
      <nav
        aria-label="Điều hướng chính"
        className="md:hidden fixed bottom-0 inset-x-0 z-30 bg-[var(--color-surface)]/95 backdrop-blur border-t border-[var(--color-border)] pb-safe"
      >
        <div className="grid grid-cols-4">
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
                className={`min-h-14 flex flex-col items-center justify-center gap-0.5 text-[11px] font-semibold cursor-pointer ${
                  active ? 'text-[var(--color-primary-text)]' : 'text-[var(--color-ink-secondary)]'
                }`}
              >
                <Icon className="w-5 h-5" />
                <span>{item.label}</span>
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
          <div className="p-3 rounded-[10px] il-surface-subtle border border-[var(--color-border)] flex items-center justify-between gap-2">
            <div>
              <p className="text-sm font-semibold text-[var(--color-ink-primary)]">Quản lý Site</p>
              <p className="text-xs text-[var(--color-ink-secondary)]">
                {activeSites.length} Site đang hoạt động · Tạo, đổi tên, lưu trữ
              </p>
            </div>
            <button
              type="button"
              onClick={openSiteManagement}
              className="min-h-10 px-3 rounded-[10px] il-btn-secondary text-xs font-semibold cursor-pointer shrink-0"
            >
              Mở quản lý
            </button>
          </div>

          <div className="space-y-2.5">
            <p className="text-xs font-semibold uppercase tracking-wider text-[var(--color-ink-muted)]">
              Đồng bộ & Kiểm tra kết nối
            </p>
            <div className="grid grid-cols-2 gap-2">
              <button
                type="button"
                disabled={syncing}
                onClick={() => refreshData(false)}
                className="min-h-11 px-3 rounded-[10px] il-btn-primary disabled:opacity-50 text-xs font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
              >
                <RefreshCw className={`w-4 h-4 ${syncing ? 'animate-spin' : ''}`} />
                <span>{syncing ? 'Đang đồng bộ...' : 'Đồng bộ ngay'}</span>
              </button>
              <button
                type="button"
                disabled={checkingConn}
                onClick={handleRunConnectionCheck}
                className="min-h-11 px-3 rounded-[10px] il-btn-contrast disabled:opacity-50 text-xs font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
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
                    className="text-xs font-bold"
                    style={{
                      color: connReport.isSuccess ? 'var(--color-active)' : 'var(--color-destructive)'
                    }}
                  >
                    {connReport.title}
                  </p>
                  <p className="text-xs text-[var(--color-ink-secondary)] mt-0.5">{connReport.message}</p>
                </div>
              </div>
            )}
          </div>

          <div className="pt-2 border-t border-[var(--color-border)] flex items-center justify-between">
            <span className="text-xs text-[var(--color-ink-muted)]">IL Timesheet v2.7.3 Web</span>
            <button
              type="button"
              onClick={handleLogout}
              className="text-xs font-semibold text-[var(--color-destructive)] hover:underline cursor-pointer"
            >
              Đăng xuất
            </button>
          </div>
        </div>
      </Modal>

      {/* Toast */}
      {toast && (
        <div className="fixed top-4 right-4 z-50 px-4 py-2.5 rounded-[10px] il-btn-contrast text-xs font-semibold shadow-lg">
          {toast}
        </div>
      )}
    </div>
  );
};
