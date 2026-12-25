import SwiftUI
import ILTimesheetCore

// MARK: - 1. Evening Shift Schedule Sheet (Per-Date Shared Evening Hours, Same-Day UI)

struct EveningShiftConfigSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    @State private var startMinute: Int = 18 * 60
    @State private var endMinute: Int = 22 * 60
    @State private var useCustomEnd = false

    private var suggestedEndMinute: Int { min(startMinute + 240, 23 * 60 + 55) }
    private var effectiveEndMinute: Int { useCustomEnd ? endMinute : suggestedEndMinute }
    private var durationMinutes: Int { max(0, effectiveEndMinute - startMinute) }
    private var isEndValid: Bool { effectiveEndMinute > startMinute && effectiveEndMinute <= 23 * 60 + 55 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            HStack {
                                DSStatusPill(text: "Ca tối", icon: WorkShift.evening.symbolName, tone: .evening)
                                Spacer()
                                Text(workDate.displayDDMMYYYY)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkSecondary)
                            }

                            Text("Ca tối · \(MinuteFormatter.formatClockVietnamese(startMinute))–\(MinuteFormatter.formatClockVietnamese(effectiveEndMinute))")
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)

                            Text("Khung giờ chuẩn \(MinuteFormatter.formatDurationShortVietnamese(durationMinutes)) trong ngày \(workDate.displayDDMMYYYY) (tự gợi ý +4h).")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)

                            DSTimeMinuteDropdown(
                                title: "Giờ bắt đầu Ca tối",
                                minute: $startMinute,
                                minMinute: 12 * 60,
                                maxMinute: 23 * 60,
                                quickStandardMinute: 18 * 60
                            )
                            .onChange(of: startMinute) { _, _ in
                                if !useCustomEnd || endMinute <= startMinute {
                                    endMinute = suggestedEndMinute
                                }
                            }

                            Divider()

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Giờ kết thúc chuẩn")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Text("Chỉ dùng làm mốc đối chiếu tăng/giảm giờ, không tự đóng ca.")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                                Spacer()
                                Text(MinuteFormatter.formatClockColon(effectiveEndMinute))
                                    .font(.headline.bold().monospacedDigit())
                                    .foregroundStyle(DSColor.evening)
                            }

                            Toggle("Tự chỉnh giờ kết thúc chuẩn", isOn: $useCustomEnd)
                                .font(.subheadline)

                            if useCustomEnd {
                                DSTimeMinuteDropdown(
                                    title: "Giờ ra chuẩn",
                                    minute: $endMinute,
                                    minMinute: min(startMinute + 5, 23 * 60 + 55),
                                    maxMinute: 23 * 60 + 55,
                                    quickStandardMinute: suggestedEndMinute
                                )

                                if !isEndValid {
                                    DSBanner(
                                        icon: "exclamationmark.triangle.fill",
                                        title: "Giờ kết thúc phải sau giờ bắt đầu trong cùng ngày",
                                        tone: .destructive
                                    )
                                }
                            }
                        }
                    }

                    DSBanner(
                        icon: "arrow.triangle.2.circlepath.circle.fill",
                        title: "Đồng bộ an toàn & không ảnh hưởng ngày khác",
                        message: "Lịch Ca tối ngày \(workDate.displayDDMMYYYY) sẽ tự đồng bộ lên máy chủ và không sửa đổi chấm công các ngày khác.",
                        tone: .completed
                    )

                    Button("Lưu giờ Ca tối") {
                        let ok = store.setEveningShiftSchedule(
                            for: workDate,
                            startMinute: startMinute,
                            endMinute: effectiveEndMinute
                        )
                        if ok {
                            DSHaptics.success()
                            dismiss()
                        }
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))
                    .disabled(!isEndValid)
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Cấu hình Ca tối")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
            }
            .onAppear {
                let win = store.shiftWindow(for: .evening, on: workDate)
                startMinute = min(max(win.startMinute, 12 * 60), 23 * 60)
                let clampedEnd = min(win.endMinute, 23 * 60 + 55)
                endMinute = max(clampedEnd, min(startMinute + 5, 23 * 60 + 55))
                useCustomEnd = (endMinute != min(startMinute + 240, 23 * 60 + 55))
            }
        }
    }
}

// MARK: - 2. Simplified Single Attendance Entry / Check-In Sheet (`Vào ca`)

struct ShiftCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let initialWorkDate: WorkDate
    let initialShift: WorkShift
    let preselectedWorker: Worker?
    let defaultSiteId: UUID?

    @State private var selectedDate: WorkDate
    @State private var selectedShift: WorkShift
    @State private var selectedWorkerId: UUID?
    @State private var workerQuery = ""
    @State private var showAllWorkers = false
    @State private var showInlineNewWorker = false
    @State private var newWorkerName = ""
    @State private var newWorkerBirthYear = ""
    @State private var duplicateConfirmWorkers: [Worker] = []
    @State private var showDuplicateAlert = false

    @State private var selectedEquipmentId: UUID? = nil
    @State private var equipmentQuery = ""
    @State private var showAllEquipment = false
    @State private var newEquipmentCode = ""
    @State private var selectedSiteId: UUID? = nil

    // Unified start/end time dropdowns (nil endMinute == "Đang làm")
    @State private var startMinute: Int = 7 * 60 + 30
    @State private var useCurrentTimeForStart = true
    @State private var endMinute: Int? = nil
    @State private var didManuallyEditStart = false
    @State private var didManuallyEditEnd = false
    @State private var notes = ""

    // Interactive alerts & inline checkout
    @State private var overlapAlertInfo: (code: String, holder: String, range: String)? = nil
    @State private var transferAlertInfo: (equipmentId: UUID, code: String, holder: String)? = nil
    @State private var checkoutTargetFromSheet: (worker: Worker, session: AttendanceSession)? = nil
    @State private var localErrorMessage: String? = nil

    init(
        workDate: WorkDate,
        initialShift: WorkShift,
        preselectedWorker: Worker? = nil,
        defaultSiteId: UUID? = nil
    ) {
        self.initialWorkDate = workDate
        self.initialShift = initialShift
        self.preselectedWorker = preselectedWorker
        self.defaultSiteId = defaultSiteId
        _selectedDate = State(initialValue: min(workDate, .today()))
        _selectedShift = State(initialValue: initialShift)
        _selectedWorkerId = State(initialValue: preselectedWorker?.id)
        _selectedSiteId = State(initialValue: defaultSiteId)
    }

    private var isToday: Bool { selectedDate == .today() }
    private var isActiveEntry: Bool { endMinute == nil }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAllowedMinute: Int { isToday ? nowMinute : (23 * 60 + 55) }

    private var shiftWindow: ShiftWindow {
        store.shiftWindow(for: selectedShift, on: selectedDate)
    }

    private var clampedStandardEnd: Int {
        min(shiftWindow.endMinute, 23 * 60 + 55)
    }

    private var genuineActiveSessionByWorker: [UUID: AttendanceSession] {
        var map: [UUID: AttendanceSession] = [:]
        for s in store.db.sessions where !s.isDeleted && s.state == .active {
            if !ShiftEngine.isStalePreviousDayActive(s, schedules: store.db.shiftSchedules) {
                map[s.workerId] = s
            }
        }
        return map
    }

    private var matchingWorkers: [Worker] {
        VietnameseSearch.searchWorkers(query: workerQuery, in: store.db.workers)
    }

    private var liveAvailability: (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        AttendanceService.equipmentAvailability(in: store.db)
    }

    private var preferredEquipmentIds: [UUID] {
        guard let wid = selectedWorkerId else { return [] }
        return AttendanceService.preferredEquipmentIds(for: wid, in: store.db)
    }

    /// Completed historical/same-day attendance can use ANY non-deleted equipment regardless of today's live custody.
    /// Live active check-ins prioritize currently available equipment (with explicit live transfer for occupied equipment).
    private var selectableEquipment: [Equipment] {
        let pool: [Equipment] = isActiveEntry
            ? liveAvailability.available
            : store.db.equipment.filter { !$0.isDeleted && $0.isActive }
        return VietnameseSearch.searchEquipment(query: equipmentQuery, in: pool, preferredEquipmentIds: preferredEquipmentIds)
    }

    private var selectedWorker: Worker? {
        selectedWorkerId.flatMap { store.worker(by: $0) }
    }

    private var timeValidationError: String? {
        if selectedDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        let effStart = (isToday && useCurrentTimeForStart) ? nowMinute : startMinute
        if isToday && effStart > nowMinute {
            return "Giờ vào không được lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
        }
        if let end = endMinute {
            if end <= effStart {
                return "Giờ ra (\(MinuteFormatter.formatClockColon(end))) phải sau giờ vào (\(MinuteFormatter.formatClockColon(effStart)))."
            }
            if isToday && end > nowMinute {
                return "Giờ ra không được lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
            }
        }
        return nil
    }

    private var missingPrerequisiteMessage: String? {
        if selectedWorkerId == nil && selectedEquipmentId == nil {
            return "Vui lòng chọn nhân công và mã máy để tiếp tục."
        }
        if selectedWorkerId == nil {
            return "Vui lòng chọn nhân công."
        }
        if selectedEquipmentId == nil {
            return "Vui lòng chọn hoặc thêm mã máy."
        }
        return nil
    }

    private var canSubmit: Bool {
        selectedWorkerId != nil && selectedEquipmentId != nil && timeValidationError == nil
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func applyDefaultsForDateAndShift(forceResetTimes: Bool) {
        let win = store.shiftWindow(for: selectedShift, on: selectedDate)
        let todayNow = Date()
        let curMin = MinuteFormatter.minuteOfDay(from: todayNow)

        if forceResetTimes || !didManuallyEditStart {
            if selectedDate == .today() {
                if let wid = selectedWorkerId {
                    let existingToday = store.db.sessions.filter { !$0.isDeleted && $0.workerId == wid && $0.workDate == selectedDate && $0.state == .completed }
                    if !existingToday.isEmpty {
                        startMinute = AttendanceService.suggestedNonOverlappingStartMinute(
                            workerId: wid,
                            workDate: selectedDate,
                            shift: selectedShift,
                            in: store.db,
                            now: todayNow
                        )
                        useCurrentTimeForStart = false
                    } else {
                        startMinute = curMin
                        useCurrentTimeForStart = true
                    }
                } else {
                    startMinute = curMin
                    useCurrentTimeForStart = true
                }
            } else {
                startMinute = win.startMinute
                useCurrentTimeForStart = false
            }
        }

        if forceResetTimes || !didManuallyEditEnd {
            if selectedDate == .today() {
                endMinute = nil // Đang làm
            } else {
                let targetEnd = min(win.endMinute, 23 * 60 + 55)
                endMinute = targetEnd > startMinute ? targetEnd : min(startMinute + 60, 23 * 60 + 55)
            }
        } else if let curEnd = endMinute {
            if selectedDate == .today() && curEnd > curMin {
                endMinute = nil
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    dateAndShiftCard
                    workerSelectionCard
                    equipmentSelectionCard
                    timeSelectionCard
                    siteAndConfirmSection
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Vào ca")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
            }
            .onAppear {
                if selectedSiteId == nil {
                    selectedSiteId = defaultSiteId ?? store.ensureDefaultSiteId()
                }
                applyDefaultsForDateAndShift(forceResetTimes: true)
                if let preselected = preselectedWorker {
                    selectedWorkerId = preselected.id
                    let preferred = AttendanceService.preferredEquipmentIds(for: preselected.id, in: store.db)
                    if isActiveEntry {
                        let availIds = Set(liveAvailability.available.map(\.id))
                        selectedEquipmentId = preferred.first(where: { availIds.contains($0) })
                    } else {
                        selectedEquipmentId = preferred.first
                    }
                }
            }
            .onChange(of: selectedDate) { _, _ in
                localErrorMessage = nil
                // Reset untouched defaults when switching between today and historical dates
                didManuallyEditStart = false
                didManuallyEditEnd = false
                applyDefaultsForDateAndShift(forceResetTimes: true)
            }
            .onChange(of: selectedShift) { _, _ in
                localErrorMessage = nil
                applyDefaultsForDateAndShift(forceResetTimes: false)
            }
            .onChange(of: selectedWorkerId) { _, _ in
                localErrorMessage = nil
                if !didManuallyEditStart && isToday {
                    applyDefaultsForDateAndShift(forceResetTimes: false)
                }
            }
            .onChange(of: selectedEquipmentId) { _, _ in localErrorMessage = nil }
            .onChange(of: startMinute) { _, _ in localErrorMessage = nil }
            .onChange(of: endMinute) { _, _ in localErrorMessage = nil }
            .sheet(item: Binding(
                get: { checkoutTargetFromSheet?.session },
                set: { if $0 == nil { checkoutTargetFromSheet = nil } }
            )) { session in
                if let target = checkoutTargetFromSheet {
                    ShiftCheckOutSheet(worker: target.worker, session: session)
                        .environmentObject(store)
                }
            }
            .alert("Trùng giờ mã máy", isPresented: Binding(
                get: { overlapAlertInfo != nil },
                set: { if !$0 { overlapAlertInfo = nil } }
            )) {
                Button("Vẫn cấp máy") {
                    overlapAlertInfo = nil
                    submit(allowOverlap: true)
                }
                Button("Chọn máy khác") {
                    overlapAlertInfo = nil
                    selectedEquipmentId = nil
                }
                Button("Hủy", role: .cancel) { overlapAlertInfo = nil }
            } message: {
                if let info = overlapAlertInfo {
                    Text("Mã máy \(info.code) có khoảng giờ trùng với \(info.holder) (\(info.range)). Bạn vẫn muốn cấp máy này cho nhân công đã chọn không?")
                }
            }
            .alert("Chuyển máy đang sử dụng?", isPresented: Binding(
                get: { transferAlertInfo != nil },
                set: { if !$0 { transferAlertInfo = nil } }
            )) {
                Button("Chuyển máy & vào ca") {
                    if let info = transferAlertInfo {
                        transferAlertInfo = nil
                        performTransfer(equipmentId: info.equipmentId)
                    }
                }
                Button("Chọn máy khác") {
                    transferAlertInfo = nil
                    selectedEquipmentId = nil
                }
                Button("Hủy", role: .cancel) { transferAlertInfo = nil }
            } message: {
                if let info = transferAlertInfo {
                    Text("Mã máy \(info.code) đang được \(info.holder) sử dụng. Chuyển máy sẽ gỡ mã máy khỏi phiên đang chạy của \(info.holder) (không tự kết thúc giờ làm) và giao sang nhân công này.")
                }
            }
            .alert("Cảnh báo trùng thông tin", isPresented: $showDuplicateAlert) {
                Button("Vẫn tạo mới") { createInlineWorker(forceAllowDuplicate: true) }
                Button("Hủy", role: .cancel) {}
            } message: {
                let names = duplicateConfirmWorkers.map(\.displayNameWithBirthYear).joined(separator: ", ")
                Text("Đã có nhân công trùng tên/năm sinh: \(names). Bạn có chắc muốn tạo hồ sơ mới cho người khác không?")
            }
        }
    }

    // MARK: - Extracted Subviews (Fast Type-Checking)

    private var dateAndShiftCard: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                DSDateSelectorRow(title: "Ngày", workDate: $selectedDate)

                if !isToday {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar.badge.clock")
                            .font(.caption)
                            .foregroundStyle(DSColor.primaryText)
                        Text("Chấm công ngày cũ — nhân công đang làm hôm nay vẫn chọn được bình thường.")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                }

                Divider()

                HStack(spacing: 6) {
                    ForEach(WorkShift.allCases) { sh in
                        let isSelected = selectedShift == sh
                        Button {
                            DSHaptics.selection()
                            selectedShift = sh
                        } label: {
                            VStack(spacing: 1) {
                                Text(sh.displayNameVietnamese)
                                    .font(.caption.weight(.semibold))
                                Text(store.shiftWindow(for: sh, on: selectedDate).formattedRangeClock)
                                    .font(.caption2.monospacedDigit())
                                    .opacity(isSelected ? 0.9 : 0.72)
                            }
                            .foregroundStyle(isSelected ? .white : DSColor.inkPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 42)
                            .background(isSelected ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var workerSelectionCard: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack {
                    Text("Nhân công")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                    Spacer()
                    if preselectedWorker == nil {
                        Button {
                            showInlineNewWorker.toggle()
                        } label: {
                            Label("Thêm mới", systemImage: "person.badge.plus")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }

                if let preselected = preselectedWorker {
                    HStack {
                        Text(preselected.displayNameWithBirthYear)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.inkPrimary)
                        Spacer()
                        DSStatusPill(text: "Đã chọn", icon: "checkmark", tone: .completed)
                    }
                } else {
                    if let chosen = selectedWorker {
                        HStack(spacing: DSSpacing.sm) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(DSColor.success)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(chosen.displayNameWithBirthYear)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                if genuineActiveSessionByWorker[chosen.id] != nil && !isActiveEntry {
                                    Text("Đang làm hôm nay · không ảnh hưởng ca hôm nay")
                                        .font(.caption2)
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                            }
                            Spacer()
                            Button("Đổi") {
                                DSHaptics.selection()
                                selectedWorkerId = nil
                            }
                            .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                        }
                        .padding(10)
                        .background(DSColor.successBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DSColor.success.opacity(0.35), lineWidth: 1))
                    }

                    if showInlineNewWorker {
                        VStack(spacing: DSSpacing.sm) {
                            TextField("Họ và tên", text: $newWorkerName)
                                .textInputAutocapitalization(.words)
                                .padding(10)
                                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                .onChange(of: newWorkerName) { oldValue, newValue in
                                    let normalized = VietnameseSearch.normalizePastedWorkerName(oldValue: oldValue, newValue: newValue)
                                    if normalized != newValue { newWorkerName = normalized }
                                }
                            HStack(spacing: DSSpacing.sm) {
                                TextField("Năm sinh (VD: 1984)", text: $newWorkerBirthYear)
                                    .keyboardType(.numberPad)
                                    .padding(10)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                Button("Lưu & chọn") {
                                    dismissKeyboard()
                                    createInlineWorker(forceAllowDuplicate: false)
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                .disabled(newWorkerName.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                        .padding(DSSpacing.sm)
                        .background(DSColor.primarySoft.opacity(0.6), in: RoundedRectangle(cornerRadius: DSRadius.sm))
                    }

                    if selectedWorker == nil {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(DSColor.inkMuted)
                            TextField("Tìm tên hoặc năm sinh...", text: $workerQuery)
                                .submitLabel(.search)
                            if !workerQuery.isEmpty {
                                Button {
                                    workerQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(DSColor.inkMuted)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                        if matchingWorkers.isEmpty {
                            VStack(spacing: DSSpacing.sm) {
                                Text(workerQuery.isEmpty ? "Chưa có nhân công trong danh bạ." : "Không tìm thấy \"\(workerQuery)\"")
                                    .font(.caption)
                                    .foregroundStyle(DSColor.inkSecondary)
                                Button {
                                    newWorkerName = workerQuery
                                    showInlineNewWorker = true
                                } label: {
                                    Label(
                                        workerQuery.isEmpty ? "Thêm nhân công mới" : "Thêm \"\(workerQuery)\" mới",
                                        systemImage: "person.badge.plus"
                                    )
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .compactSecondary))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        } else {
                            let visibleLimit = showAllWorkers ? matchingWorkers.count : (!workerQuery.isEmpty ? 12 : 4)
                            VStack(spacing: 5) {
                                ForEach(matchingWorkers.prefix(visibleLimit)) { w in
                                    workerPickerRow(w)
                                }

                                if workerQuery.isEmpty && matchingWorkers.count > 4 {
                                    Button {
                                        DSHaptics.selection()
                                        showAllWorkers.toggle()
                                    } label: {
                                        Text(showAllWorkers ? "Thu gọn danh sách" : "Xem thêm (\(matchingWorkers.count - 4) nhân công)")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 32)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func workerPickerRow(_ w: Worker) -> some View {
        let activeSession = genuineActiveSessionByWorker[w.id]
        let isBlockedByActive = (activeSession != nil) && isActiveEntry
        return HStack(spacing: 8) {
            Button {
                guard !isBlockedByActive else { return }
                DSHaptics.selection()
                dismissKeyboard()
                selectedWorkerId = w.id
                workerQuery = ""
                showAllWorkers = false
                if selectedEquipmentId == nil {
                    let preferred = AttendanceService.preferredEquipmentIds(for: w.id, in: store.db)
                    if isActiveEntry {
                        let availIds = Set(liveAvailability.available.map(\.id))
                        selectedEquipmentId = preferred.first(where: { availIds.contains($0) })
                    } else {
                        selectedEquipmentId = preferred.first
                    }
                }
            } label: {
                HStack {
                    Image(systemName: "circle")
                        .foregroundStyle(isBlockedByActive ? DSColor.inkMuted.opacity(0.4) : DSColor.inkMuted)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(w.displayNameWithBirthYear)
                            .font(.subheadline)
                            .foregroundStyle(isBlockedByActive ? DSColor.inkMuted : DSColor.inkPrimary)
                        if activeSession != nil && !isActiveEntry {
                            Text("Đang làm hôm nay")
                                .font(.caption2)
                                .foregroundStyle(DSColor.success)
                        }
                    }
                    Spacer()
                }
                .frame(minHeight: 40)
            }
            .buttonStyle(.plain)
            .disabled(isBlockedByActive)

            if let active = activeSession, isBlockedByActive {
                Button("Ra ca") {
                    dismissKeyboard()
                    checkoutTargetFromSheet = (w, active)
                }
                .buttonStyle(DSActionButtonStyle(variant: .compactDestructive))
            }
        }
        .padding(.horizontal, 10)
        .background(DSColor.surfaceMuted.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
    }

    private var equipmentSelectionCard: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack {
                    Text("Giao máy")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                    Spacer()
                    if let eq = store.equipment(by: selectedEquipmentId) {
                        DSStatusPill(text: eq.code, icon: "camera.fill", tone: .completed)
                    }
                }

                HStack(spacing: DSSpacing.sm) {
                    TextField("Thêm mã máy mới (VD: IL43)", text: $newEquipmentCode)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                        .onChange(of: newEquipmentCode) { _, newValue in
                            let upper = Equipment.uppercaseInput(newValue)
                            if upper != newValue { newEquipmentCode = upper }
                        }
                    Button("Thêm") {
                        dismissKeyboard()
                        if let eq = store.findOrCreateEquipment(code: newEquipmentCode) {
                            selectedEquipmentId = eq.id
                            newEquipmentCode = ""
                        }
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                    .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if selectableEquipment.count > 8 {
                    TextField("Tìm mã máy...", text: $equipmentQuery)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .padding(9)
                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                }

                if selectableEquipment.isEmpty {
                    Text("Chưa có mã máy sẵn sàng. Hãy nhập mã máy mới ở ô trên.")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkSecondary)
                } else {
                    let eqLimit = showAllEquipment ? selectableEquipment.count : (!equipmentQuery.isEmpty ? 24 : 8)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 7)], spacing: 7) {
                        ForEach(selectableEquipment.prefix(eqLimit)) { eq in
                            let isSelected = selectedEquipmentId == eq.id
                            let isRecent = preferredEquipmentIds.first == eq.id
                            Button {
                                DSHaptics.selection()
                                dismissKeyboard()
                                selectedEquipmentId = eq.id
                            } label: {
                                VStack(spacing: 1) {
                                    Text(eq.code)
                                        .font(.subheadline.weight(.bold).monospacedDigit())
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    if isRecent {
                                        Text("Gần đây")
                                            .font(.caption2)
                                            .opacity(isSelected ? 0.9 : 0.75)
                                    }
                                }
                                .foregroundStyle(isSelected ? .white : DSColor.inkPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 40)
                                .padding(.horizontal, 6)
                                .background(isSelected ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .strokeBorder(isSelected ? Color.clear : (isRecent ? DSColor.primary.opacity(0.4) : DSColor.border), lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if equipmentQuery.isEmpty && selectableEquipment.count > 8 {
                        Button {
                            DSHaptics.selection()
                            showAllEquipment.toggle()
                        } label: {
                            Text(showAllEquipment ? "Thu gọn mã máy" : "Xem thêm (\(selectableEquipment.count - 8) mã máy)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DSColor.primaryText)
                                .frame(maxWidth: .infinity)
                                .frame(minHeight: 30)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if isActiveEntry && !liveAvailability.occupied.isEmpty {
                    DisclosureGroup("Máy đang bận hôm nay (\(liveAvailability.occupied.count))") {
                        VStack(spacing: 6) {
                            ForEach(liveAvailability.occupied, id: \.equipment.id) { item in
                                HStack {
                                    Label(item.equipment.code, systemImage: "camera.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(DSColor.inkSecondary)
                                    Spacer()
                                    Text(item.holder.fullName)
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkMuted)
                                    if selectedWorkerId != nil {
                                        Button("Chuyển") {
                                            dismissKeyboard()
                                            transferAlertInfo = (item.equipment.id, item.equipment.code, item.holder.displayNameWithBirthYear)
                                        }
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(DSColor.warning)
                                    }
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(DSColor.inkSecondary)
                }
            }
        }
    }

    private var timeSelectionCard: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Text("Thời gian làm việc")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.inkPrimary)

                DSQuickTimeShortcutRow(
                    isToday: isToday,
                    standardMinute: shiftWindow.startMinute,
                    standardLabel: "Chuẩn ca",
                    isUsingCurrentLive: isToday && useCurrentTimeForStart,
                    selectedMinute: startMinute,
                    onSelectCurrent: {
                        startMinute = nowMinute
                        useCurrentTimeForStart = true
                        didManuallyEditStart = true
                    },
                    onSelectStandard: {
                        startMinute = shiftWindow.startMinute
                        useCurrentTimeForStart = false
                        didManuallyEditStart = true
                    }
                )

                DSTimeMinuteDropdown(
                    title: "Giờ vào",
                    minute: $startMinute,
                    minMinute: 0,
                    maxMinute: maxAllowedMinute,
                    quickCurrentMinute: isToday ? nowMinute : nil,
                    quickStandardMinute: shiftWindow.startMinute,
                    isCurrentTimeLive: isToday && useCurrentTimeForStart,
                    onSelectCurrentTime: {
                        useCurrentTimeForStart = true
                        didManuallyEditStart = true
                        localErrorMessage = nil
                    },
                    onUserChanged: {
                        useCurrentTimeForStart = false
                        didManuallyEditStart = true
                        if let curEnd = endMinute, curEnd <= startMinute {
                            endMinute = nil
                        }
                    }
                )

                Divider()

                DSEndTimeDropdown(
                    title: "Giờ ra",
                    endMinute: $endMinute,
                    startMinute: (isToday && useCurrentTimeForStart) ? nowMinute : startMinute,
                    maxMinute: maxAllowedMinute,
                    quickCurrentMinute: isToday ? nowMinute : nil,
                    quickStandardEndMinute: clampedStandardEnd,
                    onUserChanged: {
                        didManuallyEditEnd = true
                        if endMinute != nil && useCurrentTimeForStart {
                            useCurrentTimeForStart = false
                        }
                    }
                )

                let effStart = (isToday && useCurrentTimeForStart) ? nowMinute : startMinute
                if let end = endMinute, end > effStart {
                    let mins = end - effStart
                    Text("Phiên hoàn tất: \(MinuteFormatter.formatClockColon(effStart))–\(MinuteFormatter.formatClockColon(end)) · \(MinuteFormatter.formatDurationShortVietnamese(mins))")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(DSColor.primaryText)
                } else if isActiveEntry {
                    Text("Chọn \"Đang làm\" để bắt đầu phiên đang chạy; chọn giờ cụ thể nếu muốn ghi nhận phiên đã hoàn tất.")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkSecondary)
                }
            }
        }
    }

    @ViewBuilder
    private var siteAndConfirmSection: some View {
        DSCard(padding: DSSpacing.md) {
            HStack {
                Label("Site", systemImage: "building.2")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(DSColor.inkPrimary)
                Spacer()
                Picker("Site", selection: $selectedSiteId) {
                    Text("Không chọn").tag(UUID?.none)
                    ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                        Text(site.name).tag(UUID?.some(site.id))
                    }
                }
                .labelsHidden()
            }
        }

        if let timeErr = timeValidationError {
            DSBanner(icon: "exclamationmark.triangle.fill", title: timeErr, tone: .destructive)
        } else if let err = localErrorMessage {
            DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: .destructive)
        } else if let missing = missingPrerequisiteMessage {
            DSBanner(icon: "info.circle.fill", title: missing, tone: .warning)
        }

        Button {
            submit(allowOverlap: false)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isActiveEntry ? "play.circle.fill" : "checkmark.circle.fill")
                Text(
                    isActiveEntry
                        ? "Xác nhận vào \(selectedShift.displayNameVietnamese)"
                        : "Lưu chấm công \(selectedShift.displayNameVietnamese)"
                )
            }
        }
        .buttonStyle(DSActionButtonStyle(variant: .primary))
        .disabled(!canSubmit)
    }

    private func createInlineWorker(forceAllowDuplicate: Bool) {
        let year = Int(newWorkerBirthYear.trimmingCharacters(in: .whitespaces))
        if !forceAllowDuplicate {
            let dups = VietnameseSearch.potentialDuplicates(fullName: newWorkerName, birthYear: year, in: store.db.workers)
            if !dups.isEmpty {
                duplicateConfirmWorkers = dups
                showDuplicateAlert = true
                return
            }
        }
        if let created = store.createWorker(fullName: newWorkerName, birthYear: year) {
            selectedWorkerId = created.worker.id
            workerQuery = ""
            newWorkerName = ""
            newWorkerBirthYear = ""
            showInlineNewWorker = false
        }
    }

    private func submit(allowOverlap: Bool) {
        guard let workerId = selectedWorkerId else { return }
        localErrorMessage = nil

        if let concreteEnd = endMinute {
            // Completed session path: creates directly via upsertStructuredSession —
            // NEVER creates a temporary active session and NEVER interferes with today's active worker or custody!
            let effStart = (isToday && useCurrentTimeForStart) ? MinuteFormatter.minuteOfDay(from: Date()) : startMinute
            switch store.upsertStructuredSessionResult(
                sessionId: nil,
                workerId: workerId,
                workDate: selectedDate,
                startMinute: effStart,
                endMinute: concreteEnd,
                crossesMidnight: false,
                shift: selectedShift,
                updateShift: true,
                equipmentId: selectedEquipmentId,
                siteId: selectedSiteId,
                notes: notes,
                requireEquipmentForNewActive: true,
                allowEquipmentTimeOverlap: allowOverlap
            ) {
            case .success:
                DSHaptics.success()
                dismiss()
            case .failure(let error):
                if case let DomainError.equipmentTimeConflict(code, holder, range) = error {
                    overlapAlertInfo = (code, holder, range)
                    return
                }
                localErrorMessage = error.localizedDescription
            }
        } else {
            // Active session path ("Đang làm")
            let startDate: Date? = (isToday && useCurrentTimeForStart)
                ? nil
                : selectedDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
            switch store.startSessionResult(
                workerId: workerId,
                equipmentId: selectedEquipmentId,
                siteId: selectedSiteId,
                shift: selectedShift,
                notes: notes,
                startTime: startDate,
                allowEquipmentTimeOverlap: allowOverlap
            ) {
            case .success:
                DSHaptics.success()
                dismiss()
            case .failure(let error):
                if let dom = error as? DomainError {
                    switch dom {
                    case .equipmentTimeConflict(let code, let holder, let range):
                        overlapAlertInfo = (code, holder, range)
                        return
                    case .equipmentOccupied(let code, let holder):
                        if let eqId = selectedEquipmentId {
                            transferAlertInfo = (eqId, code, holder)
                            return
                        }
                    default:
                        break
                    }
                }
                localErrorMessage = error.localizedDescription
            }
        }
    }

    private func performTransfer(equipmentId: UUID) {
        guard let workerId = selectedWorkerId else { return }
        localErrorMessage = nil
        let startDate: Date? = (isToday && useCurrentTimeForStart)
            ? nil
            : selectedDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
        switch store.transferActiveEquipmentResult(
            equipmentId: equipmentId,
            toWorkerId: workerId,
            siteId: selectedSiteId,
            shift: selectedShift,
            notes: notes,
            startTime: startDate
        ) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 3. Shift Check-Out Sheet (Concrete End Time Dropdown + Live Preview + Immediate Equipment Return)

struct ShiftCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let session: AttendanceSession

    @State private var endMinute: Int = 11 * 60 + 30
    @State private var useCurrentTime = true
    @State private var overlapAlertInfo: (code: String, holder: String, range: String)? = nil
    @State private var localErrorMessage: String? = nil

    private var operationalDate: WorkDate { session.effectiveShiftDate }
    private var isToday: Bool { operationalDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var startMinute: Int { session.startMinute ?? 0 }
    private var maxAllowedMinute: Int { isToday ? nowMinute : (23 * 60 + 55) }

    private var resolvedShift: WorkShift? {
        ShiftEngine.resolvedShift(for: session, schedules: store.db.shiftSchedules)
    }

    private var shiftWindow: ShiftWindow? {
        resolvedShift.map { store.shiftWindow(for: $0, on: operationalDate) }
    }

    private var standardEndMinute: Int {
        min(shiftWindow?.endMinute ?? (startMinute + 240), 23 * 60 + 55)
    }

    private var proposedEndDate: Date {
        if isToday && useCurrentTime {
            return Date()
        }
        return operationalDate.toStartOfDayDate().addingTimeInterval(TimeInterval(endMinute * 60))
    }

    private var preview: CheckoutPreviewSummary {
        ShiftEngine.checkoutPreview(
            session: session,
            proposedEndDate: proposedEndDate,
            allDaySessions: store.db.sessions,
            schedules: store.db.shiftSchedules,
            now: Date()
        )
    }

    private var equipmentCode: String? {
        store.equipment(by: session.equipmentId)?.code
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            HStack {
                                Text(worker.displayNameWithBirthYear)
                                    .font(.headline)
                                    .foregroundStyle(DSColor.inkPrimary)
                                Spacer()
                                if let shift = resolvedShift {
                                    DSStatusPill(text: shift.displayNameVietnamese, icon: shift.symbolName, tone: shift == .evening ? .evening : .completed)
                                }
                            }

                            HStack(spacing: DSSpacing.md) {
                                Label("Vào lúc \(MinuteFormatter.formatClockColon(startMinute))", systemImage: "clock.fill")
                                    .font(.subheadline.weight(.medium).monospacedDigit())
                                    .foregroundStyle(DSColor.inkSecondary)

                                if let code = equipmentCode {
                                    DSStatusPill(text: "Trả máy \(code)", icon: "arrow.uturn.left", tone: .completed)
                                } else {
                                    DSStatusPill(text: "Chưa gắn mã máy", icon: "exclamationmark.circle", tone: .warning)
                                }
                            }
                        }
                    }

                    // Checkout Time Selector (Concrete End Time Only)
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            Text("Giờ ra ca")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkPrimary)

                            DSQuickTimeShortcutRow(
                                isToday: isToday,
                                standardMinute: standardEndMinute,
                                standardLabel: "Chuẩn ca",
                                isUsingCurrentLive: isToday && useCurrentTime,
                                selectedMinute: endMinute,
                                onSelectCurrent: {
                                    endMinute = nowMinute
                                    useCurrentTime = true
                                },
                                onSelectStandard: {
                                    endMinute = standardEndMinute
                                    useCurrentTime = false
                                }
                            )

                            DSTimeMinuteDropdown(
                                title: "Giờ ra",
                                minute: $endMinute,
                                minMinute: min(startMinute + 1, maxAllowedMinute),
                                maxMinute: maxAllowedMinute,
                                quickCurrentMinute: isToday ? nowMinute : nil,
                                quickStandardMinute: standardEndMinute,
                                isCurrentTimeLive: isToday && useCurrentTime,
                                onSelectCurrentTime: {
                                    useCurrentTime = true
                                    localErrorMessage = nil
                                },
                                onUserChanged: {
                                    useCurrentTime = false
                                    localErrorMessage = nil
                                }
                            )
                        }
                    }

                    // Live Preview
                    DSCard(borderColor: preview.isValid ? DSColor.border : DSColor.destructive.opacity(0.5)) {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            Text("Xem trước kết quả ra ca")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkPrimary)

                            if !preview.isValid, let msg = preview.validationMessage {
                                DSBanner(icon: "exclamationmark.triangle.fill", title: msg, tone: .destructive)
                            } else {
                                HStack(spacing: DSSpacing.sm) {
                                    DSMetricTile(
                                        title: "Giờ phiên này",
                                        value: MinuteFormatter.formatDurationShortVietnamese(preview.sessionDurationMinutes),
                                        subtitle: "\(MinuteFormatter.formatClockColon(preview.startMinute))–\(MinuteFormatter.formatClockColon(preview.endMinute))",
                                        tone: .completed
                                    )
                                    DSMetricTile(
                                        title: "Tổng giờ trong ca",
                                        value: MinuteFormatter.formatDurationShortVietnamese(preview.totalShiftCompletedMinutes),
                                        subtitle: preview.netShiftAdjustmentMinutes.flatMap { $0 == 0 ? nil : "Chênh chuẩn: \(ShiftEngine.formatSignedMinutes($0))" } ?? "Đã hoàn tất",
                                        tone: (preview.netShiftAdjustmentMinutes ?? 0) < 0 ? .warning : .active
                                    )
                                }

                                if let code = equipmentCode {
                                    HStack(spacing: 8) {
                                        Image(systemName: "checkmark.shield.fill")
                                            .foregroundStyle(DSColor.success)
                                        Text("Mã máy \(code) sẽ lập tức được trả về kho sẵn sàng để giao cho người khác.")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                } else {
                                    HStack(spacing: 8) {
                                        Image(systemName: "info.circle.fill")
                                            .foregroundStyle(DSColor.warning)
                                        Text("Phiên này chưa gắn mã máy từ dữ liệu cũ. Bạn vẫn có thể kết thúc bình thường và bổ sung mã máy sau.")
                                            .font(.caption)
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                }
                            }
                        }
                    }

                    if let err = localErrorMessage {
                        DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: .destructive)
                    }

                    Button {
                        confirmCheckout(allowOverlap: false)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "stop.circle.fill")
                            Text(equipmentCode != nil ? "Trả máy \(equipmentCode!) & ra ca" : "Kết thúc phiên")
                        }
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .destructive))
                    .disabled(!preview.isValid)
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Ra ca")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
            }
            .onAppear {
                if isToday {
                    useCurrentTime = true
                    endMinute = nowMinute
                } else {
                    useCurrentTime = false
                    endMinute = standardEndMinute > startMinute ? standardEndMinute : min(startMinute + 60, 23 * 60 + 55)
                }
            }
            .alert("Trùng giờ mã máy", isPresented: Binding(
                get: { overlapAlertInfo != nil },
                set: { if !$0 { overlapAlertInfo = nil } }
            )) {
                Button("Vẫn ra ca & trả máy") {
                    overlapAlertInfo = nil
                    confirmCheckout(allowOverlap: true)
                }
                Button("Hủy", role: .cancel) { overlapAlertInfo = nil }
            } message: {
                if let info = overlapAlertInfo {
                    Text("Mã máy \(info.code) phát sinh trùng giờ mới với \(info.holder) (\(info.range)). Bạn có chắc muốn ghi nhận giờ ra ca này và trả máy không?")
                }
            }
        }
    }

    private func confirmCheckout(allowOverlap: Bool) {
        localErrorMessage = nil
        let endTime: Date? = (isToday && useCurrentTime) ? nil : proposedEndDate
        switch store.endSessionResult(sessionId: session.id, endTime: endTime, allowEquipmentTimeOverlap: allowOverlap) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            if case let DomainError.equipmentTimeConflict(code, holder, range) = error {
                overlapAlertInfo = (code, holder, range)
                return
            }
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 4. Bulk Attendance Entry / Check-In Sheet (Editable Date + Unified Start/End Dropdowns + Historical Independence)

struct BulkShiftCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let initialWorkDate: WorkDate
    let initialShift: WorkShift

    @State private var selectedDate: WorkDate
    @State private var selectedShift: WorkShift
    @State private var query = ""
    @State private var selectedIds: Set<UUID> = []
    @State private var equipmentByWorker: [UUID: UUID] = [:]
    @State private var customStartOverrides: [UUID: Int] = [:]
    @State private var customEndOverrides: [UUID: Int?] = [:]
    @State private var selectedSiteId: UUID? = nil
    @State private var newEquipmentCode = ""

    @State private var sharedStartMinute: Int = 7 * 60 + 30
    @State private var useCurrentTimeForStart = true
    @State private var sharedEndMinute: Int? = nil
    @State private var didManuallyEditStart = false
    @State private var didManuallyEditEnd = false

    @State private var overlapRetryWorkerIds: [UUID] = []
    @State private var overlapAlertMessage: String? = nil

    init(workDate: WorkDate, initialShift: WorkShift) {
        self.initialWorkDate = workDate
        self.initialShift = initialShift
        _selectedDate = State(initialValue: min(workDate, .today()))
        _selectedShift = State(initialValue: initialShift)
    }

    private var isToday: Bool { selectedDate == .today() }
    private var isActiveEntry: Bool { sharedEndMinute == nil }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAllowedMinute: Int { isToday ? nowMinute : (23 * 60 + 55) }

    private var shiftWindow: ShiftWindow {
        store.shiftWindow(for: selectedShift, on: selectedDate)
    }

    private var clampedStandardEnd: Int {
        min(shiftWindow.endMinute, 23 * 60 + 55)
    }

    private var genuineActiveWorkerIds: Set<UUID> {
        Set(
            store.db.sessions
                .filter { !$0.isDeleted && $0.state == .active && !ShiftEngine.isStalePreviousDayActive($0, schedules: store.db.shiftSchedules) }
                .map(\.workerId)
        )
    }

    /// Completed historical/same-day bulk entry allows selecting ALL workers (including today's active workers).
    /// Active bulk check-in (`Đang làm`) excludes workers who already have a live active session today.
    private var eligibleWorkers: [Worker] {
        let all = VietnameseSearch.searchWorkers(query: query, in: store.db.workers)
        if isActiveEntry {
            return all.filter { !genuineActiveWorkerIds.contains($0.id) }
        }
        return all
    }

    /// Completed bulk entry allows selecting ANY non-deleted equipment regardless of today's live custody.
    private var selectableEquipmentPool: [Equipment] {
        if isActiveEntry {
            return AttendanceService.equipmentAvailability(in: store.db).available
        }
        return VietnameseSearch.searchEquipment(query: "", in: store.db.equipment)
    }

    private var missingEquipmentCount: Int {
        selectedIds.filter { equipmentByWorker[$0] == nil }.count
    }

    private var timeValidationError: String? {
        if selectedDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        let effStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        if isToday && effStart > nowMinute {
            return "Giờ vào không được lớn hơn giờ hiện tại."
        }
        if let end = sharedEndMinute {
            if end <= effStart {
                return "Giờ ra chung phải sau giờ vào chung."
            }
            if isToday && end > nowMinute {
                return "Giờ ra không được lớn hơn giờ hiện tại."
            }
        }
        return nil
    }

    private var canSubmit: Bool {
        !selectedIds.isEmpty && missingEquipmentCount == 0 && timeValidationError == nil
    }

    private func applyDefaults(forceReset: Bool) {
        let win = store.shiftWindow(for: selectedShift, on: selectedDate)
        let curMin = MinuteFormatter.minuteOfDay(from: Date())
        if forceReset || !didManuallyEditStart {
            if selectedDate == .today() {
                sharedStartMinute = curMin
                useCurrentTimeForStart = true
            } else {
                sharedStartMinute = win.startMinute
                useCurrentTimeForStart = false
            }
        }
        if forceReset || !didManuallyEditEnd {
            if selectedDate == .today() {
                sharedEndMinute = nil
            } else {
                let targetEnd = min(win.endMinute, 23 * 60 + 55)
                sharedEndMinute = targetEnd > sharedStartMinute ? targetEnd : min(sharedStartMinute + 60, 23 * 60 + 55)
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    // Date + Shift + Shared Start/End Time
                    DSCard(padding: DSSpacing.md) {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            DSDateSelectorRow(title: "Ngày", workDate: $selectedDate)

                            Divider()

                            HStack(spacing: 6) {
                                ForEach(WorkShift.allCases) { sh in
                                    let isSelected = selectedShift == sh
                                    Button {
                                        DSHaptics.selection()
                                        selectedShift = sh
                                    } label: {
                                        Text(sh.displayNameVietnamese)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(isSelected ? .white : DSColor.inkPrimary)
                                            .frame(maxWidth: .infinity)
                                            .frame(minHeight: 38)
                                            .background(isSelected ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }

                            DSQuickTimeShortcutRow(
                                isToday: isToday,
                                standardMinute: shiftWindow.startMinute,
                                standardLabel: "Chuẩn ca",
                                isUsingCurrentLive: isToday && useCurrentTimeForStart,
                                selectedMinute: sharedStartMinute,
                                onSelectCurrent: {
                                    sharedStartMinute = nowMinute
                                    useCurrentTimeForStart = true
                                    didManuallyEditStart = true
                                },
                                onSelectStandard: {
                                    sharedStartMinute = shiftWindow.startMinute
                                    useCurrentTimeForStart = false
                                    didManuallyEditStart = true
                                }
                            )

                            DSTimeMinuteDropdown(
                                title: "Giờ vào chung",
                                minute: $sharedStartMinute,
                                minMinute: 0,
                                maxMinute: maxAllowedMinute,
                                quickCurrentMinute: isToday ? nowMinute : nil,
                                quickStandardMinute: shiftWindow.startMinute,
                                isCurrentTimeLive: isToday && useCurrentTimeForStart,
                                onSelectCurrentTime: {
                                    useCurrentTimeForStart = true
                                    didManuallyEditStart = true
                                },
                                onUserChanged: {
                                    useCurrentTimeForStart = false
                                    didManuallyEditStart = true
                                    if let curEnd = sharedEndMinute, curEnd <= sharedStartMinute {
                                        sharedEndMinute = nil
                                    }
                                }
                            )

                            DSEndTimeDropdown(
                                title: "Giờ ra chung",
                                endMinute: $sharedEndMinute,
                                startMinute: (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute,
                                maxMinute: maxAllowedMinute,
                                quickCurrentMinute: isToday ? nowMinute : nil,
                                quickStandardEndMinute: clampedStandardEnd,
                                onUserChanged: {
                                    didManuallyEditEnd = true
                                    if sharedEndMinute != nil && useCurrentTimeForStart {
                                        useCurrentTimeForStart = false
                                    }
                                }
                            )
                        }
                    }

                    // Site + Quick New Equipment
                    DSCard(padding: DSSpacing.md) {
                        VStack(spacing: DSSpacing.sm) {
                            HStack(spacing: DSSpacing.sm) {
                                TextField("Thêm nhanh mã máy mới (VD: IL43)", text: $newEquipmentCode)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .padding(9)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                    .onChange(of: newEquipmentCode) { _, newValue in
                                        let upper = Equipment.uppercaseInput(newValue)
                                        if upper != newValue { newEquipmentCode = upper }
                                    }
                                Button("Thêm") {
                                    _ = store.findOrCreateEquipment(code: newEquipmentCode)
                                    newEquipmentCode = ""
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                            }

                            HStack {
                                Label("Site chung", systemImage: "building.2")
                                    .font(.subheadline)
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                Picker("Site", selection: $selectedSiteId) {
                                    Text("Không chọn").tag(UUID?.none)
                                    ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                                        Text(site.name).tag(UUID?.some(site.id))
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                    }

                    if let timeErr = timeValidationError {
                        DSBanner(icon: "exclamationmark.triangle.fill", title: timeErr, tone: .destructive)
                    }

                    if missingEquipmentCount > 0 {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: "Còn \(missingEquipmentCount) người chưa chọn mã máy",
                            message: "Mỗi nhân công cần một mã máy riêng.",
                            tone: .warning
                        )
                    }

                    TextField("Tìm nhân công theo tên hoặc năm sinh...", text: $query)
                        .padding(10)
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DSColor.border, lineWidth: 1))

                    DSSectionHeader(title: "Chọn nhân công", trailingText: "\(selectedIds.count) đã chọn")

                    VStack(spacing: DSSpacing.sm) {
                        ForEach(eligibleWorkers) { worker in
                            let isSelected = selectedIds.contains(worker.id)
                            let hasOverride = customStartOverrides[worker.id] != nil || customEndOverrides.keys.contains(worker.id)
                            DSCard(padding: DSSpacing.md, borderColor: isSelected ? DSColor.primary.opacity(0.45) : DSColor.border) {
                                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                    Button {
                                        DSHaptics.selection()
                                        if isSelected {
                                            selectedIds.remove(worker.id)
                                            equipmentByWorker.removeValue(forKey: worker.id)
                                            customStartOverrides.removeValue(forKey: worker.id)
                                            customEndOverrides.removeValue(forKey: worker.id)
                                        } else {
                                            selectedIds.insert(worker.id)
                                            let used = Set(equipmentByWorker.values)
                                            let poolIds = Set(selectableEquipmentPool.map(\.id))
                                            if let preferred = AttendanceService.preferredEquipmentIds(for: worker.id, in: store.db)
                                                .first(where: { poolIds.contains($0) && !used.contains($0) }) {
                                                equipmentByWorker[worker.id] = preferred
                                            }
                                        }
                                    } label: {
                                        HStack {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundStyle(isSelected ? DSColor.primary : DSColor.inkMuted)
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(worker.displayNameWithBirthYear)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(DSColor.inkPrimary)
                                                if !isActiveEntry && genuineActiveWorkerIds.contains(worker.id) {
                                                    Text("Đang làm hôm nay")
                                                        .font(.caption2)
                                                        .foregroundStyle(DSColor.success)
                                                }
                                            }
                                            Spacer()
                                            if isSelected && equipmentByWorker[worker.id] == nil {
                                                DSStatusPill(text: "Chọn máy", tone: .warning)
                                            }
                                        }
                                        .frame(minHeight: 36)
                                    }
                                    .buttonStyle(.plain)

                                    if isSelected {
                                        let usedByOthers = Set(equipmentByWorker.filter { $0.key != worker.id }.values)
                                        let choices = selectableEquipmentPool.filter { !usedByOthers.contains($0.id) }
                                        HStack(spacing: DSSpacing.sm) {
                                            Picker("Mã máy", selection: Binding(
                                                get: { equipmentByWorker[worker.id] },
                                                set: { equipmentByWorker[worker.id] = $0 }
                                            )) {
                                                Text("— Chọn mã máy —").tag(UUID?.none)
                                                ForEach(choices) { eq in
                                                    Text(eq.code).tag(UUID?.some(eq.id))
                                                }
                                            }
                                            .pickerStyle(.menu)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8))

                                            Spacer()

                                            Button {
                                                if hasOverride {
                                                    customStartOverrides.removeValue(forKey: worker.id)
                                                    customEndOverrides.removeValue(forKey: worker.id)
                                                } else {
                                                    let baseStart = (isToday && useCurrentTimeForStart) ? flooredFiveMinute() : sharedStartMinute
                                                    customStartOverrides[worker.id] = baseStart
                                                    customEndOverrides[worker.id] = sharedEndMinute
                                                }
                                            } label: {
                                                Label(hasOverride ? "Dùng giờ chung" : "Giờ riêng", systemImage: "clock.badge.exclamationmark")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(hasOverride ? DSColor.warning : DSColor.primaryText)
                                            }
                                            .buttonStyle(.plain)
                                        }

                                        if hasOverride {
                                            let workerStartBinding = Binding<Int>(
                                                get: { customStartOverrides[worker.id] ?? sharedStartMinute },
                                                set: { customStartOverrides[worker.id] = $0 }
                                            )
                                            let workerEndBinding = Binding<Int?>(
                                                get: {
                                                    if customEndOverrides.keys.contains(worker.id) {
                                                        return customEndOverrides[worker.id] ?? nil
                                                    }
                                                    return sharedEndMinute
                                                },
                                                set: { customEndOverrides[worker.id] = $0 }
                                            )
                                            DSTimeMinuteDropdown(
                                                title: "Giờ vào riêng",
                                                minute: workerStartBinding,
                                                minMinute: 0,
                                                maxMinute: maxAllowedMinute,
                                                quickStandardMinute: shiftWindow.startMinute
                                            )
                                            DSEndTimeDropdown(
                                                title: "Giờ ra riêng",
                                                endMinute: workerEndBinding,
                                                startMinute: customStartOverrides[worker.id] ?? sharedStartMinute,
                                                maxMinute: maxAllowedMinute,
                                                quickCurrentMinute: isToday ? nowMinute : nil,
                                                quickStandardEndMinute: clampedStandardEnd
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Button {
                        submit(workerIds: Array(selectedIds), allowOverlap: false)
                    } label: {
                        Text(
                            isActiveEntry
                                ? "Vào \(selectedShift.displayNameVietnamese) (\(selectedIds.count) nhân công)"
                                : "Lưu \(selectedShift.displayNameVietnamese) (\(selectedIds.count) nhân công)"
                        )
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))
                    .disabled(!canSubmit)
                    .padding(.top, DSSpacing.sm)
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Vào ca hàng loạt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
            }
            .onAppear {
                if selectedSiteId == nil {
                    selectedSiteId = store.ensureDefaultSiteId()
                }
                applyDefaults(forceReset: true)
            }
            .onChange(of: selectedDate) { _, _ in
                didManuallyEditStart = false
                didManuallyEditEnd = false
                applyDefaults(forceReset: true)
                // Clear selections that are ineligible if switching back to active today
                if isActiveEntry {
                    let blocked = genuineActiveWorkerIds
                    for bid in blocked {
                        selectedIds.remove(bid)
                        equipmentByWorker.removeValue(forKey: bid)
                        customStartOverrides.removeValue(forKey: bid)
                        customEndOverrides.removeValue(forKey: bid)
                    }
                }
            }
            .onChange(of: selectedShift) { _, _ in
                applyDefaults(forceReset: false)
            }
            .alert("Trùng giờ mã máy", isPresented: Binding(
                get: { overlapAlertMessage != nil },
                set: { if !$0 { overlapAlertMessage = nil; overlapRetryWorkerIds = [] } }
            )) {
                Button("Vẫn cấp máy") {
                    let retryIds = overlapRetryWorkerIds
                    overlapAlertMessage = nil
                    overlapRetryWorkerIds = []
                    submit(workerIds: retryIds, allowOverlap: true)
                }
                Button("Chọn máy khác", role: .cancel) {
                    overlapAlertMessage = nil
                    overlapRetryWorkerIds = []
                }
            } message: {
                if let msg = overlapAlertMessage {
                    Text("\(msg)\n\nBạn có muốn vẫn cấp máy cho các nhân công này không?")
                }
            }
        }
    }

    private func submit(workerIds: [UUID], allowOverlap: Bool) {
        let res = store.bulkRecordAttendance(
            workerIds: workerIds,
            workDate: selectedDate,
            equipmentByWorker: equipmentByWorker,
            siteId: selectedSiteId,
            shift: selectedShift,
            startMinute: sharedStartMinute,
            useCurrentTimeForStart: isToday && useCurrentTimeForStart,
            endMinute: sharedEndMinute,
            startMinuteByWorker: customStartOverrides,
            endMinuteByWorker: customEndOverrides,
            allowEquipmentTimeOverlap: allowOverlap
        )
        for sid in res.succeededWorkerIds {
            selectedIds.remove(sid)
        }
        if res.failures.isEmpty {
            DSHaptics.success()
            dismiss()
        } else if !allowOverlap && !res.equipmentOverlapConflictWorkerIds.isEmpty {
            let conflictSet = Set(res.equipmentOverlapConflictWorkerIds)
            let overlapFailures = res.failures.filter { conflictSet.contains($0.workerId) }
            overlapRetryWorkerIds = res.equipmentOverlapConflictWorkerIds
            overlapAlertMessage = overlapFailures.prefix(2).map(\.message).joined(separator: "\n")
        }
    }
}

// MARK: - 5. Bulk Shift Check-Out Sheet (Concrete End Time Dropdowns + Equipment Return)

struct BulkShiftCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    let shiftFilter: WorkShift?

    @State private var selectedIds: Set<UUID> = []
    @State private var sharedEndMinute: Int = 11 * 60 + 30
    @State private var useCurrentTime = true
    @State private var customEndOverrides: [UUID: Int] = [:]
    @State private var overlapRetryWorkerIds: [UUID] = []
    @State private var overlapAlertMessage: String? = nil

    private var isToday: Bool { workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAllowedMinute: Int { isToday ? nowMinute : (23 * 60 + 55) }

    private var activeItems: [(worker: Worker, session: AttendanceSession)] {
        let activeSessions = store.db.sessions.filter { session in
            guard !session.isDeleted && session.state == .active && session.effectiveShiftDate == workDate else { return false }
            if let shiftFilter {
                return ShiftEngine.resolvedShift(for: session, schedules: store.db.shiftSchedules) == shiftFilter
            }
            return true
        }
        return activeSessions.compactMap { s in
            guard let w = store.worker(by: s.workerId), !w.isDeleted else { return nil }
            return (w, s)
        }.sorted { VietnameseSearch.fold($0.worker.fullName) < VietnameseSearch.fold($1.worker.fullName) }
    }

    private var standardEndMinute: Int {
        let sh = shiftFilter ?? ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules)
        return min(store.shiftWindow(for: sh, on: workDate).endMinute, 23 * 60 + 55)
    }

    private var hasAnyFutureCheckoutSelection: Bool {
        guard isToday else { return false }
        if !useCurrentTime && sharedEndMinute > nowMinute {
            return true
        }
        for wid in selectedIds {
            if let customMin = customEndOverrides[wid], customMin > nowMinute {
                return true
            }
        }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    DSBanner(
                        icon: "arrow.uturn.left.circle.fill",
                        title: "Tự động trả mã máy khi ra ca",
                        message: "Toàn bộ mã máy đang gắn sẽ lập tức về kho sẵn sàng. Có thể đặt giờ ra riêng cho người về sớm hoặc ở lại muộn.",
                        tone: .completed
                    )

                    DSCard(padding: DSSpacing.md) {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            Text("Giờ ra chung cho nhóm")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkPrimary)

                            DSQuickTimeShortcutRow(
                                isToday: isToday,
                                standardMinute: standardEndMinute,
                                standardLabel: "Chuẩn ca",
                                isUsingCurrentLive: isToday && useCurrentTime,
                                selectedMinute: sharedEndMinute,
                                onSelectCurrent: {
                                    sharedEndMinute = nowMinute
                                    useCurrentTime = true
                                },
                                onSelectStandard: {
                                    sharedEndMinute = standardEndMinute
                                    useCurrentTime = false
                                }
                            )

                            DSTimeMinuteDropdown(
                                title: "Giờ ra chung",
                                minute: $sharedEndMinute,
                                minMinute: 1,
                                maxMinute: maxAllowedMinute,
                                quickCurrentMinute: isToday ? nowMinute : nil,
                                quickStandardMinute: standardEndMinute,
                                isCurrentTimeLive: isToday && useCurrentTime,
                                onSelectCurrentTime: {
                                    useCurrentTime = true
                                },
                                onUserChanged: {
                                    useCurrentTime = false
                                }
                            )
                        }
                    }

                    HStack {
                        DSSectionHeader(
                            title: shiftFilter.map { "Đang làm · \($0.displayNameVietnamese)" } ?? "Đang làm việc",
                            trailingText: "\(selectedIds.count)/\(activeItems.count)"
                        )
                        Button(selectedIds.count == activeItems.count ? "Bỏ chọn hết" : "Chọn tất cả") {
                            DSHaptics.selection()
                            if selectedIds.count == activeItems.count {
                                selectedIds.removeAll()
                            } else {
                                selectedIds = Set(activeItems.map(\.worker.id))
                            }
                        }
                        .font(.caption.weight(.semibold))
                    }

                    if activeItems.isEmpty {
                        DSEmptyState(
                            icon: "checkmark.circle",
                            title: "Không có nhân công đang làm",
                            message: "Tất cả nhân công trong ca này đã kết thúc phiên."
                        )
                    } else {
                        VStack(spacing: DSSpacing.sm) {
                            ForEach(activeItems, id: \.worker.id) { item in
                                let isSelected = selectedIds.contains(item.worker.id)
                                let hasOverride = customEndOverrides[item.worker.id] != nil
                                let eqCode = store.equipment(by: item.session.equipmentId)?.code
                                DSCard(padding: DSSpacing.md, borderColor: isSelected ? DSColor.destructive.opacity(0.4) : DSColor.border) {
                                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                        Button {
                                            DSHaptics.selection()
                                            if isSelected {
                                                selectedIds.remove(item.worker.id)
                                                customEndOverrides.removeValue(forKey: item.worker.id)
                                            } else {
                                                selectedIds.insert(item.worker.id)
                                            }
                                        } label: {
                                            HStack {
                                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                    .font(.title3)
                                                    .foregroundStyle(isSelected ? DSColor.destructive : DSColor.inkMuted)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(item.worker.displayNameWithBirthYear)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundStyle(DSColor.inkPrimary)
                                                    HStack(spacing: 6) {
                                                        Text("Vào \(MinuteFormatter.formatClockColon(item.session.startMinute ?? 0))")
                                                            .font(.caption.monospacedDigit())
                                                            .foregroundStyle(DSColor.inkSecondary)
                                                        if let eqCode {
                                                            DSStatusPill(text: "Trả \(eqCode)", tone: .completed)
                                                        } else {
                                                            DSStatusPill(text: "Thiếu mã máy", tone: .warning)
                                                        }
                                                    }
                                                }
                                                Spacer()
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        if isSelected {
                                            HStack {
                                                Spacer()
                                                Button {
                                                    if hasOverride {
                                                        customEndOverrides.removeValue(forKey: item.worker.id)
                                                    } else {
                                                        customEndOverrides[item.worker.id] = (isToday && useCurrentTime) ? flooredFiveMinute() : sharedEndMinute
                                                    }
                                                } label: {
                                                    Label(hasOverride ? "Dùng giờ chung" : "Đặt giờ ra riêng", systemImage: "clock.badge.checkmark")
                                                        .font(.caption.weight(.semibold))
                                                        .foregroundStyle(hasOverride ? DSColor.warning : DSColor.primaryText)
                                                }
                                                .buttonStyle(.plain)
                                            }

                                            if hasOverride {
                                                let itemStartMin = item.session.startMinute ?? 0
                                                DSTimeMinuteDropdown(
                                                    title: "Giờ ra riêng",
                                                    minute: Binding(
                                                        get: { customEndOverrides[item.worker.id] ?? maxAllowedMinute },
                                                        set: { customEndOverrides[item.worker.id] = $0 }
                                                    ),
                                                    minMinute: min(itemStartMin + 1, maxAllowedMinute),
                                                    maxMinute: maxAllowedMinute,
                                                    quickCurrentMinute: isToday ? nowMinute : nil,
                                                    quickStandardMinute: standardEndMinute
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Button {
                        submit(workerIds: Array(selectedIds), allowOverlap: false)
                    } label: {
                        Text("Ra ca & trả máy (\(selectedIds.count) nhân công)")
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .destructive))
                    .disabled(selectedIds.isEmpty || hasAnyFutureCheckoutSelection)
                    .padding(.top, DSSpacing.sm)
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Ra ca hàng loạt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
            }
            .onAppear {
                selectedIds = Set(activeItems.map(\.worker.id))
                if isToday {
                    useCurrentTime = true
                    sharedEndMinute = nowMinute
                } else {
                    useCurrentTime = false
                    sharedEndMinute = standardEndMinute
                }
            }
            .alert("Trùng giờ mã máy khi ra ca", isPresented: Binding(
                get: { overlapAlertMessage != nil },
                set: { if !$0 { overlapAlertMessage = nil; overlapRetryWorkerIds = [] } }
            )) {
                Button("Vẫn ra ca & trả máy") {
                    let retryIds = overlapRetryWorkerIds
                    overlapAlertMessage = nil
                    overlapRetryWorkerIds = []
                    submit(workerIds: retryIds, allowOverlap: true)
                }
                Button("Hủy", role: .cancel) {
                    overlapAlertMessage = nil
                    overlapRetryWorkerIds = []
                }
            } message: {
                if let msg = overlapAlertMessage {
                    Text("\(msg)\n\nCác nhân công không trùng giờ đã được ra ca thành công. Bạn có muốn vẫn ra ca và trả máy cho các nhân công còn lại không?")
                }
            }
        }
    }

    private func submit(workerIds: [UUID], allowOverlap: Bool) {
        let sharedEnd: Date? = (isToday && useCurrentTime)
            ? nil
            : workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(sharedEndMinute * 60))
        let targetSet = Set(workerIds)
        var anchoredOverrides: [UUID: Date] = [:]
        for (wid, mins) in customEndOverrides where targetSet.contains(wid) {
            anchoredOverrides[wid] = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(mins * 60))
        }
        let res = store.bulkCheckOut(
            workerIds: workerIds,
            operationalDate: workDate,
            shift: shiftFilter,
            endTime: sharedEnd,
            endTimeByWorker: anchoredOverrides,
            allowEquipmentTimeOverlap: allowOverlap
        )
        for sid in res.succeededWorkerIds {
            selectedIds.remove(sid)
        }
        if res.failures.isEmpty {
            DSHaptics.success()
            dismiss()
        } else if !allowOverlap && !res.equipmentOverlapConflictWorkerIds.isEmpty {
            let conflictSet = Set(res.equipmentOverlapConflictWorkerIds)
            let overlapFailures = res.failures.filter { conflictSet.contains($0.workerId) }
            overlapRetryWorkerIds = res.equipmentOverlapConflictWorkerIds
            overlapAlertMessage = overlapFailures.prefix(2).map(\.message).joined(separator: "\n")
        }
    }
}

// MARK: - 6. Edit Day Attendance Sheet (Shift-Grouped Sessions + Unified Start/End Add + Advanced Quick Text)

struct EditDayAttendanceSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let workDate: WorkDate
    var preferredShift: WorkShift? = nil

    @State private var quickText = ""
    @State private var didLoadInitialFields = false
    @State private var selectedEquipmentId: UUID? = nil
    @State private var selectedSiteId: UUID? = nil
    @State private var showAdvancedQuickText = false

    @State private var editingSession: AttendanceSession? = nil
    @State private var showStructuredAdd = false
    @State private var structShift: WorkShift? = nil
    @State private var structStartMinute: Int = 7 * 60 + 30
    @State private var structEndMinute: Int? = nil
    @State private var didManuallyEditStructStart = false
    @State private var didManuallyEditStructEnd = false
    @State private var structEquipmentId: UUID? = nil
    @State private var structNewEquipmentCode = ""
    @State private var structSiteId: UUID? = nil
    @State private var overlapAlertInfo: (isQuickText: Bool, code: String, holder: String, range: String)? = nil
    @State private var localErrorMessage: String? = nil

    private var isToday: Bool { workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAllowedMinute: Int { isToday ? nowMinute : (23 * 60 + 55) }
    private var structIsActive: Bool { structEndMinute == nil }

    private var summary: DailyAttendanceSummary {
        PayrollEngine.dailySummary(
            workerId: worker.id,
            date: workDate,
            sessions: store.db.sessions,
            rules: store.db.payrollRules
        )
    }

    private var groupedSessions: [(shift: WorkShift?, label: String, sessions: [AttendanceSession])] {
        var result: [(WorkShift?, String, [AttendanceSession])] = []
        for sh in WorkShift.allCases {
            let list = summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) == sh }
            if !list.isEmpty {
                result.append((sh, sh.displayNameVietnamese, list))
            }
        }
        let unclassified = summary.sessions.filter { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) == nil }
        if !unclassified.isEmpty {
            result.append((nil, "Chưa phân ca", unclassified))
        }
        return result
    }

    private var distinctEquipmentIds: Set<UUID?> { Set(summary.sessions.map(\.equipmentId)) }
    private var distinctSiteIds: Set<UUID?> { Set(summary.sessions.map(\.siteId)) }
    private var distinctShifts: Set<WorkShift?> {
        Set(summary.sessions.map { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) })
    }
    private var hasHeterogeneousMetadata: Bool {
        distinctEquipmentIds.count > 1 || distinctSiteIds.count > 1 || distinctShifts.count > 1
    }

    private var quickParsePreview: SessionParseResult { SessionTextParser.parse(quickText) }

    private var availableEquipment: [Equipment] {
        AttendanceService.equipmentAvailability(in: store.db).available
    }

    private var workerDayAuditEvents: [AuditEvent] {
        let prefix = "\(worker.id.uuidString)|\(workDate.isoString)"
        let sessionIds = Set(summary.sessions.map { $0.id.uuidString })
        return store.db.auditLog
            .filter { $0.entityId == prefix || sessionIds.contains($0.entityId) }
            .sorted { $0.timestamp > $1.timestamp }
    }

    private func applySuggestedStructuredDefaults(forceReset: Bool) {
        let sh = structShift ?? preferredShift ?? ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules)
        let win = store.shiftWindow(for: sh, on: workDate)
        let suggestedStart = AttendanceService.suggestedNonOverlappingStartMinute(
            workerId: worker.id,
            workDate: workDate,
            shift: sh,
            in: store.db
        )
        if forceReset || !didManuallyEditStructStart {
            structStartMinute = suggestedStart
        }
        if forceReset || !didManuallyEditStructEnd {
            if isToday {
                // Default to "Đang làm" on today when adding a new session after an earlier completed one
                structEndMinute = nil
            } else {
                let targetEnd = min(win.endMinute, 23 * 60 + 55)
                if targetEnd > structStartMinute {
                    structEndMinute = targetEnd
                } else {
                    structEndMinute = min(structStartMinute + 60, 23 * 60 + 55)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    // Daily Total Summary Card
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(worker.displayNameWithBirthYear)
                                        .font(.headline)
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Text("\(workDate.weekdayVietnamese), \(workDate.displayDDMMYYYY)")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                                Spacer()
                                statusPill
                            }

                            HStack(spacing: DSSpacing.sm) {
                                DSMetricTile(
                                    title: "Tổng giờ cả ngày",
                                    value: MinuteFormatter.formatDurationShortVietnamese(summary.totalCompletedMinutes),
                                    subtitle: summary.totalCompletedMinutes >= 480 ? "Mức ≥8h (30.000đ/h)" : "Mức <8h (25.000đ/h)",
                                    tone: .completed
                                )
                                DSMetricTile(
                                    title: "Tiền công ngày",
                                    value: CurrencyFormatter.formatVND(summary.dailyWageVND),
                                    subtitle: "Làm tròn lên 5.000 đ",
                                    tone: .active
                                )
                            }
                        }
                    }

                    // Shift-Grouped Sessions Section
                    DSSectionHeader(title: "Các phiên trong ngày", trailingText: "\(summary.sessions.count) phiên")

                    if groupedSessions.isEmpty {
                        DSEmptyState(
                            icon: "clock",
                            title: "Chưa có phiên nào",
                            message: "Thêm phiên mới bên dưới để ghi nhận giờ làm cho nhân công."
                        )
                    } else {
                        ForEach(groupedSessions, id: \.label) { group in
                            DSCard(padding: DSSpacing.md) {
                                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                    HStack {
                                        if let sh = group.shift {
                                            DSStatusPill(text: sh.displayNameVietnamese, icon: sh.symbolName, tone: sh == .evening ? .evening : .completed)
                                            let shiftSum = ShiftEngine.workerShiftSummary(
                                                workerId: worker.id,
                                                shift: sh,
                                                date: workDate,
                                                sessions: summary.sessions,
                                                schedules: store.db.shiftSchedules
                                            )
                                            Spacer()
                                            if let net = shiftSum.formattedNetAdjustmentVietnamese {
                                                Text("\(MinuteFormatter.formatDurationShortVietnamese(shiftSum.completedMinutes)) · \(net)")
                                                    .font(.caption.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle((shiftSum.netAdjustmentMinutes ?? 0) < 0 ? DSColor.warning : DSColor.success)
                                            } else if shiftSum.completedMinutes > 0 {
                                                Text(MinuteFormatter.formatDurationShortVietnamese(shiftSum.completedMinutes))
                                                    .font(.caption.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(DSColor.inkSecondary)
                                            }
                                        } else {
                                            DSStatusPill(text: "Chưa phân ca", icon: "questionmark.circle", tone: .warning)
                                            Spacer()
                                        }
                                    }

                                    ForEach(group.sessions) { session in
                                        HStack(spacing: DSSpacing.sm) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(session.formattedRangeVietnamese)
                                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(DSColor.inkPrimary)
                                                HStack(spacing: 6) {
                                                    if let dur = session.durationMinutes {
                                                        Text(MinuteFormatter.formatDurationShortVietnamese(dur))
                                                            .font(.caption.monospacedDigit())
                                                            .foregroundStyle(DSColor.inkSecondary)
                                                    }
                                                    if let eq = store.equipment(by: session.equipmentId)?.code {
                                                        DSStatusPill(text: eq, icon: "camera.fill", tone: .completed)
                                                    } else {
                                                        DSStatusPill(text: "Thiếu mã máy", tone: .warning)
                                                    }
                                                    if let siteName = store.site(by: session.siteId)?.name {
                                                        Text(siteName)
                                                            .font(.caption)
                                                            .foregroundStyle(DSColor.inkSecondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                            }
                                            Spacer()
                                            DSIconButton(
                                                systemName: "pencil",
                                                accessibilityLabelText: "Sửa phiên",
                                                tone: .editSubtle
                                            ) {
                                                editingSession = session
                                            }

                                            Button(role: .destructive) {
                                                store.deleteSession(session.id)
                                                syncFieldsFromCurrentSummary()
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.subheadline)
                                                    .foregroundStyle(DSColor.destructive)
                                                    .frame(width: 44, height: 44)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel("Xóa phiên")
                                        }
                                        .padding(.vertical, 4)
                                    }
                                }
                            }
                        }
                    }

                    // Unified Structured Add Session Card (No Đang làm/Hoàn tất toggle, No Overnight toggle)
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            Button {
                                showStructuredAdd.toggle()
                                if showStructuredAdd {
                                    didManuallyEditStructStart = false
                                    didManuallyEditStructEnd = false
                                    localErrorMessage = nil
                                    applySuggestedStructuredDefaults(forceReset: true)
                                }
                            } label: {
                                HStack {
                                    Label("Thêm phiên mới", systemImage: "plus.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                    Spacer()
                                    Image(systemName: showStructuredAdd ? "chevron.up" : "chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.inkMuted)
                                }
                                .frame(minHeight: 36)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if showStructuredAdd {
                                Divider()

                                Picker("Ca làm việc", selection: $structShift) {
                                    Text("Tự nhận").tag(WorkShift?.none)
                                    ForEach(WorkShift.allCases) { sh in
                                        Text(sh.shortNameVietnamese).tag(WorkShift?.some(sh))
                                    }
                                }
                                .pickerStyle(.segmented)
                                .onChange(of: structShift) { _, _ in
                                    localErrorMessage = nil
                                    applySuggestedStructuredDefaults(forceReset: false)
                                }

                                let effectiveShift = structShift ?? ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules)
                                let shiftWin = store.shiftWindow(for: effectiveShift, on: workDate)

                                DSTimeMinuteDropdown(
                                    title: "Giờ vào",
                                    minute: $structStartMinute,
                                    minMinute: 0,
                                    maxMinute: maxAllowedMinute,
                                    quickCurrentMinute: isToday ? nowMinute : nil,
                                    quickStandardMinute: shiftWin.startMinute,
                                    onUserChanged: {
                                        didManuallyEditStructStart = true
                                        localErrorMessage = nil
                                        if let curEnd = structEndMinute, curEnd <= structStartMinute {
                                            structEndMinute = nil
                                        }
                                    }
                                )

                                DSEndTimeDropdown(
                                    title: "Giờ ra",
                                    endMinute: $structEndMinute,
                                    startMinute: structStartMinute,
                                    maxMinute: maxAllowedMinute,
                                    quickCurrentMinute: isToday ? nowMinute : nil,
                                    quickStandardEndMinute: min(shiftWin.endMinute, 23 * 60 + 55),
                                    onUserChanged: {
                                        didManuallyEditStructEnd = true
                                        localErrorMessage = nil
                                    }
                                )

                                HStack(spacing: DSSpacing.sm) {
                                    TextField("Thêm mã máy mới (VD: IL20)", text: $structNewEquipmentCode)
                                        .textInputAutocapitalization(.characters)
                                        .autocorrectionDisabled()
                                        .padding(9)
                                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                        .onChange(of: structNewEquipmentCode) { _, newValue in
                                            let upper = Equipment.uppercaseInput(newValue)
                                            if upper != newValue { structNewEquipmentCode = upper }
                                        }
                                    Button("Thêm") {
                                        if let eq = store.findOrCreateEquipment(code: structNewEquipmentCode) {
                                            structEquipmentId = eq.id
                                            structNewEquipmentCode = ""
                                            localErrorMessage = nil
                                        }
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                    .disabled(structNewEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                                }

                                let choices = structIsActive
                                    ? availableEquipment
                                    : VietnameseSearch.searchEquipment(query: "", in: store.db.equipment)
                                HStack {
                                    Text(structIsActive ? "Mã máy (bắt buộc)" : "Mã máy")
                                        .font(.subheadline)
                                    Spacer()
                                    Picker("Mã máy", selection: $structEquipmentId) {
                                        Text(structIsActive ? "— Chọn máy —" : "Không chọn").tag(UUID?.none)
                                        ForEach(choices) { eq in
                                            Text(eq.code).tag(UUID?.some(eq.id))
                                        }
                                    }
                                    .labelsHidden()
                                    .onChange(of: structEquipmentId) { _, _ in localErrorMessage = nil }
                                }

                                HStack {
                                    Text("Site")
                                        .font(.subheadline)
                                    Spacer()
                                    Picker("Site", selection: $structSiteId) {
                                        Text("Không chọn").tag(UUID?.none)
                                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                                            Text(site.name).tag(UUID?.some(site.id))
                                        }
                                    }
                                    .labelsHidden()
                                    .onChange(of: structSiteId) { _, _ in localErrorMessage = nil }
                                }

                                if let err = localErrorMessage {
                                    DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: .destructive)
                                }

                                Button("Lưu phiên mới") {
                                    saveNewStructuredSession(allowOverlap: false)
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .primary))
                                .disabled(structIsActive && structEquipmentId == nil)
                            }
                        }
                    }

                    // Advanced Multi-Line Quick Text Entry (Secondary / Collapsible)
                    DSCard {
                        DisclosureGroup("Nhập nhanh cả ngày dạng văn bản (nâng cao)", isExpanded: $showAdvancedQuickText) {
                            VStack(alignment: .leading, spacing: DSSpacing.md) {
                                TextField(
                                    "Mỗi phiên một dòng, VD:\n7h30-11h30\n13h-",
                                    text: $quickText,
                                    axis: .vertical
                                )
                                .lineLimit(4...10)
                                .font(.body.monospacedDigit())
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .padding(10)
                                .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))

                                Text("Hỗ trợ h, g, : và mỗi phiên một dòng (hoặc phẩy/gạch chéo). Nhập riêng giờ vào (VD: 13h hoặc 13h-) cho phiên đang làm.")
                                    .font(.caption2)
                                    .foregroundStyle(DSColor.inkSecondary)

                                if !quickText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    if !quickParsePreview.errors.isEmpty {
                                        Text(quickParsePreview.errors.joined(separator: "\n"))
                                            .font(.caption)
                                            .foregroundStyle(DSColor.destructive)
                                    } else {
                                        let mins = quickParsePreview.totalCompletedMinutes
                                        let activeCount = quickParsePreview.tokens.filter { $0.startMinute != nil && $0.endMinute == nil && !$0.isExplicitIncompleteMarker }.count
                                        let wage = PayrollEngine.dailyWageVND(
                                            totalMinutes: mins,
                                            rule: PayrollEngine.rule(for: workDate, rules: store.db.payrollRules)
                                        )
                                        HStack {
                                            Text(
                                                activeCount > 0
                                                    ? "\(quickParsePreview.tokens.count) phiên (\(activeCount) đang làm) · \(MinuteFormatter.formatDurationCompact(mins))"
                                                    : "\(quickParsePreview.tokens.count) phiên · \(MinuteFormatter.formatDurationCompact(mins))"
                                            )
                                            Spacer()
                                            Text(CurrencyFormatter.formatVND(wage))
                                                .bold()
                                                .foregroundStyle(DSColor.primaryText)
                                        }
                                        .font(.caption.monospacedDigit())
                                    }
                                }

                                if hasHeterogeneousMetadata {
                                    DSBanner(
                                        icon: "info.circle.fill",
                                        title: "Bảo toàn ca, mã máy & Site từng phiên",
                                        message: "Hệ thống tự khớp theo mốc giờ (không phụ thuộc thứ tự dòng). Nếu muốn đổi nhiều khoảng giờ cùng lúc hoặc thêm/bớt phiên, hãy chỉnh trực tiếp từng phiên ở trên.",
                                        tone: .completed
                                    )
                                } else {
                                    HStack {
                                        Text("Mã máy mặc định")
                                            .font(.caption)
                                        Spacer()
                                        Picker("Mã máy", selection: $selectedEquipmentId) {
                                            Text("Không chọn").tag(UUID?.none)
                                            ForEach(VietnameseSearch.searchEquipment(query: "", in: store.db.equipment)) { eq in
                                                Text(eq.code).tag(UUID?.some(eq.id))
                                            }
                                        }
                                        .labelsHidden()
                                    }
                                    HStack {
                                        Text("Site")
                                            .font(.caption)
                                        Spacer()
                                        Picker("Site", selection: $selectedSiteId) {
                                            Text("Không chọn").tag(UUID?.none)
                                            ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                                                Text(site.name).tag(UUID?.some(site.id))
                                            }
                                        }
                                        .labelsHidden()
                                    }
                                }

                                Button("Lưu theo chuỗi giờ") {
                                    saveQuickText(allowOverlap: false)
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .secondary))
                            }
                            .padding(.top, DSSpacing.md)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                    }

                    if !workerDayAuditEvents.isEmpty {
                        DSCard {
                            DisclosureGroup("Lịch sử chỉnh sửa (\(workerDayAuditEvents.count))") {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(workerDayAuditEvents.prefix(10)) { ev in
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(ev.summary)
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(DSColor.inkPrimary)
                                            Text(ev.timestamp.formatted(date: .numeric, time: .shortened))
                                                .font(.caption2)
                                                .foregroundStyle(DSColor.inkMuted)
                                        }
                                    }
                                }
                                .padding(.top, DSSpacing.sm)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.inkSecondary)
                        }
                    }
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Chi tiết chấm công")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { dismiss() }
                }
            }
            .sheet(item: $editingSession) { session in
                EditSingleSessionSheet(worker: worker, session: session) {
                    syncFieldsFromCurrentSummary()
                }
                .environmentObject(store)
            }
            .onAppear {
                if !didLoadInitialFields {
                    syncFieldsFromCurrentSummary()
                    let sh = preferredShift ?? ShiftEngine.suggestedShift(schedules: store.db.shiftSchedules)
                    structShift = sh
                    applySuggestedStructuredDefaults(forceReset: true)
                    if structSiteId == nil {
                        structSiteId = store.ensureDefaultSiteId()
                    }
                    didLoadInitialFields = true
                }
            }
            .alert("Trùng giờ mã máy", isPresented: Binding(
                get: { overlapAlertInfo != nil },
                set: { if !$0 { overlapAlertInfo = nil } }
            )) {
                Button("Vẫn cấp máy") {
                    let isQuick = overlapAlertInfo?.isQuickText ?? false
                    overlapAlertInfo = nil
                    if isQuick {
                        saveQuickText(allowOverlap: true)
                    } else {
                        saveNewStructuredSession(allowOverlap: true)
                    }
                }
                Button("Chọn máy khác") {
                    if overlapAlertInfo?.isQuickText == true {
                        selectedEquipmentId = nil
                    } else {
                        structEquipmentId = nil
                    }
                    overlapAlertInfo = nil
                }
                Button("Hủy", role: .cancel) { overlapAlertInfo = nil }
            } message: {
                if let info = overlapAlertInfo {
                    Text("Mã máy \(info.code) có khoảng giờ trùng với \(info.holder) (\(info.range)). Bạn vẫn muốn lưu với mã máy này không?")
                }
            }
        }
    }

    private func saveNewStructuredSession(allowOverlap: Bool) {
        localErrorMessage = nil
        switch store.upsertStructuredSessionResult(
            workerId: worker.id,
            workDate: workDate,
            startMinute: structStartMinute,
            endMinute: structEndMinute,
            crossesMidnight: false,
            shift: structShift,
            updateShift: true,
            equipmentId: structEquipmentId,
            siteId: structSiteId,
            requireEquipmentForNewActive: true,
            allowEquipmentTimeOverlap: allowOverlap
        ) {
        case .success:
            DSHaptics.success()
            showStructuredAdd = false
            didManuallyEditStructStart = false
            didManuallyEditStructEnd = false
            syncFieldsFromCurrentSummary()
        case .failure(let error):
            if case let DomainError.equipmentTimeConflict(code, holder, range) = error {
                overlapAlertInfo = (false, code, holder, range)
                return
            }
            localErrorMessage = error.localizedDescription
        }
    }

    private func saveQuickText(allowOverlap: Bool) {
        localErrorMessage = nil
        switch store.saveDaySessionsFromTextResult(
            workerId: worker.id,
            workDate: workDate,
            text: quickText,
            equipmentId: hasHeterogeneousMetadata ? nil : selectedEquipmentId,
            siteId: hasHeterogeneousMetadata ? nil : selectedSiteId,
            allowIncomplete: true,
            allowEquipmentTimeOverlap: allowOverlap
        ) {
        case .success:
            DSHaptics.success()
            syncFieldsFromCurrentSummary()
        case .failure(let error):
            if case let DomainError.equipmentTimeConflict(code, holder, range) = error {
                overlapAlertInfo = (true, code, holder, range)
                return
            }
            store.errorBanner = error.localizedDescription
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        switch summary.status {
        case .active: DSStatusPill(text: "Đang làm", icon: "circle.fill", tone: .active)
        case .completed: DSStatusPill(text: "Hoàn tất", icon: "checkmark", tone: .completed)
        case .incomplete: DSStatusPill(text: "Chưa chốt giờ", icon: "exclamationmark.triangle.fill", tone: .warning)
        case .empty: DSStatusPill(text: "Chưa chấm", tone: .neutral)
        }
    }

    private func syncFieldsFromCurrentSummary() {
        quickText = SessionTextParser.formatSessionsForEditing(summary.sessions)
        if distinctEquipmentIds.count == 1, let onlyEq = distinctEquipmentIds.first {
            selectedEquipmentId = onlyEq
        } else {
            selectedEquipmentId = nil
        }
        if distinctSiteIds.count == 1, let onlySite = distinctSiteIds.first {
            selectedSiteId = onlySite
        } else {
            selectedSiteId = nil
        }
        if structEquipmentId == nil {
            structEquipmentId = selectedEquipmentId
        }
        if structSiteId == nil {
            structSiteId = selectedSiteId
        }
    }
}

// MARK: - 7. Edit Single Session Sheet (Unified Start/End Dropdowns + Exact-Minute Preservation, No Overnight Toggle)

struct EditSingleSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let session: AttendanceSession
    let initialForceCompleted: Bool
    let onSaved: () -> Void

    @State private var selectedShift: WorkShift?
    @State private var startMinute: Int = 7 * 60 + 30
    @State private var endMinute: Int? = nil
    @State private var equipmentId: UUID? = nil
    @State private var siteId: UUID? = nil
    @State private var notes = ""
    @State private var newEquipmentCode = ""
    @State private var overlapAlertInfo: (code: String, holder: String, range: String)? = nil
    @State private var localErrorMessage: String? = nil

    init(
        worker: Worker,
        session: AttendanceSession,
        initialForceCompleted: Bool = false,
        onSaved: @escaping () -> Void
    ) {
        self.worker = worker
        self.session = session
        self.initialForceCompleted = initialForceCompleted
        self.onSaved = onSaved
        _selectedShift = State(initialValue: session.shift)
    }

    private var isToday: Bool { session.workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAllowedMinute: Int { isToday ? nowMinute : (23 * 60 + 55) }

    var body: some View {
        NavigationStack {
            Form {
                if let err = localErrorMessage {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(DSColor.destructive)
                    }
                }

                Section("Phiên làm việc · \(worker.displayNameWithBirthYear)") {
                    LabeledContent("Ngày", value: session.workDate.displayDDMMYYYY)

                    Picker("Ca làm việc", selection: $selectedShift) {
                        Text("Chưa phân ca").tag(WorkShift?.none)
                        ForEach(WorkShift.allCases) { sh in
                            Text(sh.displayNameVietnamese).tag(WorkShift?.some(sh))
                        }
                    }

                    let shiftWin = selectedShift.map { store.shiftWindow(for: $0, on: session.workDate) }

                    DSTimeMinuteDropdown(
                        title: "Giờ vào",
                        minute: $startMinute,
                        minMinute: 0,
                        maxMinute: maxAllowedMinute,
                        quickCurrentMinute: isToday ? nowMinute : nil,
                        quickStandardMinute: shiftWin?.startMinute,
                        onUserChanged: {
                            localErrorMessage = nil
                            if let curEnd = endMinute, curEnd <= startMinute {
                                endMinute = nil
                            }
                        }
                    )

                    DSEndTimeDropdown(
                        title: "Giờ ra",
                        endMinute: $endMinute,
                        startMinute: startMinute,
                        maxMinute: maxAllowedMinute,
                        quickCurrentMinute: isToday ? nowMinute : nil,
                        quickStandardEndMinute: shiftWin.map { min($0.endMinute, 23 * 60 + 55) },
                        onUserChanged: {
                            localErrorMessage = nil
                        }
                    )

                    if endMinute == nil {
                        Text("Phiên đang làm — chọn giờ cụ thể ở mục Giờ ra để hoàn tất và trả máy.")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                }

                Section("Mã máy & Site của riêng phiên này") {
                    HStack {
                        TextField("Thêm mã máy mới (VD: IL20)", text: $newEquipmentCode)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .onChange(of: newEquipmentCode) { _, newValue in
                                let upper = Equipment.uppercaseInput(newValue)
                                if upper != newValue { newEquipmentCode = upper }
                            }
                        Button("Thêm") {
                            if let eq = store.findOrCreateEquipment(code: newEquipmentCode) {
                                equipmentId = eq.id
                                newEquipmentCode = ""
                                localErrorMessage = nil
                            }
                        }
                        .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    Picker("Mã máy", selection: $equipmentId) {
                        Text("Không chọn").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchEquipment(query: "", in: store.db.equipment)) { eq in
                            Text(eq.code).tag(UUID?.some(eq.id))
                        }
                    }
                    .onChange(of: equipmentId) { _, _ in localErrorMessage = nil }

                    Picker("Site", selection: $siteId) {
                        Text("Không chọn").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                            Text(site.name).tag(UUID?.some(site.id))
                        }
                    }
                    .onChange(of: siteId) { _, _ in localErrorMessage = nil }

                    TextField("Ghi chú (tùy chọn)", text: $notes)
                }
            }
            .navigationTitle("Sửa phiên")
            .onAppear {
                // Preserve exact untouched timestamps (e.g. 08:03, 10:08, 10:17, or legacy 24:00) verbatim!
                startMinute = session.startMinute ?? 7 * 60 + 30
                if initialForceCompleted {
                    if let existingEnd = session.endMinute {
                        endMinute = existingEnd
                    } else if isToday {
                        endMinute = max(startMinute + 5, nowMinute)
                    } else {
                        endMinute = min(startMinute + 60, 23 * 60 + 55)
                    }
                } else if session.state == .active {
                    endMinute = nil
                } else if let existingEnd = session.endMinute {
                    endMinute = existingEnd
                } else {
                    endMinute = nil
                }
                equipmentId = session.equipmentId
                siteId = session.siteId
                notes = session.notes
                selectedShift = session.shift ?? ShiftEngine.resolvedShift(for: session, schedules: store.db.shiftSchedules)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu phiên") {
                        saveEdit(allowOverlap: false)
                    }
                }
            }
            .alert("Trùng giờ mã máy", isPresented: Binding(
                get: { overlapAlertInfo != nil },
                set: { if !$0 { overlapAlertInfo = nil } }
            )) {
                Button("Vẫn cấp máy") {
                    overlapAlertInfo = nil
                    saveEdit(allowOverlap: true)
                }
                Button("Chọn máy khác") {
                    overlapAlertInfo = nil
                    equipmentId = nil
                }
                Button("Hủy", role: .cancel) { overlapAlertInfo = nil }
            } message: {
                if let info = overlapAlertInfo {
                    Text("Mã máy \(info.code) có khoảng giờ trùng với \(info.holder) (\(info.range)). Bạn vẫn muốn lưu phiên này với mã máy \(info.code) không?")
                }
            }
        }
    }

    private func saveEdit(allowOverlap: Bool) {
        localErrorMessage = nil
        switch store.upsertStructuredSessionResult(
            sessionId: session.id,
            workerId: worker.id,
            workDate: session.workDate,
            startMinute: startMinute,
            endMinute: endMinute,
            crossesMidnight: false,
            shift: selectedShift,
            updateShift: true,
            equipmentId: equipmentId,
            siteId: siteId,
            notes: notes,
            requireEquipmentForNewActive: true,
            allowEquipmentTimeOverlap: allowOverlap
        ) {
        case .success:
            DSHaptics.success()
            onSaved()
            dismiss()
        case .failure(let error):
            if case let DomainError.equipmentTimeConflict(code, holder, range) = error {
                overlapAlertInfo = (code, holder, range)
                return
            }
            localErrorMessage = error.localizedDescription
        }
    }
}
