import React, { useMemo, useState } from 'react';
import { Download, FileSpreadsheet } from 'lucide-react';
import type { AppDataset } from '../core/types';
import { compareEquipmentCodes, compareSites, compareWorkers, workerDisplayName } from '../core/vietnamese';
import {
  addDaysISO,
  displayDDMM,
  formatDurationShortVietnamese,
  formatVND,
  todayVN,
  weekStartMondayISO
} from '../core/time';
import { allocateDailyWageBySite, dailyWageVND, ruleForDate, sessionCompletedMinutes } from '../core/payroll';
import { canonicalLegacyDefaultSiteId, sessionMatchesSite } from '../core/operations';

interface ReportsViewProps {
  dataset: AppDataset;
  selectedSiteId: string | null;
}

export const ReportsView: React.FC<ReportsViewProps> = ({ dataset, selectedSiteId }) => {
  const today = todayVN();
  const thisMonday = weekStartMondayISO(today);
  const [startDate, setStartDate] = useState(thisMonday);
  const [endDate, setEndDate] = useState(addDaysISO(thisMonday, 6) > today ? today : addDaysISO(thisMonday, 6));
  const [siteId, setSiteId] = useState<string>(selectedSiteId || '');
  const [workerId, setWorkerId] = useState('');
  const [includeFullCccd, setIncludeFullCccd] = useState(false);

  const sites = useMemo(() => dataset.sites.filter((s) => !s.deletedAt && s.isActive).sort(compareSites), [dataset.sites]);
  const workers = useMemo(() => dataset.workers.filter((w) => !w.deletedAt).sort(compareWorkers), [dataset.workers]);
  const eqById = useMemo(() => new Map(dataset.equipment.map((e) => [e.id, e.code])), [dataset.equipment]);
  const siteById = useMemo(() => new Map(dataset.sites.map((s) => [s.id, s.name])), [dataset.sites]);
  const legacyDefaultSiteId = useMemo(() => canonicalLegacyDefaultSiteId(dataset), [dataset]);

  const report = useMemo(() => {
    // Load ALL sessions in date range across ALL Sites first so the combined 8h threshold & 5,000 VND rounding apply once!
    const rangeSessions = dataset.sessions.filter((s) => {
      if (s.deletedAt) return false;
      if (s.workDate < startDate || s.workDate > endDate) return false;
      if (workerId && s.workerId !== workerId) return false;
      return true;
    });

    const matchingSessions = siteId
      ? rangeSessions.filter((s) => sessionMatchesSite(s, siteId, legacyDefaultSiteId))
      : rangeSessions;

    const matchingPayments = dataset.payments.filter((p) => {
      if (p.isVoided) return false;
      if (workerId && p.workerId !== workerId) return false;
      const wStart = weekStartMondayISO(p.weekStart);
      const wEnd = addDaysISO(wStart, 6);
      return wStart <= endDate && wEnd >= startDate;
    });

    const involvedIds = new Set(matchingSessions.map((s) => s.workerId));
    if (!siteId) {
      for (const p of matchingPayments) involvedIds.add(p.workerId);
    }
    const involvedWorkers = dataset.workers.filter((w) => involvedIds.has(w.id)).sort(compareWorkers);

    const dailyAgg = new Map<string, { workers: Set<string>; minutes: number; wage: number }>();

    const rows = involvedWorkers.map((w) => {
      const wAllRange = rangeSessions.filter((s) => s.workerId === w.id);
      const fullByDate = new Map<string, typeof wAllRange>();
      for (const s of wAllRange) {
        const list = fullByDate.get(s.workDate) || [];
        list.push(s);
        fullByDate.set(s.workDate, list);
      }

      let daysCount = 0;
      let totalMinutes = 0;
      let totalWage = 0;
      const eqSet = new Set<string>();
      const siteSet = new Set<string>();
      const scopedWageByWeek = new Map<string, number>();

      for (const [d, allDayList] of fullByDate.entries()) {
        const siteDayList = siteId
          ? allDayList.filter((s) => sessionMatchesSite(s, siteId, legacyDefaultSiteId))
          : allDayList;
        if (siteDayList.length === 0) continue;

        daysCount++;
        const fullDayMin = allDayList.reduce((a, s) => a + sessionCompletedMinutes(s), 0);
        const fullDayWage = dailyWageVND(fullDayMin, ruleForDate(d, dataset.payrollRules));
        const dayMin = siteDayList.reduce((a, s) => a + sessionCompletedMinutes(s), 0);
        const dayWage = siteId
          ? (allocateDailyWageBySite(allDayList, fullDayWage, legacyDefaultSiteId).get(siteId) || 0)
          : fullDayWage;

        totalMinutes += dayMin;
        totalWage += dayWage;
        const wk = weekStartMondayISO(d);
        scopedWageByWeek.set(wk, (scopedWageByWeek.get(wk) || 0) + dayWage);

        const bucket = dailyAgg.get(d) || { workers: new Set<string>(), minutes: 0, wage: 0 };
        bucket.workers.add(w.id);
        bucket.minutes += dayMin;
        bucket.wage += dayWage;
        dailyAgg.set(d, bucket);

        for (const s of siteDayList) {
          if (s.equipmentId && eqById.has(s.equipmentId)) eqSet.add(eqById.get(s.equipmentId)!);
          if (s.siteId && siteById.has(s.siteId)) siteSet.add(siteById.get(s.siteId)!);
        }
      }

      // Reconcile paid attribution across Sites without duplicating payments
      let paid = 0;
      const relevantWeeks = new Set([
        ...scopedWageByWeek.keys(),
        ...matchingPayments.filter((p) => p.workerId === w.id).map((p) => weekStartMondayISO(p.weekStart))
      ]);
      for (const wk of relevantWeeks) {
        const wkEnd = addDaysISO(wk, 6);
        const weekPaid = dataset.payments
          .filter((p) => !p.isVoided && p.workerId === w.id && weekStartMondayISO(p.weekStart) === wk)
          .reduce((a, p) => a + p.amountVND, 0);
        if (weekPaid <= 0) continue;
        if (!siteId && wk >= startDate && wkEnd <= endDate) {
          paid += weekPaid;
        } else {
          const weekAll = dataset.sessions.filter(
            (s) => !s.deletedAt && s.workerId === w.id && s.workDate >= wk && s.workDate <= wkEnd
          );
          const wkByDate = new Map<string, typeof weekAll>();
          for (const s of weekAll) {
            const list = wkByDate.get(s.workDate) || [];
            list.push(s);
            wkByDate.set(s.workDate, list);
          }
          let fullWeekWage = 0;
          for (const [d, list] of wkByDate.entries()) {
            const dm = list.reduce((a, s) => a + sessionCompletedMinutes(s), 0);
            fullWeekWage += dailyWageVND(dm, ruleForDate(d, dataset.payrollRules));
          }
          const scopeWage = scopedWageByWeek.get(wk) || 0;
          if (fullWeekWage > 0 && scopeWage > 0) {
            paid += Math.round((weekPaid * scopeWage) / fullWeekWage);
          }
        }
      }

      return {
        worker: w,
        days: daysCount,
        totalMinutes,
        totalWage,
        paid,
        outstanding: Math.max(0, totalWage - paid),
        equipmentCodes: [...eqSet].sort(compareEquipmentCodes),
        siteNames: [...siteSet]
      };
    });

    const totals = rows.reduce(
      (acc, r) => ({
        workers: acc.workers + 1,
        days: acc.days + r.days,
        minutes: acc.minutes + r.totalMinutes,
        wage: acc.wage + r.totalWage,
        paid: acc.paid + r.paid,
        outstanding: acc.outstanding + r.outstanding
      }),
      { workers: 0, days: 0, minutes: 0, wage: 0, paid: 0, outstanding: 0 }
    );

    const dailyRows = [...dailyAgg.entries()]
      .sort(([a], [b]) => b.localeCompare(a))
      .map(([date, info]) => ({ date, workerCount: info.workers.size, minutes: info.minutes, wage: info.wage }));

    return { rows, totals, dailyRows };
  }, [dataset, startDate, endDate, siteId, workerId, eqById, siteById, legacyDefaultSiteId]);

  const buildExportUrl = (format: 'csv' | 'xlsx') => {
    const params = new URLSearchParams({
      mode: 'period',
      startDate,
      endDate
    });
    if (siteId) params.set('siteId', siteId);
    if (workerId) params.set('workerId', workerId);
    if (includeFullCccd) params.set('includeFullCccd', '1');
    return `/api/web/export/${format}?${params.toString()}`;
  };

  return (
    <div className="space-y-4 pb-20 md:pb-6">
      {/* Filters & Export Controls */}
      <div className="bg-white dark:bg-slate-900 p-4 rounded-2xl border border-slate-200 dark:border-slate-800 space-y-3">
        <div className="flex flex-wrap items-center gap-1.5">
          <button
            type="button"
            onClick={() => {
              setStartDate(today);
              setEndDate(today);
            }}
            className="min-h-8 px-2.5 rounded-lg bg-slate-100 dark:bg-slate-800 text-xs font-semibold cursor-pointer"
          >
            Hôm nay
          </button>
          <button
            type="button"
            onClick={() => {
              setStartDate(thisMonday);
              setEndDate(addDaysISO(thisMonday, 6));
            }}
            className="min-h-8 px-2.5 rounded-lg bg-slate-100 dark:bg-slate-800 text-xs font-semibold cursor-pointer"
          >
            Tuần này
          </button>
          <button
            type="button"
            onClick={() => {
              const prevMon = addDaysISO(thisMonday, -7);
              setStartDate(prevMon);
              setEndDate(addDaysISO(prevMon, 6));
            }}
            className="min-h-8 px-2.5 rounded-lg bg-slate-100 dark:bg-slate-800 text-xs font-semibold cursor-pointer"
          >
            Tuần trước
          </button>
          <button
            type="button"
            onClick={() => {
              setStartDate(`${today.slice(0, 8)}01`);
              setEndDate(today);
            }}
            className="min-h-8 px-2.5 rounded-lg bg-slate-100 dark:bg-slate-800 text-xs font-semibold cursor-pointer"
          >
            Tháng này
          </button>
        </div>

        <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-4 gap-2.5">
          <div>
            <label className="text-[11px] font-semibold text-slate-500 block mb-1">Từ ngày</label>
            <input
              type="date"
              value={startDate}
              onChange={(e) => e.target.value && setStartDate(e.target.value)}
              className="w-full min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-700 bg-slate-50 dark:bg-slate-950 text-sm"
            />
          </div>
          <div>
            <label className="text-[11px] font-semibold text-slate-500 block mb-1">Đến ngày</label>
            <input
              type="date"
              value={endDate}
              onChange={(e) => e.target.value && setEndDate(e.target.value)}
              className="w-full min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-700 bg-slate-50 dark:bg-slate-950 text-sm"
            />
          </div>
          <div>
            <label className="text-[11px] font-semibold text-slate-500 block mb-1">Site</label>
            <select
              value={siteId}
              onChange={(e) => setSiteId(e.target.value)}
              className="w-full min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-700 bg-slate-50 dark:bg-slate-950 text-sm"
            >
              <option value="">Tất cả Site</option>
              {sites.map((s) => (
                <option key={s.id} value={s.id}>
                  {s.name}
                </option>
              ))}
            </select>
          </div>
          <div>
            <label className="text-[11px] font-semibold text-slate-500 block mb-1">Nhân công</label>
            <select
              value={workerId}
              onChange={(e) => setWorkerId(e.target.value)}
              className="w-full min-h-10 px-3 rounded-xl border border-slate-200 dark:border-slate-700 bg-slate-50 dark:bg-slate-950 text-sm"
            >
              <option value="">Tất cả nhân công</option>
              {workers.map((w) => (
                <option key={w.id} value={w.id}>
                  {workerDisplayName(w)}
                </option>
              ))}
            </select>
          </div>
        </div>

        <div className="pt-2 border-t border-slate-100 dark:border-slate-800 flex flex-col sm:flex-row sm:items-center justify-between gap-2.5">
          <label className="inline-flex items-center gap-2 text-xs text-slate-600 dark:text-slate-400 cursor-pointer">
            <input
              type="checkbox"
              checked={includeFullCccd}
              onChange={(e) => setIncludeFullCccd(e.target.checked)}
              className="w-4 h-4 accent-blue-600"
            />
            <span>Kèm số CCCD đầy đủ khi xuất tệp (mặc định che 8 số đầu)</span>
          </label>
          <div className="flex items-center gap-2">
            <a
              href={buildExportUrl('xlsx')}
              download
              className="min-h-10 px-3.5 rounded-xl bg-emerald-600 hover:bg-emerald-700 text-white text-xs font-semibold inline-flex items-center gap-1.5"
            >
              <FileSpreadsheet className="w-4 h-4" />
              Tải Excel (.xlsx)
            </a>
            <a
              href={buildExportUrl('csv')}
              download
              className="min-h-10 px-3.5 rounded-xl border border-slate-300 dark:border-slate-700 hover:bg-slate-50 dark:hover:bg-slate-800 text-xs font-semibold inline-flex items-center gap-1.5"
            >
              <Download className="w-4 h-4" />
              Tải CSV
            </a>
          </div>
        </div>
      </div>

      {/* KPI Strip */}
      <div className="grid grid-cols-2 lg:grid-cols-4 gap-2.5">
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] text-slate-500">Nhân công / Ngày công</p>
          <p className="text-lg font-bold tabular-nums">
            {report.totals.workers} <span className="text-slate-400 font-normal">/</span> {report.totals.days}
          </p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] text-slate-500">Tổng giờ hoàn tất</p>
          <p className="text-lg font-bold tabular-nums">{formatDurationShortVietnamese(report.totals.minutes)}</p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] text-slate-500">Tổng chi phí lương</p>
          <p className="text-lg font-bold tabular-nums text-blue-600 dark:text-blue-400">{formatVND(report.totals.wage)}</p>
        </div>
        <div className="bg-white dark:bg-slate-900 p-3 rounded-xl border border-slate-200 dark:border-slate-800">
          <p className="text-[11px] text-slate-500">Đã trả / Còn lại</p>
          <p className="text-sm font-bold tabular-nums mt-1">
            <span className="text-emerald-600">{formatVND(report.totals.paid)}</span>
            <span className="text-slate-400 mx-1">/</span>
            <span className="text-amber-600">{formatVND(report.totals.outstanding)}</span>
          </p>
        </div>
      </div>

      {/* Daily Summary */}
      {report.dailyRows.length > 0 && (
        <div className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-3.5 space-y-2">
          <h3 className="text-xs font-semibold uppercase tracking-wider text-slate-500">Tổng hợp theo ngày</h3>
          <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-2">
            {report.dailyRows.map((d) => (
              <div key={d.date} className="p-2.5 rounded-xl bg-slate-50 dark:bg-slate-950 border border-slate-200 dark:border-slate-800 flex items-center justify-between text-xs tabular-nums">
                <div>
                  <p className="font-bold text-slate-900 dark:text-slate-100">{displayDDMM(d.date)}</p>
                  <p className="text-slate-500">{d.workerCount} người</p>
                </div>
                <div className="text-right">
                  <p className="font-semibold">{formatDurationShortVietnamese(d.minutes)}</p>
                  <p className="font-bold text-blue-600 dark:text-blue-400">{formatVND(d.wage)}</p>
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {/* Worker Breakdown Table (Desktop) / Cards (Mobile) */}
      <div className="hidden md:block bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 overflow-hidden">
        <div className="overflow-x-auto">
          <table className="w-full text-left border-collapse">
            <thead>
              <tr className="border-b border-slate-200 dark:border-slate-800 bg-slate-50/80 dark:bg-slate-950/60 text-[11px] font-semibold uppercase tracking-wider text-slate-500">
                <th className="py-2.5 px-4">Nhân công</th>
                <th className="py-2.5 px-3">Mã máy</th>
                <th className="py-2.5 px-3">Site</th>
                <th className="py-2.5 px-2 text-center">Ngày</th>
                <th className="py-2.5 px-3 text-right">Tổng giờ</th>
                <th className="py-2.5 px-3 text-right">Tổng lương</th>
                <th className="py-2.5 px-3 text-right">Đã trả</th>
                <th className="py-2.5 px-4 text-right">Còn lại</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-slate-100 dark:divide-slate-800 text-sm">
              {report.rows.map((r) => (
                <tr key={r.worker.id}>
                  <td className="py-2.5 px-4 font-semibold">{workerDisplayName(r.worker)}</td>
                  <td className="py-2.5 px-3 text-xs text-slate-600 dark:text-slate-400">{r.equipmentCodes.join(', ') || '—'}</td>
                  <td className="py-2.5 px-3 text-xs text-slate-600 dark:text-slate-400">{r.siteNames.join(', ') || '—'}</td>
                  <td className="py-2.5 px-2 text-center text-xs tabular-nums">{r.days}</td>
                  <td className="py-2.5 px-3 text-right text-xs font-semibold tabular-nums">
                    {formatDurationShortVietnamese(r.totalMinutes)}
                  </td>
                  <td className="py-2.5 px-3 text-right text-xs font-bold tabular-nums text-blue-600 dark:text-blue-400">
                    {formatVND(r.totalWage)}
                  </td>
                  <td className="py-2.5 px-3 text-right text-xs tabular-nums text-emerald-600">{formatVND(r.paid)}</td>
                  <td className="py-2.5 px-4 text-right text-xs font-bold tabular-nums text-amber-600">{formatVND(r.outstanding)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>

      <div className="md:hidden space-y-2">
        {report.rows.map((r) => (
          <div key={r.worker.id} className="bg-white dark:bg-slate-900 rounded-2xl border border-slate-200 dark:border-slate-800 p-3.5 space-y-1.5">
            <p className="text-sm font-bold break-words">{workerDisplayName(r.worker)}</p>
            <p className="text-xs text-slate-500">
              {r.days} ngày · {formatDurationShortVietnamese(r.totalMinutes)}
              {r.equipmentCodes.length > 0 ? ` · ${r.equipmentCodes.join(', ')}` : ''}
            </p>
            <div className="flex items-center justify-between text-xs tabular-nums pt-1 border-t border-slate-100 dark:border-slate-800">
              <span className="font-bold text-blue-600">{formatVND(r.totalWage)}</span>
              <span className="text-emerald-600">Trả: {formatVND(r.paid)}</span>
              <span className="font-bold text-amber-600">Còn: {formatVND(r.outstanding)}</span>
            </div>
          </div>
        ))}
      </div>
    </div>
  );
};
