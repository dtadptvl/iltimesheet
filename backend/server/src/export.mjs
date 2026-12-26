import zlib from 'node:zlib';
import { dailyWageVND } from './payroll.mjs';

function maskCCCD(cccd) {
  if (!cccd || typeof cccd !== 'string') return '';
  const t = cccd.trim();
  if (t.length < 4) return '••••';
  return `••••••••${t.slice(-4)}`;
}

function workerExportIdentifier(worker, { includeFullCccd = false } = {}) {
  const year = worker.birthYear != null ? String(worker.birthYear) : '';
  const cccd = worker.cccd ? (includeFullCccd ? String(worker.cccd) : `CCCD ${maskCCCD(worker.cccd)}`) : '';
  if (year && cccd) return `${year} · ${cccd}`;
  return year || cccd || '';
}

function vietnameseNameParts(fullName) {
  const words = String(fullName || '').trim().split(/\s+/).filter(Boolean);
  if (words.length === 0) return { given: '', middle: '', family: '' };
  if (words.length === 1) return { given: words[0], middle: '', family: '' };
  return {
    given: words[words.length - 1],
    middle: words.length > 2 ? words.slice(1, -1).join(' ') : '',
    family: words[0]
  };
}

const viCollator = new Intl.Collator('vi-VN', { sensitivity: 'variant', numeric: true });

function compareWorkers(a, b) {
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
  return String(a.id).localeCompare(String(b.id));
}

function compareEquipmentCodes(a, b) {
  return viCollator.compare(String(a || ''), String(b || ''));
}

function formatDurationShortVietnamese(minutes) {
  const mins = Math.max(0, Math.round(Number(minutes) || 0));
  const h = Math.floor(mins / 60);
  const m = mins % 60;
  if (mins === 0) return '0p';
  if (m === 0) return `${h}h`;
  if (m === 30) return `${h}.5h`;
  if (h === 0) return `${m}p`;
  return `${h}h${m}p`;
}

function formatClockVietnamese(minuteOfDay) {
  if (minuteOfDay == null) return '?';
  const clamped = Math.max(0, Math.min(1440, Math.round(minuteOfDay)));
  const h = Math.floor(clamped / 60);
  const m = clamped % 60;
  return m === 0 ? `${h}h` : `${h}h${String(m).padStart(2, '0')}`;
}

function formatSessionRange(session) {
  const s = formatClockVietnamese(session.startMinute);
  if (session.state === 'active') return `${s}–Đang làm`;
  if (session.endMinute == null) return `${s}–?`;
  return `${s}–${formatClockVietnamese(session.endMinute)}`;
}

function parseISODate(iso) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || ''));
  if (!m) return null;
  return { y: Number(m[1]), mo: Number(m[2]), d: Number(m[3]) };
}

function addDaysISO(iso, delta) {
  const p = parseISODate(iso);
  if (!p) return iso;
  const dt = new Date(Date.UTC(p.y, p.mo - 1, p.d + delta));
  return `${dt.getUTCFullYear()}-${String(dt.getUTCMonth() + 1).padStart(2, '0')}-${String(dt.getUTCDate()).padStart(2, '0')}`;
}

function weekStartMondayISO(iso) {
  const p = parseISODate(iso);
  if (!p) return iso;
  const dt = new Date(Date.UTC(p.y, p.mo - 1, p.d));
  const dow = dt.getUTCDay(); // 0=Sun..6=Sat
  const offset = dow === 0 ? -6 : 1 - dow;
  return addDaysISO(iso, offset);
}

function displayDDMM(iso) {
  const p = parseISODate(iso);
  return p ? `${String(p.d).padStart(2, '0')}/${String(p.mo).padStart(2, '0')}` : iso;
}

function displayDDMMYYYY(iso) {
  const p = parseISODate(iso);
  return p ? `${String(p.d).padStart(2, '0')}/${String(p.mo).padStart(2, '0')}/${p.y}` : iso;
}

const SHORT_WEEKDAYS = ['CN', 'T2', 'T3', 'T4', 'T5', 'T6', 'T7'];
function shortWeekdayVN(iso) {
  const p = parseISODate(iso);
  if (!p) return '';
  const dt = new Date(Date.UTC(p.y, p.mo - 1, p.d));
  return SHORT_WEEKDAYS[dt.getUTCDay()];
}

function sessionDurationMinutes(s) {
  if (s.state !== 'completed' || s.startMinute == null || s.endMinute == null) return 0;
  return Math.max(0, Number(s.endMinute) - Number(s.startMinute));
}

function ruleForDate(isoDate, rules) {
  const sorted = [...rules].sort((a, b) => String(a.effectiveFrom).localeCompare(String(b.effectiveFrom)));
  let picked = {
    thresholdMinutes: 480,
    rateBelowThresholdVND: 25000,
    rateAtOrAboveThresholdVND: 30000,
    roundingStepVND: 5000
  };
  for (const r of sorted) {
    if (String(r.effectiveFrom) <= isoDate) {
      picked = {
        ...picked,
        ...r,
        roundingStepVND: Number(r.roundingStepVND ?? r.roundingIncrementVND ?? 5000)
      };
    }
  }
  return picked;
}

function csvSafeCell(value) {
  let str = String(value ?? '');
  if (/^[=+\-@\t\r]/.test(str) && !/^-\d/.test(str)) {
    str = `'${str}`;
  }
  if (str.includes(',') || str.includes('"') || str.includes('\n') || str.includes('\r')) {
    return `"${str.replace(/"/g, '""')}"`;
  }
  return str;
}

function loadDataset(db) {
  const read = (table) => db.prepare(`SELECT payload_json FROM ${table}`).all().map((r) => JSON.parse(r.payload_json));
  return {
    workers: read('workers'),
    equipment: read('equipment'),
    sites: read('work_sites'),
    sessions: read('attendance_sessions'),
    payments: read('payments'),
    payrollRules: read('payroll_rules')
  };
}

function foldVietnamese(input) {
  return String(input || '')
    .replace(/đ/g, 'd')
    .replace(/Đ/g, 'd')
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .trim()
    .replace(/\s+/g, ' ');
}

function canonicalLegacyDefaultSiteId(sites) {
  const target = foldVietnamese('Trịnh Xá');
  const match = sites.find((s) => !s.deletedAt && foldVietnamese(s.name || s.normalizedName) === target);
  return match ? match.id : null;
}

function sessionMatchesSite(session, siteId, legacyDefaultSiteId) {
  if (!siteId) return true;
  if (session.siteId) return session.siteId === siteId;
  return Boolean(legacyDefaultSiteId) && siteId === legacyDefaultSiteId;
}

/**
 * Largest-remainder integer allocation of full-day rounded wage across Sites worked that day.
 * Guarantees 8h threshold & 5,000 VND rounding are applied ONCE on combined daily minutes and
 * summing Site shares ALWAYS equals `fullDayWageVND`.
 */
function allocateDailyWageBySite(daySessions, fullDayWageVND, legacyDefaultSiteId = null) {
  const minsBySite = new Map();
  let totalMinutes = 0;
  for (const s of daySessions) {
    const dur = sessionDurationMinutes(s);
    if (dur <= 0) continue;
    const key = s.siteId || legacyDefaultSiteId || '__none__';
    minsBySite.set(key, (minsBySite.get(key) || 0) + dur);
    totalMinutes += dur;
  }
  const result = new Map();
  if (totalMinutes <= 0 || fullDayWageVND <= 0) return result;

  const keys = [...minsBySite.keys()].sort();
  const remainders = [];
  let allocated = 0;
  for (const k of keys) {
    const numer = BigInt(fullDayWageVND) * BigInt(minsBySite.get(k));
    const denom = BigInt(totalMinutes);
    const share = Number(numer / denom);
    const rem = numer % denom;
    result.set(k, share);
    allocated += share;
    remainders.push({ k, rem });
  }
  let leftover = fullDayWageVND - allocated;
  remainders.sort((a, b) => (a.rem !== b.rem ? (b.rem > a.rem ? 1 : -1) : a.k.localeCompare(b.k)));
  for (let i = 0; i < remainders.length && leftover > 0; i++, leftover--) {
    result.set(remainders[i].k, (result.get(remainders[i].k) || 0) + 1);
  }
  return result;
}

export function buildPeriodReportData(db, { startDate, endDate, siteId = null, workerId = null, includeFullCccd = false }) {
  const data = loadDataset(db);
  const eqById = new Map(data.equipment.map((e) => [e.id, e]));
  const siteById = new Map(data.sites.map((s) => [s.id, s]));
  const legacyDefaultSiteId = canonicalLegacyDefaultSiteId(data.sites);

  // IMPORTANT: Load ALL sessions in date range across all Sites first so combined daily 8h threshold applies!
  const rangeSessions = data.sessions.filter((s) => {
    if (s.deletedAt) return false;
    if (s.workDate < startDate || s.workDate > endDate) return false;
    if (workerId && s.workerId !== workerId) return false;
    return true;
  });

  const matchingSessions = siteId
    ? rangeSessions.filter((s) => sessionMatchesSite(s, siteId, legacyDefaultSiteId))
    : rangeSessions;

  const matchingPayments = data.payments.filter((p) => {
    if (p.isVoided) return false;
    if (workerId && p.workerId !== workerId) return false;
    const wStart = weekStartMondayISO(p.weekStart);
    const wEnd = addDaysISO(wStart, 6);
    return wStart <= endDate && wEnd >= startDate;
  });

  const involvedWorkerIds = new Set(matchingSessions.map((s) => s.workerId));
  if (!siteId) {
    for (const p of matchingPayments) involvedWorkerIds.add(p.workerId);
  }

  const workers = data.workers
    .filter((w) => involvedWorkerIds.has(w.id))
    .sort(compareWorkers);

  const workerRows = workers.map((w) => {
    const wAllRangeSessions = rangeSessions.filter((s) => s.workerId === w.id);
    const fullByDate = new Map();
    for (const s of wAllRangeSessions) {
      if (!fullByDate.has(s.workDate)) fullByDate.set(s.workDate, []);
      fullByDate.get(s.workDate).push(s);
    }

    const byDate = new Map();
    let totalMinutes = 0;
    let totalWageVND = 0;
    let hasIncomplete = false;
    const eqSet = new Set();
    const siteSet = new Set();
    const scopedWageByWeek = new Map();

    for (const [date, allDayList] of fullByDate.entries()) {
      const siteDayList = siteId
        ? allDayList.filter((s) => sessionMatchesSite(s, siteId, legacyDefaultSiteId))
        : allDayList;
      if (siteDayList.length === 0) continue;

      byDate.set(date, siteDayList);
      const fullDayMin = allDayList.reduce((acc, s) => acc + sessionDurationMinutes(s), 0);
      const fullDayWage = dailyWageVND(fullDayMin, ruleForDate(date, data.payrollRules));

      let dayMin = 0;
      for (const s of siteDayList) {
        if (s.state === 'completed') dayMin += sessionDurationMinutes(s);
        if (s.state === 'incomplete' || s.state === 'active') hasIncomplete = true;
        if (s.equipmentId && eqById.has(s.equipmentId)) eqSet.add(eqById.get(s.equipmentId).code);
        if (s.siteId && siteById.has(s.siteId)) siteSet.add(siteById.get(s.siteId).name);
      }

      const dayWage = siteId
        ? (allocateDailyWageBySite(allDayList, fullDayWage, legacyDefaultSiteId).get(siteId) || 0)
        : fullDayWage;

      totalMinutes += dayMin;
      totalWageVND += dayWage;
      const wk = weekStartMondayISO(date);
      scopedWageByWeek.set(wk, (scopedWageByWeek.get(wk) || 0) + dayWage);
    }

    // Reconcile weekly paid attribution without duplicating payments across Sites
    let totalPaidVND = 0;
    const relevantWeeks = new Set([
      ...scopedWageByWeek.keys(),
      ...matchingPayments.filter((p) => p.workerId === w.id).map((p) => weekStartMondayISO(p.weekStart))
    ]);
    for (const wk of relevantWeeks) {
      const wkEnd = addDaysISO(wk, 6);
      const weekPaid = data.payments
        .filter((p) => !p.isVoided && p.workerId === w.id && weekStartMondayISO(p.weekStart) === wk)
        .reduce((acc, p) => acc + Number(p.amountVND || 0), 0);
      if (weekPaid <= 0) continue;
      if (!siteId && wk >= startDate && wkEnd <= endDate) {
        totalPaidVND += weekPaid;
      } else {
        const weekSessions = data.sessions.filter(
          (s) => !s.deletedAt && s.workerId === w.id && s.workDate >= wk && s.workDate <= wkEnd
        );
        const wkByDate = new Map();
        for (const s of weekSessions) {
          if (!wkByDate.has(s.workDate)) wkByDate.set(s.workDate, []);
          wkByDate.get(s.workDate).push(s);
        }
        let fullWeekWage = 0;
        for (const [d, list] of wkByDate.entries()) {
          const dm = list.reduce((a, s) => a + sessionDurationMinutes(s), 0);
          fullWeekWage += dailyWageVND(dm, ruleForDate(d, data.payrollRules));
        }
        const scopeWage = scopedWageByWeek.get(wk) || 0;
        if (fullWeekWage > 0 && scopeWage > 0) {
          totalPaidVND += Math.round((weekPaid * scopeWage) / fullWeekWage);
        }
      }
    }

    return {
      worker: w,
      identifier: workerExportIdentifier(w, { includeFullCccd }),
      equipmentCodes: [...eqSet].sort(compareEquipmentCodes),
      siteNames: [...siteSet].sort((a, b) => viCollator.compare(a, b)),
      attendanceDays: byDate.size,
      totalMinutes,
      totalWageVND,
      totalPaidVND,
      outstandingVND: Math.max(0, totalWageVND - totalPaidVND),
      hasIncomplete,
      sessionsByDate: byDate
    };
  });

  const totals = workerRows.reduce(
    (acc, r) => ({
      workers: acc.workers + 1,
      days: acc.days + r.attendanceDays,
      minutes: acc.minutes + r.totalMinutes,
      wage: acc.wage + r.totalWageVND,
      paid: acc.paid + r.totalPaidVND,
      outstanding: acc.outstanding + r.outstandingVND
    }),
    { workers: 0, days: 0, minutes: 0, wage: 0, paid: 0, outstanding: 0 }
  );

  return { startDate, endDate, workerRows, totals, data, eqById, siteById };
}

export function buildWeeklyReportData(db, { weekStart, siteId = null, includeFullCccd = false }) {
  const monday = weekStartMondayISO(weekStart);
  const days = Array.from({ length: 7 }, (_, i) => addDaysISO(monday, i));
  const sunday = days[6];
  const base = buildPeriodReportData(db, {
    startDate: monday,
    endDate: sunday,
    siteId,
    includeFullCccd
  });
  return { monday, sunday, days, ...base };
}

export function generateCSV(db, params) {
  const lines = [];
  if (params.mode === 'weekly') {
    const rep = buildWeeklyReportData(db, params);
    const header = [
      'Họ và tên',
      params.includeFullCccd ? 'Năm sinh / CCCD (đầy đủ)' : 'Năm sinh / CCCD',
      'Mã máy',
      'Site',
      ...rep.days.map((d) => `${shortWeekdayVN(d)} (${displayDDMM(d)})`),
      'Tổng giờ tuần',
      'Tổng lương tuần (đ)',
      'Đã trả (đ)',
      'Còn lại (đ)',
      'Trạng thái'
    ];
    lines.push(header.map(csvSafeCell).join(','));

    for (const r of rep.workerRows) {
      const dayCells = rep.days.map((d) => {
        const list = (r.sessionsByDate.get(d) || []).sort((a, b) => (a.startMinute ?? 9999) - (b.startMinute ?? 9999));
        return list.map(formatSessionRange).join('; ');
      });
      const status =
        r.totalWageVND === 0
          ? 'Chưa có công'
          : r.totalPaidVND >= r.totalWageVND
            ? 'Đã thanh toán'
            : r.totalPaidVND > 0
              ? 'Trả một phần'
              : 'Chưa trả';
      lines.push(
        [
          r.worker.fullName,
          r.identifier,
          r.equipmentCodes.join(', '),
          r.siteNames.join(', '),
          ...dayCells,
          formatDurationShortVietnamese(r.totalMinutes),
          r.totalWageVND,
          r.totalPaidVND,
          r.outstandingVND,
          status
        ]
          .map(csvSafeCell)
          .join(',')
      );
    }
  } else {
    const rep = buildPeriodReportData(db, params);
    lines.push(['Báo cáo IL Timesheet', `${displayDDMMYYYY(rep.startDate)} - ${displayDDMMYYYY(rep.endDate)}`].map(csvSafeCell).join(','));
    lines.push(['Số nhân công', rep.totals.workers, 'Tổng ngày công', rep.totals.days, 'Tổng giờ', formatDurationShortVietnamese(rep.totals.minutes)].map(csvSafeCell).join(','));
    lines.push(['Tổng lương (đ)', rep.totals.wage, 'Đã trả (đ)', rep.totals.paid, 'Còn lại (đ)', rep.totals.outstanding].map(csvSafeCell).join(','));
    lines.push('');
    lines.push(
      [
        'Họ và tên',
        params.includeFullCccd ? 'Năm sinh / CCCD (đầy đủ)' : 'Năm sinh / CCCD',
        'Mã máy',
        'Site',
        'Số ngày công',
        'Tổng giờ',
        'Tổng lương (đ)',
        'Đã trả (đ)',
        'Còn lại (đ)',
        'Kiểm tra'
      ]
        .map(csvSafeCell)
        .join(',')
    );

    for (const r of rep.workerRows) {
      lines.push(
        [
          r.worker.fullName,
          r.identifier,
          r.equipmentCodes.join(', '),
          r.siteNames.join(', '),
          r.attendanceDays,
          formatDurationShortVietnamese(r.totalMinutes),
          r.totalWageVND,
          r.totalPaidVND,
          r.outstandingVND,
          r.hasIncomplete ? 'Cần kiểm tra' : 'OK'
        ]
          .map(csvSafeCell)
          .join(',')
      );
    }
  }

  return Buffer.from('\uFEFF' + lines.join('\r\n'), 'utf8');
}

// --- Minimal zero-dependency OOXML XLSX Writer (valid ZIP + XML) ---

function escapeXml(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function colRef(index) {
  let n = index + 1;
  let s = '';
  while (n > 0) {
    const rem = (n - 1) % 26;
    s = String.fromCharCode(65 + rem) + s;
    n = Math.floor((n - 1) / 26);
  }
  return s;
}

function buildWorksheetXml(rows) {
  const rowXml = rows
    .map((cells, rIdx) => {
      const rNum = rIdx + 1;
      const cellXml = cells
        .map((val, cIdx) => {
          if (val === null || val === undefined || val === '') return '';
          const ref = `${colRef(cIdx)}${rNum}`;
          if (typeof val === 'number' && Number.isFinite(val)) {
            return `<c r="${ref}"><v>${val}</v></c>`;
          }
          return `<c r="${ref}" t="inlineStr"><is><t>${escapeXml(val)}</t></is></c>`;
        })
        .filter(Boolean)
        .join('');
      return `<row r="${rNum}">${cellXml}</row>`;
    })
    .join('');

  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>${rowXml}</sheetData></worksheet>`;
}

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let k = 0; k < 8; k++) {
      c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c >>> 0;
  }
  return table;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function buildZip(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const { name, data } of entries) {
    const nameBuf = Buffer.from(name, 'utf8');
    const rawBuf = Buffer.isBuffer(data) ? data : Buffer.from(data, 'utf8');
    const compressed = zlib.deflateRawSync(rawBuf);
    const crc = crc32(rawBuf);

    const localHeader = Buffer.alloc(30);
    localHeader.writeUInt32LE(0x04034b50, 0);
    localHeader.writeUInt16LE(20, 4);
    localHeader.writeUInt16LE(0, 6);
    localHeader.writeUInt16LE(8, 8);
    localHeader.writeUInt16LE(0, 10);
    localHeader.writeUInt16LE(0, 12);
    localHeader.writeUInt32LE(crc, 14);
    localHeader.writeUInt32LE(compressed.length, 18);
    localHeader.writeUInt32LE(rawBuf.length, 22);
    localHeader.writeUInt16LE(nameBuf.length, 26);
    localHeader.writeUInt16LE(0, 28);

    localParts.push(localHeader, nameBuf, compressed);

    const centralHeader = Buffer.alloc(46);
    centralHeader.writeUInt32LE(0x02014b50, 0);
    centralHeader.writeUInt16LE(20, 4);
    centralHeader.writeUInt16LE(20, 6);
    centralHeader.writeUInt16LE(0, 8);
    centralHeader.writeUInt16LE(8, 10);
    centralHeader.writeUInt16LE(0, 12);
    centralHeader.writeUInt16LE(0, 14);
    centralHeader.writeUInt32LE(crc, 16);
    centralHeader.writeUInt32LE(compressed.length, 20);
    centralHeader.writeUInt32LE(rawBuf.length, 24);
    centralHeader.writeUInt16LE(nameBuf.length, 28);
    centralHeader.writeUInt16LE(0, 30);
    centralHeader.writeUInt16LE(0, 32);
    centralHeader.writeUInt16LE(0, 34);
    centralHeader.writeUInt16LE(0, 36);
    centralHeader.writeUInt32LE(0, 38);
    centralHeader.writeUInt32LE(offset, 42);

    centralParts.push(centralHeader, nameBuf);
    offset += localHeader.length + nameBuf.length + compressed.length;
  }

  const centralDir = Buffer.concat(centralParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(0, 4);
  eocd.writeUInt16LE(0, 6);
  eocd.writeUInt16LE(entries.length, 8);
  eocd.writeUInt16LE(entries.length, 10);
  eocd.writeUInt32LE(centralDir.length, 12);
  eocd.writeUInt32LE(offset, 16);
  eocd.writeUInt16LE(0, 20);

  return Buffer.concat([...localParts, centralDir, eocd]);
}

function buildXLSXWorkbook(sheets) {
  const entries = [
    {
      name: '[Content_Types].xml',
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  ${sheets.map((_, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>`).join('')}
</Types>`
    },
    {
      name: '_rels/.rels',
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
</Relationships>`
    },
    {
      name: 'xl/workbook.xml',
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    ${sheets.map((s, i) => `<sheet name="${escapeXml(s.name)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('')}
  </sheets>
</workbook>`
    },
    {
      name: 'xl/_rels/workbook.xml.rels',
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  ${sheets.map((_, i) => `<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join('')}
</Relationships>`
    }
  ];

  sheets.forEach((s, i) => {
    entries.push({
      name: `xl/worksheets/sheet${i + 1}.xml`,
      data: buildWorksheetXml(s.rows)
    });
  });

  return buildZip(entries);
}

export function generateXLSX(db, params) {
  if (params.mode === 'weekly') {
    const rep = buildWeeklyReportData(db, params);
    const rows = [
      [`BÁO CÁO CHẤM CÔNG & LƯƠNG TUẦN (${displayDDMMYYYY(rep.monday)} – ${displayDDMMYYYY(rep.sunday)})`],
      ['Tổng nhân công', rep.totals.workers, 'Tổng giờ', formatDurationShortVietnamese(rep.totals.minutes), 'Tổng lương', rep.totals.wage, 'Đã trả', rep.totals.paid, 'Còn lại', rep.totals.outstanding],
      [],
      [
        'Họ và tên',
        params.includeFullCccd ? 'Năm sinh / CCCD (đầy đủ)' : 'Năm sinh / CCCD',
        'Mã máy',
        'Site',
        ...rep.days.map((d) => `${shortWeekdayVN(d)} ${displayDDMM(d)}`),
        'Tổng giờ',
        'Lương tuần (đ)',
        'Đã trả (đ)',
        'Còn lại (đ)',
        'Trạng thái'
      ]
    ];

    for (const r of rep.workerRows) {
      const dayCells = rep.days.map((d) => {
        const list = (r.sessionsByDate.get(d) || []).sort((a, b) => (a.startMinute ?? 9999) - (b.startMinute ?? 9999));
        return list.map(formatSessionRange).join('; ');
      });
      const status =
        r.totalWageVND === 0
          ? 'Chưa có công'
          : r.totalPaidVND >= r.totalWageVND
            ? 'Đã thanh toán'
            : r.totalPaidVND > 0
              ? 'Trả một phần'
              : 'Chưa trả';
      rows.push([
        r.worker.fullName,
        r.identifier,
        r.equipmentCodes.join(', '),
        r.siteNames.join(', '),
        ...dayCells,
        formatDurationShortVietnamese(r.totalMinutes),
        r.totalWageVND,
        r.totalPaidVND,
        r.outstandingVND,
        status
      ]);
    }
    return buildXLSXWorkbook([{ name: 'LuongTuan', rows }]);
  }

  const rep = buildPeriodReportData(db, params);
  const summaryRows = [
    ['BÁO CÁO CHẤM CÔNG & CHI PHÍ LƯƠNG'],
    ['Kỳ báo cáo', `${displayDDMMYYYY(rep.startDate)} – ${displayDDMMYYYY(rep.endDate)}`],
    ['Số nhân công', rep.totals.workers, 'Số ngày công', rep.totals.days],
    ['Tổng giờ làm', formatDurationShortVietnamese(rep.totals.minutes), 'Tổng chi phí lương (đ)', rep.totals.wage],
    ['Đã thanh toán (đ)', rep.totals.paid, 'Còn phải trả (đ)', rep.totals.outstanding],
    [],
    [
      'Họ và tên',
      params.includeFullCccd ? 'Năm sinh / CCCD (đầy đủ)' : 'Năm sinh / CCCD',
      'Mã máy',
      'Site',
      'Ngày công',
      'Tổng giờ',
      'Tổng lương (đ)',
      'Đã trả (đ)',
      'Còn lại (đ)',
      'Kiểm tra'
    ]
  ];

  for (const r of rep.workerRows) {
    summaryRows.push([
      r.worker.fullName,
      r.identifier,
      r.equipmentCodes.join(', '),
      r.siteNames.join(', '),
      r.attendanceDays,
      formatDurationShortVietnamese(r.totalMinutes),
      r.totalWageVND,
      r.totalPaidVND,
      r.outstandingVND,
      r.hasIncomplete ? 'Cần kiểm tra' : 'OK'
    ]);
  }

  return buildXLSXWorkbook([{ name: 'BaoCao', rows: summaryRows }]);
}
