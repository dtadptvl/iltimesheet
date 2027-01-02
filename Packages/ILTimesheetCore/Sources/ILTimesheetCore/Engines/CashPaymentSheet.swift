import Foundation

// MARK: - Cash Payment Sheet Model & Print-Ready A4 Landscape XLSX Exporter

public struct CashPaymentSheetRow: Identifiable, Sendable, Equatable {
    public var id: UUID { workerId }
    public let index: Int
    public let workerId: UUID
    public let displayName: String
    /// Dedicated `CCCD` cell value on official payment sheets (complete 12-digit string preserving leading zeros, or `""` blank when absent).
    public let cccdDisplay: String
    /// Compatibility alias returning `cccdDisplay`.
    public var identityDisplay: String { cccdDisplay }
    /// Exact completed minutes for each of the 7 cycle days (index 0...6).
    public let dailyCompletedMinutes: [Int]
    public let totalMinutes: Int
    public let totalWageVND: Int
    public let paidVND: Int
    /// Actual cash payable (`max(0, totalWageVND - paidVND)`).
    public let netPayableVND: Int
}

public struct CashPaymentSheetDocument: Sendable, Equatable {
    public let siteName: String
    public let cycleStart: WorkDate
    public let cycleEnd: WorkDate
    public let payday: WorkDate
    public let days: [WorkDate]
    public let hasPriorPayments: Bool
    public let rows: [CashPaymentSheetRow]
    public let totalWorkers: Int
    public let totalMinutes: Int
    public let totalWageVND: Int
    public let totalPaidVND: Int
    public let totalNetPayableVND: Int

    public static let confirmationSentence = "Người ký nhận xác nhận đã nhận đủ số tiền tại cột Thực nhận."
}

public enum CashPaymentSheetBuilder {
    /// Formats a worker's complete 12-digit CCCD for authorized official cash payment sheets (v2.12.3):
    /// - Valid 12-digit CCCD: complete unmasked string preserving leading zeros
    /// - Missing CCCD: blank `""` (never substitutes birth year, dash, or placeholder)
    public static func formatOfficialCCCD(_ worker: Worker) -> String {
        guard let raw = Worker.normalizeCCCD(worker.cccd), Worker.isValidCCCD(raw) else {
            return ""
        }
        return raw
    }

    /// Legacy compatibility alias returning official payment-sheet CCCD string.
    public static func formatWorkerIdentity(_ worker: Worker) -> String {
        formatOfficialCCCD(worker)
    }

    /// Builds an authoritative Cash Payment Sheet directly from calculated `WeeklyWorkerPayroll` rows
    /// for the selected Site & 7- or 8-day cycle.
    /// - Preserves Vietnamese worker-name sorting (`Tên -> Tên đệm -> Họ -> birthYear -> UUID`).
    /// - Places full name in `Họ và tên` and complete 12-digit CCCD (or blank) in the dedicated `CCCD` column.
    /// - Excludes equipment codes and individual session intervals.
    /// - Includes `Tổng lương` and `Đã trả` columns ONLY when at least one worker has prior/partial payments.
    public static func build(
        payrolls: [WeeklyWorkerPayroll],
        siteName: String,
        cycleStart: WorkDate
    ) -> CashPaymentSheetDocument {
        let days = cycleStart.cycleDays()
        let cycleEnd = days.last ?? cycleStart.cycleEnd
        let payday = cycleStart.suggestedPayday

        let sortedPayrolls = payrolls.sorted { VietnameseSearch.compareWorkers($0.worker, $1.worker) }

        let hasPriorPayments = sortedPayrolls.contains { $0.totalPaidVND > 0 }

        var rows: [CashPaymentSheetRow] = []
        rows.reserveCapacity(sortedPayrolls.count)
        for (idx, p) in sortedPayrolls.enumerated() {
            let dailyMins: [Int] = days.map { day in
                p.dailySummaries.first(where: { $0.workDate == day })?.totalCompletedMinutes ?? 0
            }
            let totalMins = dailyMins.reduce(0, +)
            let netPayable = max(0, p.outstandingVND)

            rows.append(CashPaymentSheetRow(
                index: idx + 1,
                workerId: p.worker.id,
                displayName: p.worker.fullName,
                cccdDisplay: formatOfficialCCCD(p.worker),
                dailyCompletedMinutes: dailyMins,
                totalMinutes: totalMins,
                totalWageVND: p.totalWageVND,
                paidVND: p.totalPaidVND,
                netPayableVND: netPayable
            ))
        }

        return CashPaymentSheetDocument(
            siteName: siteName.isEmpty ? "Tất cả Site" : siteName,
            cycleStart: cycleStart,
            cycleEnd: cycleEnd,
            payday: payday,
            days: days,
            hasPriorPayments: hasPriorPayments,
            rows: rows,
            totalWorkers: rows.count,
            totalMinutes: rows.reduce(0) { $0 + $1.totalMinutes },
            totalWageVND: rows.reduce(0) { $0 + $1.totalWageVND },
            totalPaidVND: rows.reduce(0) { $0 + $1.paidVND },
            totalNetPayableVND: rows.reduce(0) { $0 + $1.netPayableVND }
        )
    }

    public static func formatCompactDuration(_ minutes: Int) -> String {
        guard minutes > 0 else { return "—" }
        return MinuteFormatter.formatLiveElapsed(minutes)
    }
}

/// Print-ready A4 Landscape OOXML `.xlsx` exporter for Cash Payment Sheets:
/// - Fit to 1 page wide, automatic vertical pagination
/// - Explicit visible cell borders, repeated header row (`_xlnm.Print_Titles`)
/// - Numeric Excel time serials for daily & total durations with `[h]"h"`, `[h]"h"mm"p"`, `m"p"` formats + live `=SUM(...)`
/// - Numeric integer VND currency cells with `#,##0` formatting + live `=SUM(...)`
/// - Wide `Ký nhận` signature column and comfortable row heights for physical handwriting
public enum CashPaymentSheetXLSXExporter {
    public static func export(sheet: CashPaymentSheetDocument) -> Data {
        let dayCount = sheet.days.count
        let totalHourColIdx = 3 + dayCount // 10 for 7-day, 11 for 8-day
        let lastDayColLetter = colLetter(2 + dayCount) // J for 7-day, K for 8-day
        let colCount = totalHourColIdx + (sheet.hasPriorPayments ? 5 : 3)
        let lastCol = colLetter(colCount - 1)

        // Style indices matching `buildStylesXML()`:
        // 0: default | 1: Title (14pt bold center) | 2: Meta label/val (10pt left)
        // 3: Table header (10pt bold center, light blue fill, thin border, wrap)
        // 4: Data center (10pt center, thin border) — STT, "—"
        // 5: Data name (10pt left wrap, thin border)
        // 6: Duration whole hour `[h]"h"` (10pt center, thin border)
        // 7: Duration hour+min `[h]"h"mm"p"` (10pt center, thin border)
        // 8: Duration <1h `m"p"` (10pt center, thin border)
        // 9: Currency `#,##0` (10pt right, thin border)
        // 10: Net Payable bold `#,##0` (10pt bold right, thin border)
        // 11: Total label (10pt bold left, soft gray fill, thin border)
        // 12: Total duration whole hour `[h]"h"` (10pt bold center, soft gray fill, thin border)
        // 13: Total duration hour+min `[h]"h"mm"p"` (10pt bold center, soft gray fill, thin border)
        // 14: Total currency `#,##0` (10pt bold right, soft gray fill, thin border)
        // 15: Footer confirmation italic (9.5pt italic left)
        // 16: Signature title (10pt bold center)
        // 17: Signature subtitle (9pt italic center)

        func durationStyle(_ mins: Int, isTotal: Bool) -> Int {
            if isTotal {
                return (mins % 60 == 0) ? 12 : 13
            }
            if mins < 60 { return 8 }
            return (mins % 60 == 0) ? 6 : 7
        }

        func excelTimeSerial(_ mins: Int) -> String {
            String(format: "%.10f", Double(mins) / 1440.0)
        }

        // Column widths (A4 landscape fits cleanly on 1 page wide for both 7-day and 8-day cycles)
        let isEightDay = dayCount >= 8
        var widths: [Double] = [
            sheet.hasPriorPayments ? 4.5 : 4.8,                                      // STT
            sheet.hasPriorPayments ? (isEightDay ? 20.5 : 22.0) : (isEightDay ? 22.5 : 24.0), // Họ và tên
            sheet.hasPriorPayments ? (isEightDay ? 15.5 : 16.5) : (isEightDay ? 16.5 : 17.5)  // Năm sinh / CCCD
        ]
        for _ in 0..<dayCount { widths.append(sheet.hasPriorPayments ? (isEightDay ? 6.6 : 7.2) : (isEightDay ? 7.4 : 8.0)) }
        widths.append(sheet.hasPriorPayments ? 8.8 : 9.2) // Tổng giờ
        if sheet.hasPriorPayments {
            widths.append(contentsOf: [12.0, 11.5, 12.5]) // Tổng lương, Đã trả, Thực nhận
        } else {
            widths.append(13.5) // Thực nhận
        }
        widths.append(sheet.hasPriorPayments ? 17.0 : 20.0) // Ký nhận

        let colsXML = widths.enumerated().map { idx, w in
            "<col min=\"\(idx + 1)\" max=\"\(idx + 1)\" width=\"\(String(format: "%.1f", w))\" customWidth=\"1\"/>"
        }.joined()

        var rowsXML = ""
        var merges: [String] = []

        // Row 1: Title
        rowsXML += "<row r=\"1\" ht=\"26\" customHeight=\"1\">"
        rowsXML += inlineStrCell(ref: "A1", style: 1, text: "BẢNG THANH TOÁN TIỀN CÔNG")
        rowsXML += "</row>"
        merges.append("A1:\(lastCol)1")

        // Row 2: Site & Period
        rowsXML += "<row r=\"2\" ht=\"19\" customHeight=\"1\">"
        rowsXML += inlineStrCell(ref: "A2", style: 2, text: "Site: \(sheet.siteName)     |     Kỳ lương: \(sheet.cycleStart.displayDDMMYYYY) – \(sheet.cycleEnd.displayDDMMYYYY)")
        rowsXML += "</row>"
        merges.append("A2:\(lastCol)2")

        // Row 3: Payday & Worker count
        rowsXML += "<row r=\"3\" ht=\"19\" customHeight=\"1\">"
        rowsXML += inlineStrCell(ref: "A3", style: 2, text: "Ngày chi tiền: \(sheet.payday.displayDDMMYYYY)     |     Số nhân công: \(sheet.totalWorkers) người     |     Đơn vị: VNĐ")
        rowsXML += "</row>"
        merges.append("A3:\(lastCol)3")

        // Row 4: Blank spacer
        rowsXML += "<row r=\"4\" ht=\"8\" customHeight=\"1\"/>"

        // Row 5: Blank or subtle spacer? Keep header at row 6 matching Print_Titles $6:$6 (or put header at row 5!)
        // Using Row 5 as spacer keeps Print_Titles clean at row 6. Let's make row 5 compact 4pt or place header at row 5!
        // Placing header at row 5 (`$5:$5`) avoids double empty rows above the table.
        let hdrRow = 5
        let dataStart = 6
        let dataEnd = dataStart + max(0, sheet.rows.count - 1)
        let totRow = sheet.rows.isEmpty ? dataStart : (dataEnd + 1)

        var headers: [String] = ["STT", "Họ và tên", "CCCD"]
        for d in sheet.days {
            headers.append("\(d.shortWeekdayVietnamese)\n\(d.displayDDMM)")
        }
        headers.append("Tổng giờ")
        if sheet.hasPriorPayments {
            headers.append(contentsOf: ["Tổng lương", "Đã trả", "Thực nhận"])
        } else {
            headers.append("Thực nhận")
        }
        headers.append("Ký nhận")

        rowsXML += "<row r=\"\(hdrRow)\" ht=\"30\" customHeight=\"1\">"
        for (cIdx, h) in headers.enumerated() {
            rowsXML += inlineStrCell(ref: "\(colLetter(cIdx))\(hdrRow)", style: 3, text: h)
        }
        rowsXML += "</row>"

        // Data rows
        for (i, row) in sheet.rows.enumerated() {
            let r = dataStart + i
            let rowHeight: Double = row.displayName.count > 24 ? 32.0 : 26.0
            rowsXML += "<row r=\"\(r)\" ht=\"\(String(format: "%.0f", rowHeight))\" customHeight=\"1\">"
            rowsXML += numberCell(ref: "A\(r)", style: 4, value: "\(row.index)")
            rowsXML += inlineStrCell(ref: "B\(r)", style: 5, text: row.displayName)
            if !row.cccdDisplay.isEmpty {
                rowsXML += inlineStrCell(ref: "C\(r)", style: 18, text: row.cccdDisplay)
            } else {
                rowsXML += "<c r=\"C\(r)\" s=\"18\"/>"
            }

            for dIdx in 0..<dayCount {
                let mins = dIdx < row.dailyCompletedMinutes.count ? row.dailyCompletedMinutes[dIdx] : 0
                let ref = "\(colLetter(3 + dIdx))\(r)"
                if mins > 0 {
                    rowsXML += numberCell(ref: ref, style: durationStyle(mins, isTotal: false), value: excelTimeSerial(mins))
                } else {
                    rowsXML += inlineStrCell(ref: ref, style: 4, text: "—")
                }
            }

            // Tổng giờ as live formula `=SUM(D{r}:{lastDayColLetter}{r})` with precomputed numeric cached value
            let totalHourRef = "\(colLetter(totalHourColIdx))\(r)"
            if row.totalMinutes > 0 {
                rowsXML += formulaCell(
                    ref: totalHourRef,
                    style: durationStyle(row.totalMinutes, isTotal: false),
                    formula: "SUM(D\(r):\(lastDayColLetter)\(r))",
                    cachedValue: excelTimeSerial(row.totalMinutes)
                )
            } else {
                rowsXML += inlineStrCell(ref: totalHourRef, style: 4, text: "—")
            }

            var c = totalHourColIdx + 1
            if sheet.hasPriorPayments {
                rowsXML += numberCell(ref: "\(colLetter(c))\(r)", style: 9, value: "\(row.totalWageVND)")
                c += 1
                rowsXML += numberCell(ref: "\(colLetter(c))\(r)", style: 9, value: "\(row.paidVND)")
                c += 1
            }
            rowsXML += numberCell(ref: "\(colLetter(c))\(r)", style: 10, value: "\(row.netPayableVND)")
            c += 1
            // Empty bordered Ký nhận cell for physical signature
            rowsXML += "<c r=\"\(colLetter(c))\(r)\" s=\"4\"/>"
            rowsXML += "</row>"
        }

        // Totals Row
        rowsXML += "<row r=\"\(totRow)\" ht=\"25\" customHeight=\"1\">"
        rowsXML += inlineStrCell(ref: "A\(totRow)", style: 11, text: "Tổng cộng (\(sheet.totalWorkers) người)")
        for cIdx in 1..<totalHourColIdx {
            rowsXML += "<c r=\"\(colLetter(cIdx))\(totRow)\" s=\"11\"/>"
        }
        merges.append("A\(totRow):\(lastDayColLetter)\(totRow)")

        let totalHrsCol = colLetter(totalHourColIdx)
        if !sheet.rows.isEmpty && sheet.totalMinutes > 0 {
            rowsXML += formulaCell(
                ref: "\(totalHrsCol)\(totRow)",
                style: durationStyle(sheet.totalMinutes, isTotal: true),
                formula: "SUM(\(totalHrsCol)\(dataStart):\(totalHrsCol)\(dataEnd))",
                cachedValue: excelTimeSerial(sheet.totalMinutes)
            )
        } else {
            rowsXML += inlineStrCell(ref: "\(totalHrsCol)\(totRow)", style: 11, text: "0h")
        }

        var tc = totalHourColIdx + 1
        if sheet.hasPriorPayments {
            let wageCol = colLetter(tc)
            rowsXML += sheet.rows.isEmpty
                ? numberCell(ref: "\(wageCol)\(totRow)", style: 14, value: "0")
                : formulaCell(ref: "\(wageCol)\(totRow)", style: 14, formula: "SUM(\(wageCol)\(dataStart):\(wageCol)\(dataEnd))", cachedValue: "\(sheet.totalWageVND)")
            tc += 1
            let paidCol = colLetter(tc)
            rowsXML += sheet.rows.isEmpty
                ? numberCell(ref: "\(paidCol)\(totRow)", style: 14, value: "0")
                : formulaCell(ref: "\(paidCol)\(totRow)", style: 14, formula: "SUM(\(paidCol)\(dataStart):\(paidCol)\(dataEnd))", cachedValue: "\(sheet.totalPaidVND)")
            tc += 1
        }
        let netCol = colLetter(tc)
        rowsXML += sheet.rows.isEmpty
            ? numberCell(ref: "\(netCol)\(totRow)", style: 14, value: "0")
            : formulaCell(ref: "\(netCol)\(totRow)", style: 14, formula: "SUM(\(netCol)\(dataStart):\(netCol)\(dataEnd))", cachedValue: "\(sheet.totalNetPayableVND)")
        tc += 1
        rowsXML += "<c r=\"\(colLetter(tc))\(totRow)\" s=\"11\"/>"
        rowsXML += "</row>"

        // Footer confirmation + signature blocks
        let confirmRow = totRow + 2
        rowsXML += "<row r=\"\(confirmRow)\" ht=\"20\" customHeight=\"1\">"
        rowsXML += inlineStrCell(ref: "A\(confirmRow)", style: 15, text: CashPaymentSheetDocument.confirmationSentence)
        rowsXML += "</row>"
        merges.append("A\(confirmRow):\(lastCol)\(confirmRow)")

        let sigTitleRow = confirmRow + 2
        let sigSubRow = sigTitleRow + 1
        let leftEndCol = colLetter(4)
        let rightStartCol = colLetter(colCount - 4)

        rowsXML += "<row r=\"\(sigTitleRow)\" ht=\"20\" customHeight=\"1\">"
        rowsXML += inlineStrCell(ref: "B\(sigTitleRow)", style: 16, text: "Người lập bảng")
        rowsXML += inlineStrCell(ref: "\(rightStartCol)\(sigTitleRow)", style: 16, text: "Người chi tiền")
        rowsXML += "</row>"
        merges.append("B\(sigTitleRow):\(leftEndCol)\(sigTitleRow)")
        merges.append("\(rightStartCol)\(sigTitleRow):\(lastCol)\(sigTitleRow)")

        rowsXML += "<row r=\"\(sigSubRow)\" ht=\"18\" customHeight=\"1\">"
        rowsXML += inlineStrCell(ref: "B\(sigSubRow)", style: 17, text: "(Ký, ghi rõ họ tên)")
        rowsXML += inlineStrCell(ref: "\(rightStartCol)\(sigSubRow)", style: 17, text: "(Ký, ghi rõ họ tên)")
        rowsXML += "</row>"
        merges.append("B\(sigSubRow):\(leftEndCol)\(sigSubRow)")
        merges.append("\(rightStartCol)\(sigSubRow):\(lastCol)\(sigSubRow)")

        let mergeCellsXML = "<mergeCells count=\"\(merges.count)\">" + merges.map { "<mergeCell ref=\"\($0)\"/>" }.joined() + "</mergeCells>"

        let sheetXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetPr><pageSetUpPr fitToPage="1"/></sheetPr>
          <sheetViews><sheetView tabSelected="1" workbookViewId="0"/></sheetViews>
          <cols>\(colsXML)</cols>
          <sheetData>\(rowsXML)</sheetData>
          \(mergeCellsXML)
          <pageMargins left="0.35" right="0.35" top="0.45" bottom="0.45" header="0.2" footer="0.2"/>
          <pageSetup paperSize="9" orientation="landscape" fitToWidth="1" fitToHeight="0"/>
        </worksheet>
        """

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
        </Types>
        """

        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """

        let workbookXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets>
            <sheet name="BangKyNhan" sheetId="1" r:id="rId1"/>
          </sheets>
          <definedNames>
            <definedName name="_xlnm.Print_Area" localSheetId="0">'BangKyNhan'!$A$1:$\(lastCol)$\(sigSubRow + 3)</definedName>
            <definedName name="_xlnm.Print_Titles" localSheetId="0">'BangKyNhan'!$\(hdrRow):$\(hdrRow)</definedName>
          </definedNames>
        </workbook>
        """

        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """

        let files: [(path: String, data: Data)] = [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rootRels.utf8)),
            ("xl/workbook.xml", Data(workbookXML.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(workbookRels.utf8)),
            ("xl/styles.xml", Data(buildStylesXML().utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheetXML.utf8))
        ]
        return SimpleZIPWriter.archive(files: files)
    }

    private static func buildStylesXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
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
        </styleSheet>
        """
    }

    private static func colLetter(_ index: Int) -> String {
        var n = index + 1
        var out = ""
        while n > 0 {
            let rem = (n - 1) % 26
            out = String(UnicodeScalar(65 + rem)!) + out
            n = (n - 1) / 26
        }
        return out
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func inlineStrCell(ref: String, style: Int, text: String) -> String {
        "<c r=\"\(ref)\" s=\"\(style)\" t=\"inlineStr\"><is><t>\(xmlEscape(text))</t></is></c>"
    }

    private static func numberCell(ref: String, style: Int, value: String) -> String {
        "<c r=\"\(ref)\" s=\"\(style)\"><v>\(value)</v></c>"
    }

    private static func formulaCell(ref: String, style: Int, formula: String, cachedValue: String) -> String {
        "<c r=\"\(ref)\" s=\"\(style)\"><f>\(xmlEscape(formula))</f><v>\(cachedValue)</v></c>"
    }
}
