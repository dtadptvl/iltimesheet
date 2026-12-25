import XCTest

final class ILTimesheetUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testInteractiveDropdownsHistoricalIndependenceAndExactMinutePreservation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--synthetic-demo"]
        app.launch()

        // 1. Tap "+" FAB ("Vào ca mới")
        let addBtn = app.buttons["Vào ca mới"]
        XCTAssertTrue(addBtn.waitForExistence(timeout: 8), "Expected '+' FAB button")
        addBtn.tap()

        // 2. Switch Date inside Vào ca twice: Today (25/12) -> 24/12 -> 23/12 without dismissing form
        let prevDay = app.buttons["Ngày trước"]
        XCTAssertTrue(prevDay.waitForExistence(timeout: 5), "Expected editable date 'Ngày trước' button")
        prevDay.tap()
        usleep(350_000)
        prevDay.tap()
        usleep(350_000)

        // 3. Select Ca chiều (13:00-17:00)
        let afternoonBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ca chiều'")).firstMatch
        XCTAssertTrue(afternoonBtn.waitForExistence(timeout: 4))
        afternoonBtn.tap()
        usleep(350_000)

        // 4. Expand workers and select Lê Văn Cường · 1990 (currently ACTIVE today holding IL03!)
        let moreWorkers = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Xem thêm' AND label CONTAINS 'nhân công'")).firstMatch
        if moreWorkers.waitForExistence(timeout: 2) {
            moreWorkers.tap()
            usleep(350_000)
        }
        let activeTodayWorker = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lê Văn Cường' AND label CONTAINS 'Đang làm hôm nay'")).firstMatch
        scrollToElement(activeTodayWorker, in: app, maxSwipes: 10)
        XCTAssertTrue(activeTodayWorker.waitForExistence(timeout: 5), "Active-today worker must be selectable for historical date")
        XCTAssertTrue(activeTodayWorker.isEnabled)
        activeTodayWorker.tap()
        usleep(450_000)

        // 5. Select IL03 (currently held today — selectable for historical completed attendance!)
        var il03 = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'IL03'")).firstMatch
        if !il03.waitForExistence(timeout: 2) {
            let moreEq = app.buttons.matching(NSPredicate(format: "label CONTAINS 'mã máy'")).firstMatch
            scrollToElement(moreEq, in: app)
            if moreEq.exists {
                moreEq.tap()
                usleep(350_000)
            }
            il03 = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'IL03'")).firstMatch
        }
        scrollToElement(il03, in: app)
        XCTAssertTrue(il03.waitForExistence(timeout: 4), "Equipment held today must be selectable for historical date")
        il03.tap()
        usleep(350_000)

        // 6. Scroll to time dropdowns and ACTUALLY interact with Giờ vào dropdown (13:00 -> 13:15)
        let startDropdown = app.buttons["Giờ vào: 13:00"]
        scrollToElement(startDropdown, in: app)
        XCTAssertTrue(startDropdown.waitForExistence(timeout: 4), "Visible Giờ vào dropdown must exist")
        startDropdown.tap()
        usleep(550_000)

        let hour13 = app.buttons["13 giờ"]
        XCTAssertTrue(hour13.waitForExistence(timeout: 4), "Hour submenu '13 giờ' must appear")
        hour13.tap()
        usleep(500_000)

        let min1315 = app.buttons["13:15"]
        XCTAssertTrue(min1315.waitForExistence(timeout: 4), "5-minute option '13:15' must appear")
        min1315.tap()
        usleep(450_000)
        XCTAssertTrue(app.buttons["Giờ vào: 13:15"].waitForExistence(timeout: 4), "Giờ vào pill must visibly update to 13:15")

        // 7. ACTUALLY interact with Giờ ra dropdown: verify FIRST option is 'Đang làm', then select 17:15!
        let endDropdown = app.buttons["Giờ ra: 17:00"]
        scrollToElement(endDropdown, in: app)
        XCTAssertTrue(endDropdown.waitForExistence(timeout: 4), "Visible Giờ ra dropdown must exist")
        endDropdown.tap()
        usleep(550_000)

        let activeFirstOption = app.buttons["Đang làm"]
        XCTAssertTrue(activeFirstOption.waitForExistence(timeout: 4), "'Đang làm' MUST appear in Giờ ra dropdown")

        let hour17 = app.buttons["17 giờ"]
        XCTAssertTrue(hour17.waitForExistence(timeout: 4), "Hour submenu '17 giờ' must appear")
        hour17.tap()
        usleep(500_000)

        let min1715 = app.buttons["17:15"]
        XCTAssertTrue(min1715.waitForExistence(timeout: 4), "5-minute option '17:15' must appear")
        min1715.tap()
        usleep(450_000)
        XCTAssertTrue(app.buttons["Giờ ra: 17:15"].waitForExistence(timeout: 4), "Giờ ra pill must visibly update to 17:15")

        // 8. Save historical completed session on 23/12
        let saveBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lưu chấm công Ca chiều'")).firstMatch
        scrollToElement(saveBtn, in: app)
        XCTAssertTrue(saveBtn.waitForExistence(timeout: 4))
        saveBtn.tap()
        usleep(800_000)

        // 9. Verify Today (25/12) still has Lê Văn Cường active on IL03 untouched!
        XCTAssertTrue(app.staticTexts["Lê Văn Cường · 1990"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["IL03"].exists)

        // 10. Navigate to 23/12 on main Attendance tab and verify saved completed 13h15–17h15 (4h / 100.000 đ)
        let navPrev = app.buttons["Ngày hôm trước"]
        XCTAssertTrue(navPrev.waitForExistence(timeout: 4))
        navPrev.tap()
        usleep(500_000)
        navPrev.tap()
        usleep(700_000)

        XCTAssertTrue(app.staticTexts["Lê Văn Cường · 1990"].waitForExistence(timeout: 5))
        let dec23Interval = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '13h15'")).firstMatch
        XCTAssertTrue(dec23Interval.waitForExistence(timeout: 5), "23/12 must display saved 13h15–17h15 interval")
        usleep(700_000)

        // 11. Return to Hôm nay (25/12)
        let todayBtn = app.buttons["Hôm nay"]
        XCTAssertTrue(todayBtn.waitForExistence(timeout: 4))
        todayBtn.tap()
        usleep(700_000)

        // 12. Open Edit on Hoàng Văn Em · 1988 (existing completed 07:00–10:08 session!)
        let editHoang = app.buttons["Sửa chấm công Hoàng Văn Em"]
        scrollToElement(editHoang, in: app)
        XCTAssertTrue(editHoang.waitForExistence(timeout: 5))
        editHoang.tap()
        usleep(600_000)

        // 12a. Open Sửa phiên on 7h–10h08 -> verify exact 07:00 & 10:08 preserved, zero (5p) or overnight toggle!
        let editSingleBtn = app.buttons["Sửa phiên"].firstMatch
        XCTAssertTrue(editSingleBtn.waitForExistence(timeout: 5))
        editSingleBtn.tap()
        usleep(600_000)

        XCTAssertTrue(app.buttons["Giờ vào: 07:00"].waitForExistence(timeout: 4), "Exact start 07:00 must be shown")
        XCTAssertTrue(app.buttons["Giờ ra: 10:08"].waitForExistence(timeout: 4), "Exact end 10:08 must be preserved verbatim")
        XCTAssertFalse(app.switches.matching(NSPredicate(format: "label CONTAINS 'qua nửa đêm'")).firstMatch.exists, "Overnight toggle must be removed")
        XCTAssertFalse(app.buttons["Đổi (5p)"].exists, "Old Đổi (5p) lock must be removed")

        // Save without touching times -> verify exact 7h–10h08 stays intact
        app.buttons["Lưu phiên"].tap()
        usleep(600_000)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '10h08'")).firstMatch.waitForExistence(timeout: 4))

        // 12b. Tap Thêm phiên mới -> verify suggested non-overlapping 10:10 & Giờ ra = Đang làm!
        let addStructBtn = app.buttons["Thêm phiên mới"]
        scrollToElement(addStructBtn, in: app)
        XCTAssertTrue(addStructBtn.waitForExistence(timeout: 4))
        addStructBtn.tap()
        usleep(600_000)

        let suggestedStart = app.buttons["Giờ vào: 10:10"]
        scrollToElement(suggestedStart, in: app)
        XCTAssertTrue(suggestedStart.waitForExistence(timeout: 4), "Must suggest non-overlapping 10:10 after 07:00–10:08")
        XCTAssertTrue(app.buttons["Giờ ra: Đang làm"].waitForExistence(timeout: 4), "Giờ ra must default to Đang làm")

        // Change Giờ vào to 10:30 via real dropdown tap, keep Giờ ra = Đang làm, save!
        suggestedStart.tap()
        usleep(500_000)
        let hour10 = app.buttons["10 giờ"]
        XCTAssertTrue(hour10.waitForExistence(timeout: 4))
        hour10.tap()
        usleep(450_000)
        let min1030 = app.buttons["10:30"]
        XCTAssertTrue(min1030.waitForExistence(timeout: 4))
        min1030.tap()
        usleep(450_000)
        XCTAssertTrue(app.buttons["Giờ vào: 10:30"].waitForExistence(timeout: 4))

        let saveNewSessionBtn = app.buttons["Lưu phiên mới"]
        scrollToElement(saveNewSessionBtn, in: app)
        XCTAssertTrue(saveNewSessionBtn.waitForExistence(timeout: 4))
        saveNewSessionBtn.tap()
        usleep(700_000)

        // Verify new active 10h30 session saved alongside 7h–10h08!
        let active1030Text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '10h30'")).firstMatch
        XCTAssertTrue(active1030Text.waitForExistence(timeout: 5), "Saved active session starting 10:30 must appear")

        // 12c. Edit the active 10h30 session -> verify Giờ ra = Đang làm, change Giờ vào to 10:25 without completing!
        let editButtons = app.buttons.matching(identifier: "Sửa phiên")
        let lastEditBtn = editButtons.element(boundBy: max(0, editButtons.count - 1))
        XCTAssertTrue(lastEditBtn.waitForExistence(timeout: 4))
        lastEditBtn.tap()
        usleep(600_000)

        XCTAssertTrue(app.buttons["Giờ vào: 10:30"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Giờ ra: Đang làm"].waitForExistence(timeout: 4))
        app.buttons["Giờ vào: 10:30"].tap()
        usleep(450_000)
        app.buttons["10 giờ"].tap()
        usleep(450_000)
        app.buttons["10:25"].tap()
        usleep(450_000)
        XCTAssertTrue(app.buttons["Giờ vào: 10:25"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Giờ ra: Đang làm"].exists)
        app.buttons["Lưu phiên"].tap()
        usleep(600_000)

        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '10h25'")).firstMatch.waitForExistence(timeout: 5), "Active session must update to 10h25 and remain active")
        usleep(600_000)
    }

    private func scrollToElement(_ element: XCUIElement, in app: XCUIApplication, maxSwipes: Int = 6) {
        var swipes = 0
        while (!element.exists || !element.isHittable) && swipes < maxSwipes {
            app.swipeUp()
            usleep(250_000)
            swipes += 1
        }
    }
}
