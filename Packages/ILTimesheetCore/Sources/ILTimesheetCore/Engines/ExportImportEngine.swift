import Foundation
import CryptoKit
import zlib

// MARK: - Backup & Restore

public struct BackupPackage: Codable, Sendable, Equatable {
    public let formatVersion: Int
    public let exportedAt: Date
    public let appVersion: String
    public let checksumSHA256: String
    public let snapshot: DatabaseSnapshot

    public init(
        formatVersion: Int = 1,
        exportedAt: Date = Date(),
        appVersion: String = "1.0.0",
        checksumSHA256: String,
        snapshot: DatabaseSnapshot
    ) {
        self.formatVersion = formatVersion
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.checksumSHA256 = checksumSHA256
        self.snapshot = snapshot
    }
}

public enum BackupError: LocalizedError, Sendable, Equatable {
    case invalidJSON
    case checksumMismatch
    case unsupportedVersion(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON: return "Tệp sao lưu không đúng định dạng."
        case .checksumMismatch: return "Tệp sao lưu bị lỗi hoặc đã bị thay đổi (sai mã kiểm tra SHA-256)."
        case .unsupportedVersion(let v): return "Phiên bản sao lưu (\(v)) không được hỗ trợ."
        }
    }
}

public enum BackupManager {
    public static func exportBackup(snapshot: DatabaseSnapshot, appVersion: String = "1.0.0", now: Date = Date()) throws -> Data {
        let encoder = makeEncoder()
        let snapshotData = try encoder.encode(snapshot)
        let digest = SHA256.hash(data: snapshotData).map { String(format: "%02x", $0) }.joined()
        let package = BackupPackage(
            formatVersion: 1,
            exportedAt: now,
            appVersion: appVersion,
            checksumSHA256: digest,
            snapshot: snapshot
        )
        return try encoder.encode(package)
    }

    public static func restoreBackup(from data: Data) throws -> BackupPackage {
        let decoder = makeDecoder()
        let package: BackupPackage
        do {
            package = try decoder.decode(BackupPackage.self, from: data)
        } catch {
            throw BackupError.invalidJSON
        }
        guard package.formatVersion == 1 else {
            throw BackupError.unsupportedVersion(package.formatVersion)
        }
        let encoder = makeEncoder()
        let snapshotData = try encoder.encode(package.snapshot)
        let computed = SHA256.hash(data: snapshotData).map { String(format: "%02x", $0) }.joined()
        guard computed == package.checksumSHA256 else {
            throw BackupError.checksumMismatch
        }
        // Normalize legacy built-in 5,000 VND rules to universal 1,000 VND AFTER verifying backup checksum
        // so pre-v2.7.5 backups restore cleanly without reintroducing superseded 5,000 VND rounding.
        var normalizedSnapshot = package.snapshot
        normalizedSnapshot.payrollRules = PayrollRule.ensuringCurrentDefaults(in: normalizedSnapshot.payrollRules)
        return BackupPackage(
            formatVersion: package.formatVersion,
            exportedAt: package.exportedAt,
            appVersion: package.appVersion,
            checksumSHA256: package.checksumSHA256,
            snapshot: normalizedSnapshot
        )
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

// MARK: - CSV & Native XLSX Export

public enum ReportExporter {
    /// Exports a 7-day cycle payroll table to UTF-8 CSV (with BOM for Excel Vietnamese support).
    public static func exportWeeklyCSV(payrolls: [WeeklyWorkerPayroll], weekStart: WorkDate) -> Data {
        let cycleStart = weekStart
        let days = cycleStart.cycleDays()
        var lines: [String] = []

        var header = ["Họ và tên", "Năm sinh / CCCD", "Mã máy", "Site"]
        for d in days {
            header.append("\(d.weekdayVietnamese) (\(d.displayDDMM))")
        }
        for d in days {
            header.append("Giờ \(d.shortWeekdayVietnamese)")
        }
        for d in days {
            header.append("Lương \(d.shortWeekdayVietnamese) (đ)")
        }
        header.append(contentsOf: [
            "Tổng giờ tuần",
            "Tổng lương tuần (đ)",
            "Đã trả (đ)",
            "Còn lại (đ)",
            "Trạng thái",
            "Cảnh báo"
        ])
        lines.append(header.map(csvEscape).joined(separator: ","))

        for row in payrolls {
            var cols: [String] = [
                row.worker.fullName,
                row.worker.displayIdentifier ?? "",
                row.equipmentCodesUsed.joined(separator: ", "),
                row.siteNamesUsed.joined(separator: ", ")
            ]
            for day in row.dailySummaries {
                cols.append(SessionTextParser.formatSessions(day.sessions))
            }
            for day in row.dailySummaries {
                cols.append(day.totalCompletedMinutes > 0 ? MinuteFormatter.formatDurationColon(day.totalCompletedMinutes) : "")
            }
            for day in row.dailySummaries {
                cols.append(day.dailyWageVND > 0 ? String(day.dailyWageVND) : "")
            }
            cols.append(contentsOf: [
                MinuteFormatter.formatDurationColon(row.totalMinutes),
                String(row.totalWageVND),
                String(row.totalPaidVND),
                String(row.outstandingVND),
                paymentStatusVietnamese(row.status),
                row.incompleteWarnings.joined(separator: "; ")
            ])
            lines.append(cols.map(csvEscape).joined(separator: ","))
        }

        let bom = "\u{FEFF}"
        return Data((bom + lines.joined(separator: "\r\n")).utf8)
    }

    /// Exports a period summary report to UTF-8 CSV (with BOM).
    public static func exportReportCSV(report: ReportSummary) -> Data {
        var lines: [String] = []
        lines.append(["Báo cáo IL Timesheet", "\(report.query.startDate.displayDDMMYYYY) - \(report.query.endDate.displayDDMMYYYY)"].map(csvEscape).joined(separator: ","))
        lines.append(["Số nhân công", String(report.uniqueWorkerCount), "Tổng ngày công", String(report.attendanceDayCount), "Tổng giờ", MinuteFormatter.formatDurationColon(report.totalMinutes)].map(csvEscape).joined(separator: ","))
        lines.append(["Tổng lương (đ)", String(report.totalPayrollVND), "Đã trả (đ)", String(report.totalPaidVND), "Còn lại (đ)", String(report.outstandingVND)].map(csvEscape).joined(separator: ","))
        lines.append("")
        lines.append(["Họ và tên", "Năm sinh / CCCD", "Mã máy", "Site", "Số ngày công", "Tổng giờ", "Tổng lương (đ)", "Đã trả (đ)", "Còn lại (đ)", "Thiếu giờ"].map(csvEscape).joined(separator: ","))

        for r in report.workerRows {
            let cols = [
                r.worker.fullName,
                r.worker.displayIdentifier ?? "",
                r.equipmentCodes.joined(separator: ", "),
                r.siteNames.joined(separator: ", "),
                String(r.attendanceDayCount),
                MinuteFormatter.formatDurationColon(r.totalMinutes),
                String(r.totalPayrollVND),
                String(r.totalPaidVND),
                String(r.outstandingVND),
                r.hasIncompleteAttendance ? "Cần kiểm tra" : "OK"
            ]
            lines.append(cols.map(csvEscape).joined(separator: ","))
        }

        let bom = "\u{FEFF}"
        return Data((bom + lines.joined(separator: "\r\n")).utf8)
    }

    /// Exports a genuine multi-sheet OOXML `.xlsx` workbook (zero third-party dependencies).
    public static func exportWeeklyXLSX(payrolls: [WeeklyWorkerPayroll], weekStart: WorkDate) -> Data {
        let cycleStart = weekStart
        let days = cycleStart.cycleDays()
        let cycleEnd = days.last ?? cycleStart.cycleEnd

        var rows: [[XLSXCellValue]] = []
        rows.append([.string("BÁO CÁO CHẤM CÔNG & LƯƠNG KỲ (\(cycleStart.displayDDMMYYYY) – \(cycleEnd.displayDDMMYYYY))")])

        let totalMin = payrolls.reduce(0) { $0 + $1.totalMinutes }
        let totalWage = payrolls.reduce(0) { $0 + $1.totalWageVND }
        let totalPaid = payrolls.reduce(0) { $0 + $1.totalPaidVND }
        let totalOut = payrolls.reduce(0) { $0 + $1.outstandingVND }
        rows.append([
            .string("Tổng nhân công"), .number(Double(payrolls.count)),
            .string("Tổng giờ"), .string(MinuteFormatter.formatDurationColon(totalMin)),
            .string("Tổng lương"), .number(Double(totalWage)),
            .string("Đã trả"), .number(Double(totalPaid)),
            .string("Còn lại"), .number(Double(totalOut))
        ])
        rows.append([])

        var header: [XLSXCellValue] = [.string("Họ và tên"), .string("Năm sinh / CCCD"), .string("Mã máy"), .string("Site")]
        for d in days { header.append(.string("\(d.weekdayVietnamese) \(d.displayDDMM)")) }
        for d in days { header.append(.string("Giờ \(d.shortWeekdayVietnamese)")) }
        for d in days { header.append(.string("Lương \(d.shortWeekdayVietnamese)")) }
        header.append(contentsOf: [
            .string("Tổng giờ"),
            .string("Lương tuần (đ)"),
            .string("Đã trả (đ)"),
            .string("Còn lại (đ)"),
            .string("Trạng thái"),
            .string("Kiểm tra")
        ])
        rows.append(header)

        for p in payrolls {
            var r: [XLSXCellValue] = [
                .string(p.worker.fullName),
                .string(p.worker.displayIdentifier ?? ""),
                .string(p.equipmentCodesUsed.joined(separator: ", ")),
                .string(p.siteNamesUsed.joined(separator: ", "))
            ]
            for d in p.dailySummaries {
                r.append(.string(SessionTextParser.formatSessions(d.sessions)))
            }
            for d in p.dailySummaries {
                r.append(.string(d.totalCompletedMinutes > 0 ? MinuteFormatter.formatDurationColon(d.totalCompletedMinutes) : ""))
            }
            for d in p.dailySummaries {
                r.append(d.dailyWageVND > 0 ? .number(Double(d.dailyWageVND)) : .string(""))
            }
            r.append(contentsOf: [
                .string(MinuteFormatter.formatDurationColon(p.totalMinutes)),
                .number(Double(p.totalWageVND)),
                .number(Double(p.totalPaidVND)),
                .number(Double(p.outstandingVND)),
                .string(paymentStatusVietnamese(p.status)),
                .string(p.hasIncompleteAttendance ? p.incompleteWarnings.joined(separator: "; ") : "OK")
            ])
            rows.append(r)
        }

        return SimpleXLSXWriter.buildWorkbook(sheets: [
            (name: "BaoCaoTuan", rows: rows)
        ])
    }

    public static func exportPeriodReportXLSX(report: ReportSummary) -> Data {
        var summaryRows: [[XLSXCellValue]] = [
            [.string("BÁO CÁO CHẤM CÔNG & CHI PHÍ LƯƠNG")],
            [.string("Kỳ báo cáo"), .string("\(report.query.startDate.displayDDMMYYYY) – \(report.query.endDate.displayDDMMYYYY)")],
            [.string("Số nhân công"), .number(Double(report.uniqueWorkerCount)), .string("Số ngày công"), .number(Double(report.attendanceDayCount))],
            [.string("Tổng giờ làm"), .string(MinuteFormatter.formatDurationColon(report.totalMinutes)), .string("Tổng chi phí lương (đ)"), .number(Double(report.totalPayrollVND))],
            [.string("Đã thanh toán (đ)"), .number(Double(report.totalPaidVND)), .string("Còn phải trả (đ)"), .number(Double(report.outstandingVND))],
            [],
            [.string("Họ và tên"), .string("Năm sinh / CCCD"), .string("Mã máy"), .string("Site"), .string("Ngày công"), .string("Tổng giờ"), .string("Tổng lương (đ)"), .string("Đã trả (đ)"), .string("Còn lại (đ)"), .string("Cảnh báo")]
        ]

        for row in report.workerRows {
            summaryRows.append([
                .string(row.worker.fullName),
                .string(row.worker.displayIdentifier ?? ""),
                .string(row.equipmentCodes.joined(separator: ", ")),
                .string(row.siteNames.joined(separator: ", ")),
                .number(Double(row.attendanceDayCount)),
                .string(MinuteFormatter.formatDurationColon(row.totalMinutes)),
                .number(Double(row.totalPayrollVND)),
                .number(Double(row.totalPaidVND)),
                .number(Double(row.outstandingVND)),
                .string(row.hasIncompleteAttendance ? "Thiếu giờ" : "OK")
            ])
        }

        var seriesRows: [[XLSXCellValue]] = [
            [.string("PHÂN TÍCH THEO THỜI GIAN")],
            [.string("Giai đoạn"), .string("Từ ngày"), .string("Đến ngày"), .string("Nhân công"), .string("Ngày công"), .string("Tổng giờ"), .string("Chi phí lương (đ)")]
        ]
        for bucket in report.timeSeries {
            seriesRows.append([
                .string(bucket.label),
                .string(bucket.startDate.displayDDMMYYYY),
                .string(bucket.endDate.displayDDMMYYYY),
                .number(Double(bucket.uniqueWorkerCount)),
                .number(Double(bucket.attendanceDayCount)),
                .string(MinuteFormatter.formatDurationColon(bucket.totalMinutes)),
                .number(Double(bucket.totalPayrollVND))
            ])
        }

        return SimpleXLSXWriter.buildWorkbook(sheets: [
            (name: "TongHop", rows: summaryRows),
            (name: "TheoThoiGian", rows: seriesRows)
        ])
    }

    public static func paymentStatusVietnamese(_ status: WeeklyPaymentStatus) -> String {
        switch status {
        case .zero: return "Không phát sinh"
        case .unpaid: return "Chưa trả"
        case .partial: return "Trả một phần"
        case .paid: return "Đã trả đủ"
        case .overpaidAdjustment: return "Cần điều chỉnh (trả dư)"
        }
    }

    private static func csvEscape(_ raw: String) -> String {
        if raw.contains(",") || raw.contains("\"") || raw.contains("\n") || raw.contains("\r") {
            return "\"" + raw.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return raw
    }
}

// MARK: - Private Runtime XLSX Importer (Compatible with Owner's Weekly Attendance Format)

public struct XLSXImportReport: Sendable, Equatable {
    public let weekStart: WorkDate
    public let importedWorkersCount: Int
    public let importedSessionsCount: Int
    public let incompleteSessionsCount: Int
    public let warnings: [String]
}

public enum XLSXImporterError: LocalizedError, Sendable {
    case invalidArchive
    case sheetNotFound
    case weekStartMissing

    public var errorDescription: String? {
        switch self {
        case .invalidArchive: return "Không thể đọc tệp Excel (.xlsx)."
        case .sheetNotFound: return "Không tìm thấy trang tính chấm công trong tệp."
        case .weekStartMissing: return "Không xác định được ngày bắt đầu tuần trong tệp Excel."
        }
    }
}

public enum WeeklyXLSXImporter {
    /// Imports a private weekly `.xlsx` attendance file (e.g., owner's existing workbook layout)
    /// into `DatabaseSnapshot` at runtime. Preserves incomplete records like "17h" or "18h50"
    /// without fabricating missing times.
    public static func importWeeklyWorkbook(
        data: Data,
        into db: inout DatabaseSnapshot,
        fallbackWeekStart: WorkDate? = nil,
        now: Date = Date()
    ) throws -> XLSXImportReport {
        let entries = try SimpleZIPReader.extractAll(from: data)
        let sharedStrings: [String]
        if let ssData = entries["xl/sharedStrings.xml"] {
            sharedStrings = XLSXSharedStringsParser.parse(ssData)
        } else {
            sharedStrings = []
        }

        guard let sheetData = entries["xl/worksheets/sheet1.xml"] else {
            throw XLSXImporterError.sheetNotFound
        }

        let grid = XLSXSheetParser.parse(sheetData, sharedStrings: sharedStrings)

        // Detect weekStart from B2 (Excel serial number or dd/MM/yyyy string)
        let detectedWeekStart: WorkDate
        if let b2 = grid["B2"], let parsed = parseExcelDate(b2) {
            detectedWeekStart = parsed.weekStartMonday()
        } else if let fallback = fallbackWeekStart {
            detectedWeekStart = fallback.weekStartMonday()
        } else {
            throw XLSXImporterError.weekStartMissing
        }

        // Detect header row containing "Họ và tên" (default row 5, data starts row 7)
        let maxRow = grid.keys.compactMap { rowNumber(from: $0) }.max() ?? 0
        var headerRow = 5
        if maxRow >= 1 {
            for r in 1...min(maxRow, 15) {
                if let val = grid["A\(r)"], VietnameseSearch.fold(val).contains("ho va ten") {
                    headerRow = r
                    break
                }
            }
        }

        // Determine if column B is "Năm sinh" or "Mã máy"
        let colBHeader = VietnameseSearch.fold(grid["B\(headerRow)"] ?? "")
        let hasBirthYearColumn = colBHeader.contains("nam sinh")
        let equipmentCol = hasBirthYearColumn ? "C" : "B"
        let dayCols = hasBirthYearColumn
            ? ["D", "E", "F", "G", "H", "I", "J"]
            : ["C", "D", "E", "F", "G", "H", "I"]

        // Find first data row after header (skipping date subtitle row if A is empty)
        var startRow = headerRow + 1
        if (grid["A\(startRow)"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            startRow += 1
        }

        let weekDays = detectedWeekStart.weekDays()
        var importedWorkers = 0
        var importedSessions = 0
        var incompleteSessions = 0
        var warnings: [String] = []

        for r in startRow...max(startRow, maxRow) {
            let rawName = (grid["A\(r)"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if rawName.isEmpty { continue }

            let birthYear: Int? = hasBirthYearColumn ? Int((grid["B\(r)"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) : nil
            let rawEq = (grid["\(equipmentCol)\(r)"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            // Match existing worker by folded name (+ birthYear if provided) or create new
            let worker: Worker
            if let existing = db.workers.first(where: {
                !$0.isDeleted &&
                VietnameseSearch.fold($0.fullName) == VietnameseSearch.fold(rawName) &&
                (birthYear == nil || $0.birthYear == nil || $0.birthYear == birthYear)
            }) {
                worker = existing
            } else {
                let res = try AttendanceService.createWorker(
                    in: &db,
                    fullName: rawName,
                    birthYear: birthYear,
                    now: now,
                    source: .xlsxImport
                )
                worker = res.worker
                importedWorkers += 1
            }

            var equipmentId: UUID? = nil
            if !rawEq.isEmpty {
                equipmentId = try AttendanceService.findOrCreateEquipment(in: &db, code: rawEq, now: now, source: .xlsxImport).id
            } else {
                warnings.append("Dòng \(r) (\(rawName)): thiếu mã máy.")
            }

            for (dayIndex, colLetter) in dayCols.enumerated() where dayIndex < weekDays.count {
                let cellText = (grid["\(colLetter)\(r)"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if cellText.isEmpty { continue }

                let workDate = weekDays[dayIndex]
                let parsed = SessionTextParser.parse(cellText)
                if !parsed.errors.isEmpty {
                    // Preserve unparseable raw text as an incomplete session with warning instead of dropping!
                    let inc = AttendanceSession(
                        workerId: worker.id,
                        workDate: workDate,
                        startMinute: nil,
                        endMinute: nil,
                        state: .incomplete,
                        equipmentId: equipmentId,
                        rawInputText: cellText,
                        validationIssue: parsed.errors.joined(separator: "; "),
                        source: .xlsxImport,
                        createdAt: now,
                        updatedAt: now,
                        revision: 1
                    )
                    db.sessions.append(inc)
                    importedSessions += 1
                    incompleteSessions += 1
                    warnings.append("\(rawName) (\(workDate.displayDDMM)): \(parsed.errors.joined(separator: "; "))")
                } else {
                    let saved = try AttendanceService.saveDaySessionsFromText(
                        in: &db,
                        workerId: worker.id,
                        workDate: workDate,
                        text: cellText,
                        equipmentId: equipmentId,
                        allowIncomplete: true,
                        now: now,
                        source: .xlsxImport
                    )
                    importedSessions += saved.count
                    let incCount = saved.filter { $0.state == .incomplete }.count
                    incompleteSessions += incCount
                    if incCount > 0 {
                        warnings.append("\(rawName) (\(workDate.displayDDMM)): ghi nhận thiếu mốc giờ \"\(cellText)\" (giữ nguyên để bổ sung sau).")
                    }
                }
            }
        }

        return XLSXImportReport(
            weekStart: detectedWeekStart,
            importedWorkersCount: importedWorkers,
            importedSessionsCount: importedSessions,
            incompleteSessionsCount: incompleteSessions,
            warnings: warnings
        )
    }

    private static func rowNumber(from cellRef: String) -> Int? {
        let digits = cellRef.drop(while: { $0.isLetter })
        return Int(digits)
    }

    private static func parseExcelDate(_ raw: String) -> WorkDate? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let iso = WorkDate(isoString: trimmed) { return iso }
        // Excel serial date (days since 1899-12-30)
        if let serial = Double(trimmed), serial > 20000 && serial < 100000 {
            let days = Int(serial.rounded(.towardZero))
            let base = WorkDate(year: 1899, month: 12, day: 30)
            return base.addingDays(days)
        }
        // dd/MM/yyyy
        let parts = trimmed.split(separator: "/")
        if parts.count == 3, let d = Int(parts[0]), let m = Int(parts[1]), let y = Int(parts[2]) {
            return WorkDate(isoString: String(format: "%04d-%02d-%02d", y, m, d))
        }
        return nil
    }
}

// MARK: - Minimal Pure-Swift OOXML XLSX Writer & ZIP Reader (Zero Third-Party Dependencies)

public enum XLSXCellValue: Sendable {
    case string(String)
    case number(Double)
}

enum SimpleXLSXWriter {
    static func buildWorkbook(sheets: [(name: String, rows: [[XLSXCellValue]])]) -> Data {
        var files: [(path: String, data: Data)] = []

        var sheetContentTypes = ""
        var workbookSheetsXML = ""
        var workbookRelsXML = ""

        for (index, sheet) in sheets.enumerated() {
            let i = index + 1
            let safeName = xmlEscape(String(sheet.name.prefix(31)))
            sheetContentTypes += "<Override PartName=\"/xl/worksheets/sheet\(i).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
            workbookSheetsXML += "<sheet name=\"\(safeName)\" sheetId=\"\(i)\" r:id=\"rId\(i)\"/>"
            workbookRelsXML += "<Relationship Id=\"rId\(i)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(i).xml\"/>"

            let sheetXML = buildSheetXML(rows: sheet.rows)
            files.append(("xl/worksheets/sheet\(i).xml", Data(sheetXML.utf8)))
        }

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          \(sheetContentTypes)
        </Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets>\(workbookSheetsXML)</sheets>
        </workbook>
        """
        let wbRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          \(workbookRelsXML)
        </Relationships>
        """

        files.insert(("[Content_Types].xml", Data(contentTypes.utf8)), at: 0)
        files.insert(("_rels/.rels", Data(rootRels.utf8)), at: 1)
        files.insert(("xl/workbook.xml", Data(workbook.utf8)), at: 2)
        files.insert(("xl/_rels/workbook.xml.rels", Data(wbRels.utf8)), at: 3)

        return SimpleZIPWriter.archive(files: files)
    }

    private static func buildSheetXML(rows: [[XLSXCellValue]]) -> String {
        var body = ""
        for (rIdx, row) in rows.enumerated() {
            let rowNum = rIdx + 1
            if row.isEmpty { continue }
            body += "<row r=\"\(rowNum)\">"
            for (cIdx, val) in row.enumerated() {
                let ref = "\(columnLetters(cIdx))\(rowNum)"
                switch val {
                case .string(let s):
                    if !s.isEmpty {
                        body += "<c r=\"\(ref)\" t=\"inlineStr\"><is><t>\(xmlEscape(s))</t></is></c>"
                    }
                case .number(let n):
                    if n.rounded() == n {
                        body += "<c r=\"\(ref)\"><v>\(Int64(n))</v></c>"
                    } else {
                        body += "<c r=\"\(ref)\"><v>\(n)</v></c>"
                    }
                }
            }
            body += "</row>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>\(body)</sheetData>
        </worksheet>
        """
    }

    private static func columnLetters(_ index: Int) -> String {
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
}

enum SimpleZIPWriter {
    static func archive(files: [(path: String, data: Data)]) -> Data {
        var output = Data()
        var centralDir = Data()

        for file in files {
            let nameData = Data(file.path.utf8)
            let rawData = file.data
            let crc = rawData.withUnsafeBytes { ptr -> UInt32 in
                guard let base = ptr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                return UInt32(zlib.crc32(0, base, uInt(rawData.count)))
            }
            let compressed = rawDeflate(rawData) ?? rawData
            let method: UInt16 = (compressed.count < rawData.count) ? 8 : 0
            let payload = (method == 8) ? compressed : rawData
            let localOffset = UInt32(output.count)

            // Local file header
            output.appendLE(UInt32(0x04034b50))
            output.appendLE(UInt16(20)) // version needed
            output.appendLE(UInt16(0x0800)) // UTF-8 flag
            output.appendLE(method)
            output.appendLE(UInt16(0)) // mod time
            output.appendLE(UInt16(0)) // mod date
            output.appendLE(crc)
            output.appendLE(UInt32(payload.count))
            output.appendLE(UInt32(rawData.count))
            output.appendLE(UInt16(nameData.count))
            output.appendLE(UInt16(0)) // extra len
            output.append(nameData)
            output.append(payload)

            // Central directory entry
            centralDir.appendLE(UInt32(0x02014b50))
            centralDir.appendLE(UInt16(20)) // version made by
            centralDir.appendLE(UInt16(20)) // version needed
            centralDir.appendLE(UInt16(0x0800)) // UTF-8 flag
            centralDir.appendLE(method)
            centralDir.appendLE(UInt16(0))
            centralDir.appendLE(UInt16(0))
            centralDir.appendLE(crc)
            centralDir.appendLE(UInt32(payload.count))
            centralDir.appendLE(UInt32(rawData.count))
            centralDir.appendLE(UInt16(nameData.count))
            centralDir.appendLE(UInt16(0)) // extra
            centralDir.appendLE(UInt16(0)) // comment
            centralDir.appendLE(UInt16(0)) // disk
            centralDir.appendLE(UInt16(0)) // internal attr
            centralDir.appendLE(UInt32(0)) // external attr
            centralDir.appendLE(localOffset)
            centralDir.append(nameData)
        }

        let cdOffset = UInt32(output.count)
        output.append(centralDir)

        // End of central directory
        output.appendLE(UInt32(0x06054b50))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(0))
        output.appendLE(UInt16(files.count))
        output.appendLE(UInt16(files.count))
        output.appendLE(UInt32(centralDir.count))
        output.appendLE(cdOffset)
        output.appendLE(UInt16(0))

        return output
    }

    private static func rawDeflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(count: max(64, data.count + 64))
        var status: Int32 = Z_OK
        data.withUnsafeBytes { srcPtr in
            stream.next_in = UnsafeMutablePointer(mutating: srcPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            repeat {
                if Int(stream.total_out) >= output.count {
                    output.count += max(1024, data.count / 2)
                }
                let outCount = output.count
                output.withUnsafeMutableBytes { dstPtr in
                    let base = dstPtr.bindMemory(to: Bytef.self).baseAddress!
                    stream.next_out = base.advanced(by: Int(stream.total_out))
                    stream.avail_out = uInt(outCount - Int(stream.total_out))
                    status = deflate(&stream, Z_FINISH)
                }
            } while status == Z_OK
        }
        guard status == Z_STREAM_END else { return nil }
        output.count = Int(stream.total_out)
        return output
    }
}

enum SimpleZIPReader {
    static func extractAll(from data: Data) throws -> [String: Data] {
        guard data.count >= 22 else { throw XLSXImporterError.invalidArchive }
        // Find End of Central Directory (0x06054b50) scanning backward
        var eocdPos: Int? = nil
        let minPos = max(0, data.count - 65557)
        var pos = data.count - 22
        while pos >= minPos {
            if data.readLE32(at: pos) == 0x06054b50 {
                eocdPos = pos
                break
            }
            pos -= 1
        }
        guard let eocd = eocdPos else { throw XLSXImporterError.invalidArchive }
        let entryCount = Int(data.readLE16(at: eocd + 10))
        let cdOffset = Int(data.readLE32(at: eocd + 16))
        guard cdOffset >= 0 && cdOffset < data.count else { throw XLSXImporterError.invalidArchive }

        var result: [String: Data] = [:]
        var cursor = cdOffset

        for _ in 0..<entryCount {
            guard cursor + 46 <= data.count, data.readLE32(at: cursor) == 0x02014b50 else {
                throw XLSXImporterError.invalidArchive
            }
            let method = data.readLE16(at: cursor + 10)
            let compSize = Int(data.readLE32(at: cursor + 20))
            let uncompSize = Int(data.readLE32(at: cursor + 24))
            let nameLen = Int(data.readLE16(at: cursor + 28))
            let extraLen = Int(data.readLE16(at: cursor + 30))
            let commentLen = Int(data.readLE16(at: cursor + 32))
            let localHeaderOffset = Int(data.readLE32(at: cursor + 42))

            let nameRange = (cursor + 46)..<(cursor + 46 + nameLen)
            guard nameRange.upperBound <= data.count,
                  let name = String(data: data.subdata(in: nameRange), encoding: .utf8) else {
                throw XLSXImporterError.invalidArchive
            }
            cursor = nameRange.upperBound + extraLen + commentLen

            guard localHeaderOffset + 30 <= data.count,
                  data.readLE32(at: localHeaderOffset) == 0x04034b50 else {
                continue
            }
            let localNameLen = Int(data.readLE16(at: localHeaderOffset + 26))
            let localExtraLen = Int(data.readLE16(at: localHeaderOffset + 28))
            let payloadStart = localHeaderOffset + 30 + localNameLen + localExtraLen
            let payloadEnd = payloadStart + compSize
            guard payloadEnd <= data.count else { continue }

            let payload = data.subdata(in: payloadStart..<payloadEnd)
            if method == 0 {
                result[name] = payload
            } else if method == 8 {
                if let inflated = rawInflate(payload, expectedSize: uncompSize) {
                    result[name] = inflated
                }
            }
        }
        return result
    }

    private static func rawInflate(_ data: Data, expectedSize: Int) -> Data? {
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data(count: max(expectedSize, 256))
        var status: Int32 = Z_OK
        data.withUnsafeBytes { srcPtr in
            stream.next_in = UnsafeMutablePointer(mutating: srcPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(data.count)
            repeat {
                if Int(stream.total_out) >= output.count {
                    output.count += max(1024, expectedSize / 2)
                }
                let outCount = output.count
                output.withUnsafeMutableBytes { dstPtr in
                    let base = dstPtr.bindMemory(to: Bytef.self).baseAddress!
                    stream.next_out = base.advanced(by: Int(stream.total_out))
                    stream.avail_out = uInt(outCount - Int(stream.total_out))
                    status = inflate(&stream, Z_NO_FLUSH)
                }
            } while status == Z_OK
        }
        guard status == Z_STREAM_END || status == Z_OK else { return nil }
        output.count = Int(stream.total_out)
        return output
    }
}

private final class XLSXSharedStringsParser: NSObject, XMLParserDelegate {
    private var strings: [String] = []
    private var inSI = false
    private var inT = false
    private var current = ""

    static func parse(_ data: Data) -> [String] {
        let delegate = XLSXSharedStringsParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.strings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "si" {
            inSI = true
            current = ""
        } else if elementName == "t" && inSI {
            inT = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inSI && inT {
            current += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "t" {
            inT = false
        } else if elementName == "si" {
            inSI = false
            strings.append(current)
        }
    }
}

private final class XLSXSheetParser: NSObject, XMLParserDelegate {
    private let sharedStrings: [String]
    private var cells: [String: String] = [:]
    private var currentRef: String?
    private var currentType: String?
    private var capturingValue = false
    private var buffer = ""

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
    }

    static func parse(_ data: Data, sharedStrings: [String]) -> [String: String] {
        let delegate = XLSXSheetParser(sharedStrings: sharedStrings)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.cells
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if elementName == "c" {
            currentRef = attributeDict["r"]
            currentType = attributeDict["t"]
            buffer = ""
        } else if elementName == "v" || elementName == "t" {
            capturingValue = true
            buffer = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if capturingValue {
            buffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "v" || elementName == "t" {
            capturingValue = false
            guard let ref = currentRef else { return }
            if currentType == "s", let idx = Int(buffer.trimmingCharacters(in: .whitespacesAndNewlines)), idx >= 0, idx < sharedStrings.count {
                cells[ref] = sharedStrings[idx]
            } else {
                cells[ref] = buffer
            }
        } else if elementName == "c" {
            currentRef = nil
            currentType = nil
        }
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    func readLE16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readLE32(at offset: Int) -> UInt32 {
        UInt32(self[offset]) |
        (UInt32(self[offset + 1]) << 8) |
        (UInt32(self[offset + 2]) << 16) |
        (UInt32(self[offset + 3]) << 24)
    }
}
