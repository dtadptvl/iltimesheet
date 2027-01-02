import fs from 'node:fs';
import PDFDocument from 'pdfkit';
import { cycleDaysISO, suggestedPaydayISO } from './payroll.mjs';
import { buildPeriodReportData, buildZip } from './export.mjs';

const CONFIRMATION_SENTENCE = 'Người ký nhận xác nhận đã nhận đủ số tiền tại cột Thực nhận.';
const SHORT_WEEKDAYS = ['CN', 'T2', 'T3', 'T4', 'T5', 'T6', 'T7'];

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

function formatOfficialPaymentSheetCCCD(worker) {
  const raw = typeof worker?.cccd === 'string' ? worker.cccd.trim() : '';
  return /^\d{12}$/.test(raw) ? raw : '';
}

function parseISO(iso) {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || ''));
  return m ? { y: Number(m[1]), mo: Number(m[2]), d: Number(m[3]) } : null;
}

function displayDDMM(iso) {
  const p = parseISO(iso);
  return p ? `${String(p.d).padStart(2, '0')}/${String(p.mo).padStart(2, '0')}` : iso;
}

function displayDDMMYYYY(iso) {
  const p = parseISO(iso);
  return p ? `${String(p.d).padStart(2, '0')}/${String(p.mo).padStart(2, '0')}/${p.y}` : iso;
}

function shortWeekdayVN(iso) {
  const p = parseISO(iso);
  if (!p) return '';
  const dt = new Date(Date.UTC(p.y, p.mo - 1, p.d));
  return SHORT_WEEKDAYS[dt.getUTCDay()];
}

export function formatCompactDuration(minutes) {
  const safe = Math.max(0, Math.floor(Number(minutes) || 0));
  if (safe === 0) return '—';
  const h = Math.floor(safe / 60);
  const m = safe % 60;
  if (h === 0) return `${m}p`;
  if (m === 0) return `${h}h`;
  return `${h}h${String(m).padStart(2, '0')}p`;
}

function formatVNDPlain(amount) {
  const n = Math.round(Number(amount) || 0);
  return n.toString().replace(/\B(?=(\d{3})+(?!\d))/g, '.');
}

function sessionCompletedMinutes(s) {
  if (!s || s.deletedAt || s.state !== 'completed' || s.startMinute == null || s.endMinute == null) return 0;
  return Math.max(0, Number(s.endMinute) - Number(s.startMinute));
}

/**
 * Authoritative Cash Payment Sheet dataset matching Swift `CashPaymentSheetBuilder` 100%.
 */
export function buildCashPaymentSheetData(db, { cycleStart, siteId = null }) {
  const days = cycleDaysISO(cycleStart);
  const cycleEnd = days[days.length - 1];
  const payday = suggestedPaydayISO(cycleStart);

  const period = buildPeriodReportData(db, {
    startDate: cycleStart,
    endDate: cycleEnd,
    siteId,
    includeFullCccd: true
  });

  const siteName = siteId
    ? (period.siteById.get(siteId)?.name || 'Site')
    : 'Tất cả Site';

  const hasPriorPayments = period.workerRows.some((r) => r.totalPaidVND > 0);

  const rows = period.workerRows.map((r, idx) => {
    const dailyCompletedMinutes = days.map((d) => {
      const list = r.sessionsByDate.get(d) || [];
      return list.reduce((acc, s) => acc + sessionCompletedMinutes(s), 0);
    });
    const totalMinutes = dailyCompletedMinutes.reduce((a, b) => a + b, 0);
    const netPayableVND = Math.max(0, r.totalWageVND - r.totalPaidVND);
    const cccdDisplay = formatOfficialPaymentSheetCCCD(r.worker);

    return {
      index: idx + 1,
      workerId: r.worker.id,
      displayName: r.worker.fullName,
      cccdDisplay,
      identityDisplay: cccdDisplay,
      dailyCompletedMinutes,
      totalMinutes,
      totalWageVND: r.totalWageVND,
      paidVND: r.totalPaidVND,
      netPayableVND
    };
  });

  return {
    siteName,
    cycleStart,
    cycleEnd,
    payday,
    days,
    hasPriorPayments,
    rows,
    totalWorkers: rows.length,
    totalMinutes: rows.reduce((a, r) => a + r.totalMinutes, 0),
    totalWageVND: rows.reduce((a, r) => a + r.totalWageVND, 0),
    totalPaidVND: rows.reduce((a, r) => a + r.paidVND, 0),
    totalNetPayableVND: rows.reduce((a, r) => a + r.netPayableVND, 0)
  };
}

// ============================================================
// Print-Ready A4 Landscape OOXML XLSX Cash Payment Sheet
// ============================================================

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

function excelTimeSerial(mins) {
  return (mins / 1440).toFixed(10);
}

function durationStyle(mins, isTotal) {
  if (isTotal) return mins % 60 === 0 ? 12 : 13;
  if (mins < 60) return 8;
  return mins % 60 === 0 ? 6 : 7;
}

function inlineStrCell(ref, style, text) {
  return `<c r="${ref}" s="${style}" t="inlineStr"><is><t>${escapeXml(text)}</t></is></c>`;
}

function numberCell(ref, style, value) {
  return `<c r="${ref}" s="${style}"><v>${value}</v></c>`;
}

function formulaCell(ref, style, formula, cachedValue) {
  return `<c r="${ref}" s="${style}"><f>${escapeXml(formula)}</f><v>${cachedValue}</v></c>`;
}

function buildStylesXml() {
  return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <numFmts count="4">
    <numFmt numFmtId="164" formatCode="#,##0"/>
    <numFmt numFmtId="165" formatCode="[h]&quot;h&quot;"/>
    <numFmt numFmtId="166" formatCode="[h]&quot;h&quot;mm&quot;p&quot;"/>
    <numFmt numFmtId="167" formatCode="m&quot;p&quot;"/>
  </numFmts>
  <fonts count="5">
    <font><sz val="10"/><name val="Arial"/></font>
    <font><b/><sz val="14"/><name val="Arial"/></font>
    <font><b/><sz val="10"/><name val="Arial"/></font>
    <font><i/><sz val="9.5"/><name val="Arial"/></font>
    <font><i/><sz val="9"/><color rgb="FF475569"/><name val="Arial"/></font>
  </fonts>
  <fills count="4">
    <fill><patternFill patternType="none"/></fill>
    <fill><patternFill patternType="gray125"/></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFEFF6FF"/><bgColor indexed="64"/></patternFill></fill>
    <fill><patternFill patternType="solid"><fgColor rgb="FFF1F5F9"/><bgColor indexed="64"/></patternFill></fill>
  </fills>
  <borders count="2">
    <border><left/><right/><top/><bottom/><diagonal/></border>
    <border>
      <left style="thin"><color rgb="FF64748B"/></left>
      <right style="thin"><color rgb="FF64748B"/></right>
      <top style="thin"><color rgb="FF64748B"/></top>
      <bottom style="thin"><color rgb="FF64748B"/></bottom>
      <diagonal/>
    </border>
  </borders>
  <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
  <cellXfs count="19">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="2" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment horizontal="left" vertical="center" wrapText="1"/></xf>
    <xf numFmtId="165" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="166" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="167" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="164" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="164" fontId="2" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="left" vertical="center"/></xf>
    <xf numFmtId="165" fontId="2" fillId="3" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="166" fontId="2" fillId="3" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="164" fontId="2" fillId="3" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="right" vertical="center"/></xf>
    <xf numFmtId="0" fontId="3" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="left" vertical="center"/></xf>
    <xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="0" fontId="4" fillId="0" borderId="0" xfId="0" applyFont="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
    <xf numFmtId="49" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>
  </cellXfs>
</styleSheet>`;
}

export function generateCashPaymentSheetXLSX(db, { cycleStart, siteId = null }) {
  const sheet = buildCashPaymentSheetData(db, { cycleStart, siteId });
  return buildCashPaymentSheetXLSXBuffer(sheet);
}

export function buildCashPaymentSheetXLSXBuffer(sheet) {
  const dayCount = sheet.days.length;
  const totalHourColIdx = 3 + dayCount; // 10 for 7-day, 11 for 8-day
  const lastDayColLetter = colRef(2 + dayCount); // J for 7-day, K for 8-day
  const colCount = totalHourColIdx + (sheet.hasPriorPayments ? 5 : 3);
  const lastCol = colRef(colCount - 1);
  const hdrRow = 5;
  const dataStart = 6;
  const dataEnd = dataStart + Math.max(0, sheet.rows.length - 1);
  const totRow = sheet.rows.length === 0 ? dataStart : dataEnd + 1;

  const isEightDay = dayCount >= 8;
  const widths = [
    sheet.hasPriorPayments ? 4.5 : 4.8,
    sheet.hasPriorPayments ? (isEightDay ? 20.5 : 22.0) : (isEightDay ? 22.5 : 24.0),
    sheet.hasPriorPayments ? (isEightDay ? 15.5 : 16.5) : (isEightDay ? 16.5 : 17.5)
  ];
  for (let i = 0; i < dayCount; i++) widths.push(sheet.hasPriorPayments ? (isEightDay ? 6.6 : 7.2) : (isEightDay ? 7.4 : 8.0));
  widths.push(sheet.hasPriorPayments ? 8.8 : 9.2);
  if (sheet.hasPriorPayments) {
    widths.push(12.0, 11.5, 12.5);
  } else {
    widths.push(13.5);
  }
  widths.push(sheet.hasPriorPayments ? 17.0 : 20.0);

  const colsXml = widths
    .map((w, i) => `<col min="${i + 1}" max="${i + 1}" width="${w.toFixed(1)}" customWidth="1"/>`)
    .join('');

  const merges = [];
  let rowsXml = '';

  rowsXml += `<row r="1" ht="26" customHeight="1">${inlineStrCell('A1', 1, 'BẢNG THANH TOÁN TIỀN CÔNG')}</row>`;
  merges.push(`A1:${lastCol}1`);

  rowsXml += `<row r="2" ht="19" customHeight="1">${inlineStrCell(
    'A2',
    2,
    `Site: ${sheet.siteName}     |     Kỳ lương: ${displayDDMMYYYY(sheet.cycleStart)} – ${displayDDMMYYYY(sheet.cycleEnd)}`
  )}</row>`;
  merges.push(`A2:${lastCol}2`);

  rowsXml += `<row r="3" ht="19" customHeight="1">${inlineStrCell(
    'A3',
    2,
    `Ngày chi tiền: ${displayDDMMYYYY(sheet.payday)}     |     Số nhân công: ${sheet.totalWorkers} người     |     Đơn vị: VNĐ`
  )}</row>`;
  merges.push(`A3:${lastCol}3`);

  rowsXml += `<row r="4" ht="8" customHeight="1"/>`;

  const headers = ['STT', 'Họ và tên', 'CCCD', ...sheet.days.map((d) => `${shortWeekdayVN(d)}\n${displayDDMM(d)}`), 'Tổng giờ'];
  if (sheet.hasPriorPayments) headers.push('Tổng lương', 'Đã trả', 'Thực nhận');
  else headers.push('Thực nhận');
  headers.push('Ký nhận');

  rowsXml += `<row r="${hdrRow}" ht="30" customHeight="1">`;
  headers.forEach((h, cIdx) => {
    rowsXml += inlineStrCell(`${colRef(cIdx)}${hdrRow}`, 3, h);
  });
  rowsXml += '</row>';

  sheet.rows.forEach((row, idx) => {
    const r = dataStart + idx;
    const cccdText = typeof row.cccdDisplay === 'string' ? row.cccdDisplay : '';
    const rowHt = row.displayName.length > 24 ? 32 : 26;
    rowsXml += `<row r="${r}" ht="${rowHt}" customHeight="1">`;
    rowsXml += numberCell(`A${r}`, 4, row.index);
    rowsXml += inlineStrCell(`B${r}`, 5, row.displayName);
    rowsXml += cccdText ? inlineStrCell(`C${r}`, 18, cccdText) : `<c r="C${r}" s="18"/>`;

    for (let dIdx = 0; dIdx < dayCount; dIdx++) {
      const mins = row.dailyCompletedMinutes[dIdx] || 0;
      const ref = `${colRef(3 + dIdx)}${r}`;
      if (mins > 0) {
        rowsXml += numberCell(ref, durationStyle(mins, false), excelTimeSerial(mins));
      } else {
        rowsXml += inlineStrCell(ref, 4, '—');
      }
    }

    const totHourRef = `${colRef(totalHourColIdx)}${r}`;
    if (row.totalMinutes > 0) {
      rowsXml += formulaCell(totHourRef, durationStyle(row.totalMinutes, false), `SUM(D${r}:${lastDayColLetter}${r})`, excelTimeSerial(row.totalMinutes));
    } else {
      rowsXml += inlineStrCell(totHourRef, 4, '—');
    }

    let c = totalHourColIdx + 1;
    if (sheet.hasPriorPayments) {
      rowsXml += numberCell(`${colRef(c++)}${r}`, 9, row.totalWageVND);
      rowsXml += numberCell(`${colRef(c++)}${r}`, 9, row.paidVND);
    }
    rowsXml += numberCell(`${colRef(c++)}${r}`, 10, row.netPayableVND);
    rowsXml += `<c r="${colRef(c)}${r}" s="4"/>`;
    rowsXml += '</row>';
  });

  // Totals row
  rowsXml += `<row r="${totRow}" ht="25" customHeight="1">`;
  rowsXml += inlineStrCell(`A${totRow}`, 11, `Tổng cộng (${sheet.totalWorkers} người)`);
  for (let cIdx = 1; cIdx < totalHourColIdx; cIdx++) {
    rowsXml += `<c r="${colRef(cIdx)}${totRow}" s="11"/>`;
  }
  merges.push(`A${totRow}:${lastDayColLetter}${totRow}`);

  const totalHrsCol = colRef(totalHourColIdx);
  if (sheet.rows.length > 0 && sheet.totalMinutes > 0) {
    rowsXml += formulaCell(
      `${totalHrsCol}${totRow}`,
      durationStyle(sheet.totalMinutes, true),
      `SUM(${totalHrsCol}${dataStart}:${totalHrsCol}${dataEnd})`,
      excelTimeSerial(sheet.totalMinutes)
    );
  } else {
    rowsXml += inlineStrCell(`${totalHrsCol}${totRow}`, 11, '0h');
  }

  let tc = totalHourColIdx + 1;
  if (sheet.hasPriorPayments) {
    const wCol = colRef(tc++);
    rowsXml += sheet.rows.length === 0
      ? numberCell(`${wCol}${totRow}`, 14, 0)
      : formulaCell(`${wCol}${totRow}`, 14, `SUM(${wCol}${dataStart}:${wCol}${dataEnd})`, sheet.totalWageVND);
    const pCol = colRef(tc++);
    rowsXml += sheet.rows.length === 0
      ? numberCell(`${pCol}${totRow}`, 14, 0)
      : formulaCell(`${pCol}${totRow}`, 14, `SUM(${pCol}${dataStart}:${pCol}${dataEnd})`, sheet.totalPaidVND);
  }
  const nCol = colRef(tc++);
  rowsXml += sheet.rows.length === 0
    ? numberCell(`${nCol}${totRow}`, 14, 0)
    : formulaCell(`${nCol}${totRow}`, 14, `SUM(${nCol}${dataStart}:${nCol}${dataEnd})`, sheet.totalNetPayableVND);
  rowsXml += `<c r="${colRef(tc)}${totRow}" s="11"/>`;
  rowsXml += '</row>';

  const confirmRow = totRow + 2;
  rowsXml += `<row r="${confirmRow}" ht="20" customHeight="1">${inlineStrCell(`A${confirmRow}`, 15, CONFIRMATION_SENTENCE)}</row>`;
  merges.push(`A${confirmRow}:${lastCol}${confirmRow}`);

  const sigTitleRow = confirmRow + 2;
  const sigSubRow = sigTitleRow + 1;
  const leftEndCol = colRef(4);
  const rightStartCol = colRef(colCount - 4);

  rowsXml += `<row r="${sigTitleRow}" ht="20" customHeight="1">${inlineStrCell(`B${sigTitleRow}`, 16, 'Người lập bảng')}${inlineStrCell(`${rightStartCol}${sigTitleRow}`, 16, 'Người chi tiền')}</row>`;
  merges.push(`B${sigTitleRow}:${leftEndCol}${sigTitleRow}`);
  merges.push(`${rightStartCol}${sigTitleRow}:${lastCol}${sigTitleRow}`);

  rowsXml += `<row r="${sigSubRow}" ht="18" customHeight="1">${inlineStrCell(`B${sigSubRow}`, 17, '(Ký, ghi rõ họ tên)')}${inlineStrCell(`${rightStartCol}${sigSubRow}`, 17, '(Ký, ghi rõ họ tên)')}</row>`;
  merges.push(`B${sigSubRow}:${leftEndCol}${sigSubRow}`);
  merges.push(`${rightStartCol}${sigSubRow}:${lastCol}${sigSubRow}`);

  const mergeCellsXml = `<mergeCells count="${merges.length}">${merges.map((m) => `<mergeCell ref="${m}"/>`).join('')}</mergeCells>`;

  const sheetXml = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>
  <sheetViews><sheetView tabSelected="1" workbookViewId="0"/></sheetViews>
  <cols>${colsXml}</cols>
  <sheetData>${rowsXml}</sheetData>
  ${mergeCellsXml}
  <pageMargins left="0.35" right="0.35" top="0.45" bottom="0.45" header="0.2" footer="0.2"/>
  <pageSetup paperSize="9" orientation="landscape" fitToWidth="1" fitToHeight="0"/>
</worksheet>`;

  const entries = [
    {
      name: '[Content_Types].xml',
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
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
    <sheet name="BangKyNhan" sheetId="1" r:id="rId1"/>
  </sheets>
  <definedNames>
    <definedName name="_xlnm.Print_Area" localSheetId="0">'BangKyNhan'!$A$1:$${lastCol}$${sigSubRow + 3}</definedName>
    <definedName name="_xlnm.Print_Titles" localSheetId="0">'BangKyNhan'!$${hdrRow}:$${hdrRow}</definedName>
  </definedNames>
</workbook>`
    },
    {
      name: 'xl/_rels/workbook.xml.rels',
      data: `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
</Relationships>`
    },
    { name: 'xl/styles.xml', data: buildStylesXml() },
    { name: 'xl/worksheets/sheet1.xml', data: sheetXml }
  ];

  return buildZip(entries);
}

// ============================================================
// Print-Ready A4 Landscape PDF Cash Payment Sheet (Embedded Vietnamese TTF)
// ============================================================

function resolveVietnameseFontPaths() {
  const candidates = [
    {
      regular: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
      bold: '/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf',
      italic: '/usr/share/fonts/truetype/dejavu/DejaVuSans-Oblique.ttf'
    },
    {
      regular: '/System/Library/Fonts/Supplemental/Arial.ttf',
      bold: '/System/Library/Fonts/Supplemental/Arial Bold.ttf',
      italic: '/System/Library/Fonts/Supplemental/Arial Italic.ttf'
    }
  ];
  for (const set of candidates) {
    if (fs.existsSync(set.regular) && fs.existsSync(set.bold)) {
      return {
        regular: set.regular,
        bold: set.bold,
        italic: fs.existsSync(set.italic) ? set.italic : set.regular
      };
    }
  }
  throw new Error('Không tìm thấy font Unicode tiếng Việt (DejaVuSans / Arial) trên máy chủ để xuất PDF.');
}

function buildPdfColumns(sheet, contentWidth) {
  const isEightDay = sheet.days.length >= 8;
  if (sheet.hasPriorPayments) {
    const dayW = isEightDay ? 34 : 38;
    const cols = [
      { title: 'STT', width: isEightDay ? 21 : 22 },
      { title: 'Họ và tên', width: isEightDay ? 102 : 112 },
      { title: 'CCCD', width: isEightDay ? 76 : 80 }
    ];
    for (const d of sheet.days) {
      cols.push({ title: `${shortWeekdayVN(d)}\n${displayDDMM(d)}`, width: dayW });
    }
    cols.push(
      { title: 'Tổng giờ', width: isEightDay ? 42 : 44 },
      { title: 'Tổng lương', width: isEightDay ? 54 : 56 },
      { title: 'Đã trả', width: isEightDay ? 52 : 54 },
      { title: 'Thực nhận', width: isEightDay ? 56 : 58 }
    );
    const used = cols.reduce((sum, c) => sum + c.width, 0);
    cols.push({ title: 'Ký nhận', width: Math.max(72, contentWidth - used) });
    return cols;
  }

  const dayW = isEightDay ? 40 : 44;
  const cols = [
    { title: 'STT', width: isEightDay ? 24 : 26 },
    { title: 'Họ và tên', width: isEightDay ? 122 : 134 },
    { title: 'CCCD', width: isEightDay ? 82 : 86 }
  ];
  for (const d of sheet.days) {
    cols.push({ title: `${shortWeekdayVN(d)}\n${displayDDMM(d)}`, width: dayW });
  }
  cols.push(
    { title: 'Tổng giờ', width: isEightDay ? 46 : 50 },
    { title: 'Thực nhận', width: isEightDay ? 68 : 72 }
  );
  const used = cols.reduce((sum, c) => sum + c.width, 0);
  cols.push({ title: 'Ký nhận', width: Math.max(84, contentWidth - used) });
  return cols;
}

export async function generateCashPaymentSheetPDF(db, { cycleStart, siteId = null }) {
  const sheet = buildCashPaymentSheetData(db, { cycleStart, siteId });
  return buildCashPaymentSheetPDFBuffer(sheet);
}

export function buildCashPaymentSheetPDFBuffer(sheet) {
  return new Promise((resolve, reject) => {
    try {
      const fonts = resolveVietnameseFontPaths();
      const pageWidth = 841.89; // A4 landscape
      const pageHeight = 595.28;
      const marginX = 24;
      const marginTop = 24;
      const marginBottom = 28;
      const contentWidth = pageWidth - marginX * 2;
      const maxY = pageHeight - marginBottom - 12;
      const headerFontSize = sheet.hasPriorPayments ? 7.8 : 8.4;
      const cellFontSize = sheet.hasPriorPayments ? 8.2 : 8.8;

      const doc = new PDFDocument({
        size: [pageWidth, pageHeight],
        margins: { top: 0, bottom: 0, left: 0, right: 0 },
        autoFirstPage: false,
        bufferPages: true,
        info: {
          Title: `Bảng thanh toán tiền công - ${sheet.siteName}`,
          Author: 'IL Timesheet'
        }
      });

      const chunks = [];
      doc.on('data', (c) => chunks.push(c));
      doc.on('error', reject);
      doc.on('end', () => resolve(Buffer.concat(chunks)));

      doc.registerFont('VN', fonts.regular);
      doc.registerFont('VN-Bold', fonts.bold);
      doc.registerFont('VN-Italic', fonts.italic);

      const columns = buildPdfColumns(sheet, contentWidth);
      const firstPageHeaderH = 58;
      const contHeaderH = 24;
      const tableHeaderH = 30;
      const totalRowH = 25;
      const footerBlockH = 104;

      // Measure dynamic row heights so long Vietnamese names and combined identities never clip or split across pages
      doc.font('VN').fontSize(cellFontSize);
      const nameInnerW = columns[1].width - 6;
      const idInnerW = columns[2].width - 6;
      const rowHeights = sheet.rows.map((r) => {
        const nameH = doc.heightOfString(r.displayName, { width: nameInnerW });
        const cccdText = typeof r.cccdDisplay === 'string' ? r.cccdDisplay : '';
        const idH = cccdText ? doc.heightOfString(cccdText, { width: idInnerW }) : 0;
        return Math.max(26, Math.ceil(Math.max(nameH, idH)) + 10);
      });

      // Pre-paginate cleanly
      const pages = [];
      let cursor = 0;
      let pNum = 0;
      while (cursor < sheet.rows.length || pages.length === 0) {
        const hdrH = pNum === 0 ? firstPageHeaderH : contHeaderH;
        let y = marginTop + hdrH + tableHeaderH;
        const rowIndices = [];
        while (cursor < sheet.rows.length) {
          const rh = rowHeights[cursor];
          if (y + rh <= maxY || rowIndices.length === 0) {
            rowIndices.push(cursor);
            y += rh;
            cursor++;
          } else {
            break;
          }
        }
        const isDone = cursor >= sheet.rows.length;
        if (isDone) {
          if (y + totalRowH + footerBlockH <= maxY) {
            pages.push({ rowIndices, includeTotalRow: true, includeFooter: true });
          } else if (y + totalRowH <= maxY) {
            pages.push({ rowIndices, includeTotalRow: true, includeFooter: false });
            pages.push({ rowIndices: [], includeTotalRow: false, includeFooter: true });
          } else {
            pages.push({ rowIndices, includeTotalRow: false, includeFooter: false });
            pages.push({ rowIndices: [], includeTotalRow: true, includeFooter: true });
          }
          break;
        } else {
          pages.push({ rowIndices, includeTotalRow: false, includeFooter: false });
        }
        pNum++;
      }

      const totalPages = pages.length;
      const drawCellText = (text, x, y, w, h, { font = 'VN', size = 9, align = 'left', color = '#0F172A' } = {}) => {
        if (!text) return;
        doc.font(font).fontSize(size).fillColor(color);
        const innerW = w - 6;
        const textH = doc.heightOfString(text, { width: innerW, align });
        const topOffset = Math.max(2, (h - textH) / 2);
        doc.text(text, x + 3, y + topOffset, { width: innerW, align, lineBreak: true });
      };

      pages.forEach((plan, pIdx) => {
        doc.addPage({ size: [pageWidth, pageHeight], margins: { top: 0, bottom: 0, left: 0, right: 0 } });
        let y = marginTop;

        if (pIdx === 0) {
          doc.font('VN-Bold').fontSize(14.5).fillColor('#0F172A')
            .text('BẢNG THANH TOÁN TIỀN CÔNG', marginX, y, { width: contentWidth, align: 'center' });
          y += 22;
          doc.font('VN-Bold').fontSize(9.5).fillColor('#0F172A')
            .text(
              `Site: ${sheet.siteName}   •   Kỳ lương: ${displayDDMMYYYY(sheet.cycleStart)} – ${displayDDMMYYYY(sheet.cycleEnd)}`,
              marginX, y, { width: contentWidth, align: 'center' }
            );
          y += 15;
          doc.font('VN').fontSize(9).fillColor('#475569')
            .text(
              `Ngày chi tiền: ${displayDDMMYYYY(sheet.payday)}   •   Số nhân công: ${sheet.totalWorkers} người   •   Đơn vị tính: VNĐ`,
              marginX, y, { width: contentWidth, align: 'center' }
            );
          y += 21;
        } else {
          doc.font('VN-Bold').fontSize(9).fillColor('#475569')
            .text(
              `BẢNG THANH TOÁN TIỀN CÔNG — Site ${sheet.siteName} (${displayDDMM(sheet.cycleStart)}–${displayDDMMYYYY(sheet.cycleEnd)})`,
              marginX, y, { width: contentWidth, align: 'left' }
            );
          y += contHeaderH;
        }

        if (plan.rowIndices.length > 0 || plan.includeTotalRow) {
          let x = marginX;
          for (const col of columns) {
            doc.save();
            doc.rect(x, y, col.width, tableHeaderH).fillAndStroke('#EFF6FF', '#64748B');
            doc.restore();
            drawCellText(col.title, x, y, col.width, tableHeaderH, { font: 'VN-Bold', size: headerFontSize, align: 'center' });
            x += col.width;
          }
          y += tableHeaderH;
        }

        plan.rowIndices.forEach((rowIdx, pos) => {
          const row = sheet.rows[rowIdx];
          const rh = rowHeights[rowIdx];
          const bg = pos % 2 === 1 ? '#F8FAFC' : '#FFFFFF';
          const cells = [
            { text: String(row.index), align: 'center', font: 'VN' },
            { text: row.displayName, align: 'left', font: 'VN' },
            { text: typeof row.cccdDisplay === 'string' ? row.cccdDisplay : '', align: 'center', font: 'VN' },
            ...row.dailyCompletedMinutes.map((m) => ({ text: formatCompactDuration(m), align: 'center', font: 'VN' })),
            { text: formatCompactDuration(row.totalMinutes), align: 'center', font: 'VN-Bold' }
          ];
          if (sheet.hasPriorPayments) {
            cells.push(
              { text: formatVNDPlain(row.totalWageVND), align: 'right', font: 'VN' },
              { text: formatVNDPlain(row.paidVND), align: 'right', font: 'VN' }
            );
          }
          cells.push(
            { text: formatVNDPlain(row.netPayableVND), align: 'right', font: 'VN-Bold' },
            { text: '', align: 'center', font: 'VN' }
          );

          let x = marginX;
          columns.forEach((col, cIdx) => {
            doc.save();
            doc.lineWidth(0.55).rect(x, y, col.width, rh).fillAndStroke(bg, '#64748B');
            doc.restore();
            drawCellText(cells[cIdx].text, x, y, col.width, rh, {
              font: cells[cIdx].font,
              size: cellFontSize,
              align: cells[cIdx].align
            });
            x += col.width;
          });
          y += rh;
        });

        if (plan.includeTotalRow) {
          const totalHourIdx = 3 + sheet.days.length;
          const leftW = columns.slice(0, totalHourIdx).reduce((a, c) => a + c.width, 0);
          doc.save();
          doc.lineWidth(0.75).rect(marginX, y, leftW, totalRowH).fillAndStroke('#F1F5F9', '#64748B');
          doc.restore();
          drawCellText(`Tổng cộng (${sheet.totalWorkers} nhân công)`, marginX + 2, y, leftW - 4, totalRowH, {
            font: 'VN-Bold',
            size: cellFontSize,
            align: 'left'
          });

          const rightCells = [
            { text: sheet.totalMinutes > 0 ? formatCompactDuration(sheet.totalMinutes) : '0h', align: 'center' }
          ];
          if (sheet.hasPriorPayments) {
            rightCells.push(
              { text: formatVNDPlain(sheet.totalWageVND), align: 'right' },
              { text: formatVNDPlain(sheet.totalPaidVND), align: 'right' }
            );
          }
          rightCells.push(
            { text: formatVNDPlain(sheet.totalNetPayableVND), align: 'right' },
            { text: '', align: 'center' }
          );

          let x = marginX + leftW;
          rightCells.forEach((cell, offset) => {
            const col = columns[totalHourIdx + offset];
            doc.save();
            doc.lineWidth(0.75).rect(x, y, col.width, totalRowH).fillAndStroke('#F1F5F9', '#64748B');
            doc.restore();
            drawCellText(cell.text, x, y, col.width, totalRowH, {
              font: 'VN-Bold',
              size: cellFontSize,
              align: cell.align
            });
            x += col.width;
          });
          y += totalRowH;
        }

        if (plan.includeFooter) {
          y += 12;
          doc.font('VN-Italic').fontSize(9).fillColor('#0F172A')
            .text(CONFIRMATION_SENTENCE, marginX, y, { width: contentWidth, align: 'left' });
          y += 22;
          const half = contentWidth / 2;
          doc.font('VN-Bold').fontSize(9.5).fillColor('#0F172A')
            .text('Người lập bảng', marginX, y, { width: half, align: 'center' })
            .text('Người chi tiền', marginX + half, y, { width: half, align: 'center' });
          y += 14;
          doc.font('VN-Italic').fontSize(8.5).fillColor('#475569')
            .text('(Ký, ghi rõ họ tên)', marginX, y, { width: half, align: 'center' })
            .text('(Ký, ghi rõ họ tên)', marginX + half, y, { width: half, align: 'center' });
        }

        doc.font('VN').fontSize(8).fillColor('#64748B')
          .text(`Trang ${pIdx + 1} / ${totalPages}`, marginX, pageHeight - marginBottom + 4, {
            width: contentWidth,
            align: 'right'
          });
      });

      doc.end();
    } catch (err) {
      reject(err);
    }
  });
}
