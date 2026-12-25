import SwiftUI
import ILTimesheetCore

// MARK: - 1. Evening Shift Schedule Sheet (Per-Date Shared Evening Start)

struct EveningShiftConfigSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    @State private var startTime = Date()
    @State private var endTime = Date()
    @State private var useCustomEnd = false
    @State private var customEndIsNextDay = false

    private var startMinute: Int { MinuteFormatter.minuteOfDay(from: startTime) }
    private var suggestedEndMinute: Int { startMinute + 240 }
    private var effectiveEndMinute: Int {
        if useCustomEnd {
            let baseMin = MinuteFormatter.minuteOfDay(from: endTime)
            return customEndIsNextDay ? (1440 + baseMin) : baseMin
        }
        return suggestedEndMinute
    }
    private var durationMinutes: Int { max(0, effectiveEndMinute - startMinute) }
    private var isEndValid: Bool { effectiveEndMinute > startMinute && effectiveEndMinute <= startMinute + 12 * 60 }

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

                            Text("Ca tối · \(MinuteFormatter.formatClockVietnamese(startMinute))–\(MinuteFormatter.formatClockVietnameseWithNextDay(effectiveEndMinute))")
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(DSColor.inkPrimary)

                            Text("Khung giờ chuẩn \(MinuteFormatter.formatDurationShortVietnamese(durationMinutes)) (tự gợi ý +4h, hỗ trợ ca qua nửa đêm).")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)

                            DSFiveMinuteTimePicker(
                                title: "Giờ vào chuẩn Ca tối",
                                selection: $startTime,
                                style: .wheels
                            )
                            .onChange(of: startTime) { _, _ in
                                if !useCustomEnd {
                                    let suggested = startMinute + 240
                                    customEndIsNextDay = suggested > 1440
                                    let endClock = suggested > 1440 ? (suggested - 1440) : min(suggested, 23 * 60 + 59)
                                    endTime = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(endClock * 60))
                                }
                            }

                            Divider()

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Giờ kết thúc chuẩn (gợi ý +4 giờ)")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Text("Chỉ dùng làm mốc đối chiếu tăng/giảm giờ, không tự đóng ca.")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                }
                                Spacer()
                                Text(MinuteFormatter.formatClockColonWithNextDay(effectiveEndMinute))
                                    .font(.headline.bold().monospacedDigit())
                                    .foregroundStyle(DSColor.evening)
                            }

                            Toggle("Tự chỉnh giờ kết thúc chuẩn", isOn: $useCustomEnd)
                                .font(.subheadline)

                            if useCustomEnd {
                                DSFiveMinuteTimePicker(
                                    title: "Giờ ra chuẩn",
                                    selection: $endTime,
                                    style: .compact
                                )

                                Toggle("Kết thúc sang ngày hôm sau (+1 ngày)", isOn: $customEndIsNextDay)
                                    .font(.subheadline)

                                if !isEndValid {
                                    DSBanner(
                                        icon: "exclamationmark.triangle.fill",
                                        title: "Giờ kết thúc phải sau giờ bắt đầu",
                                        message: "Nếu ca kết thúc sau 00:00 (VD: 00:30), hãy bật \"Kết thúc sang ngày hôm sau (+1 ngày)\".",
                                        tone: .destructive
                                    )
                                }
                            }
                        }
                    }

                    DSBanner(
                        icon: "arrow.triangle.2.circlepath.circle.fill",
                        title: "Đồng bộ an toàn & không ảnh hưởng ngày khác",
                        message: "Lịch Ca tối ngày \(workDate.displayDDMMYYYY) sẽ tự đồng bộ lên máy chủ. Nếu ca qua 00:00, tiền lương vẫn tính chính xác theo từng ngày lịch (trước 24:00 và sau 00:00).",
                        tone: .completed
                    )

                    Button("Lưu giờ Ca tối") {
                        let ok = store.setEveningShiftSchedule(
                            for: workDate,
                            startMinute: startMinute,
                            endMinute: useCustomEnd ? effectiveEndMinute : nil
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
                let base = workDate.toStartOfDayDate()
                startTime = base.addingTimeInterval(TimeInterval(win.startMinute * 60))
                customEndIsNextDay = win.endMinute > 1440
                let displayEndMin = win.endMinute > 1440 ? (win.endMinute - 1440) : min(win.endMinute, 23 * 60 + 59)
                endTime = base.addingTimeInterval(TimeInterval(displayEndMin * 60))
                useCustomEnd = (win.endMinute != win.startMinute + 240)
            }
        }
    }
}

// MARK: - 2. Shift Check-In Sheet (Fast Single-Worker or Multi-Worker Shift Check-In)

struct ShiftCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    let initialShift: WorkShift
    let preselectedWorker: Worker?
    let defaultSiteId: UUID?

    @State private var selectedShift: WorkShift
    @State private var selectedWorkerId: UUID?
    @State private var workerQuery = ""
    @State private var showInlineNewWorker = false
    @State private var newWorkerName = ""
    @State private var newWorkerBirthYear = ""
    @State private var duplicateConfirmWorkers: [Worker] = []
    @State private var showDuplicateAlert = false

    @State private var selectedEquipmentId: UUID? = nil
    @State private var equipmentQuery = ""
    @State private var newEquipmentCode = ""
    @State private var selectedSiteId: UUID? = nil

    @State private var timeChoice: ShiftTimeChoice = .current
    @State private var customTime = Date()
    @State private var notes = ""

    // Build 10 Sec 8 & 14 interactive states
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
        self.workDate = workDate
        self.initialShift = initialShift
        self.preselectedWorker = preselectedWorker
        self.defaultSiteId = defaultSiteId
        _selectedShift = State(initialValue: initialShift)
        _selectedWorkerId = State(initialValue: preselectedWorker?.id)
        _selectedSiteId = State(initialValue: defaultSiteId)
    }

    private var shiftWindow: ShiftWindow {
        store.shiftWindow(for: selectedShift, on: workDate)
    }

    /// Only genuinely active sessions (today / active overnight) prevent simultaneous check-in;
    /// stale previous-day active sessions never block today's check-in!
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

    private var availability: (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        AttendanceService.equipmentAvailability(in: store.db)
    }

    private var preferredEquipmentIds: [UUID] {
        guard let wid = selectedWorkerId else { return [] }
        return AttendanceService.preferredEquipmentIds(for: wid, in: store.db)
    }

    private var filteredAvailableEquipment: [Equipment] {
        VietnameseSearch.searchEquipment(query: equipmentQuery, in: availability.available, preferredEquipmentIds: preferredEquipmentIds)
    }

    private var selectedWorker: Worker? {
        selectedWorkerId.flatMap { store.worker(by: $0) }
    }

    private var missingPrerequisiteMessage: String? {
        if selectedWorkerId == nil && selectedEquipmentId == nil {
            return "Cần chọn nhân công (bước 2) và mã máy (bước 3) để xác nhận vào ca."
        }
        if selectedWorkerId == nil {
            return "Vui lòng chọn nhân công ở bước 2."
        }
        if selectedEquipmentId == nil {
            return "Vui lòng chọn hoặc thêm mã máy ở bước 3."
        }
        return nil
    }

    private var canSubmit: Bool {
        selectedWorkerId != nil && selectedEquipmentId != nil
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.lg) {
                    // Step 1: Confirm Shift
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            HStack {
                                Text("1. Chọn ca làm việc")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                Spacer()
                                Text(shiftWindow.formattedRangeClock)
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.primaryText)
                            }

                            HStack(spacing: 6) {
                                ForEach(WorkShift.allCases) { sh in
                                    let isSelected = selectedShift == sh
                                    Button {
                                        DSHaptics.selection()
                                        selectedShift = sh
                                    } label: {
                                        VStack(spacing: 2) {
                                            Text(sh.displayNameVietnamese)
                                                .font(.caption.weight(.semibold))
                                            Text(store.shiftWindow(for: sh, on: workDate).formattedRangeClock)
                                                .font(.caption2.monospacedDigit())
                                                .opacity(isSelected ? 0.9 : 0.7)
                                        }
                                        .foregroundStyle(isSelected ? .white : DSColor.inkPrimary)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .background(isSelected ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    // Step 2: Select Worker (or fixed preselected worker)
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            HStack {
                                Text("2. Nhân công")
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
                                        .font(.headline)
                                        .foregroundStyle(DSColor.inkPrimary)
                                    Spacer()
                                    DSStatusPill(text: "Đã chọn", icon: "checkmark", tone: .completed)
                                }
                            } else {
                                // Clearly separated Selected Worker Card
                                if let chosen = selectedWorker {
                                    HStack(spacing: DSSpacing.sm) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(DSColor.success)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("Đã chọn nhân công")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(DSColor.success)
                                            Text(chosen.displayNameWithBirthYear)
                                                .font(.subheadline.weight(.bold))
                                                .foregroundStyle(DSColor.inkPrimary)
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
                                        TextField("Tìm tên hoặc năm sinh (không dấu)...", text: $workerQuery)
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
                                        .padding(.vertical, 8)
                                    } else {
                                        VStack(spacing: 6) {
                                            ForEach(matchingWorkers.prefix(12)) { w in
                                                let activeSession = genuineActiveSessionByWorker[w.id]
                                                let isAlreadyActive = activeSession != nil
                                                HStack(spacing: 8) {
                                                    Button {
                                                        guard !isAlreadyActive else { return }
                                                        DSHaptics.selection()
                                                        dismissKeyboard()
                                                        selectedWorkerId = w.id
                                                        workerQuery = ""
                                                        if selectedEquipmentId == nil {
                                                            selectedEquipmentId = AttendanceService.preferredEquipmentIds(for: w.id, in: store.db).first
                                                        }
                                                    } label: {
                                                        HStack {
                                                            Image(systemName: "circle")
                                                                .foregroundStyle(isAlreadyActive ? DSColor.inkMuted.opacity(0.4) : DSColor.inkMuted)
                                                            Text(w.displayNameWithBirthYear)
                                                                .font(.subheadline)
                                                                .foregroundStyle(isAlreadyActive ? DSColor.inkMuted : DSColor.inkPrimary)
                                                            Spacer()
                                                        }
                                                        .frame(minHeight: 42)
                                                    }
                                                    .buttonStyle(.plain)
                                                    .disabled(isAlreadyActive)

                                                    if let active = activeSession {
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
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Step 3: Equipment (Mandatory, Uppercase, Searchable, Camera Icon)
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            HStack {
                                Text("3. Giao máy (bắt buộc)")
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
                                    .padding(10)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))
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

                            if availability.available.count > 6 {
                                TextField("Tìm mã máy sẵn sàng...", text: $equipmentQuery)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .padding(10)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))
                            }

                            if filteredAvailableEquipment.isEmpty {
                                Text("Chưa có mã máy sẵn sàng. Hãy nhập mã máy mới ở ô trên.")
                                    .font(.caption)
                                    .foregroundStyle(DSColor.inkSecondary)
                            } else {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 8)], spacing: 8) {
                                    ForEach(filteredAvailableEquipment.prefix(24)) { eq in
                                        let isSelected = selectedEquipmentId == eq.id
                                        let isRecent = preferredEquipmentIds.first == eq.id
                                        Button {
                                            DSHaptics.selection()
                                            dismissKeyboard()
                                            selectedEquipmentId = eq.id
                                        } label: {
                                            VStack(spacing: 2) {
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
                                            .frame(minHeight: 42)
                                            .padding(.horizontal, 6)
                                            .background(isSelected ? DSColor.primary : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .strokeBorder(isSelected ? Color.clear : (isRecent ? DSColor.primary.opacity(0.4) : DSColor.border), lineWidth: 1)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            if !availability.occupied.isEmpty {
                                DisclosureGroup("Máy đang bận (\(availability.occupied.count))") {
                                    VStack(spacing: 6) {
                                        ForEach(availability.occupied, id: \.equipment.id) { item in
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

                    // Step 4: Check-In Time (Giờ chuẩn ca / Giờ hiện tại / Giờ khác)
                    DSCard {
                        DSTimeChoiceControl(
                            label: "4. Giờ vào ca thực tế",
                            standardMinute: shiftWindow.startMinute,
                            standardHint: "Giờ chuẩn \(selectedShift.displayNameVietnamese): \(MinuteFormatter.formatClockColon(shiftWindow.startMinute)). Không cho phép ghi nhận giờ trong tương lai.",
                            allowFuture: false,
                            workDate: workDate,
                            choice: $timeChoice,
                            customTime: $customTime
                        )
                    }

                    // Site Selector (Default: Trịnh Xá or User Preference)
                    DSCard {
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

                    if let err = localErrorMessage {
                        DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: .destructive)
                    }

                    if let missing = missingPrerequisiteMessage {
                        DSBanner(icon: "info.circle.fill", title: missing, tone: .warning)
                    }

                    // Step 5: Confirm CTA
                    Button {
                        submit(allowOverlap: false)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "play.circle.fill")
                            Text("Xác nhận vào \(selectedShift.displayNameVietnamese)")
                        }
                    }
                    .buttonStyle(DSActionButtonStyle(variant: .primary))
                    .disabled(!canSubmit)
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
                if let preselected = preselectedWorker {
                    selectedWorkerId = preselected.id
                    selectedEquipmentId = AttendanceService.preferredEquipmentIds(for: preselected.id, in: store.db).first
                }
                if workDate == .today() {
                    timeChoice = .current
                    customTime = floorToFiveMinuteIncrement(Date())
                } else {
                    timeChoice = .standard
                    customTime = shiftWindow.startDate(on: workDate)
                }
            }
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
        let startTime = resolveShiftDateTime(
            choice: timeChoice,
            standardMinute: shiftWindow.startMinute,
            customTime: customTime,
            on: workDate
        )
        switch store.startSessionResult(
            workerId: workerId,
            equipmentId: selectedEquipmentId,
            siteId: selectedSiteId,
            shift: selectedShift,
            notes: notes,
            startTime: startTime,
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

    private func performTransfer(equipmentId: UUID) {
        guard let workerId = selectedWorkerId else { return }
        localErrorMessage = nil
        let startTime = resolveShiftDateTime(
            choice: timeChoice,
            standardMinute: shiftWindow.startMinute,
            customTime: customTime,
            on: workDate
        )
        switch store.transferActiveEquipmentResult(
            equipmentId: equipmentId,
            toWorkerId: workerId,
            siteId: selectedSiteId,
            shift: selectedShift,
            notes: notes,
            startTime: startTime
        ) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 3. Shift Check-Out Sheet (Fast Preview + Standard / Current / Custom Time + Equipment Return)

struct ShiftCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let session: AttendanceSession

    @State private var timeChoice: ShiftTimeChoice = .current
    @State private var customTime = Date()
    @State private var overlapAlertInfo: (code: String, holder: String, range: String)? = nil
    @State private var localErrorMessage: String? = nil

    private var operationalDate: WorkDate {
        session.effectiveShiftDate
    }

    private var resolvedShift: WorkShift? {
        ShiftEngine.resolvedShift(for: session, schedules: store.db.shiftSchedules)
    }

    private var shiftWindow: ShiftWindow? {
        resolvedShift.map { store.shiftWindow(for: $0, on: operationalDate) }
    }

    private var standardEndMinute: Int {
        shiftWindow?.endMinute ?? ((session.startMinute ?? 450) + 240)
    }

    private var proposedEndDate: Date {
        switch timeChoice {
        case .standard:
            return operationalDate.toStartOfDayDate().addingTimeInterval(TimeInterval(standardEndMinute * 60))
        case .current:
            return Date()
        case .custom:
            return resolveShiftDateTime(
                choice: .custom,
                standardMinute: standardEndMinute,
                customTime: customTime,
                on: operationalDate,
                allowNextDay: true
            ) ?? Date()
        }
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
                    // Worker & Shift Header Card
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
                                Label("Vào lúc \(MinuteFormatter.formatClockColon(session.startMinute ?? 0))", systemImage: "clock.fill")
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

                    // Checkout Time Selector
                    DSCard {
                        DSTimeChoiceControl(
                            label: "Chọn giờ ra ca",
                            standardMinute: standardEndMinute,
                            standardHint: shiftWindow.map { "Giờ kết thúc chuẩn \($0.shift.displayNameVietnamese): \(MinuteFormatter.formatClockColonWithNextDay($0.endMinute))." } ?? "Mốc 4 giờ sau giờ vào.",
                            allowFuture: false,
                            allowNextDay: true,
                            workDate: operationalDate,
                            choice: $timeChoice,
                            customTime: $customTime
                        )
                    }

                    // Live Preview Before Confirming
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
                                        subtitle: "\(MinuteFormatter.formatClockColonWithNextDay(preview.startMinute))–\(MinuteFormatter.formatClockColonWithNextDay(preview.endMinute))",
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

                    // Primary Checkout Button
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
                let standardEndDate = operationalDate.toStartOfDayDate().addingTimeInterval(TimeInterval(standardEndMinute * 60))
                let standardInFuture = AttendanceService.isFutureMinute(standardEndDate, relativeTo: Date())
                if standardInFuture || operationalDate == .today() {
                    timeChoice = .current
                    customTime = floorToFiveMinuteIncrement(Date())
                } else {
                    timeChoice = .standard
                    customTime = standardEndDate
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
        let endTime: Date? = (timeChoice == .current) ? nil : proposedEndDate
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

// MARK: - 4. Bulk Shift Check-In Sheet (Shared Time + Per-Worker Equipment + Per-Worker Time Overrides)

struct BulkShiftCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    let initialShift: WorkShift

    @State private var selectedShift: WorkShift
    @State private var query = ""
    @State private var selectedIds: Set<UUID> = []
    @State private var equipmentByWorker: [UUID: UUID] = [:]
    @State private var customTimeOverrides: [UUID: Date] = [:]
    @State private var selectedSiteId: UUID? = nil
    @State private var newEquipmentCode = ""
    @State private var sharedTimeChoice: ShiftTimeChoice = .current
    @State private var sharedCustomTime = Date()
    @State private var overlapRetryWorkerIds: [UUID] = []
    @State private var overlapAlertMessage: String? = nil

    init(workDate: WorkDate, initialShift: WorkShift) {
        self.workDate = workDate
        self.initialShift = initialShift
        _selectedShift = State(initialValue: initialShift)
    }

    private var shiftWindow: ShiftWindow {
        store.shiftWindow(for: selectedShift, on: workDate)
    }

    private var eligibleWorkers: [Worker] {
        let genuineActiveIds = Set(
            store.db.sessions
                .filter { !$0.isDeleted && $0.state == .active && !ShiftEngine.isStalePreviousDayActive($0, schedules: store.db.shiftSchedules) }
                .map(\.workerId)
        )
        return VietnameseSearch.searchWorkers(query: query, in: store.db.workers)
            .filter { !genuineActiveIds.contains($0.id) }
    }

    private var availableEquipment: [Equipment] {
        AttendanceService.equipmentAvailability(in: store.db).available
    }

    private var missingEquipmentCount: Int {
        selectedIds.filter { equipmentByWorker[$0] == nil }.count
    }

    private var canSubmit: Bool {
        !selectedIds.isEmpty && missingEquipmentCount == 0
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    // Shift & Shared Check-In Time
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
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

                            DSTimeChoiceControl(
                                label: "Giờ vào chung cho nhóm",
                                standardMinute: shiftWindow.startMinute,
                                standardHint: "Áp dụng \(MinuteFormatter.formatClockColon(shiftWindow.startMinute)) cho cả nhóm (có thể chỉnh giờ riêng cho người đến sớm/muộn bên dưới).",
                                allowFuture: false,
                                workDate: workDate,
                                choice: $sharedTimeChoice,
                                customTime: $sharedCustomTime
                            )
                        }
                    }

                    // Site + Quick New Equipment
                    DSCard {
                        VStack(spacing: DSSpacing.sm) {
                            HStack(spacing: DSSpacing.sm) {
                                TextField("Thêm nhanh mã máy mới (VD: IL43)", text: $newEquipmentCode)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                                    .padding(10)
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

                    if missingEquipmentCount > 0 {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: "Còn \(missingEquipmentCount) người chưa chọn mã máy",
                            message: "Mỗi nhân công vào ca cần một mã máy riêng đang sẵn sàng.",
                            tone: .warning
                        )
                    }

                    // Worker Search & Selection
                    TextField("Tìm nhân công theo tên hoặc năm sinh...", text: $query)
                        .padding(11)
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DSColor.border, lineWidth: 1))

                    DSSectionHeader(title: "Chọn nhân công", trailingText: "\(selectedIds.count) đã chọn")

                    LazyVStack(spacing: DSSpacing.sm) {
                        ForEach(eligibleWorkers) { worker in
                            let isSelected = selectedIds.contains(worker.id)
                            let hasOverride = customTimeOverrides[worker.id] != nil
                            DSCard(padding: DSSpacing.md, borderColor: isSelected ? DSColor.primary.opacity(0.45) : DSColor.border) {
                                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                    Button {
                                        DSHaptics.selection()
                                        if isSelected {
                                            selectedIds.remove(worker.id)
                                            equipmentByWorker.removeValue(forKey: worker.id)
                                            customTimeOverrides.removeValue(forKey: worker.id)
                                        } else {
                                            selectedIds.insert(worker.id)
                                            let used = Set(equipmentByWorker.values)
                                            if let preferred = AttendanceService.preferredEquipmentIds(for: worker.id, in: store.db).first(where: { !used.contains($0) }) {
                                                equipmentByWorker[worker.id] = preferred
                                            }
                                        }
                                    } label: {
                                        HStack {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .font(.title3)
                                                .foregroundStyle(isSelected ? DSColor.primary : DSColor.inkMuted)
                                            Text(worker.displayNameWithBirthYear)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(DSColor.inkPrimary)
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
                                        let choices = availableEquipment.filter { !usedByOthers.contains($0.id) }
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
                                                    customTimeOverrides.removeValue(forKey: worker.id)
                                                } else {
                                                    let base = resolveShiftDateTime(choice: sharedTimeChoice, standardMinute: shiftWindow.startMinute, customTime: sharedCustomTime, on: workDate) ?? Date()
                                                    customTimeOverrides[worker.id] = floorToFiveMinuteIncrement(base)
                                                }
                                            } label: {
                                                Label(hasOverride ? "Bỏ giờ riêng" : "Giờ riêng", systemImage: "clock.badge.exclamationmark")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(hasOverride ? DSColor.warning : DSColor.primaryText)
                                            }
                                            .buttonStyle(.plain)
                                        }

                                        if hasOverride {
                                            DSFiveMinuteTimePicker(
                                                title: "Giờ vào riêng (5p)",
                                                selection: Binding(
                                                    get: { customTimeOverrides[worker.id] ?? floorToFiveMinuteIncrement(Date()) },
                                                    set: { customTimeOverrides[worker.id] = $0 }
                                                ),
                                                minDate: workDate.toStartOfDayDate(),
                                                maxDate: workDate == .today() ? Date() : workDate.toStartOfDayDate().addingTimeInterval(23 * 3600 + 59 * 60),
                                                style: .compact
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
                        Text("Vào \(selectedShift.displayNameVietnamese) (\(selectedIds.count) nhân công)")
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
                if workDate == .today() {
                    sharedTimeChoice = .current
                    sharedCustomTime = floorToFiveMinuteIncrement(Date())
                } else {
                    sharedTimeChoice = .standard
                    sharedCustomTime = shiftWindow.startDate(on: workDate)
                }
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
        let sharedStart = resolveShiftDateTime(
            choice: sharedTimeChoice,
            standardMinute: shiftWindow.startMinute,
            customTime: sharedCustomTime,
            on: workDate
        )
        var anchoredOverrides: [UUID: Date] = [:]
        for (wid, dt) in customTimeOverrides {
            let min = MinuteFormatter.minuteOfDay(from: dt)
            anchoredOverrides[wid] = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(min * 60))
        }
        let res = store.bulkCheckIn(
            workerIds: workerIds,
            equipmentByWorker: equipmentByWorker,
            siteId: selectedSiteId,
            shift: selectedShift,
            startTime: sharedStart,
            startTimeByWorker: anchoredOverrides,
            allowEquipmentTimeOverlap: allowOverlap
        )
        // Deselect already-succeeded workers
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

// MARK: - 5. Bulk Shift Check-Out Sheet (Shared Checkout Time + Per-Worker Overrides + Equipment Return)

struct BulkShiftCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    let shiftFilter: WorkShift?

    @State private var selectedIds: Set<UUID> = []
    @State private var sharedTimeChoice: ShiftTimeChoice = .current
    @State private var sharedCustomTime = Date()
    @State private var customTimeOverrides: [UUID: Date] = [:]
    @State private var overlapRetryWorkerIds: [UUID] = []
    @State private var overlapAlertMessage: String? = nil

    /// Build 10 (Sec 15B): Strictly scopes eligible active workers to `effectiveShiftDate == workDate`
    /// so unresolved previous-day sessions are never swept into today's bulk checkout, while genuine
    /// overnight continuations whose operational shift date is `workDate` remain eligible.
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
        return store.shiftWindow(for: sh, on: workDate).endMinute
    }

    private var hasAnyFutureCheckoutSelection: Bool {
        let now = Date()
        if let shared = resolveShiftDateTime(
            choice: sharedTimeChoice,
            standardMinute: standardEndMinute,
            customTime: sharedCustomTime,
            on: workDate,
            allowNextDay: true
        ), AttendanceService.isFutureMinute(shared, relativeTo: now) {
            return true
        }
        for wid in selectedIds {
            if let dt = customTimeOverrides[wid], AttendanceService.isFutureMinute(dt, relativeTo: now) {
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

                    DSCard {
                        DSTimeChoiceControl(
                            label: "Giờ ra chung cho nhóm",
                            standardMinute: standardEndMinute,
                            standardHint: "Áp dụng giờ ra chuẩn \(MinuteFormatter.formatClockColonWithNextDay(standardEndMinute)) cho các nhân công đã chọn.",
                            allowFuture: false,
                            allowNextDay: true,
                            workDate: workDate,
                            choice: $sharedTimeChoice,
                            customTime: $sharedCustomTime
                        )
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
                        LazyVStack(spacing: DSSpacing.sm) {
                            ForEach(activeItems, id: \.worker.id) { item in
                                let isSelected = selectedIds.contains(item.worker.id)
                                let hasOverride = customTimeOverrides[item.worker.id] != nil
                                let eqCode = store.equipment(by: item.session.equipmentId)?.code
                                DSCard(padding: DSSpacing.md, borderColor: isSelected ? DSColor.destructive.opacity(0.4) : DSColor.border) {
                                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                        Button {
                                            DSHaptics.selection()
                                            if isSelected {
                                                selectedIds.remove(item.worker.id)
                                                customTimeOverrides.removeValue(forKey: item.worker.id)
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
                                                        customTimeOverrides.removeValue(forKey: item.worker.id)
                                                    } else {
                                                        let base = resolveShiftDateTime(choice: sharedTimeChoice, standardMinute: standardEndMinute, customTime: sharedCustomTime, on: item.session.effectiveShiftDate, allowNextDay: true) ?? Date()
                                                        customTimeOverrides[item.worker.id] = floorToFiveMinuteIncrement(base)
                                                    }
                                                } label: {
                                                    Label(hasOverride ? "Dùng giờ chung" : "Đặt giờ ra riêng", systemImage: "clock.badge.checkmark")
                                                        .font(.caption.weight(.semibold))
                                                        .foregroundStyle(hasOverride ? DSColor.warning : DSColor.primaryText)
                                                }
                                                .buttonStyle(.plain)
                                            }

                                            if hasOverride {
                                                let itemStart = item.session.workDate.toStartOfDayDate().addingTimeInterval(TimeInterval((item.session.startMinute ?? 0) * 60))
                                                let now = Date()
                                                let maxEnd = min(now, item.session.effectiveShiftDate.addingDays(1).toStartOfDayDate().addingTimeInterval(TimeInterval((23 * 60 + 59) * 60)))
                                                DSFiveMinuteTimePicker(
                                                    title: "Giờ ra riêng (5p)",
                                                    selection: Binding(
                                                        get: { customTimeOverrides[item.worker.id] ?? floorToFiveMinuteIncrement(min(now, maxEnd)) },
                                                        set: { customTimeOverrides[item.worker.id] = $0 }
                                                    ),
                                                    minDate: min(itemStart, maxEnd),
                                                    maxDate: maxEnd,
                                                    style: .compact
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
                let standardDate = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(standardEndMinute * 60))
                if workDate == .today() || AttendanceService.isFutureMinute(standardDate, relativeTo: Date()) {
                    sharedTimeChoice = .current
                    sharedCustomTime = floorToFiveMinuteIncrement(Date())
                } else {
                    sharedTimeChoice = .standard
                    sharedCustomTime = standardDate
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
        let sharedEnd = resolveShiftDateTime(
            choice: sharedTimeChoice,
            standardMinute: standardEndMinute,
            customTime: sharedCustomTime,
            on: workDate,
            allowNextDay: true
        )
        let targetSet = Set(workerIds)
        var anchoredOverrides: [UUID: Date] = [:]
        for item in activeItems where targetSet.contains(item.worker.id) {
            if let dt = customTimeOverrides[item.worker.id] {
                anchoredOverrides[item.worker.id] = dt
            }
        }
        let res = store.bulkCheckOut(
            workerIds: workerIds,
            operationalDate: workDate,
            shift: shiftFilter,
            endTime: sharedEnd,
            endTimeByWorker: anchoredOverrides,
            allowEquipmentTimeOverlap: allowOverlap
        )
        // Immediately deselect already-succeeded workers so retries NEVER repeat them!
        for sid in res.succeededWorkerIds {
            selectedIds.remove(sid)
            customTimeOverrides.removeValue(forKey: sid)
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

// MARK: - 6. Edit Day Attendance Sheet (Shift-Grouped Sessions + Structured Add + Advanced Quick Text)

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
    @State private var structIsActive = false
    @State private var structStart = Date()
    @State private var structEnd = Date()
    @State private var structOvernight = false
    @State private var structEquipmentId: UUID? = nil
    @State private var structNewEquipmentCode = ""
    @State private var structSiteId: UUID? = nil
    @State private var overlapAlertInfo: (isQuickText: Bool, code: String, holder: String, range: String)? = nil
    @State private var localErrorMessage: String? = nil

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

    private var distinctEquipmentIds: Set<UUID?> {
        Set(summary.sessions.map(\.equipmentId))
    }

    private var distinctSiteIds: Set<UUID?> {
        Set(summary.sessions.map(\.siteId))
    }

    private var distinctShifts: Set<WorkShift?> {
        Set(summary.sessions.map { ShiftEngine.resolvedShift(for: $0, schedules: store.db.shiftSchedules) })
    }

    private var hasHeterogeneousMetadata: Bool {
        distinctEquipmentIds.count > 1 || distinctSiteIds.count > 1 || distinctShifts.count > 1
    }

    private var quickParsePreview: SessionParseResult {
        SessionTextParser.parse(quickText)
    }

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

                    // Structured Add Session Card
                    DSCard {
                        VStack(alignment: .leading, spacing: DSSpacing.md) {
                            Button {
                                showStructuredAdd.toggle()
                            } label: {
                                HStack {
                                    Label("Thêm phiên mới (chọn ca, giờ, mã máy)", systemImage: "plus.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                    Spacer()
                                    Image(systemName: showStructuredAdd ? "chevron.up" : "chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.inkMuted)
                                }
                            }
                            .buttonStyle(.plain)

                            if showStructuredAdd {
                                Divider()

                                Picker("Ca làm việc", selection: $structShift) {
                                    Text("Tự nhận theo giờ").tag(WorkShift?.none)
                                    ForEach(WorkShift.allCases) { sh in
                                        Text(sh.displayNameVietnamese).tag(WorkShift?.some(sh))
                                    }
                                }
                                .pickerStyle(.segmented)

                                Picker("Trạng thái phiên", selection: $structIsActive) {
                                    Text("Đang làm").tag(true)
                                    Text("Hoàn tất").tag(false)
                                }
                                .pickerStyle(.segmented)

                                DSFiveMinuteTimePicker(
                                    title: "Giờ vào (5p)",
                                    selection: $structStart,
                                    style: .compact
                                )

                                if !structIsActive {
                                    DSFiveMinuteTimePicker(
                                        title: "Giờ ra (5p)",
                                        selection: $structEnd,
                                        style: .compact
                                    )
                                    Toggle("Làm qua nửa đêm (+1 ngày)", isOn: $structOvernight)
                                        .font(.subheadline)
                                }

                                HStack(spacing: DSSpacing.sm) {
                                    TextField("Thêm mã máy mới (VD: IL20)", text: $structNewEquipmentCode)
                                        .textInputAutocapitalization(.characters)
                                        .autocorrectionDisabled()
                                        .padding(10)
                                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9))
                                        .onChange(of: structNewEquipmentCode) { _, newValue in
                                            let upper = Equipment.uppercaseInput(newValue)
                                            if upper != newValue { structNewEquipmentCode = upper }
                                        }
                                    Button("Thêm") {
                                        if let eq = store.findOrCreateEquipment(code: structNewEquipmentCode) {
                                            structEquipmentId = eq.id
                                            structNewEquipmentCode = ""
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
                    let win = store.shiftWindow(for: sh, on: workDate)
                    structStart = win.startDate(on: workDate)
                    structEnd = win.endDate(on: workDate)
                    structIsActive = false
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
        let sMin = MinuteFormatter.minuteOfDay(from: structStart)
        let eMin: Int? = structIsActive ? nil : MinuteFormatter.minuteOfDay(from: structEnd)
        switch store.upsertStructuredSessionResult(
            workerId: worker.id,
            workDate: workDate,
            startMinute: sMin,
            endMinute: eMin,
            crossesMidnight: structIsActive ? false : structOvernight,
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

// MARK: - 7. Edit Single Session Sheet (Explicit Shift + Đang làm / Hoàn tất + Equipment + Site + Notes)

struct EditSingleSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let session: AttendanceSession
    let initialForceCompleted: Bool
    let onSaved: () -> Void

    @State private var selectedShift: WorkShift?
    @State private var isActiveSession: Bool
    @State private var startDate = Date()
    @State private var endDate = Date()
    @State private var crossesMidnight = false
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
        _isActiveSession = State(initialValue: initialForceCompleted ? false : (session.state == .active))
        _selectedShift = State(initialValue: session.shift)
    }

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

                    Picker("Trạng thái phiên", selection: $isActiveSession) {
                        Text("Đang làm").tag(true)
                        Text("Hoàn tất").tag(false)
                    }
                    .pickerStyle(.segmented)

                    DSFiveMinuteTimePicker(
                        title: "Giờ vào",
                        selection: $startDate,
                        style: .compact
                    )

                    if !isActiveSession {
                        DSFiveMinuteTimePicker(
                            title: "Giờ ra",
                            selection: $endDate,
                            minDate: session.workDate.toStartOfDayDate(),
                            maxDate: (session.workDate == .today() && !crossesMidnight) ? Date() : nil,
                            style: .compact
                        )
                        Toggle("Làm qua nửa đêm (+1 ngày)", isOn: $crossesMidnight)
                        if crossesMidnight && session.workDate >= .today() {
                            Text("Lưu ý: không thể hoàn tất giờ ra sang ngày mai khi chưa đến thời điểm đó.")
                                .font(.caption)
                                .foregroundStyle(DSColor.warning)
                        }
                    } else {
                        Text("Phiên đang làm không yêu cầu giờ ra. Chuyển sang \"Hoàn tất\" khi muốn ghi nhận giờ kết thúc thực tế.")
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

                    Picker("Site", selection: $siteId) {
                        Text("Không chọn").tag(UUID?.none)
                        ForEach(VietnameseSearch.searchSites(query: "", in: store.db.sites)) { site in
                            Text(site.name).tag(UUID?.some(site.id))
                        }
                    }

                    TextField("Ghi chú (tùy chọn)", text: $notes)
                }
            }
            .navigationTitle("Sửa phiên")
            .onAppear {
                let base = session.workDate.toStartOfDayDate()
                let sMin = session.startMinute ?? 7 * 60 + 30
                let defaultEndMin: Int
                if let existingEnd = session.endMinute {
                    if existingEnd >= 1440 {
                        crossesMidnight = true
                        defaultEndMin = existingEnd - 1440
                    } else {
                        crossesMidnight = false
                        defaultEndMin = existingEnd
                    }
                } else if session.workDate == .today() {
                    let nowMin = MinuteFormatter.minuteOfDay(from: Date())
                    defaultEndMin = nowMin > sMin ? (nowMin / 5) * 5 : min(sMin + 60, 23 * 60 + 55)
                    crossesMidnight = false
                } else {
                    defaultEndMin = min(sMin + 60, 23 * 60 + 55)
                    crossesMidnight = false
                }
                startDate = base.addingTimeInterval(TimeInterval(sMin * 60))
                endDate = base.addingTimeInterval(TimeInterval(min(max(defaultEndMin, 0), 23 * 60 + 59) * 60))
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
        let sMin = MinuteFormatter.minuteOfDay(from: startDate)
        let eMin: Int? = isActiveSession ? nil : MinuteFormatter.minuteOfDay(from: endDate)
        switch store.upsertStructuredSessionResult(
            sessionId: session.id,
            workerId: worker.id,
            workDate: session.workDate,
            startMinute: sMin,
            endMinute: eMin,
            crossesMidnight: isActiveSession ? false : crossesMidnight,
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
