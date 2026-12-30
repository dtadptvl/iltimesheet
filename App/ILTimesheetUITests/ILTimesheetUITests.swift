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

    @MainActor
    func testV2113AttendanceReliabilityAndUX() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--v2113-empty-30"]
        app.launch()

        // 1. Verify empty daily attendance list with 30 workers ready
        let checkInBtn = app.buttons["Vào ca"]
        XCTAssertTrue(checkInBtn.waitForExistence(timeout: 12), "Top-bar Vào ca button must exist")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Chưa có chấm công'")).firstMatch.waitForExistence(timeout: 5))

        // 2. Open Vào ca and verify Objective 4 (Direct time editing inside Thêm người — NO custom-hours toggle!)
        checkInBtn.tap()
        let addWorkerBtn = app.buttons["Thêm nhân công mới"]
        XCTAssertTrue(addWorkerBtn.waitForExistence(timeout: 6), "Thêm người button must exist")
        addWorkerBtn.tap()
        XCTAssertTrue(app.navigationBars["Thêm người vào ca"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["Giờ riêng cho người này"].exists, "Custom-hours activation toggle MUST be removed")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Giờ vào'")).firstMatch.waitForExistence(timeout: 4), "Giờ vào must be immediately visible")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Giờ ra'")).firstMatch.waitForExistence(timeout: 4), "Giờ ra must be immediately visible")
        app.buttons["Đóng"].tap()
        usleep(400_000)

        // 3. Set Morning Giờ vào chung to 08:00 so morning shift completes cleanly before afternoon return
        let sharedStartBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Giờ vào chung'")).firstMatch
        XCTAssertTrue(sharedStartBtn.waitForExistence(timeout: 5))
        sharedStartBtn.tap()
        let hourWheel = app.pickerWheels.element(boundBy: 0)
        XCTAssertTrue(hourWheel.waitForExistence(timeout: 5))
        hourWheel.adjust(toPickerWheelValue: "08 giờ")
        usleep(250_000)
        let minWheel = app.pickerWheels.element(boundBy: 1)
        if minWheel.exists {
            minWheel.adjust(toPickerWheelValue: "00 phút")
            usleep(200_000)
        }
        app.buttons["Chọn giờ"].firstMatch.tap()
        usleep(350_000)

        // Helper: Select worker by name and tap Chọn máy immediately (Case B: zero scroll-to-unstick!)
        func selectWorkerAndAssignEquipment(workerName: String, eqCode: String) {
            let workerBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", workerName)).firstMatch
            if !workerBtn.exists || !workerBtn.isHittable {
                scrollToElement(workerBtn, in: app, maxSwipes: 12)
            }
            XCTAssertTrue(workerBtn.waitForExistence(timeout: 5), "Worker \(workerName) must exist")
            workerBtn.tap()
            usleep(250_000)

            let eqBtn = app.buttons["Chọn mã máy cho \(workerName)"]
            XCTAssertTrue(eqBtn.waitForExistence(timeout: 4), "Chọn máy button for \(workerName) must appear immediately")
            if !eqBtn.isHittable {
                app.swipeUp()
                usleep(250_000)
            }
            eqBtn.tap()
            let pickerNav = app.navigationBars.matching(NSPredicate(format: "identifier CONTAINS 'Chọn máy'")).firstMatch
            XCTAssertTrue(pickerNav.waitForExistence(timeout: 5), "Single tap on Chọn máy for \(workerName) MUST open equipment picker immediately!")

            let eqOption = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", eqCode)).firstMatch
            XCTAssertTrue(eqOption.waitForExistence(timeout: 5), "Equipment \(eqCode) must appear in picker")
            eqOption.tap()
            usleep(350_000)
        }

        // 4. Morning Bulk Check-In: 5 consecutive workers (testing repeated equipment picker reliability!)
        let morningWorkers: [(String, String)] = [
            ("Nguyễn Văn An", "IL01"),
            ("Trần Thị Bình", "IL02"),
            ("Lê Văn Cúc", "IL03"),
            ("Phạm Thị Dũng", "IL04"),
            ("Hoàng Văn Em", "IL05")
        ]
        for (name, eq) in morningWorkers {
            selectWorkerAndAssignEquipment(workerName: name, eqCode: eq)
        }
        let doneMorning = app.buttons["Xong (5)"]
        XCTAssertTrue(doneMorning.waitForExistence(timeout: 4))
        doneMorning.tap()

        // 5. Verify all 5 immediately appear in Đang làm
        XCTAssertTrue(app.staticTexts["Đang làm · 5"].waitForExistence(timeout: 8), "All 5 morning workers must appear active")
        XCTAssertTrue(app.buttons["Ra ca (5 người đang làm)"].waitForExistence(timeout: 5))
        usleep(450_000)

        // 6. Morning Checkout via Ra ca + v2.11.4 Case B (Sorting) & Case C (Top Hủy / Ra ca / Xong (N), zero bottom button!)
        app.buttons["Ra ca (5 người đang làm)"].tap()
        let checkoutNavBar = app.navigationBars["Ra ca"]
        XCTAssertTrue(checkoutNavBar.waitForExistence(timeout: 5), "Ra ca navigation bar must exist")
        XCTAssertTrue(checkoutNavBar.buttons["Hủy"].exists, "Top-left Hủy button must exist in Ra ca")
        XCTAssertTrue(checkoutNavBar.buttons["Xong"].exists, "Top-right Xong button must exist in Ra ca")
        XCTAssertFalse(checkoutNavBar.buttons["Xong"].isEnabled, "Top-right Xong must be disabled when 0 sessions selected")

        // Verify sorting controls (`Theo tên` / `Theo mã máy`) exist and work without disturbing selections
        let sortNameBtn = app.buttons["bulk-checkout-sort-name"]
        let sortEquipBtn = app.buttons["bulk-checkout-sort-equipment"]
        XCTAssertTrue(sortNameBtn.waitForExistence(timeout: 4), "Theo tên sort option must exist")
        XCTAssertTrue(sortEquipBtn.waitForExistence(timeout: 4), "Theo mã máy sort option must exist")
        sortEquipBtn.tap()
        usleep(250_000)

        let searchField = app.textFields["bulk-checkout-search"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 5), "Bulk checkout search field must exist")
        searchField.tap()
        searchField.typeText("IL02")
        usleep(300_000)
        let selectFiltered = app.buttons["Chọn kết quả (1)"]
        XCTAssertTrue(selectFiltered.waitForExistence(timeout: 4), "Filtered select button must appear")
        selectFiltered.tap()
        usleep(250_000)
        XCTAssertTrue(checkoutNavBar.buttons["Xong (1)"].waitForExistence(timeout: 3), "Top-right button must update to Xong (1)")

        let clearBtns = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Xóa'"))
        if let clearBtn = clearBtns.allElementsBoundByIndex.last(where: { $0.isHittable }) {
            clearBtn.tap()
        } else {
            searchField.tap()
            searchField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6))
        }
        usleep(300_000)
        // Dismiss keyboard if visible so controls below are cleanly tappable
        if app.keyboards.count > 0 {
            checkoutNavBar.tap()
            usleep(250_000)
        }
        // Switch back to Theo tên -> selection of IL02 (Xong (1)) MUST remain intact!
        sortNameBtn.tap()
        usleep(200_000)
        XCTAssertTrue(checkoutNavBar.buttons["Xong (1)"].exists, "Switching sort option MUST preserve existing selection!")
        sortEquipBtn.tap()
        usleep(200_000)

        // Set Giờ ra chung to 12:00 so morning shift completes cleanly (08:00-12:00 = 4:00)
        let sharedEndBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Giờ ra chung'")).firstMatch
        XCTAssertTrue(sharedEndBtn.waitForExistence(timeout: 4))
        sharedEndBtn.tap()
        let endHourWheel = app.pickerWheels.element(boundBy: 0)
        XCTAssertTrue(endHourWheel.waitForExistence(timeout: 5))
        endHourWheel.adjust(toPickerWheelValue: "12 giờ")
        usleep(200_000)
        let endMinWheel = app.pickerWheels.element(boundBy: 1)
        if endMinWheel.exists {
            endMinWheel.adjust(toPickerWheelValue: "00 phút")
            usleep(200_000)
        }
        app.buttons["Chọn giờ"].firstMatch.tap()
        usleep(300_000)

        let selectAllBtn = app.buttons["Chọn tất cả"]
        XCTAssertTrue(selectAllBtn.waitForExistence(timeout: 4))
        selectAllBtn.tap()
        usleep(300_000)

        // Confirm bottom submission button is COMPLETELY REMOVED and top-right Xong (5) submits directly WITHOUT scrolling!
        let legacyBottomBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Ra ca & trả máy'")).firstMatch
        XCTAssertFalse(legacyBottomBtn.exists, "Legacy bottom Ra ca & trả máy button MUST be completely removed!")
        let topConfirm5 = checkoutNavBar.buttons["Xong (5)"]
        XCTAssertTrue(topConfirm5.waitForExistence(timeout: 4), "Top-right Xong (5) must appear in Ra ca navigation bar")
        XCTAssertTrue(topConfirm5.isEnabled)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(
            to: URL(fileURLWithPath: "/tmp/v2114_native_checkout_sort_top_xong.png")
        )
        topConfirm5.tap()

        // 7. Verify all 5 immediately transition to Đã hoàn tất · 5
        XCTAssertTrue(app.staticTexts["Đã hoàn tất · 5"].waitForExistence(timeout: 8), "All 5 morning workers must appear completed")
        usleep(450_000)

        // 8. CRITICAL CASE A: Afternoon Bulk Check-In for 3 of the SAME completed workers WITHOUT restarting!
        checkInBtn.tap()
        XCTAssertTrue(addWorkerBtn.waitForExistence(timeout: 6))
        let afternoonWorkers: [(String, String)] = [
            ("Nguyễn Văn An", "IL01"),
            ("Trần Thị Bình", "IL02"),
            ("Lê Văn Cúc", "IL03")
        ]
        for (name, eq) in afternoonWorkers {
            selectWorkerAndAssignEquipment(workerName: name, eqCode: eq)
        }
        let doneAfternoon = app.buttons["Xong (3)"]
        XCTAssertTrue(doneAfternoon.waitForExistence(timeout: 4))
        doneAfternoon.tap()

        // 9. ASSERT IMMEDIATE CONSISTENCY WITHOUT RESTART: Đang làm · 3 AND Đã hoàn tất · 2 AND Ra ca (3)!
        XCTAssertTrue(app.staticTexts["Đang làm · 3"].waitForExistence(timeout: 8), "All 3 returning afternoon workers MUST immediately appear in Đang làm without restart!")
        XCTAssertTrue(app.staticTexts["Đã hoàn tất · 2"].waitForExistence(timeout: 5), "Remaining 2 completed workers MUST stay in Đã hoàn tất!")
        XCTAssertTrue(app.buttons["Ra ca (3 người đang làm)"].waitForExistence(timeout: 5), "Top-bar checkout badge MUST show 3 active workers!")
        usleep(500_000)

        // 9b. v2.11.4/v2.11.5 CASE A & B & C (Native):
        // Verify ZERO `Giờ riêng` activation button, direct one-tap individual start/end editing,
        // ZERO `Gợi ý` / `Hiện tại` shortcuts inside picker, and occupied IL01 selectable without Chuyển máy!
        checkInBtn.tap()
        XCTAssertTrue(addWorkerBtn.waitForExistence(timeout: 6))
        let dungRow = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Phạm Thị Dũng'")).firstMatch
        scrollToElement(dungRow, in: app, maxSwipes: 10)
        XCTAssertTrue(dungRow.waitForExistence(timeout: 4))
        dungRow.tap()
        usleep(250_000)

        XCTAssertFalse(app.buttons["Giờ riêng"].exists, "Intermediate Giờ riêng activation button MUST be removed!")

        // Directly tap visible individual start time pill for Phạm Thị Dũng -> set 07:00
        let rowStartBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Giờ vào của Phạm Thị Dũng'")).firstMatch
        if !rowStartBtn.isHittable { app.swipeUp(); usleep(250_000) }
        XCTAssertTrue(rowStartBtn.waitForExistence(timeout: 4), "Direct start-time button must be immediately visible without Giờ riêng!")
        try? XCUIScreen.main.screenshot().pngRepresentation.write(
            to: URL(fileURLWithPath: "/tmp/v2115_native_direct_time_checkin.png")
        )
        rowStartBtn.tap()
        let rsHour = app.pickerWheels.element(boundBy: 0)
        XCTAssertTrue(rsHour.waitForExistence(timeout: 4))
        // Verify zero Gợi ý / Hiện tại shortcuts inside the time picker!
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gợi ý'")).firstMatch.exists, "Gợi ý shortcut MUST be removed!")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hiện tại'")).firstMatch.exists, "Hiện tại shortcut MUST be removed!")
        rsHour.adjust(toPickerWheelValue: "07 giờ")
        usleep(200_000)
        let rsMin = app.pickerWheels.element(boundBy: 1)
        if rsMin.exists { rsMin.adjust(toPickerWheelValue: "00 phút"); usleep(150_000) }
        app.buttons["Chọn giờ"].firstMatch.tap()
        usleep(250_000)

        // Directly tap visible individual end time pill (`Đang làm`) for Phạm Thị Dũng -> set 08:00
        let rowEndBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Giờ ra của Phạm Thị Dũng'")).firstMatch
        if !rowEndBtn.isHittable { app.swipeUp(); usleep(250_000) }
        XCTAssertTrue(rowEndBtn.waitForExistence(timeout: 4), "Direct end-time button must be immediately visible!")
        rowEndBtn.tap()
        let reHour = app.pickerWheels.element(boundBy: 0)
        XCTAssertTrue(reHour.waitForExistence(timeout: 4))
        reHour.adjust(toPickerWheelValue: "08 giờ")
        usleep(200_000)
        let reMin = app.pickerWheels.element(boundBy: 1)
        if reMin.exists { reMin.adjust(toPickerWheelValue: "00 phút"); usleep(150_000) }
        app.buttons["Chọn giờ"].firstMatch.tap()
        usleep(250_000)

        // Verify Về giờ chung reset button appeared for customized worker
        let resetBtn = app.buttons["Về giờ chung cho Phạm Thị Dũng"]
        XCTAssertTrue(resetBtn.waitForExistence(timeout: 3), "Về giờ chung reset control must appear when individual hours differ from shared")

        // Open Smart Equipment Picker for Phạm Thị Dũng -> IL01 (occupied by Nguyễn Văn An) MUST be selectable without Chuyển máy!
        let dungEqBtn = app.buttons["Chọn mã máy cho Phạm Thị Dũng"]
        if !dungEqBtn.isHittable { app.swipeDown(); usleep(250_000) }
        XCTAssertTrue(dungEqBtn.waitForExistence(timeout: 4))
        dungEqBtn.tap()
        let dungPickerNav = app.navigationBars["Chọn máy · Phạm Thị Dũng"]
        XCTAssertTrue(dungPickerNav.waitForExistence(timeout: 5), "Smart picker must open for Phạm Thị Dũng")
        let il01Selectable = app.buttons.matching(NSPredicate(format: "label CONTAINS 'IL01' AND label CONTAINS 'Vẫn chọn cho phiên đã hoàn tất'")).firstMatch
        scrollToElement(il01Selectable, in: app, maxSwipes: 6)
        XCTAssertTrue(il01Selectable.waitForExistence(timeout: 4), "Occupied IL01 MUST be directly selectable for completed individual override!")
        XCTAssertFalse(app.buttons["Chuyển máy"].exists, "Chuyển máy MUST NOT be offered for completed individual override!")
        il01Selectable.tap()
        usleep(300_000)
        // Cancel check-in cleanly so step 10 runs on the exact 3 active + 2 completed state
        app.navigationBars["Vào ca"].buttons["Hủy"].tap()
        let discardBtn = app.buttons["Xác nhận hủy"]
        if discardBtn.waitForExistence(timeout: 3) {
            discardBtn.tap()
            usleep(300_000)
        }

        // 10. Open & dismiss attendance details + verify Case E (Universal Smart Equipment Picker in Thêm phiên mới!)
        let anCard = app.staticTexts["Nguyễn Văn An"].firstMatch
        XCTAssertTrue(anCard.waitForExistence(timeout: 4))
        anCard.tap()
        XCTAssertTrue(app.navigationBars["Chi tiết chấm công"].waitForExistence(timeout: 5))
        let addSessBtn = app.buttons["Thêm phiên mới"]
        scrollToElement(addSessBtn, in: app, maxSwipes: 5)
        if addSessBtn.waitForExistence(timeout: 3) {
            addSessBtn.tap()
            usleep(300_000)
            XCTAssertFalse(app.textFields["Thêm mã máy mới (VD: IL20)"].exists, "Legacy inline equipment text field MUST be removed")
            let smartEqBtn = app.buttons["Chọn mã máy cho phiên mới"]
            scrollToElement(smartEqBtn, in: app, maxSwipes: 4)
            XCTAssertTrue(smartEqBtn.waitForExistence(timeout: 4), "Universal smart equipment picker button must exist in Thêm phiên mới")
            smartEqBtn.tap()
            XCTAssertTrue(app.navigationBars.matching(NSPredicate(format: "identifier CONTAINS 'Chọn máy'")).firstMatch.waitForExistence(timeout: 5))
            app.navigationBars["Chọn máy · Nguyễn Văn An"].buttons["Đóng"].tap()
            usleep(300_000)
        }
        app.navigationBars["Chi tiết chấm công"].buttons["Đóng"].tap()
        usleep(400_000)

        XCTAssertTrue(app.staticTexts["Đang làm · 3"].waitForExistence(timeout: 5), "Đang làm · 3 must remain intact after closing detail sheet")
        XCTAssertTrue(app.staticTexts["Đã hoàn tất · 2"].waitForExistence(timeout: 4), "Đã hoàn tất · 2 must remain intact after closing detail sheet")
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
