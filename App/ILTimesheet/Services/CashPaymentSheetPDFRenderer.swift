import Foundation
import UIKit
import ILTimesheetCore

/// Native A4 Landscape print-ready Vietnamese PDF renderer for `CashPaymentSheetDocument`.
/// Uses `UIGraphicsPDFRenderer` with embedded native iOS Vietnamese fonts, crisp table borders,
/// automatic row height for long names, zero split rows across pages, repeated headers on every
/// page, wide handwritten signature column, and kept-together confirmation + signature footer.
enum CashPaymentSheetPDFRenderer {
    // A4 Landscape in points (297mm x 210mm at 72 dpi)
    private static let pageRect = CGRect(x: 0, y: 0, width: 841.89, height: 595.28)
    private static let marginX: CGFloat = 24
    private static let marginTop: CGFloat = 24
    private static let marginBottom: CGFloat = 28
    private static var contentWidth: CGFloat { pageRect.width - marginX * 2 }

    static func render(sheet: CashPaymentSheetDocument) -> Data {
        let columns = buildColumns(for: sheet)
        let titleFont = UIFont.systemFont(ofSize: 15, weight: .bold)
        let metaFont = UIFont.systemFont(ofSize: 9.5, weight: .regular)
        let metaBoldFont = UIFont.systemFont(ofSize: 9.5, weight: .semibold)
        let headerFont = UIFont.systemFont(ofSize: sheet.hasPriorPayments ? 7.8 : 8.4, weight: .bold)
        let cellFont = UIFont.systemFont(ofSize: sheet.hasPriorPayments ? 8.2 : 8.8, weight: .regular)
        let cellBoldFont = UIFont.systemFont(ofSize: sheet.hasPriorPayments ? 8.2 : 8.8, weight: .bold)
        let italicFont = UIFont.italicSystemFont(ofSize: 9.0)
        let sigTitleFont = UIFont.systemFont(ofSize: 9.5, weight: .bold)
        let sigSubFont = UIFont.italicSystemFont(ofSize: 8.5)
        let pageNumFont = UIFont.systemFont(ofSize: 8.0, weight: .regular)

        let inkPrimary = UIColor(red: 0.06, green: 0.09, blue: 0.16, alpha: 1.0)
        let inkMuted = UIColor(red: 0.39, green: 0.45, blue: 0.55, alpha: 1.0)
        let borderColor = UIColor(red: 0.45, green: 0.52, blue: 0.62, alpha: 1.0)
        let headerFill = UIColor(red: 0.93, green: 0.96, blue: 1.0, alpha: 1.0)
        let totalFill = UIColor(red: 0.95, green: 0.97, blue: 0.99, alpha: 1.0)
        let zebraFill = UIColor(red: 0.985, green: 0.99, blue: 0.995, alpha: 1.0)

        // Pre-paginate rows so we know exact total page count (`Trang X / Y`)
        let firstPageHeaderHeight: CGFloat = 58
        let continuationHeaderHeight: CGFloat = 24
        let tableHeaderHeight: CGFloat = 30
        let totalRowHeight: CGFloat = 25
        let footerBlockHeight: CGFloat = 104
        let maxY = pageRect.height - marginBottom - 12

        let nameColWidth = columns[1].width - 6
        let idColWidth = columns[2].width - 6
        let rowHeights: [CGFloat] = sheet.rows.map { row in
            let nameRect = (row.displayName as NSString).boundingRect(
                with: CGSize(width: nameColWidth, height: 100),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: cellFont],
                context: nil
            )
            let idRect = row.cccdDisplay.isEmpty ? .zero : (row.cccdDisplay as NSString).boundingRect(
                with: CGSize(width: idColWidth, height: 100),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: cellFont],
                context: nil
            )
            return max(26, ceil(max(nameRect.height, idRect.height)) + 10)
        }

        struct PagePlan {
            let rowIndices: [Int]
            let includeTotalRow: Bool
            let includeFooter: Bool
        }

        var pages: [PagePlan] = []
        var cursorIdx = 0
        var pageNum = 0

        while cursorIdx < sheet.rows.count || pages.isEmpty {
            let headerH = (pageNum == 0) ? firstPageHeaderHeight : continuationHeaderHeight
            var y = marginTop + headerH + tableHeaderHeight
            var indices: [Int] = []

            while cursorIdx < sheet.rows.count {
                let h = rowHeights[cursorIdx]
                if y + h <= maxY || indices.isEmpty {
                    indices.append(cursorIdx)
                    y += h
                    cursorIdx += 1
                } else {
                    break
                }
            }

            let isLastRows = (cursorIdx >= sheet.rows.count)
            if isLastRows {
                if y + totalRowHeight + footerBlockHeight <= maxY {
                    pages.append(PagePlan(rowIndices: indices, includeTotalRow: true, includeFooter: true))
                } else if y + totalRowHeight <= maxY {
                    pages.append(PagePlan(rowIndices: indices, includeTotalRow: true, includeFooter: false))
                    pages.append(PagePlan(rowIndices: [], includeTotalRow: false, includeFooter: true))
                } else {
                    pages.append(PagePlan(rowIndices: indices, includeTotalRow: false, includeFooter: false))
                    pages.append(PagePlan(rowIndices: [], includeTotalRow: true, includeFooter: true))
                }
                break
            } else {
                pages.append(PagePlan(rowIndices: indices, includeTotalRow: false, includeFooter: false))
            }
            pageNum += 1
        }

        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        return renderer.pdfData { ctx in
            let totalPages = pages.count
            for (pIdx, plan) in pages.enumerated() {
                ctx.beginPage()
                let cg = ctx.cgContext
                var y = marginTop

                if pIdx == 0 {
                    drawCenteredText("BẢNG THANH TOÁN TIỀN CÔNG", in: CGRect(x: marginX, y: y, width: contentWidth, height: 22), font: titleFont, color: inkPrimary)
                    y += 24

                    let meta1 = "Site: \(sheet.siteName)   •   Kỳ lương: \(sheet.cycleStart.displayDDMMYYYY) – \(sheet.cycleEnd.displayDDMMYYYY)"
                    drawCenteredText(meta1, in: CGRect(x: marginX, y: y, width: contentWidth, height: 14), font: metaBoldFont, color: inkPrimary)
                    y += 15

                    let meta2 = "Ngày chi tiền: \(sheet.payday.displayDDMMYYYY)   •   Số nhân công: \(sheet.totalWorkers) người   •   Đơn vị tính: VNĐ"
                    drawCenteredText(meta2, in: CGRect(x: marginX, y: y, width: contentWidth, height: 14), font: metaFont, color: inkMuted)
                    y += 19
                } else {
                    let contTitle = "BẢNG THANH TOÁN TIỀN CÔNG — Site \(sheet.siteName) (\(sheet.cycleStart.displayDDMM)–\(sheet.cycleEnd.displayDDMMYYYY))"
                    drawText(contTitle, in: CGRect(x: marginX, y: y, width: contentWidth, height: 16), font: metaBoldFont, color: inkMuted, alignment: .left)
                    y += continuationHeaderHeight
                }

                // Draw Table Header whenever this page has worker rows or the totals row
                if !plan.rowIndices.isEmpty || plan.includeTotalRow {
                    var x = marginX
                    for col in columns {
                        let rect = CGRect(x: x, y: y, width: col.width, height: tableHeaderHeight)
                        cg.setFillColor(headerFill.cgColor)
                        cg.fill(rect)
                        cg.setStrokeColor(borderColor.cgColor)
                        cg.setLineWidth(0.75)
                        cg.stroke(rect)
                        drawText(col.title, in: rect.insetBy(dx: 2, dy: 2), font: headerFont, color: inkPrimary, alignment: .center, verticalCenter: true)
                        x += col.width
                    }
                    y += tableHeaderHeight
                }

                // Draw Worker Rows (never split across pages)
                for (rowPos, rowIdx) in plan.rowIndices.enumerated() {
                    let row = sheet.rows[rowIdx]
                    let h = rowHeights[rowIdx]
                    var x = marginX
                    let fill = (rowPos % 2 == 1) ? zebraFill : UIColor.white

                    var values: [(String, NSTextAlignment, UIFont)] = [
                        ("\(row.index)", .center, cellFont),
                        (row.displayName, .left, cellFont),
                        (row.cccdDisplay, .center, cellFont)
                    ]
                    for mins in row.dailyCompletedMinutes {
                        values.append((CashPaymentSheetBuilder.formatCompactDuration(mins), .center, cellFont))
                    }
                    values.append((CashPaymentSheetBuilder.formatCompactDuration(row.totalMinutes), .center, cellBoldFont))
                    if sheet.hasPriorPayments {
                        values.append((formatAmountNoSymbol(row.totalWageVND), .right, cellFont))
                        values.append((formatAmountNoSymbol(row.paidVND), .right, cellFont))
                    }
                    values.append((formatAmountNoSymbol(row.netPayableVND), .right, cellBoldFont))
                    values.append(("", .center, cellFont)) // Ký nhận

                    for (cIdx, col) in columns.enumerated() {
                        let rect = CGRect(x: x, y: y, width: col.width, height: h)
                        cg.setFillColor(fill.cgColor)
                        cg.fill(rect)
                        cg.setStrokeColor(borderColor.cgColor)
                        cg.setLineWidth(0.55)
                        cg.stroke(rect)
                        let (txt, align, fnt) = values[cIdx]
                        if !txt.isEmpty {
                            drawText(txt, in: rect.insetBy(dx: 3, dy: 2), font: fnt, color: inkPrimary, alignment: align, verticalCenter: true)
                        }
                        x += col.width
                    }
                    y += h
                }

                // Draw Totals Row
                if plan.includeTotalRow {
                    let totalHourColIdx = 3 + sheet.days.count
                    let mergedLeftWidth = columns[0..<totalHourColIdx].reduce(CGFloat(0)) { $0 + $1.width }
                    let labelRect = CGRect(x: marginX, y: y, width: mergedLeftWidth, height: totalRowHeight)
                    cg.setFillColor(totalFill.cgColor)
                    cg.fill(labelRect)
                    cg.setStrokeColor(borderColor.cgColor)
                    cg.setLineWidth(0.75)
                    cg.stroke(labelRect)
                    drawText("Tổng cộng (\(sheet.totalWorkers) nhân công)", in: labelRect.insetBy(dx: 6, dy: 2), font: cellBoldFont, color: inkPrimary, alignment: .left, verticalCenter: true)

                    var x = marginX + mergedLeftWidth
                    var totalCells: [(String, NSTextAlignment)] = [
                        (sheet.totalMinutes > 0 ? CashPaymentSheetBuilder.formatCompactDuration(sheet.totalMinutes) : "0h", .center)
                    ]
                    if sheet.hasPriorPayments {
                        totalCells.append((formatAmountNoSymbol(sheet.totalWageVND), .right))
                        totalCells.append((formatAmountNoSymbol(sheet.totalPaidVND), .right))
                    }
                    totalCells.append((formatAmountNoSymbol(sheet.totalNetPayableVND), .right))
                    totalCells.append(("", .center))

                    for (offset, cell) in totalCells.enumerated() {
                        let col = columns[totalHourColIdx + offset]
                        let rect = CGRect(x: x, y: y, width: col.width, height: totalRowHeight)
                        cg.setFillColor(totalFill.cgColor)
                        cg.fill(rect)
                        cg.setStrokeColor(borderColor.cgColor)
                        cg.setLineWidth(0.75)
                        cg.stroke(rect)
                        if !cell.0.isEmpty {
                            drawText(cell.0, in: rect.insetBy(dx: 3, dy: 2), font: cellBoldFont, color: inkPrimary, alignment: cell.1, verticalCenter: true)
                        }
                        x += col.width
                    }
                    y += totalRowHeight
                }

                // Draw Footer Confirmation + Signature Areas
                if plan.includeFooter {
                    y += 12
                    drawText(
                        CashPaymentSheetDocument.confirmationSentence,
                        in: CGRect(x: marginX, y: y, width: contentWidth, height: 15),
                        font: italicFont,
                        color: inkPrimary,
                        alignment: .left
                    )
                    y += 22

                    let half = contentWidth / 2
                    drawCenteredText("Người lập bảng", in: CGRect(x: marginX, y: y, width: half, height: 15), font: sigTitleFont, color: inkPrimary)
                    drawCenteredText("Người chi tiền", in: CGRect(x: marginX + half, y: y, width: half, height: 15), font: sigTitleFont, color: inkPrimary)
                    y += 15
                    drawCenteredText("(Ký, ghi rõ họ tên)", in: CGRect(x: marginX, y: y, width: half, height: 13), font: sigSubFont, color: inkMuted)
                    drawCenteredText("(Ký, ghi rõ họ tên)", in: CGRect(x: marginX + half, y: y, width: half, height: 13), font: sigSubFont, color: inkMuted)
                }

                // Page Number Footer
                let pageLabel = "Trang \(pIdx + 1) / \(totalPages)"
                drawText(pageLabel, in: CGRect(x: marginX, y: pageRect.height - marginBottom + 4, width: contentWidth, height: 12), font: pageNumFont, color: inkMuted, alignment: .right)
            }
        }
    }

    private struct ColumnSpec {
        let title: String
        let width: CGFloat
    }

    private static func buildColumns(for sheet: CashPaymentSheetDocument) -> [ColumnSpec] {
        // Total contentWidth = 793.89 pt (supports both 7-day regular and 8-day transitional cycles)
        let isEightDay = sheet.days.count >= 8
        if sheet.hasPriorPayments {
            let dayW: CGFloat = isEightDay ? 34 : 38
            var cols: [ColumnSpec] = [
                ColumnSpec(title: "STT", width: isEightDay ? 21 : 22),
                ColumnSpec(title: "Họ và tên", width: isEightDay ? 102 : 112),
                ColumnSpec(title: "CCCD", width: isEightDay ? 76 : 80)
            ]
            for d in sheet.days {
                cols.append(ColumnSpec(title: "\(d.shortWeekdayVietnamese)\n\(d.displayDDMM)", width: dayW))
            }
            cols.append(ColumnSpec(title: "Tổng giờ", width: isEightDay ? 42 : 44))
            cols.append(ColumnSpec(title: "Tổng lương", width: isEightDay ? 54 : 56))
            cols.append(ColumnSpec(title: "Đã trả", width: isEightDay ? 52 : 54))
            cols.append(ColumnSpec(title: "Thực nhận", width: isEightDay ? 56 : 58))
            let used = cols.reduce(CGFloat(0)) { $0 + $1.width }
            cols.append(ColumnSpec(title: "Ký nhận", width: max(72, contentWidth - used)))
            return cols
        } else {
            let dayW: CGFloat = isEightDay ? 40 : 44
            var cols: [ColumnSpec] = [
                ColumnSpec(title: "STT", width: isEightDay ? 24 : 26),
                ColumnSpec(title: "Họ và tên", width: isEightDay ? 122 : 134),
                ColumnSpec(title: "CCCD", width: isEightDay ? 82 : 86)
            ]
            for d in sheet.days {
                cols.append(ColumnSpec(title: "\(d.shortWeekdayVietnamese)\n\(d.displayDDMM)", width: dayW))
            }
            cols.append(ColumnSpec(title: "Tổng giờ", width: isEightDay ? 46 : 50))
            cols.append(ColumnSpec(title: "Thực nhận", width: isEightDay ? 68 : 72))
            let used = cols.reduce(CGFloat(0)) { $0 + $1.width }
            cols.append(ColumnSpec(title: "Ký nhận", width: max(84, contentWidth - used)))
            return cols
        }
    }

    private static func formatAmountNoSymbol(_ amount: Int) -> String {
        CurrencyFormatter.formatVND(amount, includeSymbol: false)
    }

    private static func drawCenteredText(_ text: String, in rect: CGRect, font: UIFont, color: UIColor) {
        drawText(text, in: rect, font: font, color: color, alignment: .center, verticalCenter: false)
    }

    private static func drawText(
        _ text: String,
        in rect: CGRect,
        font: UIFont,
        color: UIColor,
        alignment: NSTextAlignment,
        verticalCenter: Bool = false
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        var drawRect = rect
        if verticalCenter {
            let bounds = (text as NSString).boundingRect(
                with: CGSize(width: rect.width, height: rect.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs,
                context: nil
            )
            let dy = max(0, (rect.height - bounds.height) / 2.0)
            drawRect = CGRect(x: rect.minX, y: rect.minY + dy, width: rect.width, height: rect.height - dy)
        }
        (text as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
    }
}
