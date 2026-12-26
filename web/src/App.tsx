import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  BarChart3,
  Building2,
  Clock,
  LogOut,
  Moon,
  RefreshCw,
  Sun,
  Users,
  Wallet
} from 'lucide-react';
import type { AppDataset, SyncOperationGroup, SyncPushOperation, WorkerDayBaseline } from './core/types';
import {
  ApiError,
  applyPullToDataset,
  checkWebSession,
  logoutWeb,
  pullWebDataset,
  pushWebOperations
} from './core/api';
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

  useEffect(() => {
    document.documentElement.classList.toggle('dark', darkMode);
    window.localStorage.setItem('il_theme', darkMode ? 'dark' : 'light');
  }, [darkMode]);

  const showToast = useCallback((msg: string) => {
    setToast(msg);
    window.setTimeout(() => setToast((cur) => (cur === msg ? null : cur)), 2800);
  }, []);

  const refreshData = useCallback(async (full = false) => {
    setSyncing(true);
    try {
      const since = full ? 0 : latestSeqRef.current;
      const pull = await pullWebDataset(since);
      latestSeqRef.current = pull.latestSeq;
      setDataset((prev) => applyPullToDataset(full ? null : prev, pull));
      setBannerError(null);
    } catch (err) {
      if (err instanceof ApiError && err.status === 401) {
        setAuthenticated(false);
        setCsrfToken('');
        setDataset(null);
        latestSeqRef.current = 0;
      } else {
        setBannerError(err instanceof Error ? err.message : 'Không thể đồng bộ dữ liệu.');
      }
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
      options?: { workerDayBaseline?: WorkerDayBaseline; groups?: SyncOperationGroup[] }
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
          const okCount = resp.groupResults.filter((g) => g.ok).length;
          const failedGroups = resp.groupResults.filter((g) => !g.ok);
          if (failedGroups.length > 0) {
            const detail = failedGroups
              .map((g) => `${g.label ? `${g.label}: ` : ''}${g.reason || 'Xung đột dữ liệu'}`)
              .join(' | ');
            setBannerError(
              okCount > 0
                ? `Đã lưu ${okCount}/${resp.groupResults.length} người. Lỗi: ${detail}`
                : detail
            );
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
        setBannerError(err instanceof Error ? err.message : 'Không thể lưu thay đổi.');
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
      <div className="min-h-[100dvh] flex items-center justify-center bg-slate-50 dark:bg-slate-950 text-sm text-slate-500">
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
    <div className="min-h-[100dvh] flex bg-slate-50 dark:bg-slate-950 text-slate-900 dark:text-slate-100">
      {/* Desktop Sidebar */}
      <aside className="hidden md:flex md:flex-col md:w-56 shrink-0 bg-white dark:bg-slate-900 border-r border-slate-200 dark:border-slate-800 sticky top-0 h-screen">
        <div className="p-4 flex items-center gap-2.5 border-b border-slate-200 dark:border-slate-800">
          <div className="w-9 h-9 rounded-xl bg-slate-900 dark:bg-blue-600 flex items-center justify-center shrink-0">
            <svg viewBox="0 0 64 64" className="w-6 h-6" aria-hidden="true">
              <circle cx="30" cy="32" r="18" fill="none" stroke="#FFFFFF" strokeWidth="5" />
              <path d="M30 21v11l7 4" fill="none" stroke="#FFFFFF" strokeWidth="5" strokeLinecap="round" strokeLinejoin="round" />
              <circle cx="47" cy="46" r="10" fill="#2563EB" />
              <path d="M42.5 46l3 3 6-6.5" fill="none" stroke="#FFFFFF" strokeWidth="3.2" strokeLinecap="round" strokeLinejoin="round" />
            </svg>
          </div>
          <div className="min-w-0">
            <p className="text-sm font-bold leading-tight truncate">IL Timesheet</p>
            <p className="text-[11px] text-slate-500">v2.6.1 Web</p>
          </div>
        </div>

        {/* Desktop Site Selector (Local Per-Browser Operational Scope) */}
        {activeSites.length > 0 && (
          <div className="px-2.5 pt-2.5">
            <label className="text-[10px] font-semibold uppercase tracking-wider text-slate-500 px-1 block mb-1">
              Site đang làm việc
            </label>
            <div className="relative flex items-center">
              <Building2 className="w-3.5 h-3.5 text-blue-600 dark:text-blue-400 absolute left-2.5 pointer-events-none" />
              <select
                value={resolvedSiteId || ''}
                onChange={(e) => handleSelectSite(e.target.value)}
                aria-label="Chọn Site đang làm việc"
                className="w-full min-h-9 pl-8 pr-2.5 rounded-xl border border-blue-200 dark:border-blue-900 bg-blue-50/70 dark:bg-blue-950/40 text-xs font-semibold text-blue-800 dark:text-blue-200 truncate cursor-pointer"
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
                onClick={() => setActiveTab(item.id)}
                className={`w-full min-h-10 px-3 rounded-xl flex items-center gap-2.5 text-sm font-semibold transition-colors cursor-pointer ${
                  active
                    ? 'bg-blue-600 text-white shadow-xs'
                    : 'text-slate-600 dark:text-slate-300 hover:bg-slate-100 dark:hover:bg-slate-800'
                }`}
              >
                <Icon className="w-4 h-4 shrink-0" />
                <span>{item.label}</span>
              </button>
            );
          })}
        </nav>

        <div className="p-2.5 border-t border-slate-200 dark:border-slate-800 space-y-1">
          <button
            type="button"
            onClick={() => refreshData(false)}
            className="w-full min-h-9 px-3 rounded-xl text-xs font-medium text-slate-600 dark:text-slate-300 hover:bg-slate-100 dark:hover:bg-slate-800 flex items-center gap-2 cursor-pointer"
          >
            <RefreshCw className={`w-3.5 h-3.5 ${syncing ? 'animate-spin text-blue-600' : ''}`} />
            <span>{syncing ? 'Đang đồng bộ...' : 'Làm mới dữ liệu'}</span>
          </button>
          <button
            type="button"
            onClick={() => setDarkMode((v) => !v)}
            className="w-full min-h-9 px-3 rounded-xl text-xs font-medium text-slate-600 dark:text-slate-300 hover:bg-slate-100 dark:hover:bg-slate-800 flex items-center gap-2 cursor-pointer"
          >
            {darkMode ? <Sun className="w-3.5 h-3.5" /> : <Moon className="w-3.5 h-3.5" />}
            <span>{darkMode ? 'Giao diện sáng' : 'Giao diện tối'}</span>
          </button>
          <button
            type="button"
            onClick={handleLogout}
            className="w-full min-h-9 px-3 rounded-xl text-xs font-medium text-red-600 dark:text-red-400 hover:bg-red-50 dark:hover:bg-red-950/40 flex items-center gap-2 cursor-pointer"
          >
            <LogOut className="w-3.5 h-3.5" />
            <span>Đăng xuất</span>
          </button>
        </div>
      </aside>

      {/* Main Content Area */}
      <div className="flex-1 min-w-0 flex flex-col">
        {/* Mobile Top Bar */}
        <header className="md:hidden sticky top-0 z-30 bg-white/95 dark:bg-slate-900/95 backdrop-blur border-b border-slate-200 dark:border-slate-800 px-4 py-2.5 flex items-center justify-between gap-2">
          <div className="flex items-center gap-2 min-w-0">
            <div className="w-7 h-7 rounded-lg bg-slate-900 dark:bg-blue-600 flex items-center justify-center shrink-0">
              <Clock className="w-4 h-4 text-white" />
            </div>
            <h1 className="text-base font-bold truncate">{tabTitle}</h1>
            {activeSites.length > 0 && (
              <select
                value={resolvedSiteId || ''}
                onChange={(e) => handleSelectSite(e.target.value)}
                aria-label="Site đang làm việc"
                className="max-w-[125px] min-h-8 px-2 rounded-lg border border-blue-200 dark:border-blue-900 bg-blue-50 dark:bg-blue-950/50 text-xs font-semibold text-blue-700 dark:text-blue-300 truncate"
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
              className="min-h-10 min-w-10 rounded-xl inline-flex items-center justify-center text-slate-600 dark:text-slate-300 cursor-pointer"
            >
              <RefreshCw className={`w-4 h-4 ${syncing ? 'animate-spin text-blue-600' : ''}`} />
            </button>
            <button
              type="button"
              onClick={() => setDarkMode((v) => !v)}
              aria-label="Đổi giao diện sáng tối"
              className="min-h-10 min-w-10 rounded-xl inline-flex items-center justify-center text-slate-600 dark:text-slate-300 cursor-pointer"
            >
              {darkMode ? <Sun className="w-4 h-4" /> : <Moon className="w-4 h-4" />}
            </button>
            <button
              type="button"
              onClick={handleLogout}
              aria-label="Đăng xuất"
              className="min-h-10 min-w-10 rounded-xl inline-flex items-center justify-center text-red-600 dark:text-red-400 cursor-pointer"
            >
              <LogOut className="w-4 h-4" />
            </button>
          </div>
        </header>

        <main className="flex-1 w-full max-w-7xl mx-auto px-3 sm:px-5 py-4 space-y-3">
          {bannerError && (
            <div className="p-3 rounded-xl bg-red-50 dark:bg-red-950/40 border border-red-200 dark:border-red-900 text-xs text-red-700 dark:text-red-300 flex items-center justify-between gap-2">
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
            <div className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-8 text-center text-sm text-slate-500 animate-pulse">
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
                />
              )}
              {activeTab === 'workers' && (
                <WorkersView
                  key={`wrk-${resolvedSiteId || 'none'}`}
                  dataset={dataset}
                  selectedSiteId={resolvedSiteId}
                  onSelectSite={handleSelectSite}
                  onCommit={handleCommit}
                />
              )}
              {activeTab === 'payroll' && (
                <PayrollView
                  key={`pay-${resolvedSiteId || 'none'}`}
                  dataset={dataset}
                  selectedSiteId={resolvedSiteId}
                  onCommit={handleCommit}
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

      {/* Mobile Bottom Tab Bar */}
      <nav
        aria-label="Điều hướng chính"
        className="md:hidden fixed bottom-0 inset-x-0 z-30 bg-white/95 dark:bg-slate-900/95 backdrop-blur border-t border-slate-200 dark:border-slate-800 pb-safe"
      >
        <div className="grid grid-cols-4">
          {navItems.map((item) => {
            const Icon = item.icon;
            const active = activeTab === item.id;
            return (
              <button
                key={item.id}
                type="button"
                onClick={() => setActiveTab(item.id)}
                className={`min-h-14 flex flex-col items-center justify-center gap-0.5 text-[11px] font-semibold cursor-pointer ${
                  active ? 'text-blue-600 dark:text-blue-400' : 'text-slate-500 dark:text-slate-400'
                }`}
              >
                <Icon className="w-5 h-5" />
                <span>{item.label}</span>
              </button>
            );
          })}
        </div>
      </nav>

      {/* Toast */}
      {toast && (
        <div className="fixed top-4 right-4 z-50 px-4 py-2.5 rounded-xl bg-slate-900 dark:bg-blue-600 text-white text-xs font-semibold shadow-lg">
          {toast}
        </div>
      )}
    </div>
  );
};
