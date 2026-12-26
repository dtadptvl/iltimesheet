import SwiftUI
import ILTimesheetCore

// MARK: - Shared One-Tap Same-Day Future-Start Warning Card

private struct DSFutureStartWarningCard: View {
    let message: String
    let actionTitle: String
    let isEnabled: Bool
    let onApprove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(DSColor.warning)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Giờ vào lớn hơn giờ hiện tại")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                    Text(message)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(DSColor.inkSecondary)
                }
            }
            Button {
                onApprove()
            } label: {
                Text(actionTitle)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 40)
            }
            .buttonStyle(.borderedProminent)
            .tint(DSColor.warning)
            .disabled(!isEnabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DSColor.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                .strokeBorder(DSColor.warning.opacity(0.45), lineWidth: 1)
        )
    }
}

// MARK: - 1. Simple Daily Check-In Sheet (`Vào ca`)

struct ShiftCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let initialWorkDate: WorkDate
    let preselectedWorker: Worker?
    let defaultSiteId: UUID?

    @State private var selectedDate: WorkDate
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
    @State private var useCurrentTimeForStart = false
    @State private var endMinute: Int? = nil
    @State private var didManuallyEditStart = false
    @State private var didManuallyEditEnd = false
    @State private var notes = ""

    // Interactive alerts & inline checkout
    @State private var transferAlertInfo: (equipmentId: UUID, code: String, holder: String, allowFutureStartToday: Bool)? = nil
    @State private var checkoutTargetFromSheet: (worker: Worker, session: AttendanceSession)? = nil
    @State private var localErrorMessage: String? = nil

    init(
        workDate: WorkDate,
        preselectedWorker: Worker? = nil,
        defaultSiteId: UUID? = nil
    ) {
        self.initialWorkDate = workDate
        self.preselectedWorker = preselectedWorker
        self.defaultSiteId = defaultSiteId
        _selectedDate = State(initialValue: min(workDate, .today()))
        _selectedWorkerId = State(initialValue: preselectedWorker?.id)
        _selectedSiteId = State(initialValue: defaultSiteId)
    }

    private var isToday: Bool { selectedDate == .today() }
    private var isActiveEntry: Bool { endMinute == nil }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }

    private var selectedWorkerBlockedIntervals: [DSBlockedTimeInterval] {
        guard let wid = selectedWorkerId else { return [] }
        let sameDaySessions = store.db.sessions.filter {
            !$0.isDeleted && $0.workerId == wid && $0.workDate == selectedDate
        }
        return DSBlockedTimeInterval.from(sessions: sameDaySessions)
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

    private var effectiveSiteScopeId: UUID? {
        selectedSiteId ?? store.resolvedDefaultSiteId
    }

    private var matchingWorkers: [Worker] {
        VietnameseSearch.searchWorkers(query: workerQuery, in: store.db.workers, siteId: effectiveSiteScopeId)
    }

    private var liveAvailability: (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        AttendanceService.equipmentAvailability(in: store.db, siteId: effectiveSiteScopeId)
    }

    /// Completed historical/same-day attendance can use ANY non-deleted equipment in the selected Site regardless of today's live custody.
    /// Live active check-ins show currently available equipment in deterministic natural ascending order (`IL04, IL09, ...`).
    private var selectableEquipment: [Equipment] {
        let pool: [Equipment] = isActiveEntry
            ? liveAvailability.available
            : store.db.equipment.filter { !$0.isDeleted && $0.isActive && (effectiveSiteScopeId == nil || $0.siteId == effectiveSiteScopeId) }
        return VietnameseSearch.searchEquipment(query: equipmentQuery, in: pool)
    }

    private var selectedWorker: Worker? {
        selectedWorkerId.flatMap { store.worker(by: $0) }
    }

    private var effectiveStartMinute: Int {
        (isToday && useCurrentTimeForStart) ? nowMinute : startMinute
    }

    private var futureStartWarning: (startMinute: Int, nowMinute: Int)? {
        guard isToday, isActiveEntry, effectiveStartMinute > nowMinute else { return nil }
        return (effectiveStartMinute, nowMinute)
    }

    private var timeValidationError: String? {
        if selectedDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        let effStart = effectiveStartMinute
        if let end = endMinute {
            if isToday && effStart > nowMinute {
                return "Không thể tạo phiên hoàn tất với giờ vào lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
            }
            if end <= effStart {
                return "Giờ ra (\(MinuteFormatter.formatClockColon(end))) phải sau giờ vào (\(MinuteFormatter.formatClockColon(effStart)))."
            }
            if isToday && end > maxAuthorizedEndMinute {
                return "Giờ ra tối đa hiện tại là \(MinuteFormatter.formatClockColon(maxAuthorizedEndMinute))."
            }
        }
        return nil
    }

    private var missingPrerequisiteMessage: String? {
        if selectedWorkerId == nil && selectedEquipmentId == nil {
            return "Vui lòng chọn nhân công và mã máy."
        }
        if selectedWorkerId == nil {
            return "Vui lòng chọn nhân công."
        }
        if selectedEquipmentId == nil {
            return "Vui lòng chọn hoặc thêm mã máy."
        }
        return nil
    }

    private var canApproveFutureStart: Bool {
        selectedWorkerId != nil && selectedEquipmentId != nil && timeValidationError == nil
    }

    private var canSubmit: Bool {
        canApproveFutureStart && futureStartWarning == nil
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func applyDefaultsForDate(forceResetTimes: Bool) {
        let now = Date()
        if forceResetTimes || !didManuallyEditStart {
            startMinute = AttendanceService.suggestedRoundedStartMinute(
                forWorker: selectedWorkerId,
                on: selectedDate,
                in: store.db,
                now: now
            )
            useCurrentTimeForStart = false
        }

        if forceResetTimes || !didManuallyEditEnd {
            let workerAlreadyActive = selectedWorkerId.map { genuineActiveSessionByWorker[$0] != nil } ?? false
            if selectedDate == .today() && !workerAlreadyActive {
                endMinute = nil // Đang làm
            } else {
                let suggestedEnd = min(startMinute + 240, 23 * 60 + 55)
                endMinute = suggestedEnd > startMinute ? suggestedEnd : min(startMinute + 60, 23 * 60 + 55)
            }
        } else if let curEnd = endMinute {
            if selectedDate == .today() && curEnd > maxAuthorizedEndMinute {
                endMinute = nil
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    dateCard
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { submit() }
                        .fontWeight(.semibold)
                        .disabled(!canSubmit)
                }
            }
            .onAppear {
                if selectedSiteId == nil {
                    selectedSiteId = defaultSiteId ?? store.ensureDefaultSiteId()
                }
                applyDefaultsForDate(forceResetTimes: true)
                if let preselected = preselectedWorker {
                    selectedWorkerId = preselected.id
                }
            }
            .onChange(of: selectedDate) { _, _ in
                localErrorMessage = nil
                didManuallyEditStart = false
                didManuallyEditEnd = false
                applyDefaultsForDate(forceResetTimes: true)
            }
            .onChange(of: selectedWorkerId) { _, _ in
                localErrorMessage = nil
                if !didManuallyEditStart {
                    applyDefaultsForDate(forceResetTimes: false)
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
            .alert("Chuyển máy đang sử dụng?", isPresented: Binding(
                get: { transferAlertInfo != nil },
                set: { if !$0 { transferAlertInfo = nil } }
            )) {
                Button("Chuyển máy & vào ca") {
                    if let info = transferAlertInfo {
                        transferAlertInfo = nil
                        performTransfer(equipmentId: info.equipmentId, allowFutureStartToday: info.allowFutureStartToday)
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
                Text("Đã có nhân công trùng tên/năm sinh trong Site này: \(names). Bạn có chắc muốn tạo hồ sơ mới cho người khác không?")
            }
        }
    }

    // MARK: - Extracted Subviews

    private var dateCard: some View {
        DSCard(padding: DSSpacing.md) {
            DSDateSelectorRow(title: "Ngày", workDate: $selectedDate)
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
                                    Text("Đang làm hôm nay · không ảnh hưởng phiên hôm nay")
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
                                TextField("Năm sinh / CCCD", text: $newWorkerBirthYear)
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
                            TextField("Tìm tên, năm sinh hoặc CCCD...", text: $workerQuery)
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
                        switch store.findOrCreateEquipmentResult(code: newEquipmentCode, siteId: effectiveSiteScopeId) {
                        case .success(let eq):
                            selectedEquipmentId = eq.id
                            newEquipmentCode = ""
                        case .failure(let error):
                            localErrorMessage = error.localizedDescription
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
                            Button {
                                DSHaptics.selection()
                                dismissKeyboard()
                                selectedEquipmentId = eq.id
                            } label: {
                                Text(eq.code)
                                    .font(.subheadline.weight(.bold).monospacedDigit())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .foregroundStyle(isSelected ? .white : DSColor.inkPrimary)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 40)
                                    .padding(.horizontal, 6)
                                    .background(isSelected ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9)
                                            .strokeBorder(isSelected ? Color.clear : DSColor.border, lineWidth: 1)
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
                    DisclosureGroup("Máy đang bận (\(liveAvailability.occupied.count))") {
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
                                            transferAlertInfo = (item.equipment.id, item.equipment.code, item.holder.displayNameWithBirthYear, false)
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
                DSTimeMinuteDropdown(
                    title: "Giờ vào",
                    minute: $startMinute,
                    minMinute: 0,
                    maxMinute: 23 * 60 + 55,
                    blockedIntervals: selectedWorkerBlockedIntervals,
                    quickCurrentMinute: isToday ? nowMinute : nil,
                    quickSuggestedMinute: isToday ? AttendanceService.suggestedRoundedStartMinute(forWorker: selectedWorkerId, on: selectedDate, in: store.db, now: Date()) : nil,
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
                    maxMinute: 23 * 60 + 55,
                    blockedIntervals: selectedWorkerBlockedIntervals,
                    allowActiveOption: selectedWorkerId.map { genuineActiveSessionByWorker[$0] == nil } ?? true,
                    quickCurrentMinute: isToday ? nowMinute : nil,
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
                    Text("\(MinuteFormatter.formatClockColon(effStart))–\(MinuteFormatter.formatClockColon(end)) · \(MinuteFormatter.formatDurationShortVietnamese(mins))")
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(DSColor.primaryText)
                }
            }
        }
    }

    @ViewBuilder
    private var siteAndConfirmSection: some View {
        if let timeErr = timeValidationError {
            DSBanner(icon: "exclamationmark.triangle.fill", title: timeErr, tone: .destructive)
        } else if let err = localErrorMessage {
            DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: .destructive)
        } else if let missing = missingPrerequisiteMessage {
            DSBanner(icon: "info.circle.fill", title: missing, tone: .warning)
        }

        if let warn = futureStartWarning {
            DSFutureStartWarningCard(
                message: "Giờ vào: \(MinuteFormatter.formatClockColon(warn.startMinute)) — Hiện tại: \(MinuteFormatter.formatClockColon(warn.nowMinute)).",
                actionTitle: "Vẫn thêm",
                isEnabled: canApproveFutureStart
            ) {
                submit(allowFutureStartToday: true)
            }
        }

        Button {
            submit(allowFutureStartToday: false)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isActiveEntry ? "play.circle.fill" : "checkmark.circle.fill")
                Text(isActiveEntry ? "Xác nhận vào" : "Lưu chấm công")
            }
        }
        .buttonStyle(DSActionButtonStyle(variant: .primary))
        .disabled(!canSubmit)
    }

    private func createInlineWorker(forceAllowDuplicate: Bool) {
        localErrorMessage = nil
        let parsed: ParsedWorkerIdentifier
        switch Worker.parseIdentifier(newWorkerBirthYear) {
        case .success(let value):
            parsed = value
        case .failure(let err):
            localErrorMessage = err.localizedDescription
            return
        }
        let year: Int?
        let cccd: String?
        switch parsed {
        case .empty:
            year = nil; cccd = nil
        case .birthYear(let y):
            year = y; cccd = nil
        case .cccd(let digits):
            year = nil; cccd = digits
        }
        if !forceAllowDuplicate {
            let dups = VietnameseSearch.potentialDuplicates(
                fullName: newWorkerName,
                birthYear: year,
                cccd: cccd,
                siteId: effectiveSiteScopeId,
                in: store.db.workers
            )
            if !dups.isEmpty {
                duplicateConfirmWorkers = dups
                showDuplicateAlert = true
                return
            }
        }
        switch store.createWorkerResult(fullName: newWorkerName, birthYear: year, cccd: cccd, siteId: effectiveSiteScopeId) {
        case .success(let created):
            selectedWorkerId = created.worker.id
            workerQuery = ""
            newWorkerName = ""
            newWorkerBirthYear = ""
            showInlineNewWorker = false
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }

    private func submit(allowFutureStartToday: Bool = false) {
        guard let workerId = selectedWorkerId else { return }
        localErrorMessage = nil

        if let concreteEnd = endMinute {
            let effStart = (isToday && useCurrentTimeForStart) ? MinuteFormatter.minuteOfDay(from: Date()) : startMinute
            switch store.upsertStructuredSessionResult(
                sessionId: nil,
                workerId: workerId,
                workDate: selectedDate,
                startMinute: effStart,
                endMinute: concreteEnd,
                crossesMidnight: false,
                shift: nil,
                updateShift: false,
                equipmentId: selectedEquipmentId,
                siteId: selectedSiteId,
                notes: notes,
                requireEquipmentForNewActive: true,
                allowEquipmentTimeOverlap: true,
                allowFutureStartToday: false
            ) {
            case .success:
                DSHaptics.success()
                dismiss()
            case .failure(let error):
                localErrorMessage = error.localizedDescription
            }
        } else {
            let startDate: Date? = (isToday && useCurrentTimeForStart)
                ? nil
                : selectedDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
            switch store.startSessionResult(
                workerId: workerId,
                equipmentId: selectedEquipmentId,
                siteId: selectedSiteId,
                shift: nil,
                notes: notes,
                startTime: startDate,
                allowEquipmentTimeOverlap: true,
                allowFutureStartToday: allowFutureStartToday
            ) {
            case .success:
                DSHaptics.success()
                dismiss()
            case .failure(let error):
                if case let DomainError.equipmentOccupied(code, holder) = error, let eqId = selectedEquipmentId {
                    transferAlertInfo = (eqId, code, holder, allowFutureStartToday)
                    return
                }
                localErrorMessage = error.localizedDescription
            }
        }
    }

    private func performTransfer(equipmentId: UUID, allowFutureStartToday: Bool = false) {
        guard let workerId = selectedWorkerId else { return }
        localErrorMessage = nil
        let startDate: Date? = (isToday && useCurrentTimeForStart)
            ? nil
            : selectedDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
        switch store.transferActiveEquipmentResult(
            equipmentId: equipmentId,
            toWorkerId: workerId,
            siteId: selectedSiteId,
            shift: nil,
            notes: notes,
            startTime: startDate,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        ) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 2. Simple Daily Check-Out Sheet (Worker-Friendly Rounded Default + Immediate Equipment Return)

struct ShiftCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let session: AttendanceSession

    @State private var endMinute: Int = 17 * 60
    @State private var useCurrentTime = false
    @State private var localErrorMessage: String? = nil

    private var operationalDate: WorkDate { session.workDate }
    private var isToday: Bool { operationalDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var startMinute: Int { session.startMinute ?? 0 }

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

    private var projectedDailySummary: (totalMinutes: Int, dailyWageVND: Int) {
        let otherCompleted = store.db.sessions
            .filter { !$0.isDeleted && $0.id != session.id && $0.workerId == worker.id && $0.workDate == operationalDate && $0.state == .completed }
            .compactMap(\.durationMinutes)
            .reduce(0, +)
        let total = otherCompleted + max(0, preview.sessionDurationMinutes)
        let rule = PayrollEngine.rule(for: operationalDate, rules: store.db.payrollRules)
        return (total, PayrollEngine.dailyWageVND(totalMinutes: total, rule: rule))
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
                            Text(worker.displayNameWithBirthYear)
                                .font(.headline)
                                .foregroundStyle(DSColor.inkPrimary)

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

                    DSCard {
                        DSTimeMinuteDropdown(
                            title: "Giờ ra",
                            minute: $endMinute,
                            minMinute: min(startMinute + 1, 23 * 60 + 55),
                            maxMinute: 23 * 60 + 55,
                            quickCurrentMinute: isToday ? nowMinute : nil,
                            quickSuggestedMinute: isToday ? min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 55) : nil,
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

                    DSCard(borderColor: preview.isValid ? DSColor.border : DSColor.destructive.opacity(0.5)) {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            if !preview.isValid, let msg = preview.validationMessage {
                                DSBanner(icon: "exclamationmark.triangle.fill", title: msg, tone: .destructive)
                            } else {
                                let projected = projectedDailySummary
                                HStack(spacing: DSSpacing.sm) {
                                    DSMetricTile(
                                        title: "Phiên này",
                                        value: MinuteFormatter.formatDurationShortVietnamese(preview.sessionDurationMinutes),
                                        subtitle: "\(MinuteFormatter.formatClockColon(preview.startMinute))–\(MinuteFormatter.formatClockColon(preview.endMinute))",
                                        tone: .completed
                                    )
                                    DSMetricTile(
                                        title: "Tổng ngày",
                                        value: MinuteFormatter.formatDurationShortVietnamese(projected.totalMinutes),
                                        subtitle: CurrencyFormatter.formatVND(projected.dailyWageVND),
                                        tone: .active
                                    )
                                }

                                if let code = equipmentCode {
                                    HStack(spacing: 8) {
                                        Image(systemName: "checkmark.shield.fill")
                                            .foregroundStyle(DSColor.success)
                                        Text("Mã máy \(code) sẽ lập tức trả về kho sẵn sàng.")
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
                        confirmCheckout()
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
                    useCurrentTime = false
                    let rounded = MinuteFormatter.suggestedRoundedEndMinute(from: Date())
                    let clamped = min(rounded, 23 * 60 + 55)
                    endMinute = clamped > startMinute ? clamped : min(max(nowMinute, startMinute + 1), 23 * 60 + 55)
                } else {
                    useCurrentTime = false
                    let suggested = min(startMinute + 240, 23 * 60 + 55)
                    endMinute = suggested > startMinute ? suggested : min(startMinute + 60, 23 * 60 + 55)
                }
            }
        }
    }

    private func confirmCheckout() {
        localErrorMessage = nil
        let endTime: Date? = (isToday && useCurrentTime) ? nil : proposedEndDate
        switch store.endSessionResult(sessionId: session.id, endTime: endTime, allowEquipmentTimeOverlap: true) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 3. Bulk Daily Check-In Sheet (`Vào hàng loạt`)

struct BulkShiftCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let initialWorkDate: WorkDate

    @State private var selectedDate: WorkDate
    @State private var query = ""
    @State private var selectedIds: Set<UUID> = []
    @State private var equipmentByWorker: [UUID: UUID] = [:]
    @State private var customStartOverrides: [UUID: Int] = [:]
    @State private var customEndOverrides: [UUID: Int?] = [:]
    @State private var selectedSiteId: UUID? = nil
    @State private var newEquipmentCode = ""

    @State private var sharedStartMinute: Int = 7 * 60 + 30
    @State private var useCurrentTimeForStart = false
    @State private var sharedEndMinute: Int? = nil
    @State private var didManuallyEditStart = false
    @State private var didManuallyEditEnd = false

    init(workDate: WorkDate) {
        self.initialWorkDate = workDate
        _selectedDate = State(initialValue: min(workDate, .today()))
    }

    private var isToday: Bool { selectedDate == .today() }
    private var isActiveEntry: Bool { sharedEndMinute == nil }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }

    private var effectiveSiteScopeId: UUID? {
        selectedSiteId ?? store.resolvedDefaultSiteId
    }

    private func blockedIntervals(for workerId: UUID) -> [DSBlockedTimeInterval] {
        let sameDay = store.db.sessions.filter {
            !$0.isDeleted && $0.workerId == workerId && $0.workDate == selectedDate
        }
        return DSBlockedTimeInterval.from(sessions: sameDay)
    }

    private var genuineActiveWorkerIds: Set<UUID> {
        Set(
            store.db.sessions
                .filter { !$0.isDeleted && $0.state == .active && !ShiftEngine.isStalePreviousDayActive($0, schedules: store.db.shiftSchedules) }
                .map(\.workerId)
        )
    }

    private var eligibleWorkers: [Worker] {
        let all = VietnameseSearch.searchWorkers(query: query, in: store.db.workers, siteId: effectiveSiteScopeId)
        if isActiveEntry {
            return all.filter { !genuineActiveWorkerIds.contains($0.id) }
        }
        return all
    }

    private var selectableEquipmentPool: [Equipment] {
        if isActiveEntry {
            return AttendanceService.equipmentAvailability(in: store.db, siteId: effectiveSiteScopeId).available
        }
        return VietnameseSearch.searchEquipment(query: "", in: store.db.equipment, siteId: effectiveSiteScopeId)
    }

    private var missingEquipmentCount: Int {
        selectedIds.filter { equipmentByWorker[$0] == nil }.count
    }

    private var bulkFutureStartSummary: (count: Int, latestStart: Int, nowMin: Int)? {
        guard isToday else { return nil }
        let effStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        var affectedStarts: [Int] = []
        if selectedIds.isEmpty {
            if sharedEndMinute == nil && effStart > nowMinute {
                affectedStarts.append(effStart)
            }
        } else {
            for wid in selectedIds {
                let wStart = customStartOverrides[wid] ?? effStart
                let wEnd: Int? = customEndOverrides.keys.contains(wid) ? (customEndOverrides[wid] ?? nil) : sharedEndMinute
                if wEnd == nil && wStart > nowMinute {
                    affectedStarts.append(wStart)
                }
            }
        }
        guard !affectedStarts.isEmpty else { return nil }
        return (affectedStarts.count, affectedStarts.max() ?? effStart, nowMinute)
    }

    private var timeValidationError: String? {
        if selectedDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        let effStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        if let end = sharedEndMinute {
            if isToday && effStart > nowMinute {
                return "Không thể tạo phiên hoàn tất với giờ vào chung lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
            }
            if end <= effStart {
                return "Giờ ra chung phải sau giờ vào chung."
            }
            if isToday && end > maxAuthorizedEndMinute {
                return "Giờ ra chung tối đa hiện tại là \(MinuteFormatter.formatClockColon(maxAuthorizedEndMinute))."
            }
        }
        for wid in selectedIds {
            let wStart = customStartOverrides[wid] ?? effStart
            let wEnd: Int? = customEndOverrides.keys.contains(wid) ? (customEndOverrides[wid] ?? nil) : sharedEndMinute
            if let we = wEnd {
                if isToday && wStart > nowMinute {
                    return "Có phiên hoàn tất có giờ vào riêng lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
                }
                if we <= wStart {
                    return "Có giờ ra riêng không hợp lệ (phải sau giờ vào)."
                }
                if isToday && we > maxAuthorizedEndMinute {
                    return "Có giờ ra riêng vượt quá mức tối đa hiện tại (\(MinuteFormatter.formatClockColon(maxAuthorizedEndMinute)))."
                }
            }
        }
        return nil
    }

    private var canApproveFutureStart: Bool {
        !selectedIds.isEmpty && missingEquipmentCount == 0 && timeValidationError == nil
    }

    private var canSubmit: Bool {
        canApproveFutureStart && bulkFutureStartSummary == nil
    }

    private func applyDefaults(forceReset: Bool) {
        let now = Date()
        if forceReset || !didManuallyEditStart {
            if selectedDate == .today() {
                sharedStartMinute = MinuteFormatter.suggestedRoundedStartMinute(from: now)
                useCurrentTimeForStart = false
            } else {
                sharedStartMinute = 7 * 60 + 30
                useCurrentTimeForStart = false
            }
        }
        if forceReset || !didManuallyEditEnd {
            if selectedDate == .today() {
                sharedEndMinute = nil
            } else {
                let targetEnd = min(sharedStartMinute + 240, 23 * 60 + 55)
                sharedEndMinute = targetEnd > sharedStartMinute ? targetEnd : min(sharedStartMinute + 60, 23 * 60 + 55)
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    bulkTimeCard
                    bulkEquipmentAndSiteCard
                    bulkBannersSection
                    bulkWorkerSearchAndList
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Vào hàng loạt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { submit() }
                        .fontWeight(.semibold)
                        .disabled(!canSubmit)
                }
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
        }
    }

    private var bulkTimeCard: some View {
        DSCard(padding: DSSpacing.md) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                DSDateSelectorRow(title: "Ngày", workDate: $selectedDate)
                Divider()
                DSTimeMinuteDropdown(
                    title: "Giờ vào chung",
                    minute: $sharedStartMinute,
                    minMinute: 0,
                    maxMinute: 23 * 60 + 55,
                    quickCurrentMinute: isToday ? nowMinute : nil,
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
                    maxMinute: 23 * 60 + 55,
                    quickCurrentMinute: isToday ? nowMinute : nil,
                    onUserChanged: {
                        didManuallyEditEnd = true
                        if sharedEndMinute != nil && useCurrentTimeForStart {
                            useCurrentTimeForStart = false
                        }
                    }
                )
            }
        }
    }

    private var bulkEquipmentAndSiteCard: some View {
        DSCard(padding: DSSpacing.md) {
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
                    switch store.findOrCreateEquipmentResult(code: newEquipmentCode, siteId: effectiveSiteScopeId) {
                    case .success:
                        newEquipmentCode = ""
                    case .failure(let error):
                        store.errorBanner = error.localizedDescription
                    }
                }
                .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var bulkBannersSection: some View {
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
        if let warn = bulkFutureStartSummary {
            let msg = selectedIds.isEmpty
                ? "Giờ vào: \(MinuteFormatter.formatClockColon(warn.latestStart)) — Hiện tại: \(MinuteFormatter.formatClockColon(warn.nowMin)). Chọn nhân công và mã máy để tiếp tục."
                : (warn.count == 1
                    ? "Giờ vào: \(MinuteFormatter.formatClockColon(warn.latestStart)) — Hiện tại: \(MinuteFormatter.formatClockColon(warn.nowMin))."
                    : "Có \(warn.count) nhân công có giờ vào sau giờ hiện tại (\(MinuteFormatter.formatClockColon(warn.nowMin))).")
            DSFutureStartWarningCard(
                message: msg,
                actionTitle: "Vẫn thêm",
                isEnabled: canApproveFutureStart
            ) {
                submit(allowFutureStartToday: true)
            }
        }
    }

    @ViewBuilder
    private var bulkWorkerSearchAndList: some View {
        TextField("Tìm tên, năm sinh hoặc CCCD...", text: $query)
            .padding(10)
            .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DSColor.border, lineWidth: 1))

        DSSectionHeader(title: "Chọn nhân công", trailingText: "\(selectedIds.count) đã chọn")

        VStack(spacing: 8) {
            ForEach(eligibleWorkers) { worker in
                bulkWorkerRow(worker)
            }
        }
    }

    private func bulkWorkerRow(_ worker: Worker) -> some View {
        let isSelected = selectedIds.contains(worker.id)
        let hasOverride = customStartOverrides[worker.id] != nil || customEndOverrides.keys.contains(worker.id)
        return DSCard(padding: 10, borderColor: isSelected ? DSColor.primary.opacity(0.45) : DSColor.border) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    DSHaptics.selection()
                    if isSelected {
                        selectedIds.remove(worker.id)
                        equipmentByWorker.removeValue(forKey: worker.id)
                        customStartOverrides.removeValue(forKey: worker.id)
                        customEndOverrides.removeValue(forKey: worker.id)
                    } else {
                        selectedIds.insert(worker.id)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? DSColor.primary : DSColor.inkMuted)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(worker.displayNameWithBirthYear)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(DSColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            if !isActiveEntry && genuineActiveWorkerIds.contains(worker.id) {
                                Text("Đang làm hôm nay")
                                    .font(.caption2)
                                    .foregroundStyle(DSColor.success)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 34)
                }
                .buttonStyle(.plain)

                if isSelected {
                    bulkWorkerSelectedControls(worker: worker, hasOverride: hasOverride)
                }
            }
        }
    }

    @ViewBuilder
    private func bulkWorkerSelectedControls(worker: Worker, hasOverride: Bool) -> some View {
        let usedByOthers = Set(equipmentByWorker.filter { $0.key != worker.id }.values)
        let choices = selectableEquipmentPool.filter { !usedByOthers.contains($0.id) }
        let chosenEqCode = store.equipment(by: equipmentByWorker[worker.id])?.code

        HStack(spacing: 8) {
            Menu {
                Button("Chưa chọn máy") {
                    equipmentByWorker.removeValue(forKey: worker.id)
                }
                ForEach(choices) { eq in
                    Button(eq.code) {
                        DSHaptics.selection()
                        equipmentByWorker[worker.id] = eq.id
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "camera.fill")
                        .font(.caption2.weight(.semibold))
                    Text(chosenEqCode ?? "Chọn máy")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(chosenEqCode != nil ? DSColor.primaryText : DSColor.inkSecondary)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(chosenEqCode != nil ? DSColor.primarySoft : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(chosenEqCode != nil ? DSColor.primary.opacity(0.35) : DSColor.border, lineWidth: 1)
                )
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 6)

            Button {
                if hasOverride {
                    customStartOverrides.removeValue(forKey: worker.id)
                    customEndOverrides.removeValue(forKey: worker.id)
                } else {
                    let baseStart = (isToday && useCurrentTimeForStart)
                        ? MinuteFormatter.suggestedRoundedStartMinute(from: Date())
                        : sharedStartMinute
                    customStartOverrides[worker.id] = baseStart
                    customEndOverrides[worker.id] = sharedEndMinute
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "clock")
                        .font(.caption2.weight(.semibold))
                    Text(hasOverride ? "Giờ chung" : "Giờ riêng")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(hasOverride ? DSColor.warning : DSColor.primaryText)
                .padding(.horizontal, 9)
                .frame(height: 34)
                .background(hasOverride ? DSColor.warning.opacity(0.14) : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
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
            let workerBlocked = blockedIntervals(for: worker.id)
            DSTimeMinuteDropdown(
                title: "Giờ vào riêng",
                minute: workerStartBinding,
                minMinute: 0,
                maxMinute: 23 * 60 + 55,
                blockedIntervals: workerBlocked
            )
            DSEndTimeDropdown(
                title: "Giờ ra riêng",
                endMinute: workerEndBinding,
                startMinute: customStartOverrides[worker.id] ?? sharedStartMinute,
                maxMinute: 23 * 60 + 55,
                blockedIntervals: workerBlocked,
                quickCurrentMinute: isToday ? nowMinute : nil
            )
        }
    }

    private func submit(allowFutureStartToday: Bool = false) {
        let res = store.bulkRecordAttendance(
            workerIds: Array(selectedIds),
            workDate: selectedDate,
            equipmentByWorker: equipmentByWorker,
            siteId: selectedSiteId,
            shift: nil,
            startMinute: sharedStartMinute,
            useCurrentTimeForStart: isToday && useCurrentTimeForStart,
            endMinute: sharedEndMinute,
            startMinuteByWorker: customStartOverrides,
            endMinuteByWorker: customEndOverrides,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        )
        for sid in res.succeededWorkerIds {
            selectedIds.remove(sid)
        }
        if res.failures.isEmpty {
            DSHaptics.success()
            dismiss()
        }
    }
}

// MARK: - 4. Compact Bulk Daily Check-Out Sheet (`Ra hàng loạt`)

struct BulkShiftCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate

    @State private var selectedIds: Set<UUID> = []
    @State private var sharedEndMinute: Int = 17 * 60
    @State private var useCurrentTime = false
    @State private var customEndOverrides: [UUID: Int] = [:]
    @State private var expandedCustomWorkerId: UUID? = nil

    private var isToday: Bool { workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }

    private var activeItems: [(worker: Worker, session: AttendanceSession)] {
        let activeSiteId = store.resolvedDefaultSiteId
        let legacySiteId = store.legacyDefaultSiteId
        let activeSessions = store.db.sessions.filter { session in
            guard !session.isDeleted && session.state == .active && session.workDate == workDate else { return false }
            if let activeSiteId {
                return AttendanceService.sessionMatchesSite(session, siteId: activeSiteId, legacyDefaultSiteId: legacySiteId)
            }
            return true
        }
        return activeSessions.compactMap { s in
            guard let w = store.worker(by: s.workerId), !w.isDeleted else { return nil }
            return (w, s)
        }.sorted { VietnameseSearch.compareWorkers($0.worker, $1.worker) }
    }

    private var hasAnyFutureCheckoutSelection: Bool {
        guard isToday else { return false }
        if !useCurrentTime && sharedEndMinute > maxAuthorizedEndMinute {
            return true
        }
        for wid in selectedIds {
            if let customMin = customEndOverrides[wid], customMin > maxAuthorizedEndMinute {
                return true
            }
        }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    DSCard(padding: DSSpacing.md) {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            DSTimeMinuteDropdown(
                                title: "Giờ ra chung",
                                minute: $sharedEndMinute,
                                minMinute: 1,
                                maxMinute: 23 * 60 + 55,
                                quickCurrentMinute: isToday ? nowMinute : nil,
                                isCurrentTimeLive: isToday && useCurrentTime,
                                onSelectCurrentTime: {
                                    useCurrentTime = true
                                },
                                onUserChanged: {
                                    useCurrentTime = false
                                }
                            )

                            if hasAnyFutureCheckoutSelection {
                                DSBanner(
                                    icon: "exclamationmark.triangle.fill",
                                    title: "Giờ ra tối đa hiện tại là \(MinuteFormatter.formatClockColon(maxAuthorizedEndMinute)).",
                                    tone: .destructive
                                )
                            }
                        }
                    }

                    HStack {
                        DSSectionHeader(
                            title: "Đang làm việc",
                            trailingText: "\(selectedIds.count)/\(activeItems.count)"
                        )
                        if !activeItems.isEmpty {
                            Button(selectedIds.count == activeItems.count ? "Bỏ chọn hết" : "Chọn tất cả") {
                                DSHaptics.selection()
                                if selectedIds.count == activeItems.count {
                                    selectedIds.removeAll()
                                    expandedCustomWorkerId = nil
                                } else {
                                    selectedIds = Set(activeItems.map(\.worker.id))
                                }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }

                    if activeItems.isEmpty {
                        DSEmptyState(
                            icon: "checkmark.circle",
                            title: "Không có nhân công đang làm",
                            message: "Tất cả nhân công ngày \(workDate.displayDDMMYYYY) tại \(store.activeSiteName) đã ra ca."
                        )
                    } else {
                        VStack(spacing: 8) {
                            ForEach(activeItems, id: \.worker.id) { item in
                                bulkCheckoutWorkerRow(worker: item.worker, session: item.session)
                            }
                        }
                    }

                    Button {
                        submit()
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
            .navigationTitle("Ra hàng loạt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
            }
            .onAppear {
                // ALWAYS open with 0/N selected so operator selects workers as equipment is returned.
                selectedIds = []
                customEndOverrides = [:]
                expandedCustomWorkerId = nil
                if isToday {
                    useCurrentTime = false
                    sharedEndMinute = min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 55)
                } else {
                    useCurrentTime = false
                    sharedEndMinute = 17 * 60
                }
            }
        }
    }

    private func bulkCheckoutWorkerRow(worker: Worker, session: AttendanceSession) -> some View {
        let isSelected = selectedIds.contains(worker.id)
        let customMinute = customEndOverrides[worker.id]
        let isExpanded = expandedCustomWorkerId == worker.id
        let eqCode = store.equipment(by: session.equipmentId)?.code
        return DSCard(
            padding: 10,
            borderColor: isSelected ? DSColor.primary.opacity(0.45) : DSColor.border
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        DSHaptics.selection()
                        if isSelected {
                            selectedIds.remove(worker.id)
                            customEndOverrides.removeValue(forKey: worker.id)
                            if expandedCustomWorkerId == worker.id {
                                expandedCustomWorkerId = nil
                            }
                        } else {
                            selectedIds.insert(worker.id)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? DSColor.primary : DSColor.inkMuted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(worker.displayNameWithBirthYear)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 6) {
                                    Text("Vào \(MinuteFormatter.formatClockVietnamese(session.startMinute ?? 0))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(DSColor.inkSecondary)
                                    if let startMin = session.startMinute,
                                       !AttendanceService.hasSessionStartArrived(workDate: session.workDate, startMinute: startMin) {
                                        Text("Chưa đến giờ vào")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(DSColor.destructive)
                                    }
                                    if let eqCode {
                                        HStack(spacing: 3) {
                                            Image(systemName: "camera.fill")
                                                .font(.system(size: 10, weight: .semibold))
                                            Text(eqCode)
                                                .font(.caption.weight(.semibold).monospacedDigit())
                                        }
                                        .foregroundStyle(DSColor.primaryText)
                                    } else {
                                        Text("Thiếu mã máy")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(DSColor.warning)
                                    }
                                }
                            }
                            Spacer(minLength: 4)
                        }
                    }
                    .buttonStyle(.plain)

                    Button {
                        DSHaptics.selection()
                        if !isSelected {
                            selectedIds.insert(worker.id)
                        }
                        if customMinute == nil {
                            let seedMin = (isToday && useCurrentTime)
                                ? min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 55)
                                : sharedEndMinute
                            customEndOverrides[worker.id] = max(seedMin, (session.startMinute ?? 0) + 1)
                            expandedCustomWorkerId = worker.id
                        } else if isExpanded {
                            expandedCustomWorkerId = nil
                        } else {
                            expandedCustomWorkerId = worker.id
                        }
                    } label: {
                        if let customMinute {
                            HStack(spacing: 4) {
                                Image(systemName: "clock.fill")
                                    .font(.caption2)
                                Text(MinuteFormatter.formatClockColon(customMinute))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(DSColor.primaryText)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 34)
                            .background(DSColor.primarySoft, in: Capsule())
                        } else {
                            Image(systemName: "clock")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(isSelected ? DSColor.primaryText : DSColor.inkMuted)
                                .frame(width: 36, height: 36)
                                .background(DSColor.surfaceMuted, in: Circle())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        customMinute.map { "Giờ ra riêng \(MinuteFormatter.formatClockColon($0)) cho \(worker.fullName)" }
                            ?? "Đặt giờ ra riêng cho \(worker.fullName)"
                    )
                }

                if isSelected && isExpanded, customMinute != nil {
                    let itemStartMin = session.startMinute ?? 0
                    VStack(spacing: 6) {
                        DSTimeMinuteDropdown(
                            title: "Giờ ra riêng",
                            minute: Binding(
                                get: { customEndOverrides[worker.id] ?? sharedEndMinute },
                                set: { customEndOverrides[worker.id] = $0 }
                            ),
                            minMinute: min(itemStartMin + 1, 23 * 60 + 55),
                            maxMinute: 23 * 60 + 55,
                            quickCurrentMinute: isToday ? nowMinute : nil
                        )
                        HStack {
                            Spacer()
                            Button("Dùng giờ chung") {
                                customEndOverrides.removeValue(forKey: worker.id)
                                expandedCustomWorkerId = nil
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.inkSecondary)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private func submit() {
        let sharedEnd: Date? = (isToday && useCurrentTime)
            ? nil
            : workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(sharedEndMinute * 60))
        let targetSet = selectedIds
        var anchoredOverrides: [UUID: Date] = [:]
        for (wid, mins) in customEndOverrides where targetSet.contains(wid) {
            anchoredOverrides[wid] = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(mins * 60))
        }
        let res = store.bulkCheckOut(
            workerIds: Array(selectedIds),
            operationalDate: workDate,
            shift: nil,
            endTime: sharedEnd,
            endTimeByWorker: anchoredOverrides,
            allowEquipmentTimeOverlap: true
        )
        for sid in res.succeededWorkerIds {
            selectedIds.remove(sid)
        }
        if res.failures.isEmpty {
            DSHaptics.success()
            dismiss()
        }
    }
}

// MARK: - 5. Compact Returning-Worker Add Session Popup (`Thêm phiên mới` from Daily Card `+`)

struct QuickAddWorkerSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let workDate: WorkDate
    var defaultSiteId: UUID? = nil

    @State private var startMinute: Int = 7 * 60 + 30
    @State private var useCurrentTimeForStart = false
    @State private var endMinute: Int? = nil
    @State private var selectedEquipmentId: UUID? = nil
    @State private var newEquipmentCode = ""
    @State private var selectedSiteId: UUID? = nil
    @State private var transferAlertInfo: (equipmentId: UUID, code: String, holder: String, allowFutureStartToday: Bool)? = nil
    @State private var localErrorMessage: String? = nil

    private var isToday: Bool { workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }
    private var isActiveEntry: Bool { endMinute == nil }

    private var sameDaySessions: [AttendanceSession] {
        store.db.sessions.filter { !$0.isDeleted && $0.workerId == worker.id && $0.workDate == workDate }
    }

    private var blockedIntervals: [DSBlockedTimeInterval] {
        DSBlockedTimeInterval.from(sessions: sameDaySessions)
    }

    private var hasExistingActiveToday: Bool {
        store.db.sessions.contains {
            !$0.isDeleted && $0.workerId == worker.id && $0.state == .active &&
            !ShiftEngine.isStalePreviousDayActive($0, schedules: store.db.shiftSchedules)
        }
    }

    private func canBeActive(at startMin: Int) -> Bool {
        !hasExistingActiveToday && DSTimeMenuCatalog.nextBlockedStart(after: startMin, blocked: blockedIntervals) == nil
    }

    private var effectiveSiteScopeId: UUID? {
        selectedSiteId ?? defaultSiteId ?? store.resolvedDefaultSiteId
    }

    private var liveAvailability: (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        AttendanceService.equipmentAvailability(in: store.db, siteId: effectiveSiteScopeId)
    }

    private var equipmentChoices: [Equipment] {
        if isActiveEntry {
            return liveAvailability.available
        }
        return VietnameseSearch.searchEquipment(query: "", in: store.db.equipment, siteId: effectiveSiteScopeId)
    }

    private var effectiveStartMinute: Int {
        (isToday && useCurrentTimeForStart) ? nowMinute : startMinute
    }

    private var futureStartWarning: (startMinute: Int, nowMinute: Int)? {
        guard isToday, isActiveEntry, effectiveStartMinute > nowMinute else { return nil }
        return (effectiveStartMinute, nowMinute)
    }

    private var validationError: String? {
        if workDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        let effStart = effectiveStartMinute
        if let end = endMinute {
            if isToday && effStart > nowMinute {
                return "Không thể tạo phiên hoàn tất với giờ vào lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
            }
            if end <= effStart {
                return "Giờ ra phải sau giờ vào."
            }
            if isToday && end > maxAuthorizedEndMinute {
                return "Giờ ra tối đa hiện tại là \(MinuteFormatter.formatClockColon(maxAuthorizedEndMinute))."
            }
            for b in blockedIntervals where effStart < b.endMinute && end > b.startMinute {
                return "Trùng giờ với phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
            }
        } else {
            if selectedEquipmentId == nil {
                return "Vui lòng chọn mã máy."
            }
            if hasExistingActiveToday {
                return "Nhân công đang có phiên chạy. Hãy chọn giờ ra cụ thể."
            }
            for b in blockedIntervals where effStart < b.endMinute {
                return "Giờ vào trùng phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
            }
        }
        return nil
    }

    private var canApproveFutureStart: Bool {
        validationError == nil && (!isActiveEntry || selectedEquipmentId != nil)
    }

    private var canSave: Bool {
        canApproveFutureStart && futureStartWarning == nil
    }

    private func suggestedConcreteEnd(forStart startMin: Int) -> Int? {
        let nextBlocked = DSTimeMenuCatalog.nextBlockedStart(after: startMin, blocked: blockedIntervals)
        let rawUpper = min(nextBlocked ?? (23 * 60 + 55), isToday ? maxAuthorizedEndMinute : (23 * 60 + 55))
        guard rawUpper > startMin else { return nil }
        let candidate: Int
        if let nextB = nextBlocked, nextB == rawUpper, rawUpper - startMin >= 30 {
            candidate = min(((rawUpper - 10) / 5) * 5, startMin + 240)
        } else if rawUpper - startMin >= 5 {
            candidate = min((rawUpper / 5) * 5, startMin + 240)
        } else {
            candidate = rawUpper
        }
        return (candidate > startMin && candidate <= rawUpper) ? candidate : rawUpper
    }

    private func applyDefaults() {
        let now = Date()
        let suggested = AttendanceService.suggestedRoundedStartMinute(
            forWorker: worker.id,
            on: workDate,
            in: store.db,
            now: now
        )
        startMinute = suggested
        useCurrentTimeForStart = false
        if isToday && canBeActive(at: suggested) {
            endMinute = nil
        } else {
            endMinute = suggestedConcreteEnd(forStart: suggested)
        }
        if selectedSiteId == nil {
            selectedSiteId = defaultSiteId ?? sameDaySessions.last?.siteId ?? store.ensureDefaultSiteId()
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    // Compact worker & date context
                    HStack {
                        Text(worker.displayNameWithBirthYear)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(DSColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Text(workDate.displayDDMMYYYY)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkSecondary)
                    }
                    .padding(.horizontal, 4)

                    if let err = localErrorMessage ?? validationError {
                        DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: localErrorMessage != nil ? .destructive : .warning)
                    }

                    if let warn = futureStartWarning {
                        DSFutureStartWarningCard(
                            message: "Giờ vào: \(MinuteFormatter.formatClockColon(warn.startMinute)) — Hiện tại: \(MinuteFormatter.formatClockColon(warn.nowMinute)).",
                            actionTitle: "Vẫn thêm",
                            isEnabled: canApproveFutureStart
                        ) {
                            save(allowFutureStartToday: true)
                        }
                    }

                    // Giờ vào + Giờ ra (two-column pickers)
                    DSCard(padding: DSSpacing.md) {
                        VStack(spacing: DSSpacing.sm) {
                            DSTimeMinuteDropdown(
                                title: "Giờ vào",
                                minute: $startMinute,
                                minMinute: 0,
                                maxMinute: 23 * 60 + 55,
                                blockedIntervals: blockedIntervals,
                                quickCurrentMinute: isToday ? nowMinute : nil,
                                quickSuggestedMinute: isToday ? AttendanceService.suggestedRoundedStartMinute(forWorker: worker.id, on: workDate, in: store.db, now: Date()) : nil,
                                isCurrentTimeLive: isToday && useCurrentTimeForStart,
                                onSelectCurrentTime: {
                                    useCurrentTimeForStart = true
                                    localErrorMessage = nil
                                },
                                onUserChanged: {
                                    useCurrentTimeForStart = false
                                    localErrorMessage = nil
                                    let activeOK = canBeActive(at: startMinute)
                                    let nextB = DSTimeMenuCatalog.nextBlockedStart(after: startMinute, blocked: blockedIntervals)
                                    if let curEnd = endMinute {
                                        let exceedsNext = nextB.map { curEnd > $0 } ?? false
                                        if curEnd <= startMinute || exceedsNext {
                                            endMinute = (isToday && activeOK) ? nil : suggestedConcreteEnd(forStart: startMinute)
                                        }
                                    } else if !activeOK {
                                        endMinute = suggestedConcreteEnd(forStart: startMinute)
                                    }
                                }
                            )

                            Divider()

                            DSEndTimeDropdown(
                                title: "Giờ ra",
                                endMinute: $endMinute,
                                startMinute: (isToday && useCurrentTimeForStart) ? nowMinute : startMinute,
                                maxMinute: 23 * 60 + 55,
                                blockedIntervals: blockedIntervals,
                                allowActiveOption: canBeActive(at: (isToday && useCurrentTimeForStart) ? nowMinute : startMinute),
                                quickCurrentMinute: isToday ? nowMinute : nil,
                                onUserChanged: {
                                    localErrorMessage = nil
                                    if endMinute != nil && useCurrentTimeForStart {
                                        useCurrentTimeForStart = false
                                    }
                                }
                            )
                        }
                    }

                    // Mã máy + Site
                    DSCard(padding: DSSpacing.md) {
                        VStack(spacing: DSSpacing.sm) {
                            HStack(spacing: DSSpacing.sm) {
                                TextField("Thêm mã máy mới (VD: IL20)", text: $newEquipmentCode)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .padding(9)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                    .onChange(of: newEquipmentCode) { _, newValue in
                                        let upper = Equipment.uppercaseInput(newValue)
                                        if upper != newValue { newEquipmentCode = upper }
                                    }
                                Button("Thêm") {
                                    switch store.findOrCreateEquipmentResult(code: newEquipmentCode, siteId: effectiveSiteScopeId) {
                                    case .success(let eq):
                                        selectedEquipmentId = eq.id
                                        newEquipmentCode = ""
                                        localErrorMessage = nil
                                    case .failure(let error):
                                        localErrorMessage = error.localizedDescription
                                    }
                                }
                                .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                .disabled(newEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                            }

                            HStack {
                                Label(isActiveEntry ? "Mã máy" : "Mã máy", systemImage: "camera.fill")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(DSColor.inkPrimary)
                                Spacer()
                                Picker("Mã máy", selection: $selectedEquipmentId) {
                                    Text(isActiveEntry ? "— Chọn máy —" : "Không chọn").tag(UUID?.none)
                                    ForEach(equipmentChoices) { eq in
                                        Text(eq.code).tag(UUID?.some(eq.id))
                                    }
                                }
                                .labelsHidden()
                                .onChange(of: selectedEquipmentId) { _, _ in localErrorMessage = nil }
                            }

                            if isActiveEntry && !liveAvailability.occupied.isEmpty {
                                DisclosureGroup("Máy đang bận (\(liveAvailability.occupied.count))") {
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
                                                Button("Chuyển") {
                                                    transferAlertInfo = (item.equipment.id, item.equipment.code, item.holder.displayNameWithBirthYear, false)
                                                }
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(DSColor.warning)
                                            }
                                        }
                                    }
                                    .padding(.top, 4)
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DSColor.inkSecondary)
                            }
                        }
                    }
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle("Thêm phiên mới")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("Hủy")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        save()
                    } label: {
                        Image(systemName: "checkmark")
                            .font(.subheadline.weight(.bold))
                    }
                    .disabled(!canSave)
                    .accessibilityLabel("Lưu phiên mới")
                }
            }
            .onAppear {
                applyDefaults()
            }
            .alert("Chuyển máy đang sử dụng?", isPresented: Binding(
                get: { transferAlertInfo != nil },
                set: { if !$0 { transferAlertInfo = nil } }
            )) {
                Button("Chuyển máy & vào ca") {
                    if let info = transferAlertInfo {
                        transferAlertInfo = nil
                        performTransfer(equipmentId: info.equipmentId, allowFutureStartToday: info.allowFutureStartToday)
                    }
                }
                Button("Hủy", role: .cancel) { transferAlertInfo = nil }
            } message: {
                if let info = transferAlertInfo {
                    Text("Mã máy \(info.code) đang được \(info.holder) sử dụng. Chuyển máy sẽ gỡ mã máy khỏi phiên đang chạy của \(info.holder) và giao cho \(worker.displayNameWithBirthYear).")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save(allowFutureStartToday: Bool = false) {
        localErrorMessage = nil
        if let concreteEnd = endMinute {
            let effStart = (isToday && useCurrentTimeForStart) ? MinuteFormatter.minuteOfDay(from: Date()) : startMinute
            switch store.upsertStructuredSessionResult(
                sessionId: nil,
                workerId: worker.id,
                workDate: workDate,
                startMinute: effStart,
                endMinute: concreteEnd,
                crossesMidnight: false,
                shift: nil,
                updateShift: false,
                equipmentId: selectedEquipmentId,
                siteId: selectedSiteId,
                requireEquipmentForNewActive: true,
                allowEquipmentTimeOverlap: true,
                allowFutureStartToday: false
            ) {
            case .success:
                DSHaptics.success()
                dismiss()
            case .failure(let error):
                localErrorMessage = error.localizedDescription
            }
        } else {
            let startDate: Date? = (isToday && useCurrentTimeForStart)
                ? nil
                : workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
            switch store.startSessionResult(
                workerId: worker.id,
                equipmentId: selectedEquipmentId,
                siteId: selectedSiteId,
                shift: nil,
                startTime: startDate,
                allowEquipmentTimeOverlap: true,
                allowFutureStartToday: allowFutureStartToday
            ) {
            case .success:
                DSHaptics.success()
                dismiss()
            case .failure(let error):
                if case let DomainError.equipmentOccupied(code, holder) = error, let eqId = selectedEquipmentId {
                    transferAlertInfo = (eqId, code, holder, allowFutureStartToday)
                    return
                }
                localErrorMessage = error.localizedDescription
            }
        }
    }

    private func performTransfer(equipmentId: UUID, allowFutureStartToday: Bool = false) {
        localErrorMessage = nil
        let startDate: Date? = (isToday && useCurrentTimeForStart)
            ? nil
            : workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
        switch store.transferActiveEquipmentResult(
            equipmentId: equipmentId,
            toWorkerId: worker.id,
            siteId: selectedSiteId,
            shift: nil,
            startTime: startDate,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        ) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 6. Edit Day Attendance Sheet (Local Immediate Save/Discard per Section — No Global Hủy/Xong)

struct EditDayAttendanceSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let workDate: WorkDate

    @State private var editingSession: AttendanceSession? = nil

    // Local collapsible "Thêm phiên mới" state (X discards & collapses; Checkmark validates & saves immediately)
    @State private var showAddSession = false
    @State private var structStartMinute: Int = 7 * 60 + 30
    @State private var structEndMinute: Int? = nil
    @State private var structEquipmentId: UUID? = nil
    @State private var structNewEquipmentCode = ""
    @State private var structSiteId: UUID? = nil
    @State private var addErrorMessage: String? = nil

    // Local collapsible "Nhập nhanh" state (X discards & collapses; Checkmark validates & saves immediately)
    @State private var showQuickText = false
    @State private var quickText = ""
    @State private var quickTextInitialSnapshot = ""
    @State private var quickTextBaselineRevisions: [UUID: Int] = [:]
    @State private var quickEquipmentId: UUID? = nil
    @State private var quickSiteId: UUID? = nil
    @State private var quickTextErrorMessage: String? = nil

    @State private var generalErrorMessage: String? = nil

    private var isToday: Bool { workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }
    private var structIsActive: Bool { structEndMinute == nil }

    private var summary: DailyAttendanceSummary {
        PayrollEngine.dailySummary(
            workerId: worker.id,
            date: workDate,
            sessions: store.db.sessions,
            rules: store.db.payrollRules
        )
    }

    private var orderedSessions: [AttendanceSession] {
        summary.sessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
    }

    private var currentDayRevisionMap: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: orderedSessions.map { ($0.id, $0.revision) })
    }

    private var hasUnsavedQuickTextEdits: Bool {
        quickText != quickTextInitialSnapshot
    }

    private var isQuickTextBaselineStale: Bool {
        showQuickText && currentDayRevisionMap != quickTextBaselineRevisions
    }

    private var blockedIntervals: [DSBlockedTimeInterval] {
        DSBlockedTimeInterval.from(sessions: orderedSessions)
    }

    private var distinctEquipmentIds: Set<UUID?> { Set(orderedSessions.map(\.equipmentId)) }
    private var distinctSiteIds: Set<UUID?> { Set(orderedSessions.map(\.siteId)) }
    private var hasHeterogeneousMetadata: Bool {
        distinctEquipmentIds.count > 1 || distinctSiteIds.count > 1
    }

    private var quickParsePreview: SessionParseResult { SessionTextParser.parse(quickText) }

    private var effectiveSiteScopeId: UUID? {
        worker.siteId ?? store.resolvedDefaultSiteId
    }

    private var availableEquipment: [Equipment] {
        AttendanceService.equipmentAvailability(in: store.db, siteId: effectiveSiteScopeId).available
    }

    private var workerDayAuditEvents: [AuditEvent] {
        let prefix = "\(worker.id.uuidString)|\(workDate.isoString)"
        let sessionIds = Set(orderedSessions.map { $0.id.uuidString })
        return store.db.auditLog
            .filter { $0.entityId == prefix || sessionIds.contains($0.entityId) }
            .sorted { $0.timestamp > $1.timestamp }
    }

    private var hasExistingActiveSession: Bool {
        orderedSessions.contains(where: { !$0.isDeleted && $0.state == .active })
    }

    private func canNewSessionBeActive(at startMinute: Int) -> Bool {
        !hasExistingActiveSession && DSTimeMenuCatalog.nextBlockedStart(after: startMinute, blocked: blockedIntervals) == nil
    }

    private var structAddFutureStartWarning: (startMinute: Int, nowMinute: Int)? {
        guard isToday, structIsActive, structStartMinute > nowMinute else { return nil }
        return (structStartMinute, nowMinute)
    }

    private var structAddValidationError: String? {
        if workDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        if let end = structEndMinute {
            if isToday && structStartMinute > nowMinute {
                return "Không thể tạo phiên hoàn tất với giờ vào lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
            }
            if end <= structStartMinute {
                return "Giờ ra phải sau giờ vào."
            }
            if isToday && end > maxAuthorizedEndMinute {
                return "Giờ ra tối đa hiện tại là \(MinuteFormatter.formatClockColon(maxAuthorizedEndMinute))."
            }
            for b in blockedIntervals where structStartMinute < b.endMinute && end > b.startMinute {
                return "Khoảng giờ bị trùng với phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
            }
        } else {
            if structEquipmentId == nil {
                return "Vui lòng chọn mã máy cho phiên đang làm."
            }
            if hasExistingActiveSession {
                return "Nhân công đã có phiên đang làm. Hãy chọn giờ ra cụ thể."
            }
            for b in blockedIntervals where structStartMinute < b.endMinute {
                return "Giờ vào đang trùng với phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
            }
        }
        return nil
    }

    private var quickTextFutureStartWarning: (startMinute: Int, nowMinute: Int)? {
        guard isToday, quickParsePreview.errors.isEmpty else { return nil }
        for token in quickParsePreview.tokens where token.isStartOnlyOpen && !token.isExplicitIncompleteMarker {
            if let st = token.startMinute, st > nowMinute {
                let unchanged = orderedSessions.contains { $0.state == .active && $0.startMinute == st && $0.endMinute == nil }
                if !unchanged {
                    return (st, nowMinute)
                }
            }
        }
        return nil
    }

    private func suggestedConcreteEndMinute(forStart startMinute: Int) -> Int? {
        let nextBlocked = DSTimeMenuCatalog.nextBlockedStart(after: startMinute, blocked: blockedIntervals)
        let rawUpper = min(nextBlocked ?? (23 * 60 + 55), isToday ? maxAuthorizedEndMinute : (23 * 60 + 55))
        guard rawUpper > startMinute else { return nil }
        let candidate: Int
        if let nextB = nextBlocked, nextB == rawUpper, rawUpper - startMinute >= 30 {
            candidate = min(((rawUpper - 10) / 5) * 5, startMinute + 240)
        } else if rawUpper - startMinute >= 5 {
            candidate = min((rawUpper / 5) * 5, startMinute + 240)
        } else {
            candidate = rawUpper
        }
        return (candidate > startMinute && candidate <= rawUpper) ? candidate : rawUpper
    }

    private func suggestedStartMinute() -> Int {
        let blocked = blockedIntervals
        let maxStart = isToday ? nowMinute : (23 * 60 + 50)

        func hasUsableRoom(startingAt minute: Int) -> Bool {
            guard minute >= 0 && minute <= maxStart else { return false }
            guard DSTimeMenuCatalog.isStartAvailable(minute, blocked: blocked) else { return false }
            if canNewSessionBeActive(at: minute) { return true }
            let nextB = DSTimeMenuCatalog.nextBlockedStart(after: minute, blocked: blocked) ?? (23 * 60 + 55)
            let upper = min(nextB, isToday ? maxAuthorizedEndMinute : (23 * 60 + 55))
            return upper > minute
        }

        if !hasExistingActiveSession && isToday {
            let roundedNow = MinuteFormatter.suggestedRoundedStartMinute(fromMinute: nowMinute)
            if hasUsableRoom(startingAt: roundedNow) { return roundedNow }
        }

        let completedEnds = orderedSessions
            .filter { !$0.isDeleted && $0.state != .active }
            .compactMap(\.endMinute)
            .sorted()

        for endMin in completedEnds.reversed() {
            let nextFive = ((endMin / 5) + 1) * 5
            if hasUsableRoom(startingAt: nextFive) { return nextFive }
            let nextOne = endMin + 1
            if hasUsableRoom(startingAt: nextOne) { return nextOne }
        }

        for anchor in [7 * 60 + 30, 13 * 60, 18 * 60] {
            if hasUsableRoom(startingAt: anchor) { return anchor }
        }
        for step in stride(from: 7 * 60, through: 23 * 60 + 50, by: 5) {
            if hasUsableRoom(startingAt: step) { return step }
        }
        for step in stride(from: 0, through: 6 * 60 + 55, by: 5) {
            if hasUsableRoom(startingAt: step) { return step }
        }
        return 7 * 60 + 30
    }

    private func prepareAddSessionDefaults() {
        let suggested = suggestedStartMinute()
        structStartMinute = suggested
        if isToday && canNewSessionBeActive(at: suggested) {
            structEndMinute = nil
        } else {
            structEndMinute = suggestedConcreteEndMinute(forStart: suggested)
        }
        structEquipmentId = (distinctEquipmentIds.count == 1 ? distinctEquipmentIds.first ?? nil : nil)
        structSiteId = (distinctSiteIds.count == 1 ? distinctSiteIds.first ?? nil : nil) ?? store.ensureDefaultSiteId()
        structNewEquipmentCode = ""
        addErrorMessage = nil
    }

    private func prepareQuickTextDefaults() {
        let formatted = SessionTextParser.formatSessionsForEditing(orderedSessions)
        quickText = formatted
        quickTextInitialSnapshot = formatted
        quickTextBaselineRevisions = currentDayRevisionMap
        quickEquipmentId = distinctEquipmentIds.count == 1 ? (distinctEquipmentIds.first ?? nil) : nil
        quickSiteId = (distinctSiteIds.count == 1 ? (distinctSiteIds.first ?? nil) : nil) ?? store.ensureDefaultSiteId()
        quickTextErrorMessage = nil
    }

    private func syncQuickTextAfterLocalChange() {
        guard showQuickText else { return }
        if !hasUnsavedQuickTextEdits {
            prepareQuickTextDefaults()
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    if let err = generalErrorMessage {
                        DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: .destructive)
                    }

                    // Live Daily Total Summary Card
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            Text(worker.displayNameWithBirthYear)
                                .font(.headline)
                                .foregroundStyle(DSColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack {
                                Text("\(workDate.weekdayVietnamese), \(workDate.displayDDMMYYYY)")
                                    .font(.caption)
                                    .foregroundStyle(DSColor.inkSecondary)
                                Spacer()
                                statusPill
                            }

                            HStack(spacing: DSSpacing.sm) {
                                DSMetricTile(
                                    title: "Tổng giờ ngày",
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

                    // Live Chronological Sessions List
                    DSSectionHeader(title: "Các phiên trong ngày", trailingText: "\(orderedSessions.count) phiên")

                    if orderedSessions.isEmpty {
                        DSEmptyState(
                            icon: "clock",
                            title: "Chưa có phiên nào",
                            message: "Mở Thêm phiên mới bên dưới để ghi nhận giờ làm."
                        )
                    } else {
                        DSCard(padding: DSSpacing.md) {
                            VStack(spacing: 0) {
                                ForEach(Array(orderedSessions.enumerated()), id: \.element.id) { idx, session in
                                    if idx > 0 { Divider().padding(.vertical, 4) }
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
                                            generalErrorMessage = nil
                                            switch store.deleteSessionResult(session.id) {
                                            case .success:
                                                DSHaptics.impactLight()
                                                syncQuickTextAfterLocalChange()
                                            case .failure(let error):
                                                generalErrorMessage = error.localizedDescription
                                            }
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

                    // Local Save/Discard "Thêm phiên mới" Card (X = discard & collapse, Checkmark = validate & save immediately)
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            if showAddSession {
                                HStack(spacing: 8) {
                                    Label("Thêm phiên mới", systemImage: "plus.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                    Spacer()
                                    Button {
                                        DSHaptics.impactLight()
                                        addErrorMessage = nil
                                        showAddSession = false
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DSColor.inkSecondary)
                                            .frame(width: 36, height: 36)
                                            .background(DSColor.surfaceMuted, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Hủy thêm phiên")

                                    Button {
                                        saveNewSessionImmediately(allowFutureStartToday: false)
                                    } label: {
                                        let canCheckSave = structAddValidationError == nil && structAddFutureStartWarning == nil
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 36, height: 36)
                                            .background(canCheckSave ? DSColor.primary : DSColor.inkMuted.opacity(0.4), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(structAddValidationError != nil || structAddFutureStartWarning != nil)
                                    .accessibilityLabel("Lưu phiên mới")
                                }
                            } else {
                                Button {
                                    DSHaptics.selection()
                                    prepareAddSessionDefaults()
                                    showAddSession = true
                                } label: {
                                    HStack {
                                        Label("Thêm phiên mới", systemImage: "plus.circle.fill")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                        Spacer()
                                        Image(systemName: "chevron.down")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.inkMuted)
                                    }
                                    .frame(minHeight: 36)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            if showAddSession {
                                Divider()

                                DSTimeMinuteDropdown(
                                    title: "Giờ vào",
                                    minute: $structStartMinute,
                                    minMinute: 0,
                                    maxMinute: 23 * 60 + 55,
                                    blockedIntervals: blockedIntervals,
                                    quickCurrentMinute: isToday ? nowMinute : nil,
                                    quickSuggestedMinute: isToday ? MinuteFormatter.suggestedRoundedStartMinute(fromMinute: nowMinute) : nil,
                                    onUserChanged: {
                                        addErrorMessage = nil
                                        let canBeActive = canNewSessionBeActive(at: structStartMinute)
                                        let nextBlocked = DSTimeMenuCatalog.nextBlockedStart(after: structStartMinute, blocked: blockedIntervals)
                                        if let curEnd = structEndMinute {
                                            let exceedsNext = nextBlocked.map { curEnd > $0 } ?? false
                                            if curEnd <= structStartMinute || exceedsNext {
                                                structEndMinute = (isToday && canBeActive) ? nil : suggestedConcreteEndMinute(forStart: structStartMinute)
                                            }
                                        } else if !canBeActive {
                                            structEndMinute = suggestedConcreteEndMinute(forStart: structStartMinute)
                                        }
                                    }
                                )

                                DSEndTimeDropdown(
                                    title: "Giờ ra",
                                    endMinute: $structEndMinute,
                                    startMinute: structStartMinute,
                                    maxMinute: 23 * 60 + 55,
                                    blockedIntervals: blockedIntervals,
                                    allowActiveOption: canNewSessionBeActive(at: structStartMinute),
                                    quickCurrentMinute: isToday ? nowMinute : nil,
                                    onUserChanged: {
                                        addErrorMessage = nil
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
                                        if let eq = store.findOrCreateEquipment(code: structNewEquipmentCode, siteId: effectiveSiteScopeId) {
                                            structEquipmentId = eq.id
                                            structNewEquipmentCode = ""
                                            addErrorMessage = nil
                                        }
                                    }
                                    .buttonStyle(DSActionButtonStyle(variant: .compactPrimary))
                                    .disabled(structNewEquipmentCode.trimmingCharacters(in: .whitespaces).isEmpty)
                                }

                                let choices = structIsActive
                                    ? availableEquipment
                                    : VietnameseSearch.searchEquipment(query: "", in: store.db.equipment, siteId: effectiveSiteScopeId)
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
                                    .onChange(of: structEquipmentId) { _, _ in addErrorMessage = nil }
                                }

                                if let err = addErrorMessage ?? structAddValidationError {
                                    DSBanner(
                                        icon: "exclamationmark.triangle.fill",
                                        title: err,
                                        tone: addErrorMessage != nil ? .destructive : .warning
                                    )
                                }

                                if let warn = structAddFutureStartWarning {
                                    DSFutureStartWarningCard(
                                        message: "Giờ vào: \(MinuteFormatter.formatClockColon(warn.startMinute)) — Hiện tại: \(MinuteFormatter.formatClockColon(warn.nowMinute)).",
                                        actionTitle: "Vẫn thêm",
                                        isEnabled: structAddValidationError == nil
                                    ) {
                                        saveNewSessionImmediately(allowFutureStartToday: true)
                                    }
                                }
                            }
                        }
                    }

                    // Local Save/Discard "Nhập nhanh" Card (X = discard & collapse, Checkmark = validate & save immediately)
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            if showQuickText {
                                HStack(spacing: 8) {
                                    Text("Nhập nhanh")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Spacer()
                                    Button {
                                        DSHaptics.impactLight()
                                        quickTextErrorMessage = nil
                                        showQuickText = false
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DSColor.inkSecondary)
                                            .frame(width: 36, height: 36)
                                            .background(DSColor.surfaceMuted, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Hủy nhập nhanh")

                                    Button {
                                        saveQuickTextImmediately(allowFutureStartToday: false)
                                    } label: {
                                        let canQuickSave = quickParsePreview.errors.isEmpty && quickTextFutureStartWarning == nil
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 36, height: 36)
                                            .background(canQuickSave ? DSColor.primary : DSColor.inkMuted.opacity(0.4), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!quickParsePreview.errors.isEmpty || quickTextFutureStartWarning != nil)
                                    .accessibilityLabel("Lưu nhập nhanh")
                                }
                            } else {
                                Button {
                                    DSHaptics.selection()
                                    prepareQuickTextDefaults()
                                    showQuickText = true
                                } label: {
                                    HStack {
                                        Text("Nhập nhanh")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(DSColor.inkPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.down")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.inkMuted)
                                    }
                                    .frame(minHeight: 36)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            if showQuickText {
                                Divider()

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
                                .onChange(of: quickText) { _, _ in quickTextErrorMessage = nil }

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
                                                    ? "\(quickParsePreview.tokens.count) phiên (\(activeCount) đang làm) · \(MinuteFormatter.formatDurationShortVietnamese(mins))"
                                                    : "\(quickParsePreview.tokens.count) phiên · \(MinuteFormatter.formatDurationShortVietnamese(mins))"
                                            )
                                            Spacer()
                                            Text(CurrencyFormatter.formatVND(wage))
                                                .bold()
                                                .foregroundStyle(DSColor.primaryText)
                                        }
                                        .font(.caption.monospacedDigit())
                                    }
                                }

                                if !hasHeterogeneousMetadata {
                                    HStack {
                                        Text("Mã máy mặc định")
                                            .font(.caption)
                                        Spacer()
                                        Picker("Mã máy", selection: $quickEquipmentId) {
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
                                        Picker("Site", selection: $quickSiteId) {
                                            Text("Không chọn").tag(UUID?.none)
                                            ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                                                Text(site.name).tag(UUID?.some(site.id))
                                            }
                                        }
                                        .labelsHidden()
                                    }
                                }

                                if isQuickTextBaselineStale && quickTextErrorMessage == nil {
                                    VStack(alignment: .leading, spacing: 6) {
                                        DSBanner(
                                            icon: "exclamationmark.triangle.fill",
                                            title: "Chấm công ngày này vừa thay đổi (từ đồng bộ hoặc chỉnh sửa khác). Nội dung bạn đang nhập được giữ lại để tránh ghi đè.",
                                            tone: .warning
                                        )
                                        Button("Tải lại giờ mới nhất") {
                                            DSHaptics.selection()
                                            prepareQuickTextDefaults()
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                    }
                                }

                                if let qErr = quickTextErrorMessage {
                                    VStack(alignment: .leading, spacing: 6) {
                                        DSBanner(icon: "exclamationmark.triangle.fill", title: qErr, tone: .destructive)
                                        if isQuickTextBaselineStale {
                                            Button("Tải lại giờ mới nhất") {
                                                DSHaptics.selection()
                                                prepareQuickTextDefaults()
                                            }
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                        }
                                    }
                                }

                                if let warn = quickTextFutureStartWarning {
                                    DSFutureStartWarningCard(
                                        message: "Giờ vào: \(MinuteFormatter.formatClockColon(warn.startMinute)) — Hiện tại: \(MinuteFormatter.formatClockColon(warn.nowMinute)).",
                                        actionTitle: "Vẫn lưu",
                                        isEnabled: quickParsePreview.errors.isEmpty && !isQuickTextBaselineStale
                                    ) {
                                        saveQuickTextImmediately(allowFutureStartToday: true)
                                    }
                                }
                            }
                        }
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
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        dismiss()
                    }
                }
            }
            .sheet(item: $editingSession) { session in
                EditSingleSessionSheet(
                    worker: worker,
                    session: session,
                    onSaved: {
                        syncQuickTextAfterLocalChange()
                    }
                )
                .environmentObject(store)
            }
        }
    }

    private func saveNewSessionImmediately(allowFutureStartToday: Bool = false) {
        addErrorMessage = nil
        if let err = structAddValidationError {
            addErrorMessage = err
            return
        }
        let result: Result<Void, Error>
        if let concreteEnd = structEndMinute {
            switch store.upsertStructuredSessionResult(
                sessionId: nil,
                workerId: worker.id,
                workDate: workDate,
                startMinute: structStartMinute,
                endMinute: concreteEnd,
                crossesMidnight: false,
                shift: nil,
                updateShift: false,
                equipmentId: structEquipmentId,
                siteId: structSiteId,
                requireEquipmentForNewActive: true,
                allowEquipmentTimeOverlap: true,
                allowFutureStartToday: false
            ) {
            case .success: result = .success(())
            case .failure(let err): result = .failure(err)
            }
        } else {
            let startDate = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(structStartMinute * 60))
            switch store.startSessionResult(
                workerId: worker.id,
                equipmentId: structEquipmentId,
                siteId: structSiteId,
                shift: nil,
                startTime: startDate,
                allowEquipmentTimeOverlap: true,
                allowFutureStartToday: allowFutureStartToday
            ) {
            case .success: result = .success(())
            case .failure(let err): result = .failure(err)
            }
        }

        switch result {
        case .success:
            DSHaptics.success()
            showAddSession = false
            syncQuickTextAfterLocalChange()
        case .failure(let error):
            addErrorMessage = error.localizedDescription
        }
    }

    private func saveQuickTextImmediately(allowFutureStartToday: Bool = false) {
        quickTextErrorMessage = nil
        switch store.saveDaySessionsFromTextResult(
            workerId: worker.id,
            workDate: workDate,
            text: quickText,
            equipmentId: hasHeterogeneousMetadata ? nil : quickEquipmentId,
            siteId: hasHeterogeneousMetadata ? nil : quickSiteId,
            allowIncomplete: true,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday,
            expectedBaselineRevisions: quickTextBaselineRevisions
        ) {
        case .success:
            DSHaptics.success()
            quickTextBaselineRevisions = currentDayRevisionMap
            quickTextInitialSnapshot = quickText
            showQuickText = false
        case .failure(let error):
            quickTextErrorMessage = error.localizedDescription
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
}

// MARK: - 6. Edit Single Session Sheet (No Shift Picker, Unified Start/End Dropdowns + Exact-Minute Preservation)

struct EditSingleSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let session: AttendanceSession
    let initialForceCompleted: Bool
    let blockedIntervals: [DSBlockedTimeInterval]?
    let onDraftCommit: ((AttendanceSession) -> Void)?
    let onSaved: () -> Void

    @State private var startMinute: Int = 7 * 60 + 30
    @State private var endMinute: Int? = nil
    @State private var equipmentId: UUID? = nil
    @State private var siteId: UUID? = nil
    @State private var notes = ""
    @State private var newEquipmentCode = ""
    @State private var localErrorMessage: String? = nil

    init(
        worker: Worker,
        session: AttendanceSession,
        initialForceCompleted: Bool = false,
        blockedIntervals: [DSBlockedTimeInterval]? = nil,
        onDraftCommit: ((AttendanceSession) -> Void)? = nil,
        onSaved: @escaping () -> Void = {}
    ) {
        self.worker = worker
        self.session = session
        self.initialForceCompleted = initialForceCompleted
        self.blockedIntervals = blockedIntervals
        self.onDraftCommit = onDraftCommit
        self.onSaved = onSaved
    }

    private var isToday: Bool { session.workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }

    private var effectiveBlockedIntervals: [DSBlockedTimeInterval] {
        if let blockedIntervals { return blockedIntervals }
        let sameDay = store.db.sessions.filter {
            !$0.isDeleted && $0.workerId == worker.id && $0.workDate == session.workDate
        }
        return DSBlockedTimeInterval.from(sessions: sameDay, excludingSessionId: session.id)
    }

    private var editFutureStartWarning: (startMinute: Int, nowMinute: Int)? {
        guard isToday, endMinute == nil, startMinute > nowMinute else { return nil }
        if session.state == .active && session.startMinute == startMinute {
            return nil
        }
        return (startMinute, nowMinute)
    }

    private var editValidationError: String? {
        if session.workDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        if let end = endMinute {
            if isToday && startMinute > nowMinute {
                return "Không thể tạo phiên hoàn tất với giờ vào lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
            }
            if end <= startMinute {
                return "Giờ ra phải sau giờ vào."
            }
            if isToday && end > maxAuthorizedEndMinute {
                return "Giờ ra tối đa hiện tại là \(MinuteFormatter.formatClockColon(maxAuthorizedEndMinute))."
            }
            for b in effectiveBlockedIntervals where startMinute < b.endMinute && end > b.startMinute {
                return "Khoảng giờ bị trùng với phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
            }
        } else {
            for b in effectiveBlockedIntervals where startMinute < b.endMinute {
                return "Giờ vào bị trùng với phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
            }
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                if let err = localErrorMessage ?? editValidationError {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(DSColor.destructive)
                    }
                }

                if let warn = editFutureStartWarning {
                    Section {
                        DSFutureStartWarningCard(
                            message: "Giờ vào: \(MinuteFormatter.formatClockColon(warn.startMinute)) — Hiện tại: \(MinuteFormatter.formatClockColon(warn.nowMinute)).",
                            actionTitle: "Vẫn lưu",
                            isEnabled: editValidationError == nil
                        ) {
                            saveEdit(allowFutureStartToday: true)
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 6))
                        .listRowBackground(Color.clear)
                    }
                }

                Section("Phiên làm việc · \(worker.displayNameWithBirthYear)") {
                    LabeledContent("Ngày", value: session.workDate.displayDDMMYYYY)

                    DSTimeMinuteDropdown(
                        title: "Giờ vào",
                        minute: $startMinute,
                        minMinute: 0,
                        maxMinute: 23 * 60 + 55,
                        blockedIntervals: effectiveBlockedIntervals,
                        quickCurrentMinute: isToday ? nowMinute : nil,
                        onUserChanged: {
                            localErrorMessage = nil
                            let canBeActive = !effectiveBlockedIntervals.contains(where: { $0.isActive }) &&
                                DSTimeMenuCatalog.nextBlockedStart(after: startMinute, blocked: effectiveBlockedIntervals) == nil
                            let nextBlocked = DSTimeMenuCatalog.nextBlockedStart(after: startMinute, blocked: effectiveBlockedIntervals)
                            if let curEnd = endMinute {
                                let exceedsNext = nextBlocked.map { curEnd > $0 } ?? false
                                if curEnd <= startMinute || exceedsNext {
                                    if canBeActive {
                                        endMinute = nil
                                    } else {
                                        let upper = min(nextBlocked ?? (23 * 60 + 55), isToday ? maxAuthorizedEndMinute : (23 * 60 + 55))
                                        endMinute = upper > startMinute ? upper : nil
                                    }
                                }
                            } else if !canBeActive {
                                let upper = min(nextBlocked ?? (23 * 60 + 55), isToday ? maxAuthorizedEndMinute : (23 * 60 + 55))
                                endMinute = upper > startMinute ? upper : nil
                            }
                        }
                    )

                    DSEndTimeDropdown(
                        title: "Giờ ra",
                        endMinute: $endMinute,
                        startMinute: startMinute,
                        maxMinute: 23 * 60 + 55,
                        blockedIntervals: effectiveBlockedIntervals,
                        allowActiveOption: !effectiveBlockedIntervals.contains(where: { $0.isActive }),
                        quickCurrentMinute: isToday ? nowMinute : nil,
                        onUserChanged: {
                            localErrorMessage = nil
                        }
                    )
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
                // Preserve exact untouched timestamps (e.g. 08:03, 10:08, 10:17) verbatim!
                startMinute = session.startMinute ?? 7 * 60 + 30
                if initialForceCompleted {
                    if let existingEnd = session.endMinute {
                        endMinute = existingEnd
                    } else if isToday {
                        endMinute = max(startMinute + 5, min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 55))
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
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(onDraftCommit != nil ? "Xong" : "Lưu phiên") {
                        saveEdit(allowFutureStartToday: false)
                    }
                    .fontWeight(.semibold)
                    .disabled(editValidationError != nil || editFutureStartWarning != nil)
                }
            }
        }
    }

    private func saveEdit(allowFutureStartToday: Bool = false) {
        localErrorMessage = nil

        if let err = editValidationError {
            localErrorMessage = err
            return
        }
        if editFutureStartWarning != nil && !allowFutureStartToday {
            localErrorMessage = "Giờ vào lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute)))."
            return
        }

        if let onDraftCommit {
            var updated = session
            updated.startMinute = startMinute
            updated.endMinute = endMinute
            updated.state = (endMinute == nil) ? .active : .completed
            updated.equipmentId = equipmentId
            updated.siteId = siteId
            updated.notes = notes
            onDraftCommit(updated)
            dismiss()
            return
        }

        switch store.upsertStructuredSessionResult(
            sessionId: session.id,
            workerId: worker.id,
            workDate: session.workDate,
            startMinute: startMinute,
            endMinute: endMinute,
            crossesMidnight: false,
            shift: session.shift,
            updateShift: false,
            equipmentId: equipmentId,
            siteId: siteId,
            notes: notes,
            requireEquipmentForNewActive: true,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        ) {
        case .success:
            DSHaptics.success()
            onSaved()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}
