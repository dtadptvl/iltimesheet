import SwiftUI
import ILTimesheetCore

// MARK: - Shared Same-Day Future-Start Confirmation Dialog Payload (v2.11.8)

private struct FutureStartConfirmPayload: Equatable {
    let message: String
    let confirmTitle: String
    let reviewedFingerprint: String
    let affectedWorkerIds: Set<UUID>
}

private enum FutureStartConfirmationCopy {
    struct Entry {
        let workerName: String?
        let startMinute: Int
        let scheduledEndMinute: Int?
    }

    static func buildMessage(
        entries: [Entry],
        nowMinute: Int,
        isEditing: Bool
    ) -> String {
        let nowStr = MinuteFormatter.formatWallClockVietnamese(nowMinute)
        let hasScheduledEnd = entries.contains { $0.scheduledEndMinute != nil }
        let verb = isEditing ? "lưu" : "thêm"

        if entries.count == 1, let single = entries.first {
            let startStr = MinuteFormatter.formatWallClockVietnamese(single.startMinute)
            if let endMin = single.scheduledEndMinute {
                let endStr = MinuteFormatter.formatWallClockVietnamese(endMin)
                return "Giờ vào: \(startStr) – Giờ ra: \(endStr) — Hiện tại: \(nowStr).\nPhiên sẽ giữ mã máy ngay và tự động ra ca lúc \(endStr).\n\nBạn có muốn tiếp tục \(verb) ca làm này không?"
            }
            return "Giờ vào: \(startStr) — Hiện tại: \(nowStr).\n\nBạn có muốn tiếp tục \(verb) ca làm này không?"
        }

        let previewLimit = 3
        let previewParts = entries.prefix(previewLimit).map { e -> String in
            let timeStr = e.scheduledEndMinute.map {
                "\(MinuteFormatter.formatWallClockVietnamese(e.startMinute))–\(MinuteFormatter.formatWallClockVietnamese($0))"
            } ?? MinuteFormatter.formatWallClockVietnamese(e.startMinute)
            if let name = e.workerName, !name.isEmpty {
                return "\(name) (\(timeStr))"
            }
            return timeStr
        }
        let remainder = max(0, entries.count - previewLimit)
        let summaryList = remainder > 0
            ? "\(previewParts.joined(separator: ", ")) và \(remainder) người khác"
            : previewParts.joined(separator: ", ")
        let schedNote = hasScheduledEnd
            ? "\nCác phiên có giờ ra trong tương lai sẽ giữ mã máy ngay và tự động ra ca đúng giờ hẹn."
            : ""
        return "Có \(entries.count) nhân công có giờ vào sau giờ hiện tại (\(nowStr)): \(summaryList).\(schedNote)\n\nBạn có muốn tiếp tục \(verb) các ca làm này không?"
    }
}

// MARK: - 1. Unified Daily Check-In Sheet (`Vào ca` — 1 or Many Workers)
// Standalone `ShiftCheckInSheet` retired in v2.7.2 (Build 31); all general & worker-specific
// check-in entry points route to `BulkShiftCheckInSheet` with optional `preselectedWorker`.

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

    private var liveSession: AttendanceSession {
        store.db.sessions.first(where: { $0.id == session.id && !$0.isDeleted }) ?? session
    }

    private var isFixedShiftBound: Bool {
        liveSession.shift != nil
            && liveSession.shiftWindowStartMinute != nil
            && liveSession.shiftWindowEndMinute != nil
    }

    private var maxShiftEndMinute: Int {
        if isFixedShiftBound, let wEnd = liveSession.shiftWindowEndMinute {
            return wEnd
        }
        return 23 * 60 + 55
    }

    private var effectiveTargetEndMinute: Int {
        (isToday && useCurrentTime) ? nowMinute : endMinute
    }

    private var proposedEndDate: Date {
        if isToday && useCurrentTime {
            return Date()
        }
        return operationalDate.toStartOfDayDate().addingTimeInterval(TimeInterval(endMinute * 60))
    }

    private var preview: CheckoutPreviewSummary {
        ShiftEngine.checkoutPreview(
            session: liveSession,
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
                                    DSStatusPill(
                                        text: preview.isScheduledFuture ? "Giữ máy \(code)" : "Trả máy \(code)",
                                        icon: preview.isScheduledFuture ? "camera.fill" : "arrow.uturn.left",
                                        tone: preview.isScheduledFuture ? .active : .completed
                                    )
                                } else {
                                    DSStatusPill(text: "Chưa gắn mã máy", icon: "exclamationmark.circle", tone: .warning)
                                }
                            }

                            if let existingSched = liveSession.scheduledEndMinute {
                                HStack(spacing: 8) {
                                    Label(
                                        "Đang hẹn tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(existingSched))",
                                        systemImage: "clock.badge.checkmark"
                                    )
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(DSColor.primaryText)
                                    Spacer()
                                    if !isFixedShiftBound {
                                        Button("Hủy lịch") {
                                            cancelSchedule()
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.destructive)
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(DSColor.primarySoft, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                            }
                        }
                    }

                    DSCard {
                        DSTimeMinuteDropdown(
                            title: "Giờ ra",
                            minute: $endMinute,
                            minMinute: min(startMinute + 1, maxShiftEndMinute),
                            maxMinute: maxShiftEndMinute,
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
                                DSLedgerMetricStrip(items: [
                                    DSLedgerMetric(
                                        id: "session",
                                        label: "Phiên này (\(MinuteFormatter.formatWallClockRangeVietnamese(startMinute: preview.startMinute, endMinute: preview.endMinute)))",
                                        value: MinuteFormatter.formatDurationHMM(preview.sessionDurationMinutes),
                                        tone: .completed
                                    ),
                                    DSLedgerMetric(
                                        id: "day",
                                        label: "Tổng ngày · \(MinuteFormatter.formatDurationHMM(projected.totalMinutes))",
                                        value: CurrencyFormatter.formatVND(projected.dailyWageVND),
                                        tone: .active
                                    )
                                ])

                                if preview.isScheduledFuture {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: "clock.badge.checkmark")
                                            .foregroundStyle(DSColor.primaryText)
                                        Text(
                                            equipmentCode.map {
                                                "Phiên vẫn đang làm & giữ máy \($0) đến \(MinuteFormatter.formatWallClockVietnamese(effectiveTargetEndMinute)), sau đó hệ thống tự ra ca và trả máy."
                                            } ?? "Phiên vẫn đang làm đến \(MinuteFormatter.formatWallClockVietnamese(effectiveTargetEndMinute)), sau đó hệ thống tự ra ca."
                                        )
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    }
                                } else if let code = equipmentCode {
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
                            Image(systemName: preview.isScheduledFuture ? "clock.badge.checkmark" : "stop.circle.fill")
                            Text(
                                preview.isScheduledFuture
                                    ? "Đặt lịch tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(effectiveTargetEndMinute))"
                                    : (equipmentCode != nil ? "Trả máy \(equipmentCode!) & ra ca" : "Kết thúc phiên")
                            )
                        }
                    }
                    .buttonStyle(DSActionButtonStyle(variant: preview.isScheduledFuture ? .primary : .destructive))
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
                if let existingSched = liveSession.scheduledEndMinute {
                    useCurrentTime = false
                    endMinute = existingSched
                } else if isToday {
                    useCurrentTime = false
                    endMinute = MinuteFormatter.safeSuggestedCheckoutMinute(
                        fromMinute: nowMinute,
                        startMinute: startMinute,
                        maxAllowedMinute: 23 * 60 + 55
                    )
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
        let targetMin = effectiveTargetEndMinute
        switch store.checkoutOrScheduleSessionResult(sessionId: session.id, targetEndMinute: targetMin, allowEquipmentTimeOverlap: true) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }

    private func cancelSchedule() {
        localErrorMessage = nil
        switch store.cancelScheduledCheckoutResult(sessionId: session.id) {
        case .success:
            DSHaptics.selection()
            dismiss()
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 3. Unified Daily Check-In Sheet (`Vào ca` — Durable Drafts, Smart Equipment & Integrated Worker Registration)

struct BulkShiftCheckInSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let initialWorkDate: WorkDate
    let initialShift: WorkShift?
    let preselectedWorker: Worker?
    let defaultSiteId: UUID?
    let initialRestoredDraft: CheckInDraft?

    @State private var draftId: UUID = UUID()
    @State private var draftCreatedAt: Date = Date()
    @State private var selectedDate: WorkDate
    @State private var selectedShift: WorkShift
    @State private var draftShiftWindowStart: Int? = nil
    @State private var draftShiftWindowEnd: Int? = nil
    @State private var isShiftContextExpanded = false
    @State private var query = ""
    @State private var selectedIds: Set<UUID> = []
    @State private var equipmentByWorker: [UUID: UUID] = [:]
    @State private var customStartOverrides: [UUID: Int] = [:]
    @State private var customEndOverrides: [UUID: Int?] = [:]
    @State private var selectedSiteId: UUID? = nil

    @State private var sharedStartMinute: Int = 7 * 60
    @State private var useCurrentTimeForStart = false
    @State private var sharedEndMinute: Int? = 11 * 60
    @State private var didManuallyEditStart = false
    @State private var didManuallyEditEnd = false
    @State private var initialDefaultStartMinute: Int? = nil
    @State private var initialDefaultEndMinute: Int? = nil
    @State private var didInitializeDefaults = false
    @State private var didFinishOrDiscard = false

    private enum BulkCheckInActiveSheet: Identifiable {
        case cancelConfirm(UUID)
        case addWorker(UUID)
        case equipmentPicker(UUID, Worker)
        case workerStartTime(UUID, Worker)
        case workerEndTime(UUID, Worker)
        case checkout(UUID, Worker, AttendanceSession)

        var id: String {
            switch self {
            case .cancelConfirm(let token): return "cancel-\(token.uuidString)"
            case .addWorker(let token): return "add-\(token.uuidString)"
            case .equipmentPicker(let token, let w): return "eq-\(token.uuidString)-\(w.id.uuidString)"
            case .workerStartTime(let token, let w): return "start-\(token.uuidString)-\(w.id.uuidString)"
            case .workerEndTime(let token, let w): return "end-\(token.uuidString)-\(w.id.uuidString)"
            case .checkout(let token, _, let s): return "co-\(token.uuidString)-\(s.id.uuidString)"
            }
        }
    }

    @State private var activeSheet: BulkCheckInActiveSheet? = nil
    @State private var nestedNewWorkerDraft = NestedNewWorkerDraft()
    @State private var nestedEquipmentDraft = NestedEquipmentDraft()
    @State private var recentlyCreatedWorkerIds: [UUID] = []
    @State private var approvedFutureStartWorkerIds: Set<UUID> = []
    @State private var unresolvedSubmissions: [UnresolvedCheckInSubmission] = []
    @State private var pendingDirectoryOperations: [PendingDraftDirectoryOperation] = []
    @State private var revalidationConflicts: [CheckInDraftConflict] = []
    @State private var isPreviousDayRestoredDraft = false
    @State private var draftStorageError: String? = nil
    @State private var scrollToRecentToken = 0
    @State private var lastJumpedMissingWorkerId: UUID? = nil
    @State private var highlightedMissingWorkerId: UUID? = nil
    @State private var missingJumpTargetWorkerId: UUID? = nil
    @State private var missingJumpToken = 0
    @State private var missingJumpHint: String? = nil
    @State private var localErrorMessage: String? = nil
    @State private var transferAlertInfo: (equipmentId: UUID, code: String, holder: String, targetWorkerId: UUID, targetWorkerName: String)? = nil
    @State private var pendingFutureStartConfirm: FutureStartConfirmPayload? = nil
    @State private var isSubmitting = false
    @FocusState private var searchFocused: Bool

    init(
        workDate: WorkDate,
        initialShift: WorkShift? = nil,
        preselectedWorker: Worker? = nil,
        defaultSiteId: UUID? = nil,
        restoredDraft: CheckInDraft? = nil
    ) {
        self.initialWorkDate = workDate
        self.initialShift = initialShift
        self.preselectedWorker = preselectedWorker
        self.defaultSiteId = defaultSiteId
        self.initialRestoredDraft = restoredDraft
        let startDate = restoredDraft?.workDate ?? min(workDate, .today())
        let startShift = restoredDraft?.shift ?? initialShift ?? ShiftEngine.suggestedShift(at: Date(), config: .default)
        _selectedDate = State(initialValue: startDate)
        _selectedShift = State(initialValue: startShift)
        _draftShiftWindowStart = State(initialValue: restoredDraft?.shiftWindowStartMinute)
        _draftShiftWindowEnd = State(initialValue: restoredDraft?.shiftWindowEndMinute)
        _selectedSiteId = State(initialValue: restoredDraft?.siteId ?? defaultSiteId)
    }

    private var activeShiftWindow: ShiftTimeRange {
        store.activeSiteShiftConfig.range(for: selectedShift)
    }

    private var hasShiftConfigChangedSinceDraft: Bool {
        guard let ws = draftShiftWindowStart, let we = draftShiftWindowEnd else { return false }
        return ws != activeShiftWindow.startMinute || we != activeShiftWindow.endMinute
    }

    private var unsubmittedSelectedWorkerIds: [UUID] {
        let unresolvedWorkerIds = Set(unresolvedSubmissions.map(\.workerId))
        return selectedIds.filter { !unresolvedWorkerIds.contains($0) }
    }

    private var requiresShiftConfigReview: Bool {
        // v2.12.3 Section 10.1: An unresolved submission for Worker A MUST NEVER grant implicit
        // shift-config approval to unrelated unsubmitted Worker B! Require explicit review
        // whenever ANY unsubmitted selected worker exists (or no unresolved submissions exist yet).
        hasShiftConfigChangedSinceDraft && (!unsubmittedSelectedWorkerIds.isEmpty || unresolvedSubmissions.isEmpty)
    }

    private var isToday: Bool { selectedDate == .today() }
    private var isActiveEntry: Bool {
        guard isToday else { return false }
        guard let end = sharedEndMinute else { return true }
        let effStart = useCurrentTimeForStart ? nowMinute : sharedStartMinute
        return end > effStart && end > nowMinute
    }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }

    private var effectiveSiteScopeId: UUID? {
        selectedSiteId ?? store.resolvedDefaultSiteId
    }

    private func buildCurrentDraftSnapshot() -> CheckInDraft {
        var draft = CheckInDraft(
            draftId: draftId,
            siteId: effectiveSiteScopeId,
            workDate: selectedDate,
            shift: selectedShift,
            shiftWindowStartMinute: draftShiftWindowStart ?? activeShiftWindow.startMinute,
            shiftWindowEndMinute: draftShiftWindowEnd ?? activeShiftWindow.endMinute,
            selectedWorkerIds: Array(selectedIds).sorted { $0.uuidString < $1.uuidString },
            equipmentByWorkerId: equipmentByWorker,
            sharedStartMinute: sharedStartMinute,
            useCurrentTimeForStart: useCurrentTimeForStart,
            sharedEndMinute: sharedEndMinute,
            didManuallyEditStart: didManuallyEditStart,
            didManuallyEditEnd: didManuallyEditEnd,
            customStartOverrides: customStartOverrides,
            recentlyCreatedWorkerIds: recentlyCreatedWorkerIds,
            workerSearchQuery: query,
            nestedNewWorker: nestedNewWorkerDraft,
            nestedEquipment: nestedEquipmentDraft,
            approvedFutureStartWorkerIds: Array(approvedFutureStartWorkerIds).sorted { $0.uuidString < $1.uuidString },
            unresolvedSubmissions: unresolvedSubmissions,
            pendingDirectoryOperations: pendingDirectoryOperations,
            validationMessage: localErrorMessage,
            createdAt: draftCreatedAt,
            updatedAt: Date()
        )
        draft.setCustomEndOverrides(customEndOverrides)
        return draft
    }

    private var hasMeaningfulChanges: Bool {
        buildCurrentDraftSnapshot().hasMeaningfulChanges
    }

    private func persistDraftNow() {
        guard didInitializeDefaults && !didFinishOrDiscard else { return }
        let draft = buildCurrentDraftSnapshot()
        if draft.hasMeaningfulChanges {
            switch store.saveCheckInDraft(draft) {
            case .success:
                draftStorageError = nil
            case .failure(let err):
                draftStorageError = "Không thể lưu tự động bản nháp: \(err.localizedDescription)"
            }
        } else {
            _ = store.clearCheckInDraft(forSiteId: effectiveSiteScopeId)
            draftStorageError = nil
        }
    }

    private func discardDraftAndClose() {
        guard unresolvedSubmissions.isEmpty && pendingDirectoryOperations.isEmpty else {
            localErrorMessage = "Đang có thao tác đã gửi chưa rõ kết quả. Vui lòng kiểm tra hoặc thử lại trước khi xóa bản nháp."
            return
        }
        didFinishOrDiscard = true
        _ = store.clearCheckInDraft(forSiteId: effectiveSiteScopeId)
        dismiss()
    }

    private func saveDraftAndExit() {
        let draft = buildCurrentDraftSnapshot()
        switch store.saveCheckInDraft(draft) {
        case .success:
            draftStorageError = nil
            dismiss()
        case .failure(let err):
            draftStorageError = "Không thể lưu bản nháp vào máy: \(err.localizedDescription)"
        }
    }

    private func requestCancel() {
        searchFocused = false
        if hasMeaningfulChanges {
            activeSheet = .cancelConfirm(UUID())
        } else {
            didFinishOrDiscard = true
            _ = store.clearCheckInDraft(forSiteId: effectiveSiteScopeId)
            dismiss()
        }
    }

    private func blockedIntervals(for workerId: UUID) -> [DSBlockedTimeInterval] {
        let sameDay = store.db.sessions.filter {
            !$0.isDeleted && $0.workerId == workerId && $0.workDate == selectedDate
        }
        return DSBlockedTimeInterval.from(sessions: sameDay)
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

    private var genuineActiveWorkerIds: Set<UUID> {
        Set(genuineActiveSessionByWorker.keys)
    }

    private func effectivePickerContext(for workerId: UUID) -> EquipmentPickerAttendanceContext {
        EquipmentPickerAttendanceContext.resolveForDraftWorker(
            workerId: workerId,
            workDate: selectedDate,
            sharedStartMinute: sharedStartMinute,
            useCurrentTimeForStart: useCurrentTimeForStart,
            sharedEndMinute: sharedEndMinute,
            customStartOverrides: customStartOverrides,
            customEndOverrides: customEndOverrides,
            supportsActiveTransfer: true
        )
    }

    private var missingEquipmentCount: Int {
        selectedIds.filter { wid in
            effectivePickerContext(for: wid).requiresLiveCustody && equipmentByWorker[wid] == nil
        }.count
    }

    private var bulkFutureStartSummary: (count: Int, latestStart: Int, nowMin: Int)? {
        guard isToday else { return nil }
        let effStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        var affectedStarts: [Int] = []
        if selectedIds.isEmpty {
            let validRange = sharedEndMinute.map { $0 > effStart } ?? true
            if effStart > nowMinute && validRange {
                affectedStarts.append(effStart)
            }
        } else {
            for wid in selectedIds {
                let wStart = customStartOverrides[wid] ?? effStart
                let wEnd: Int? = customEndOverrides.keys.contains(wid) ? (customEndOverrides[wid] ?? nil) : sharedEndMinute
                let validRange = wEnd.map { $0 > wStart } ?? true
                if wStart > nowMinute && validRange {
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
        if requiresShiftConfigReview {
            return "Khung giờ \(selectedShift.displayNameVietnamese) đã đổi sang \(activeShiftWindow.formattedRangeVietnamese). Vui lòng xác nhận khung giờ mới ở thông báo phía trên trước khi lưu."
        }
        if !isToday {
            let hasAnyActive = selectedIds.isEmpty
                ? (sharedEndMinute == nil)
                : selectedIds.contains { wid in
                    let wEnd: Int? = customEndOverrides.keys.contains(wid) ? (customEndOverrides[wid] ?? nil) : sharedEndMinute
                    return wEnd == nil
                }
            if hasAnyActive {
                return "Ngày \(selectedDate.displayDDMMYYYY) là ngày trước hôm nay. Hãy chọn giờ ra cụ thể hoặc đổi sang hôm nay (không tạo phiên Đang làm cho ngày cũ)."
            }
        }
        let effStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        let shiftWin = activeShiftWindow
        if selectedIds.isEmpty {
            if let boundErr = ShiftEngine.validateShiftBounds(
                startMinute: effStart,
                endMinute: sharedEndMinute,
                shift: selectedShift,
                window: shiftWin,
                requireConcreteEnd: true
            ) {
                return boundErr
            }
        }
        let unresolvedByWorker = Dictionary(uniqueKeysWithValues: unresolvedSubmissions.map { ($0.workerId, $0) })
        for wid in selectedIds {
            let wStart = customStartOverrides[wid] ?? effStart
            let wEnd: Int? = customEndOverrides.keys.contains(wid) ? (customEndOverrides[wid] ?? nil) : sharedEndMinute
            let effectiveWindow: ShiftTimeRange = {
                if let unres = unresolvedByWorker[wid],
                   let uws = unres.shiftWindowStartMinute,
                   let uwe = unres.shiftWindowEndMinute,
                   uwe > uws {
                    return ShiftTimeRange(startMinute: uws, endMinute: uwe)
                }
                return shiftWin
            }()
            if let boundErr = ShiftEngine.validateShiftBounds(
                startMinute: wStart,
                endMinute: wEnd,
                shift: selectedShift,
                window: effectiveWindow,
                requireConcreteEnd: true
            ) {
                return boundErr
            }
        }
        return nil
    }

    private var canSubmit: Bool {
        !selectedIds.isEmpty && missingEquipmentCount == 0 && timeValidationError == nil && !isSubmitting
    }

    private func bulkSubmissionIntentFingerprint(nowMin: Int) -> String {
        let effStart = (isToday && useCurrentTimeForStart) ? nowMin : sharedStartMinute
        let win = activeShiftWindow
        let parts = selectedIds
            .sorted { $0.uuidString < $1.uuidString }
            .map { wid -> String in
                let wStart = customStartOverrides[wid] ?? effStart
                let wEnd: Int? = customEndOverrides.keys.contains(wid) ? (customEndOverrides[wid] ?? nil) : sharedEndMinute
                let eqStr = equipmentByWorker[wid]?.uuidString ?? "none"
                let endStr = wEnd.map(String.init) ?? "active"
                return "\(wid.uuidString):\(wStart):\(endStr):\(eqStr)"
            }
        return "\(selectedDate.isoString)|\(effectiveSiteScopeId?.uuidString ?? "none")|\(selectedShift.rawValue)|\(win.startMinute)-\(win.endMinute)|\(parts.joined(separator: ";"))"
    }

    private func handleConfirmTap() {
        guard !isSubmitting else { return }
        localErrorMessage = nil
        draftStorageError = nil
        guard !selectedIds.isEmpty else {
            localErrorMessage = "Vui lòng chọn ít nhất một nhân công."
            return
        }
        if let timeErr = timeValidationError {
            localErrorMessage = timeErr
            return
        }
        if missingEquipmentCount > 0 {
            localErrorMessage = "Vui lòng chọn mã máy cho tất cả nhân công vào ca đang làm hoặc đặt lịch trong ngày."
            return
        }

        let liveNowMin = MinuteFormatter.minuteOfDay(from: Date())
        let effStart = (isToday && useCurrentTimeForStart) ? liveNowMin : sharedStartMinute

        // Check duplicate equipment among workers claiming live custody in this batch before asking confirmation
        var seenLiveEq = Set<UUID>()
        for wid in selectedIds {
            if effectivePickerContext(for: wid).requiresLiveCustody, let eqId = equipmentByWorker[wid] {
                if !seenLiveEq.insert(eqId).inserted {
                    localErrorMessage = "Không thể giao cùng một mã máy cho hai người đang làm hoặc đặt lịch cùng lúc."
                    return
                }
            }
        }

        var hasApprovedUnresolvedFutureStart = false
        if isToday {
            let sortedSelected = selectedIds
                .compactMap { store.worker(by: $0) }
                .sorted(by: VietnameseSearch.compareWorkers)
            let unresolvedByWorker = Dictionary(uniqueKeysWithValues: unresolvedSubmissions.map { ($0.workerId, $0) })
            var futureEntries: [FutureStartConfirmationCopy.Entry] = []
            var affectedIds = Set<UUID>()
            for worker in sortedSelected {
                let wid = worker.id
                let wStart = customStartOverrides[wid] ?? effStart
                let wEnd: Int? = customEndOverrides.keys.contains(wid) ? (customEndOverrides[wid] ?? nil) : sharedEndMinute
                let validRange = wEnd.map { $0 > wStart } ?? true
                guard wStart > liveNowMin && validRange else { continue }
                if let unres = unresolvedByWorker[wid],
                   unres.approvedFutureStartToday,
                   unres.workDate == selectedDate,
                   unres.shift == selectedShift,
                   unres.startMinute == wStart,
                   unres.endMinute == wEnd,
                   unres.equipmentId == equipmentByWorker[wid] {
                    hasApprovedUnresolvedFutureStart = true
                    continue
                }
                affectedIds.insert(wid)
                let schedEnd: Int? = (wEnd != nil && wEnd! > liveNowMin) ? wEnd : nil
                futureEntries.append(.init(workerName: worker.fullName, startMinute: wStart, scheduledEndMinute: schedEnd))
            }
            if !futureEntries.isEmpty {
                let fp = bulkSubmissionIntentFingerprint(nowMin: liveNowMin)
                let msg = FutureStartConfirmationCopy.buildMessage(entries: futureEntries, nowMinute: liveNowMin, isEditing: false)
                pendingFutureStartConfirm = FutureStartConfirmPayload(
                    message: msg,
                    confirmTitle: "Vẫn thêm",
                    reviewedFingerprint: fp,
                    affectedWorkerIds: affectedIds
                )
                return
            }
        }

        submit(allowFutureStartToday: hasApprovedUnresolvedFutureStart)
    }

    private var confirmButtonTitle: String {
        selectedIds.isEmpty ? "Xong" : "Xong (\(selectedIds.count))"
    }

    private func applyDefaults(forceReset: Bool) {
        let win = activeShiftWindow
        if forceReset || !didManuallyEditStart {
            sharedStartMinute = win.startMinute
            useCurrentTimeForStart = false
        }
        if forceReset || !didManuallyEditEnd {
            sharedEndMinute = win.endMinute
        }
        if forceReset {
            draftShiftWindowStart = win.startMinute
            draftShiftWindowEnd = win.endMinute
            initialDefaultStartMinute = sharedStartMinute
            initialDefaultEndMinute = sharedEndMinute
        }
    }

    private func handleShiftChanged(_ newShift: WorkShift) {
        guard didInitializeDefaults else { return }
        selectedShift = newShift
        didManuallyEditStart = false
        didManuallyEditEnd = false
        localErrorMessage = nil
        applyDefaults(forceReset: true)
        persistDraftNow()
    }

    private struct BulkCheckInRenderData {
        let genuineActiveSessionByWorker: [UUID: AttendanceSession]
        let genuineActiveWorkerIds: Set<UUID>
        let occupiedTodayByEqId: [UUID: (holderName: String, sessionId: UUID)]
        let siteEquipmentAll: [Equipment]
        let equipmentCodeById: [UUID: String]
        let recentlyCreatedWorkers: [Worker]
        let regularEligibleWorkers: [Worker]
        let searchedActiveWorkers: [(worker: Worker, session: AttendanceSession)]
    }

    private func buildRenderData() -> BulkCheckInRenderData {
        var activeMap: [UUID: AttendanceSession] = [:]
        for s in store.db.sessions where !s.isDeleted && s.state == .active {
            if !ShiftEngine.isStalePreviousDayActive(s, schedules: store.db.shiftSchedules) {
                activeMap[s.workerId] = s
            }
        }
        let activeIds = Set(activeMap.keys)

        let avail = AttendanceService.equipmentAvailability(in: store.db, siteId: effectiveSiteScopeId)
        let occupiedMap: [UUID: (holderName: String, sessionId: UUID)] = Dictionary(
            uniqueKeysWithValues: avail.occupied.map { ($0.equipment.id, ($0.holder.fullName, $0.session.id)) }
        )
        let siteEqAll = store.db.equipment.filter { eq in
            effectiveSiteScopeId == nil || eq.siteId == effectiveSiteScopeId
        }
        let eqCodeMap = Dictionary(uniqueKeysWithValues: store.db.equipment.map { ($0.id, $0.code) })

        let allMatched = VietnameseSearch.searchWorkers(query: query, in: store.db.workers, siteId: effectiveSiteScopeId)
        let eligibleAll = isActiveEntry ? allMatched.filter { !activeIds.contains($0.id) || selectedIds.contains($0.id) } : allMatched
        let eligibleById = Dictionary(uniqueKeysWithValues: eligibleAll.map { ($0.id, $0) })

        let recentOrdered: [Worker] = recentlyCreatedWorkerIds.compactMap { eligibleById[$0] }
        let recentSet = Set(recentOrdered.map(\.id))

        var regular = eligibleAll.filter { !recentSet.contains($0.id) }
        if query.trimmingCharacters(in: .whitespaces).isEmpty,
           let preId = preselectedWorker?.id,
           let idx = regular.firstIndex(where: { $0.id == preId }),
           idx > 0 {
            let item = regular.remove(at: idx)
            regular.insert(item, at: 0)
        }

        let searchedActive: [(worker: Worker, session: AttendanceSession)]
        if isActiveEntry && !query.trimmingCharacters(in: .whitespaces).isEmpty {
            searchedActive = allMatched.compactMap { w in
                guard !selectedIds.contains(w.id), let active = activeMap[w.id] else { return nil }
                return (w, active)
            }
        } else {
            searchedActive = []
        }

        return BulkCheckInRenderData(
            genuineActiveSessionByWorker: activeMap,
            genuineActiveWorkerIds: activeIds,
            occupiedTodayByEqId: occupiedMap,
            siteEquipmentAll: siteEqAll,
            equipmentCodeById: eqCodeMap,
            recentlyCreatedWorkers: recentOrdered,
            regularEligibleWorkers: regular,
            searchedActiveWorkers: searchedActive
        )
    }

    private func draftSelectedResultForPicker(
        excludingWorkerId: UUID?,
        targetRequiresLiveCustody: Bool = true,
        excludingNestedNewWorker: Bool = false
    ) -> (reservations: [UUID: (workerId: UUID, workerName: String)], unresolvedEquipmentIds: Set<UUID>) {
        let nestedStart = nestedNewWorkerDraft.useCustomTime
            ? (nestedNewWorkerDraft.customStartMinute ?? ((isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute))
            : ((isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute)
        let nestedEnd: Int? = nestedNewWorkerDraft.useCustomTime
            ? (nestedNewWorkerDraft.customIsActive ? nil : nestedNewWorkerDraft.customEndMinute)
            : sharedEndMinute
        let nestedCtx = EquipmentPickerAttendanceContext.resolve(
            workDate: selectedDate,
            effectiveStartMinute: nestedStart,
            effectiveEndMinute: nestedEnd,
            supportsActiveTransfer: false
        )
        return EquipmentSuggestionEngine.buildEffectiveDraftEquipmentMap(
            excludingWorkerId: excludingWorkerId,
            targetRequiresLiveCustody: targetRequiresLiveCustody,
            workDate: selectedDate,
            sharedStartMinute: sharedStartMinute,
            useCurrentTimeForStart: useCurrentTimeForStart,
            sharedEndMinute: sharedEndMinute,
            equipmentByWorker: equipmentByWorker,
            customStartOverrides: customStartOverrides,
            customEndOverrides: customEndOverrides,
            workerNameById: { wid in store.worker(by: wid)?.fullName ?? "Nhân công khác" },
            unresolvedSubmissions: unresolvedSubmissions,
            nestedNewWorkerEquipmentId: nestedNewWorkerDraft.isOpen ? nestedNewWorkerDraft.equipmentId : nil,
            nestedNewWorkerName: nestedNewWorkerDraft.fullName,
            nestedNewWorkerRequiresLiveCustody: nestedNewWorkerDraft.isOpen && nestedCtx.requiresLiveCustody,
            excludingNestedNewWorker: excludingNestedNewWorker
        )
    }

    private func restoreFromDraft(_ draft: CheckInDraft) {
        draftId = draft.draftId
        draftCreatedAt = draft.createdAt
        selectedDate = draft.workDate
        if let savedShift = draft.shift {
            selectedShift = savedShift
        }
        draftShiftWindowStart = draft.shiftWindowStartMinute
        draftShiftWindowEnd = draft.shiftWindowEndMinute
        selectedSiteId = draft.siteId ?? defaultSiteId ?? store.resolvedDefaultSiteId
        sharedStartMinute = draft.sharedStartMinute
        useCurrentTimeForStart = draft.useCurrentTimeForStart && (draft.workDate == .today())
        sharedEndMinute = draft.sharedEndMinute
        didManuallyEditStart = draft.didManuallyEditStart
        didManuallyEditEnd = draft.didManuallyEditEnd
        selectedIds = Set(draft.selectedWorkerIds)
        equipmentByWorker = draft.equipmentByWorkerId
        customStartOverrides = draft.customStartOverrides
        customEndOverrides = draft.decodedCustomEndOverrides()
        recentlyCreatedWorkerIds = draft.recentlyCreatedWorkerIds
        query = draft.workerSearchQuery
        nestedNewWorkerDraft = draft.nestedNewWorker
        nestedEquipmentDraft = draft.nestedEquipment
        approvedFutureStartWorkerIds = Set(draft.approvedFutureStartWorkerIds)
        unresolvedSubmissions = draft.unresolvedSubmissions
        pendingDirectoryOperations = draft.pendingDirectoryOperations
        localErrorMessage = draft.validationMessage

        let reval = CheckInDraftStore.revalidate(draft: draft, against: store.db)
        isPreviousDayRestoredDraft = reval.isPreviousDayDraft
        revalidationConflicts = reval.conflicts
        if !reval.confirmedSubmittedWorkerIds.isEmpty {
            let confirmedSet = Set(reval.confirmedSubmittedWorkerIds)
            selectedIds.subtract(confirmedSet)
            for wid in confirmedSet {
                equipmentByWorker.removeValue(forKey: wid)
                customStartOverrides.removeValue(forKey: wid)
                customEndOverrides.removeValue(forKey: wid)
            }
            unresolvedSubmissions.removeAll { confirmedSet.contains($0.workerId) }
        }
        if draft.nestedNewWorker.isOpen {
            activeSheet = .addWorker(UUID())
        }
    }

    private func applyUpdatedDraftState(_ updated: CheckInDraft) {
        selectedIds = Set(updated.selectedWorkerIds)
        equipmentByWorker = updated.equipmentByWorkerId
        customStartOverrides = updated.customStartOverrides
        customEndOverrides = updated.decodedCustomEndOverrides()
        recentlyCreatedWorkerIds = updated.recentlyCreatedWorkerIds
        query = updated.workerSearchQuery
        nestedNewWorkerDraft = updated.nestedNewWorker
        nestedEquipmentDraft = updated.nestedEquipment
        unresolvedSubmissions = updated.unresolvedSubmissions
        pendingDirectoryOperations = updated.pendingDirectoryOperations
    }

    var body: some View {
        let render = buildRenderData()
        NavigationStack {
            bulkScrollContent(render: render)
                .scrollDismissesKeyboard(.interactively)
                .background(DSColor.canvas)
                .navigationTitle("Vào ca")
                .navigationBarTitleDisplayMode(.inline)
                .interactiveDismissDisabled(hasMeaningfulChanges)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Hủy") { requestCancel() }
                            .accessibilityIdentifier("bulk-checkin-cancel-btn")
                    }
                    ToolbarItem(placement: .principal) {
                        Button {
                            DSHaptics.selection()
                            searchFocused = false
                            nestedNewWorkerDraft.isOpen = true
                            persistDraftNow()
                            activeSheet = .addWorker(UUID())
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "person.badge.plus")
                                    .font(.system(size: 13, weight: .semibold))
                                Text("Thêm người mới")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.82)
                            }
                            .foregroundStyle(DSColor.primaryText)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(DSColor.primarySoft, in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(DSColor.primaryBorder, lineWidth: 0.75)
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Thêm người mới")
                        .accessibilityHint("Mở khung đăng ký nhân công mới vào ca")
                        .accessibilityIdentifier("bulk-checkin-add-worker-btn")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(confirmButtonTitle) { handleConfirmTap() }
                            .fontWeight(.semibold)
                            .disabled(!canSubmit)
                            .accessibilityIdentifier("bulk-checkin-submit-btn")
                    }
                }
                .sheet(item: $activeSheet, onDismiss: {
                    if nestedNewWorkerDraft.isOpen {
                        nestedNewWorkerDraft.isOpen = false
                    }
                    if nestedEquipmentDraft.targetWorkerId != nil {
                        nestedEquipmentDraft = NestedEquipmentDraft()
                    }
                    persistDraftNow()
                }) { sheet in
                    switch sheet {
                    case .cancelConfirm:
                        CheckInCancelConfirmSheet(
                            selectedCount: selectedIds.count,
                            assignedEquipmentCount: selectedIds.filter { equipmentByWorker[$0] != nil }.count,
                            hasUnresolvedSubmissions: !unresolvedSubmissions.isEmpty || !pendingDirectoryOperations.isEmpty,
                            onContinue: { activeSheet = nil },
                            onSaveAndExit: {
                                activeSheet = nil
                                saveDraftAndExit()
                            },
                            onDiscard: {
                                activeSheet = nil
                                discardDraftAndClose()
                            }
                        )
                    case .addWorker:
                        addWorkerSheetContent(render: render)
                    case .equipmentPicker(_, let targetWorker):
                        equipmentPickerSheetContent(targetWorker: targetWorker, render: render)
                    case .workerStartTime(_, let targetWorker):
                        workerStartTimePickerSheet(targetWorker: targetWorker)
                    case .workerEndTime(_, let targetWorker):
                        workerEndTimePickerSheet(targetWorker: targetWorker)
                    case .checkout(_, let worker, let session):
                        ShiftCheckOutSheet(worker: worker, session: session)
                            .environmentObject(store)
                    }
                }
                .onAppear { handleOnAppear() }
                .onChange(of: selectedDate) { _, _ in handleDateChanged() }
                .onChange(of: searchFocused) { _, focused in
                    if focused && isShiftContextExpanded {
                        isShiftContextExpanded = false
                    }
                }
                .onChange(of: selectedIds) { _, _ in persistDraftNow() }
                .onChange(of: equipmentByWorker) { _, _ in persistDraftNow() }
                .onChange(of: sharedStartMinute) { _, _ in persistDraftNow() }
                .onChange(of: sharedEndMinute) { _, _ in persistDraftNow() }
                .onChange(of: useCurrentTimeForStart) { _, _ in persistDraftNow() }
                .onChange(of: customStartOverrides) { _, _ in persistDraftNow() }
                .onChange(of: query) { _, _ in persistDraftNow() }
                .alert("Chuyển máy & vào ca", isPresented: Binding(
                    get: { transferAlertInfo != nil },
                    set: { if !$0 { transferAlertInfo = nil } }
                )) {
                    Button("Chuyển máy & vào ca") {
                        if let info = transferAlertInfo {
                            transferAlertInfo = nil
                            performEquipmentTransfer(info)
                        }
                    }
                    Button("Hủy", role: .cancel) {
                        transferAlertInfo = nil
                    }
                } message: {
                    if let info = transferAlertInfo {
                        Text("Máy \(info.code) đang do \(info.holder) giữ hôm nay. Chuyển máy sang \(info.targetWorkerName) và bắt đầu phiên mới? (Phiên đang làm của \(info.holder) sẽ không bị tự chốt giờ.)")
                    }
                }
                .alert("Giờ vào lớn hơn giờ hiện tại", isPresented: Binding(
                    get: { pendingFutureStartConfirm != nil },
                    set: { if !$0 { pendingFutureStartConfirm = nil } }
                )) {
                    Button(pendingFutureStartConfirm?.confirmTitle ?? "Vẫn thêm") {
                        guard let confirm = pendingFutureStartConfirm else { return }
                        pendingFutureStartConfirm = nil
                        guard !isSubmitting else { return }
                        let liveNow = MinuteFormatter.minuteOfDay(from: Date())
                        guard bulkSubmissionIntentFingerprint(nowMin: liveNow) == confirm.reviewedFingerprint else {
                            handleConfirmTap()
                            return
                        }
                        approvedFutureStartWorkerIds = confirm.affectedWorkerIds
                        persistDraftNow()
                        submit(allowFutureStartToday: true)
                    }
                    Button("Quay lại sửa giờ", role: .cancel) {
                        pendingFutureStartConfirm = nil
                    }
                } message: {
                    if let confirm = pendingFutureStartConfirm {
                        Text(confirm.message)
                    }
                }
        }
    }

    @ViewBuilder
    private func bulkScrollContent(render: BulkCheckInRenderData) -> some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                // Single flat LazyVStack directly inside ScrollView (never nesting LazyVStack inside VStack!)
                // so dynamically expanding selected worker rows always keep hit-test geometry synchronized
                // with visual frames without requiring a scroll gesture to restore button responsiveness.
                LazyVStack(alignment: .leading, spacing: DSSpacing.md) {
                    bulkTimeCard
                    bulkBannersSection
                    bulkWorkerSearchAndList(render: render)
                }
                .padding(DSSpacing.lg)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if missingEquipmentCount > 0 {
                    stickyMissingEquipmentJumpBar(render: render)
                }
            }
            .onChange(of: scrollToRecentToken) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    scrollProxy.scrollTo("bulk-worker-search-anchor", anchor: .top)
                }
            }
            .onChange(of: missingJumpToken) { _, _ in
                guard let targetId = missingJumpTargetWorkerId else { return }
                let rowAnchorId = "bulk-worker-row-\(targetId.uuidString)"
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.22)) {
                        scrollProxy.scrollTo(rowAnchorId, anchor: .center)
                    }
                }
            }
            .onChange(of: missingEquipmentCount) { _, newCount in
                if newCount == 0 {
                    lastJumpedMissingWorkerId = nil
                    highlightedMissingWorkerId = nil
                    missingJumpHint = nil
                }
            }
        }
    }

    private func orderedMissingEquipmentWorkerIds(render: BulkCheckInRenderData) -> [UUID] {
        let missingSet = Set(selectedIds.filter { wid in
            effectivePickerContext(for: wid).requiresLiveCustody && equipmentByWorker[wid] == nil
        })
        guard !missingSet.isEmpty else { return [] }
        var ordered: [UUID] = []
        var seen = Set<UUID>()
        for w in render.recentlyCreatedWorkers where missingSet.contains(w.id) && seen.insert(w.id).inserted {
            ordered.append(w.id)
        }
        for w in render.regularEligibleWorkers where missingSet.contains(w.id) && seen.insert(w.id).inserted {
            ordered.append(w.id)
        }
        // Include any selected unassigned workers currently hidden by the active search query
        let hiddenWorkers = store.db.workers
            .filter { missingSet.contains($0.id) && !seen.contains($0.id) }
            .sorted(by: VietnameseSearch.compareWorkers)
        for w in hiddenWorkers where seen.insert(w.id).inserted {
            ordered.append(w.id)
        }
        return ordered
    }

    private func jumpToNextMissingEquipmentWorker(render: BulkCheckInRenderData) {
        let ordered = orderedMissingEquipmentWorkerIds(render: render)
        guard !ordered.isEmpty else { return }
        let targetId: UUID
        if let lastId = lastJumpedMissingWorkerId, let idx = ordered.firstIndex(of: lastId) {
            targetId = ordered[(idx + 1) % ordered.count]
        } else {
            targetId = ordered[0]
        }

        let visibleIds = Set(render.recentlyCreatedWorkers.map(\.id) + render.regularEligibleWorkers.map(\.id))
        if !visibleIds.contains(targetId) && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let targetName = store.worker(by: targetId)?.fullName ?? "nhân công"
            query = ""
            missingJumpHint = "Đã xóa lọc tìm kiếm để hiển thị \(targetName)"
        } else {
            missingJumpHint = nil
        }

        DSHaptics.selection()
        lastJumpedMissingWorkerId = targetId
        highlightedMissingWorkerId = targetId
        missingJumpTargetWorkerId = targetId
        missingJumpToken += 1

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if highlightedMissingWorkerId == targetId {
                highlightedMissingWorkerId = nil
            }
        }
    }

    private func stickyMissingEquipmentJumpBar(render: BulkCheckInRenderData) -> some View {
        Button {
            jumpToNextMissingEquipmentWorker(render: render)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DSColor.warning)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Còn \(missingEquipmentCount) người chưa chọn mã máy")
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(DSColor.inkPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                    Text(missingJumpHint ?? "Chạm để chuyển đến nhân công chưa gán máy")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(DSColor.inkSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DSColor.warning)
                    .frame(width: 28, height: 28)
                    .background(DSColor.warning.opacity(0.16), in: Circle())
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(minHeight: 48)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DSColor.surface)
            .background(DSColor.warningBg)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(DSColor.warning.opacity(0.35))
                    .frame(height: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Còn \(missingEquipmentCount) người chưa chọn mã máy. Chạm để nhảy đến người chưa gán máy.")
    }

    private func handleOnAppear() {
        _ = store.reconcileStaleSessionsIfNeeded()
        guard !didInitializeDefaults else { return }
        let existingDraft = initialRestoredDraft ?? store.loadCheckInDraft(forSiteId: defaultSiteId ?? store.resolvedDefaultSiteId)
        if let existingDraft, existingDraft.hasMeaningfulChanges {
            restoreFromDraft(existingDraft)
            if let pre = preselectedWorker, !pre.isDeleted {
                if !isActiveEntry || !genuineActiveWorkerIds.contains(pre.id) {
                    selectedIds.insert(pre.id)
                }
            }
            didInitializeDefaults = true
            persistDraftNow()
            return
        }
        didInitializeDefaults = true
        if selectedSiteId == nil {
            selectedSiteId = defaultSiteId ?? store.ensureDefaultSiteId()
        }
        applyDefaults(forceReset: true)
        if let pre = preselectedWorker, !pre.isDeleted {
            if !isActiveEntry || !genuineActiveWorkerIds.contains(pre.id) {
                selectedIds.insert(pre.id)
            }
        }
        persistDraftNow()
    }

    private func handleDateChanged() {
        guard didInitializeDefaults else { return }
        didManuallyEditStart = false
        didManuallyEditEnd = false
        localErrorMessage = nil
        isPreviousDayRestoredDraft = selectedDate < .today()
        revalidationConflicts.removeAll { $0.id == "previous_day_active" }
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
        persistDraftNow()
    }

    @ViewBuilder
    private func addWorkerSheetContent(render: BulkCheckInRenderData) -> some View {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefillName = nestedNewWorkerDraft.fullName.isEmpty
            && !trimmedQuery.isEmpty
            && render.regularEligibleWorkers.isEmpty
            && render.recentlyCreatedWorkers.isEmpty
            && render.searchedActiveWorkers.isEmpty
            ? trimmedQuery
            : nestedNewWorkerDraft.fullName
        let initialNested: NestedNewWorkerDraft = {
            var d = nestedNewWorkerDraft
            d.isOpen = true
            if d.fullName.isEmpty && !prefillName.isEmpty { d.fullName = prefillName }
            return d
        }()
        let nestedDraftRes = draftSelectedResultForPicker(excludingWorkerId: nil, excludingNestedNewWorker: true)
        CheckInNewWorkerSheet(
            siteId: effectiveSiteScopeId,
            workDate: selectedDate,
            sharedStartMinute: (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute,
            sharedEndMinute: sharedEndMinute,
            initialDraft: initialNested,
            siteEquipmentAll: render.siteEquipmentAll,
            occupiedTodayByEqId: render.occupiedTodayByEqId,
            draftSelectedByEqId: nestedDraftRes.reservations,
            onDraftChange: { updatedNested in
                nestedNewWorkerDraft = updatedNested
                persistDraftNow()
            },
            onRegisterEquipmentForNewWorker: { rawCode, currentNested in
                nestedNewWorkerDraft = currentNested
                let snap = buildCurrentDraftSnapshot()
                switch store.registerOrRestoreEquipmentInCheckInDraft(
                    snap,
                    rawCode: rawCode,
                    targetWorkerId: nil,
                    targetsNestedNewWorker: true
                ) {
                case .success(let outcome):
                    applyUpdatedDraftState(outcome.updatedDraft)
                    if let storageErr = outcome.draftStorageError {
                        draftStorageError = storageErr
                    }
                    return .success(outcome.equipment)
                case .failure(let error):
                    return .failure(error)
                }
            },
            onRegisterWorkerForCheckIn: { fullName, birthYear, cccd, notes, chosenEqId, useCustom, customStart, customEnd, keepAdding in
                let snap = buildCurrentDraftSnapshot()
                switch store.registerWorkerInCheckInDraft(
                    snap,
                    fullName: fullName,
                    birthYear: birthYear,
                    cccd: cccd,
                    notes: notes,
                    intendedEquipmentId: chosenEqId,
                    useCustomTime: useCustom,
                    customStartMinute: customStart,
                    customEndMinute: customEnd,
                    keepAdding: keepAdding
                ) {
                case .success(let outcome):
                    localErrorMessage = nil
                    applyUpdatedDraftState(outcome.updatedDraft)
                    if let storageErr = outcome.draftStorageError {
                        draftStorageError = storageErr
                    }
                    scrollToRecentToken += 1
                    return .success(outcome)
                case .failure(let error):
                    return .failure(error)
                }
            }
        )
        .environmentObject(store)
    }

    @ViewBuilder
    private func equipmentPickerSheetContent(targetWorker: Worker, render: BulkCheckInRenderData) -> some View {
        let pickerCtx = effectivePickerContext(for: targetWorker.id)
        let draftRes = draftSelectedResultForPicker(
            excludingWorkerId: targetWorker.id,
            targetRequiresLiveCustody: pickerCtx.requiresLiveCustody,
            excludingNestedNewWorker: false
        )
        DSEquipmentQuickPickerSheet(
            workerName: targetWorker.fullName,
            currentWorkerId: targetWorker.id,
            currentEquipmentId: equipmentByWorker[targetWorker.id],
            siteEquipment: render.siteEquipmentAll,
            occupiedTodayByEquipmentId: render.occupiedTodayByEqId,
            draftSelectedByEquipmentId: draftRes.reservations,
            unresolvedDraftEquipmentIds: draftRes.unresolvedEquipmentIds,
            allowTransferOccupied: pickerCtx.allowTransferOccupied || pickerCtx.isEffectiveScheduledFuture,
            allowSelectingOccupied: pickerCtx.allowSelectingOccupied,
            initialSearchText: nestedEquipmentDraft.targetWorkerId == targetWorker.id ? nestedEquipmentDraft.searchText : "",
            initialCustomCodeInput: nestedEquipmentDraft.targetWorkerId == targetWorker.id ? nestedEquipmentDraft.customCodeInput : "",
            initialCustomExpanded: nestedEquipmentDraft.targetWorkerId == targetWorker.id ? nestedEquipmentDraft.isCustomCodeExpanded : false,
            onDraftInputChange: { sText, cCode, expanded in
                nestedEquipmentDraft = NestedEquipmentDraft(
                    targetWorkerId: targetWorker.id,
                    searchText: sText,
                    customCodeInput: cCode,
                    isCustomCodeExpanded: expanded
                )
                persistDraftNow()
            },
            onSelect: { chosenId in
                if let chosenId {
                    equipmentByWorker[targetWorker.id] = chosenId
                } else {
                    equipmentByWorker.removeValue(forKey: targetWorker.id)
                }
                revalidationConflicts.removeAll { $0.workerId == targetWorker.id }
                persistDraftNow()
            },
            onCreateOrRestoreCode: { rawCode in
                let snap = buildCurrentDraftSnapshot()
                switch store.registerOrRestoreEquipmentInCheckInDraft(
                    snap,
                    rawCode: rawCode,
                    targetWorkerId: targetWorker.id,
                    targetsNestedNewWorker: false
                ) {
                case .success(let outcome):
                    applyUpdatedDraftState(outcome.updatedDraft)
                    revalidationConflicts.removeAll { $0.workerId == targetWorker.id }
                    if let storageErr = outcome.draftStorageError {
                        draftStorageError = storageErr
                    }
                    return .success(outcome.equipment)
                case .failure(let error):
                    return .failure(error)
                }
            },
            onRequestTransfer: { eq, holderName in
                transferAlertInfo = (
                    eq.id,
                    eq.code,
                    holderName,
                    targetWorker.id,
                    targetWorker.displayNameWithBirthYear
                )
            }
        )
    }

    @ViewBuilder
    private func workerStartTimePickerSheet(targetWorker: Worker) -> some View {
        let effSharedStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        let currentStart = customStartOverrides[targetWorker.id] ?? effSharedStart
        let hasStartOverride = customStartOverrides[targetWorker.id] != nil
        let workerBlocked = blockedIntervals(for: targetWorker.id)
        let shiftWin = activeShiftWindow
        DSTwoColumnTimePickerSheet(
            title: "Giờ vào · \(targetWorker.fullName)",
            initialMinute: currentStart,
            existingExactMinute: (currentStart % 5 != 0) ? currentStart : nil,
            allowActive: false,
            isCurrentlyActive: false,
            resetToSharedAction: hasStartOverride ? {
                customStartOverrides.removeValue(forKey: targetWorker.id)
                persistDraftNow()
            } : nil,
            fiveMinuteProvider: { hour in
                DSTimeMenuCatalog.validStartMinutes(
                    forHour: hour,
                    minMinute: shiftWin.startMinute,
                    maxMinute: max(shiftWin.startMinute, shiftWin.endMinute - 5),
                    blocked: workerBlocked
                )
            },
            onSelectActive: nil,
            onCommitMinute: { picked in
                if picked == effSharedStart {
                    customStartOverrides.removeValue(forKey: targetWorker.id)
                } else {
                    customStartOverrides[targetWorker.id] = picked
                }
                // Preserve any explicitly selected end time untouched (v2.11.6 P1: never silently clear or invent end time)
                localErrorMessage = nil
                persistDraftNow()
            }
        )
    }

    @ViewBuilder
    private func workerEndTimePickerSheet(targetWorker: Worker) -> some View {
        let effSharedStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        let wStart = customStartOverrides[targetWorker.id] ?? effSharedStart
        let hasEndOverride = customEndOverrides.keys.contains(targetWorker.id)
        let currentEnd: Int? = hasEndOverride ? (customEndOverrides[targetWorker.id] ?? nil) : sharedEndMinute
        let workerBlocked = blockedIntervals(for: targetWorker.id)
        let shiftWin = activeShiftWindow
        let defaultConcrete: Int = shiftWin.endMinute
        DSTwoColumnTimePickerSheet(
            title: "Giờ ra · \(targetWorker.fullName)",
            initialMinute: currentEnd ?? defaultConcrete,
            existingExactMinute: (currentEnd.map { $0 % 5 != 0 } ?? false) ? currentEnd : nil,
            allowActive: false,
            isCurrentlyActive: false,
            resetToSharedAction: hasEndOverride ? {
                customEndOverrides.removeValue(forKey: targetWorker.id)
                persistDraftNow()
            } : nil,
            fiveMinuteProvider: { hour in
                DSTimeMenuCatalog.validEndMinutes(
                    forHour: hour,
                    startMinute: max(wStart, shiftWin.startMinute),
                    maxMinute: shiftWin.endMinute,
                    blocked: workerBlocked
                )
            },
            onSelectActive: nil,
            onCommitMinute: { picked in
                if sharedEndMinute == picked {
                    customEndOverrides.removeValue(forKey: targetWorker.id)
                } else {
                    customEndOverrides[targetWorker.id] = picked
                }
                localErrorMessage = nil
                persistDraftNow()
            }
        )
    }

    private var bulkTimeCard: some View {
        let effSharedStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        let shiftWin = activeShiftWindow
        let endLabel = sharedEndMinute.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "Đang làm"
        return DSCard(padding: DSSpacing.sm) {
            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                Button {
                    DSHaptics.selection()
                    searchFocused = false
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isShiftContextExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "clock")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                        Text("\(selectedShift.displayNameVietnamese) · \(MinuteFormatter.formatWallClockVietnamese(effSharedStart))–\(endLabel) · \(selectedDate.displayDDMM)")
                            .font(.footnote.weight(.semibold).monospacedDigit())
                            .foregroundStyle(DSColor.inkPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 4)
                        Text(isShiftContextExpanded ? "Thu gọn" : "Đổi")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                        Image(systemName: isShiftContextExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(DSColor.primaryText)
                    }
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("bulk-checkin-context-toggle")

                if isShiftContextExpanded {
                    Divider()
                    HStack(spacing: 6) {
                        ForEach(WorkShift.allCases, id: \.self) { sh in
                            let active = (sh == selectedShift)
                            Button {
                                DSHaptics.selection()
                                handleShiftChanged(sh)
                            } label: {
                                Text(sh.shortNameVietnamese)
                                    .font(.caption.weight(active ? .bold : .semibold))
                                    .foregroundStyle(active ? DSColor.primaryText : DSColor.inkSecondary)
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: 32)
                                    .background(active ? DSColor.primarySoft : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous)
                                            .strokeBorder(active ? DSColor.primaryBorder : DSColor.border, lineWidth: active ? 1 : 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    DSDateSelectorRow(title: "Ngày", workDate: $selectedDate)
                    DSTimeMinuteDropdown(
                        title: "Giờ vào chung",
                        minute: $sharedStartMinute,
                        minMinute: shiftWin.startMinute,
                        maxMinute: max(shiftWin.startMinute, shiftWin.endMinute - 5),
                        onUserChanged: {
                            useCurrentTimeForStart = false
                            didManuallyEditStart = (sharedStartMinute != initialDefaultStartMinute)
                            localErrorMessage = nil
                            persistDraftNow()
                        }
                    )
                    DSEndTimeDropdown(
                        title: "Giờ ra chung",
                        endMinute: $sharedEndMinute,
                        startMinute: max(effSharedStart, shiftWin.startMinute),
                        maxMinute: shiftWin.endMinute,
                        allowActiveOption: false,
                        defaultConcreteMinute: shiftWin.endMinute,
                        onUserChanged: {
                            didManuallyEditEnd = (sharedEndMinute != initialDefaultEndMinute)
                            localErrorMessage = nil
                            if sharedEndMinute != nil && useCurrentTimeForStart {
                                useCurrentTimeForStart = false
                            }
                            persistDraftNow()
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var bulkBannersSection: some View {
        if hasShiftConfigChangedSinceDraft, let ws = draftShiftWindowStart, let we = draftShiftWindowEnd {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "clock.arrow.2.circlepath")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DSColor.warning)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Khung giờ \(selectedShift.displayNameVietnamese) đã thay đổi")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(DSColor.inkPrimary)
                        Text("Bản nháp cũ dùng \(MinuteFormatter.formatWallClockVietnamese(ws))–\(MinuteFormatter.formatWallClockVietnamese(we)), khung hiện tại là \(activeShiftWindow.formattedRangeVietnamese). Nhân công, máy và giờ đã nhập vẫn được giữ nguyên.")
                            .font(.caption)
                            .foregroundStyle(DSColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    Button {
                        DSHaptics.selection()
                        draftShiftWindowStart = activeShiftWindow.startMinute
                        draftShiftWindowEnd = activeShiftWindow.endMinute
                        localErrorMessage = nil
                        persistDraftNow()
                    } label: {
                        Text("Giữ giờ & xác nhận")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.primaryInk)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        DSHaptics.selection()
                        // Preserve exact submitted hours of any unresolved workers before resetting shared defaults
                        for unres in unresolvedSubmissions {
                            customStartOverrides[unres.workerId] = unres.startMinute
                            customEndOverrides[unres.workerId] = unres.endMinute
                        }
                        applyDefaults(forceReset: true)
                        localErrorMessage = nil
                        persistDraftNow()
                    } label: {
                        Text("Đặt lại giờ mặc định")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(DSColor.primarySoft, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .background(DSColor.warningBg, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                    .strokeBorder(DSColor.warning.opacity(0.45), lineWidth: 1)
            )
        }
        if let storageErr = draftStorageError {
            DSBanner(icon: "externaldrive.badge.exclamationmark", title: storageErr, tone: .warning)
        }
        if isPreviousDayRestoredDraft {
            DSBanner(
                icon: "calendar.badge.clock",
                title: "Đang khôi phục bản nháp ngày \(selectedDate.displayDDMMYYYY)",
                message: "Ngày và giờ cũ được giữ nguyên. Chọn giờ ra cụ thể nếu ghi nhận bổ sung cho ngày cũ, hoặc đổi sang hôm nay.",
                tone: .warning
            )
        }
        if !revalidationConflicts.isEmpty {
            DSBanner(
                icon: "exclamationmark.triangle.fill",
                title: "Cần kiểm tra \(revalidationConflicts.count) thay đổi từ khi lưu nháp",
                message: revalidationConflicts.map(\.message).joined(separator: "\n"),
                tone: .warning
            )
        }
        if let err = localErrorMessage {
            DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: .destructive)
        }
        if let timeErr = timeValidationError {
            DSBanner(icon: "exclamationmark.triangle.fill", title: timeErr, tone: .destructive)
        }
    }

    @ViewBuilder
    private func bulkWorkerSearchAndList(render: BulkCheckInRenderData) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(DSColor.inkMuted)
            TextField("Tìm tên, năm sinh hoặc CCCD...", text: $query)
                .focused($searchFocused)
                .textInputAutocapitalization(.words)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(DSColor.inkMuted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DSColor.border, lineWidth: 0.5))
        .id("bulk-worker-search-anchor")

        if !render.recentlyCreatedWorkers.isEmpty {
            DSSectionHeader(
                title: "Vừa thêm",
                trailingText: "\(render.recentlyCreatedWorkers.count) mới"
            )

            ForEach(render.recentlyCreatedWorkers) { worker in
                bulkWorkerRow(worker, render: render, isRecentlyCreated: true)
            }
        }

        DSSectionHeader(
            title: render.recentlyCreatedWorkers.isEmpty ? "Chọn nhân công" : "Danh sách nhân công",
            trailingText: "\(selectedIds.count) đã chọn"
        )

        if render.recentlyCreatedWorkers.isEmpty && render.regularEligibleWorkers.isEmpty && render.searchedActiveWorkers.isEmpty {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            DSCard(padding: DSSpacing.md) {
                VStack(spacing: 10) {
                    Text(trimmed.isEmpty
                         ? "Chưa có nhân công sẵn sàng tại Site này."
                         : "Không tìm thấy \"\(trimmed)\"")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(DSColor.inkSecondary)
                        .multilineTextAlignment(.center)
                    if !trimmed.isEmpty {
                        Button {
                            DSHaptics.selection()
                            searchFocused = false
                            nestedNewWorkerDraft.isOpen = true
                            // Preserve any meaningful unfinished registration draft instead of overwriting
                            if nestedNewWorkerDraft.fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                nestedNewWorkerDraft.fullName = trimmed
                            }
                            persistDraftNow()
                            activeSheet = .addWorker(UUID())
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "person.badge.plus")
                                    .font(.footnote.weight(.semibold))
                                Text("Thêm \(trimmed)")
                                    .font(.footnote.weight(.semibold))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                            }
                            .foregroundStyle(DSColor.primaryInk)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .frame(minHeight: 40)
                            .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("bulk-checkin-contextual-add-btn")
                    }
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            ForEach(render.regularEligibleWorkers) { worker in
                bulkWorkerRow(worker, render: render, isRecentlyCreated: false)
            }
            ForEach(render.searchedActiveWorkers, id: \.worker.id) { item in
                let startLabel = MinuteFormatter.formatClockVietnamese(item.session.startMinute ?? 0)
                let isFutureStart = (item.session.startMinute ?? 0) > nowMinute
                let statusLine: String = {
                    if let sched = item.session.scheduledEndMinute {
                        let schedLabel = MinuteFormatter.formatClockVietnamese(sched)
                        return isFutureStart
                            ? "Sắp vào \(startLabel) · hẹn ra \(schedLabel)"
                            : "Đang làm từ \(startLabel) · hẹn ra \(schedLabel)"
                    }
                    return isFutureStart ? "Sắp vào \(startLabel)" : "Đang làm từ \(startLabel)"
                }()
                DSCard(padding: 10, borderColor: DSColor.border) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.worker.displayNameWithBirthYear)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(DSColor.inkMuted)
                            Text(statusLine)
                                .font(.caption)
                                .foregroundStyle(DSColor.success)
                        }
                        Spacer()
                        Button("Ra ca") {
                            DSHaptics.selection()
                            searchFocused = false
                            activeSheet = .checkout(UUID(), item.worker, item.session)
                        }
                        .buttonStyle(DSActionButtonStyle(variant: .compactDestructive))
                    }
                }
            }
        }
    }

    private func bulkWorkerRow(_ worker: Worker, render: BulkCheckInRenderData, isRecentlyCreated: Bool) -> some View {
        let isSelected = selectedIds.contains(worker.id)
        let hasStartOverride = customStartOverrides[worker.id] != nil
        let hasEndOverride = customEndOverrides.keys.contains(worker.id)
        let hasOverride = hasStartOverride || hasEndOverride
        let effSharedStart = (isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute
        let effStart = customStartOverrides[worker.id] ?? effSharedStart
        let effEnd: Int? = hasEndOverride ? (customEndOverrides[worker.id] ?? nil) : sharedEndMinute
        let workerBoundError: String? = isSelected
            ? ShiftEngine.validateShiftBounds(
                startMinute: effStart,
                endMinute: effEnd,
                shift: selectedShift,
                window: activeShiftWindow,
                requireConcreteEnd: true
            )
            : nil
        let hasInvalidRange = workerBoundError != nil
        let chosenEqCode = equipmentByWorker[worker.id].flatMap { render.equipmentCodeById[$0] }
        let isJumpHighlighted = highlightedMissingWorkerId == worker.id

        return DSCard(
            padding: 9,
            borderColor: isJumpHighlighted
                ? DSColor.warning
                : (hasInvalidRange
                    ? DSColor.destructive
                    : (isRecentlyCreated ? DSColor.primaryBorder : (isSelected ? DSColor.primary.opacity(0.45) : DSColor.border)))
        ) {
            VStack(alignment: .leading, spacing: isSelected ? 4 : 0) {
                // Row 1: Selection + Worker Name/Identity (left) | Start Time pill (upper right when selected)
                HStack(alignment: .center, spacing: 8) {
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
                        persistDraftNow()
                    } label: {
                        HStack(spacing: 8) {
                            if isRecentlyCreated {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(DSColor.primary)
                                    .frame(width: 3, height: 20)
                                    .accessibilityHidden(true)
                            }
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? DSColor.primary : DSColor.inkMuted)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(worker.displayNameWithBirthYear)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(DSColor.inkPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if !isSelected && isRecentlyCreated {
                                    Text("Mới tạo")
                                        .font(.caption2)
                                        .foregroundStyle(DSColor.primaryText)
                                } else if !isActiveEntry && render.genuineActiveWorkerIds.contains(worker.id) {
                                    Text("Đang làm hôm nay")
                                        .font(.caption2)
                                        .foregroundStyle(DSColor.success)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isSelected {
                        Button {
                            DSHaptics.selection()
                            searchFocused = false
                            activeSheet = .workerStartTime(UUID(), worker)
                        } label: {
                            Text(MinuteFormatter.formatWallClockVietnamese(effStart))
                                .font(.footnote.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .foregroundStyle(
                                    hasInvalidRange
                                        ? DSColor.destructive
                                        : (hasStartOverride ? DSColor.warning : DSColor.inkPrimary)
                                )
                                .padding(.horizontal, 10)
                                .frame(minWidth: 74, minHeight: 32, maxHeight: 32)
                                .background(
                                    hasInvalidRange
                                        ? DSColor.destructiveBg
                                        : (hasStartOverride ? DSColor.warningBg : DSColor.surfaceMuted),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            hasInvalidRange
                                                ? DSColor.destructive.opacity(0.75)
                                                : (hasStartOverride ? DSColor.warning.opacity(0.55) : DSColor.border),
                                            lineWidth: 0.75
                                        )
                                )
                                .frame(minHeight: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("Giờ vào của \(worker.fullName): \(MinuteFormatter.formatWallClockVietnamese(effStart))")
                        .accessibilityIdentifier("checkin-worker-start-\(worker.id.uuidString)")
                    }
                }

                // Row 2 (only when selected): Equipment picker (left, aligned under name) | Reset (if overridden) + End Time pill (lower right)
                if isSelected {
                    HStack(alignment: .center, spacing: 6) {
                        Button {
                            DSHaptics.selection()
                            searchFocused = false
                            if !ShiftEngine.staleActiveSessions(in: store.db).isEmpty {
                                _ = store.reconcileStaleSessionsIfNeeded()
                            }
                            activeSheet = .equipmentPicker(UUID(), worker)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "camera.fill")
                                    .font(.caption2.weight(.semibold))
                                Text(chosenEqCode ?? "Chọn máy")
                                    .font(.footnote.weight(.semibold).monospacedDigit())
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(chosenEqCode != nil ? DSColor.primaryText : DSColor.inkSecondary)
                            .padding(.horizontal, 9)
                            .frame(height: 32)
                            .background(chosenEqCode != nil ? DSColor.primarySoft : DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(chosenEqCode != nil ? DSColor.primaryBorder : DSColor.border, lineWidth: 0.75)
                            )
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.leading, 28)
                        .accessibilityLabel("Chọn mã máy cho \(worker.fullName)")

                        Spacer(minLength: 4)

                        if hasOverride {
                            Button {
                                DSHaptics.selection()
                                searchFocused = false
                                customStartOverrides.removeValue(forKey: worker.id)
                                customEndOverrides.removeValue(forKey: worker.id)
                                persistDraftNow()
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.inkSecondary)
                                    .frame(width: 30, height: 32)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .frame(minHeight: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Về giờ chung cho \(worker.fullName)")
                            .accessibilityIdentifier("checkin-worker-reset-\(worker.id.uuidString)")
                        }

                        Button {
                            DSHaptics.selection()
                            searchFocused = false
                            activeSheet = .workerEndTime(UUID(), worker)
                        } label: {
                            Text(effEnd.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "Đang làm")
                                .font(.footnote.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .foregroundStyle(
                                    hasInvalidRange
                                        ? DSColor.destructive
                                        : (effEnd == nil
                                            ? DSColor.success
                                            : (hasEndOverride ? DSColor.warning : DSColor.inkPrimary))
                                )
                                .padding(.horizontal, 10)
                                .frame(minWidth: 74, minHeight: 32, maxHeight: 32)
                                .background(
                                    hasInvalidRange
                                        ? DSColor.destructiveBg
                                        : (effEnd == nil
                                            ? DSColor.successBg.opacity(hasEndOverride ? 1.0 : 0.8)
                                            : (hasEndOverride ? DSColor.warningBg : DSColor.surfaceMuted)),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            hasInvalidRange
                                                ? DSColor.destructive.opacity(0.75)
                                                : (effEnd == nil
                                                    ? DSColor.success.opacity(hasEndOverride ? 0.6 : 0.35)
                                                    : (hasEndOverride ? DSColor.warning.opacity(0.55) : DSColor.border)),
                                            lineWidth: 0.75
                                        )
                                )
                                .frame(minHeight: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("Giờ ra của \(worker.fullName): \(effEnd.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "Đang làm")")
                        .accessibilityIdentifier("checkin-worker-end-\(worker.id.uuidString)")
                    }

                    if let workerBoundError {
                        Text(workerBoundError)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(DSColor.destructive)
                            .padding(.leading, 28)
                    }
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                .strokeBorder(isJumpHighlighted ? DSColor.warning : Color.clear, lineWidth: 2)
        )
        .id("bulk-worker-row-\(worker.id.uuidString)")
    }

    private func submit(allowFutureStartToday: Bool = false) {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        localErrorMessage = nil
        draftStorageError = nil
        _ = store.reconcileStaleSessionsIfNeeded()
        let draftSnapshot = buildCurrentDraftSnapshot()
        let outcome = store.submitCheckInDraft(
            draftSnapshot,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        )
        if !allowFutureStartToday {
            approvedFutureStartWorkerIds = []
        }
        if let storageErr = outcome.draftStorageError {
            draftStorageError = storageErr
        }
        for sid in outcome.bulkResult.succeededWorkerIds {
            selectedIds.remove(sid)
            equipmentByWorker.removeValue(forKey: sid)
            customStartOverrides.removeValue(forKey: sid)
            customEndOverrides.removeValue(forKey: sid)
            unresolvedSubmissions.removeAll { $0.workerId == sid }
            revalidationConflicts.removeAll { $0.workerId == sid }
        }
        if let remaining = outcome.remainingDraft {
            unresolvedSubmissions = remaining.unresolvedSubmissions
        } else {
            unresolvedSubmissions = []
        }
        if outcome.bulkResult.failures.isEmpty && outcome.draftStorageError == nil {
            didFinishOrDiscard = true
            DSHaptics.success()
            dismiss()
        } else if !outcome.bulkResult.failures.isEmpty {
            localErrorMessage = outcome.bulkResult.failures.map { pair in
                let name = store.worker(by: pair.0)?.fullName ?? "Nhân công"
                return "\(name): \(pair.1)"
            }.joined(separator: "\n")
        }
    }

    private func performEquipmentTransfer(_ info: (equipmentId: UUID, code: String, holder: String, targetWorkerId: UUID, targetWorkerName: String)) {
        localErrorMessage = nil
        draftStorageError = nil
        // Execution-path guard (v2.11.4 / v2.12.1): re-verify target worker's CURRENT effective attendance context
        // right before transfer — permit live active OR fixed-shift scheduled-future check-ins on today.
        let currentCtx = effectivePickerContext(for: info.targetWorkerId)
        guard currentCtx.isEffectiveActive || currentCtx.isEffectiveScheduledFuture else {
            localErrorMessage = currentCtx.isToday
                ? "Không thể chuyển máy \(info.code) cho \(info.targetWorkerName) vì phiên này đã kết thúc. Hãy chọn mã máy trực tiếp cho phiên đã hoàn tất."
                : "Không thể chuyển máy \(info.code) cho ngày cũ (\(selectedDate.displayDDMMYYYY)). Hãy chọn mã máy trực tiếp cho phiên đã hoàn tất."
            return
        }
        let wStart = customStartOverrides[info.targetWorkerId] ?? ((isToday && useCurrentTimeForStart) ? nowMinute : sharedStartMinute)
        let isFuture = isToday && wStart > nowMinute
        let startDate: Date? = (isToday && useCurrentTimeForStart && customStartOverrides[info.targetWorkerId] == nil)
            ? nil
            : selectedDate.toStartOfDayDate().addingTimeInterval(TimeInterval(wStart * 60))
        let draftSnapshot = buildCurrentDraftSnapshot()
        switch store.transferEquipmentInDraft(
            draftSnapshot,
            equipmentId: info.equipmentId,
            targetWorkerId: info.targetWorkerId,
            startTime: startDate,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: isFuture
        ) {
        case .success(let res):
            selectedIds.remove(info.targetWorkerId)
            equipmentByWorker.removeValue(forKey: info.targetWorkerId)
            customStartOverrides.removeValue(forKey: info.targetWorkerId)
            customEndOverrides.removeValue(forKey: info.targetWorkerId)
            unresolvedSubmissions = res.remainingDraft?.unresolvedSubmissions ?? []
            pendingDirectoryOperations = res.remainingDraft?.pendingDirectoryOperations ?? []
            if let storageErr = res.draftStorageError {
                draftStorageError = storageErr
            }
            DSHaptics.success()
            if (res.didClearDraft || selectedIds.isEmpty) && res.draftStorageError == nil {
                didFinishOrDiscard = true
                dismiss()
            }
        case .failure(let error):
            localErrorMessage = error.localizedDescription
        }
    }
}

// MARK: - 3a. Redesigned Compact Native Cancellation Bottom Sheet (Hallmark Cobalt v2.9.1)

private struct CheckInCancelConfirmSheet: View {
    let selectedCount: Int
    let assignedEquipmentCount: Int
    let hasUnresolvedSubmissions: Bool
    let onContinue: () -> Void
    let onSaveAndExit: () -> Void
    let onDiscard: () -> Void

    private var contextSubtitle: String {
        if hasUnresolvedSubmissions {
            return "Đang có thao tác đã gửi chờ đối chiếu kết quả"
        }
        if selectedCount > 0 {
            return "\(selectedCount) nhân công · \(assignedEquipmentCount) máy đã chọn"
        }
        return "Đang có thông tin vào ca nhập dở"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Chưa hoàn tất vào ca")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(DSColor.inkPrimary)
                Text(contextSubtitle)
                    .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(DSColor.inkSecondary)
            }

            VStack(spacing: 9) {
                Button {
                    DSHaptics.selection()
                    onContinue()
                } label: {
                    Text("Tiếp tục nhập")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(DSColor.primaryInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    DSHaptics.selection()
                    onSaveAndExit()
                } label: {
                    Text("Lưu nháp và thoát")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                                .strokeBorder(DSColor.borderStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                if !hasUnresolvedSubmissions {
                    Button {
                        DSHaptics.selection()
                        onDiscard()
                    } label: {
                        Text("Xác nhận hủy")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DSColor.destructive)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(DSColor.destructiveBg, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(
                hasUnresolvedSubmissions
                    ? "Không thể hủy khi còn thao tác đã gửi chưa đối chiếu."
                    : "Bản nháp đang nhập dở sẽ bị bỏ. Chấm công đã lưu và danh bạ không bị ảnh hưởng."
            )
            .font(.system(size: 12))
            .foregroundStyle(DSColor.inkMuted)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DSColor.canvas.ignoresSafeArea())
        .presentationDetents([.height(hasUnresolvedSubmissions ? 245 : 292)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(20)
    }
}

// MARK: - 3b. Integrated New-Worker Registration Inside `Vào ca` (v2.9.0)

private struct CheckInNewWorkerSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let siteId: UUID?
    let workDate: WorkDate
    let sharedStartMinute: Int
    let sharedEndMinute: Int?
    let siteEquipmentAll: [Equipment]
    let occupiedTodayByEqId: [UUID: (holderName: String, sessionId: UUID)]
    let draftSelectedByEqId: [UUID: (workerId: UUID, workerName: String)]
    let onDraftChange: (NestedNewWorkerDraft) -> Void
    let onRegisterEquipmentForNewWorker: (String, NestedNewWorkerDraft) -> Result<Equipment, Error>
    let onRegisterWorkerForCheckIn: (String, Int?, String?, String, UUID?, Bool, Int?, Int?, Bool) -> Result<CheckInWorkerRegistrationOutcome, Error>

    @State private var fullName: String
    @State private var birthYearText: String
    @State private var cccdText: String
    @State private var notes: String
    @State private var selectedEquipmentId: UUID?
    @State private var useCustomTime: Bool
    @State private var customStartMinute: Int
    @State private var customEndMinute: Int?
    @State private var showEquipmentPicker = false
    @State private var duplicateWarnings: [Worker] = []
    @State private var pendingKeepAdding = false
    @State private var showDuplicateAlert = false
    @State private var validationError: String? = nil
    @State private var createdCountInSession = 0
    @FocusState private var nameFocused: Bool

    init(
        siteId: UUID?,
        workDate: WorkDate,
        sharedStartMinute: Int,
        sharedEndMinute: Int?,
        initialDraft: NestedNewWorkerDraft,
        siteEquipmentAll: [Equipment],
        occupiedTodayByEqId: [UUID: (holderName: String, sessionId: UUID)],
        draftSelectedByEqId: [UUID: (workerId: UUID, workerName: String)],
        onDraftChange: @escaping (NestedNewWorkerDraft) -> Void,
        onRegisterEquipmentForNewWorker: @escaping (String, NestedNewWorkerDraft) -> Result<Equipment, Error>,
        onRegisterWorkerForCheckIn: @escaping (String, Int?, String?, String, UUID?, Bool, Int?, Int?, Bool) -> Result<CheckInWorkerRegistrationOutcome, Error>
    ) {
        self.siteId = siteId
        self.workDate = workDate
        self.sharedStartMinute = sharedStartMinute
        self.sharedEndMinute = sharedEndMinute
        self.siteEquipmentAll = siteEquipmentAll
        self.occupiedTodayByEqId = occupiedTodayByEqId
        self.draftSelectedByEqId = draftSelectedByEqId
        self.onDraftChange = onDraftChange
        self.onRegisterEquipmentForNewWorker = onRegisterEquipmentForNewWorker
        self.onRegisterWorkerForCheckIn = onRegisterWorkerForCheckIn
        _fullName = State(initialValue: initialDraft.fullName)
        _birthYearText = State(initialValue: initialDraft.birthYearText)
        _cccdText = State(initialValue: initialDraft.cccdText)
        _notes = State(initialValue: initialDraft.notes)
        _selectedEquipmentId = State(initialValue: initialDraft.equipmentId)
        _useCustomTime = State(initialValue: initialDraft.useCustomTime)
        _customStartMinute = State(initialValue: initialDraft.customStartMinute ?? sharedStartMinute)
        _customEndMinute = State(initialValue: initialDraft.useCustomTime ? (initialDraft.customIsActive ? nil : initialDraft.customEndMinute) : sharedEndMinute)
    }

    private var isToday: Bool { workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }

    private var selectedEquipmentCode: String? {
        guard let id = selectedEquipmentId else { return nil }
        return store.equipment(by: id)?.code
    }

    private func emitDraft(isOpen: Bool = true) {
        onDraftChange(NestedNewWorkerDraft(
            isOpen: isOpen,
            fullName: fullName,
            birthYearText: birthYearText,
            cccdText: cccdText,
            notes: notes,
            equipmentId: selectedEquipmentId,
            useCustomTime: useCustomTime,
            customStartMinute: useCustomTime ? customStartMinute : nil,
            customEndMinute: useCustomTime ? customEndMinute : nil,
            customIsActive: customEndMinute == nil
        ))
    }

    private func updateCustomTimeState() {
        useCustomTime = (customStartMinute != sharedStartMinute || customEndMinute != sharedEndMinute)
        validationError = nil
        emitDraft()
    }

    private func resetForNextWorker() {
        fullName = ""
        birthYearText = ""
        cccdText = ""
        notes = ""
        selectedEquipmentId = nil
        useCustomTime = false
        customStartMinute = sharedStartMinute
        customEndMinute = sharedEndMinute
        validationError = nil
        emitDraft(isOpen: true)
        nameFocused = true
    }

    var body: some View {
        NavigationStack {
            Form {
                if createdCountInSession > 0 {
                    Section {
                        Label("Đã thêm \(createdCountInSession) người vào bản nháp Vào ca · Tiếp tục nhập người tiếp theo", systemImage: "checkmark.circle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DSColor.success)
                    }
                }

                Section("Thông tin nhân công") {
                    TextField("Họ và tên", text: $fullName)
                        .focused($nameFocused)
                        .textInputAutocapitalization(.words)
                        .onChange(of: fullName) { oldValue, newValue in
                            let normalized = VietnameseSearch.normalizePastedWorkerName(oldValue: oldValue, newValue: newValue)
                            if normalized != newValue { fullName = normalized }
                            validationError = nil
                            emitDraft()
                        }
                    TextField("Năm sinh (ví dụ: 1968)", text: $birthYearText)
                        .keyboardType(.numberPad)
                        .onChange(of: birthYearText) { _, _ in
                            validationError = nil
                            emitDraft()
                        }
                    TextField("Số CCCD (12 chữ số)", text: $cccdText)
                        .keyboardType(.numberPad)
                        .onChange(of: cccdText) { _, _ in
                            validationError = nil
                            emitDraft()
                        }
                    TextField("Ghi chú (tùy chọn)", text: $notes)
                        .onChange(of: notes) { _, _ in emitDraft() }
                }

                Section("Mã máy & giờ vào ca") {
                    Button {
                        DSHaptics.selection()
                        showEquipmentPicker = true
                    } label: {
                        HStack {
                            Label("Mã máy", systemImage: "camera.fill")
                                .foregroundStyle(DSColor.inkPrimary)
                            Spacer()
                            Text(selectedEquipmentCode ?? "Chọn hoặc tạo mã máy")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(selectedEquipmentCode != nil ? DSColor.primaryText : DSColor.inkMuted)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DSColor.inkMuted)
                        }
                    }

                    DSTimeMinuteDropdown(
                        title: "Giờ vào",
                        minute: $customStartMinute,
                        minMinute: 0,
                        maxMinute: 23 * 60 + 55,
                        onUserChanged: {
                            updateCustomTimeState()
                        }
                    )
                    DSEndTimeDropdown(
                        title: "Giờ ra",
                        endMinute: $customEndMinute,
                        startMinute: customStartMinute,
                        maxMinute: 23 * 60 + 55,
                        allowActiveOption: isToday,
                        defaultConcreteMinute: isToday ? MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: nowMinute, startMinute: customStartMinute, maxAllowedMinute: 23 * 60 + 55) : nil,
                        onUserChanged: {
                            updateCustomTimeState()
                        }
                    )
                    if let curEnd = customEndMinute, curEnd <= customStartMinute {
                        Text("Giờ ra (\(MinuteFormatter.formatWallClockVietnamese(curEnd))) phải sau giờ vào (\(MinuteFormatter.formatWallClockVietnamese(customStartMinute))).")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(DSColor.destructive)
                    }

                    HStack {
                        Text(useCustomTime ? "Đang dùng giờ riêng cho người này" : "Đang dùng giờ chung của đợt vào ca")
                            .font(.caption)
                            .foregroundStyle(useCustomTime ? DSColor.primaryText : DSColor.inkMuted)
                        Spacer()
                        if useCustomTime {
                            Button("Về giờ chung") {
                                DSHaptics.selection()
                                customStartMinute = sharedStartMinute
                                customEndMinute = sharedEndMinute
                                useCustomTime = false
                                validationError = nil
                                emitDraft()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DSColor.primaryText)
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let err = validationError {
                    Section {
                        Text(err)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(DSColor.destructive)
                    }
                }

                Section {
                    Button {
                        save(forceDuplicate: false, keepAdding: true)
                    } label: {
                        HStack {
                            Image(systemName: "person.badge.plus")
                            Text("Lưu & thêm người tiếp")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(fullName.trimmingCharacters(in: .whitespaces).isEmpty)
                } footer: {
                    Text("Lưu chỉ thêm nhân công vào danh bạ và chọn sẵn trong Vào ca. Phiên chấm công chỉ được tạo khi bấm Xong ở màn hình Vào ca.")
                }
            }
            .navigationTitle("Thêm người vào ca")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        emitDraft(isOpen: false)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") { save(forceDuplicate: false, keepAdding: false) }
                        .fontWeight(.semibold)
                        .disabled(fullName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(isPresented: $showEquipmentPicker) {
                let latestSiteEq = store.db.equipment.filter { siteId == nil || $0.siteId == siteId }
                let nestedCtx = EquipmentPickerAttendanceContext.resolve(
                    workDate: workDate,
                    effectiveStartMinute: customStartMinute,
                    effectiveEndMinute: customEndMinute,
                    supportsActiveTransfer: false
                )
                DSEquipmentQuickPickerSheet(
                    workerName: fullName.trimmingCharacters(in: .whitespaces).isEmpty ? "Nhân công mới" : fullName,
                    currentWorkerId: nil,
                    currentEquipmentId: selectedEquipmentId,
                    siteEquipment: latestSiteEq,
                    occupiedTodayByEquipmentId: occupiedTodayByEqId,
                    draftSelectedByEquipmentId: nestedCtx.requiresLiveCustody ? draftSelectedByEqId : [:],
                    allowTransferOccupied: false,
                    allowSelectingOccupied: nestedCtx.allowSelectingOccupied,
                    onSelect: { chosenId in
                        selectedEquipmentId = chosenId
                        emitDraft()
                    },
                    onCreateOrRestoreCode: { rawCode in
                        let currentNested = NestedNewWorkerDraft(
                            isOpen: true,
                            fullName: fullName,
                            birthYearText: birthYearText,
                            cccdText: cccdText,
                            notes: notes,
                            equipmentId: selectedEquipmentId,
                            useCustomTime: useCustomTime,
                            customStartMinute: useCustomTime ? customStartMinute : nil,
                            customEndMinute: useCustomTime ? customEndMinute : nil,
                            customIsActive: customEndMinute == nil
                        )
                        return onRegisterEquipmentForNewWorker(rawCode, currentNested)
                    }
                )
            }
            .alert("Cảnh báo có thể trùng hồ sơ", isPresented: $showDuplicateAlert) {
                Button("Vẫn lưu") { save(forceDuplicate: true, keepAdding: pendingKeepAdding) }
                Button("Kiểm tra lại", role: .cancel) {}
            } message: {
                let list = duplicateWarnings.map(\.displayNameWithBirthYear).joined(separator: ", ")
                Text("Trong danh bạ Site này đã có: \(list). Nếu đây là người khác trùng tên/năm sinh, bạn vẫn có thể lưu.")
            }
        }
    }

    private func save(forceDuplicate: Bool, keepAdding: Bool) {
        validationError = nil
        let resolvedYear: Int?
        switch Worker.parseBirthYear(birthYearText) {
        case .success(let year):
            resolvedYear = year
        case .failure(let err):
            validationError = err.localizedDescription
            return
        }

        let resolvedCCCD: String?
        switch Worker.parseCCCD(cccdText) {
        case .success(let digits):
            resolvedCCCD = digits
        case .failure(let err):
            validationError = err.localizedDescription
            return
        }

        if let endMin = customEndMinute, endMin <= customStartMinute {
            validationError = "Giờ ra phải sau giờ vào."
            return
        }

        if !forceDuplicate {
            let dups = VietnameseSearch.potentialDuplicates(
                fullName: fullName,
                birthYear: resolvedYear,
                cccd: resolvedCCCD,
                excludingId: nil,
                siteId: siteId,
                in: store.db.workers
            )
            if !dups.isEmpty {
                duplicateWarnings = dups
                pendingKeepAdding = keepAdding
                showDuplicateAlert = true
                return
            }
        }

        switch onRegisterWorkerForCheckIn(
            fullName,
            resolvedYear,
            resolvedCCCD,
            notes,
            selectedEquipmentId,
            useCustomTime,
            useCustomTime ? customStartMinute : nil,
            useCustomTime ? customEndMinute : nil,
            keepAdding
        ) {
        case .success(let outcome):
            DSHaptics.success()
            createdCountInSession += 1
            if let storageErr = outcome.draftStorageError {
                validationError = storageErr
            }
            if keepAdding {
                resetForNextWorker()
            } else {
                dismiss()
            }
        case .failure(let error):
            validationError = error.localizedDescription
        }
    }
}

// MARK: - 4. Compact Durable Daily Check-Out Sheet (`Ra ca`, v2.10.0)

struct BulkShiftCheckOutSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let workDate: WorkDate
    var filterShift: WorkShift? = nil
    var unclassifiedOnly: Bool = false
    var restoredDraft: CheckOutDraft? = nil

    @State private var draftId = UUID()
    @State private var draftWorkDate: WorkDate = .today()
    @State private var draftShift: WorkShift? = nil
    @State private var draftCreatedAt = Date()
    @State private var selectedSessionIds: [UUID] = []
    @State private var sessionContextBySessionId: [UUID: CheckOutDraftSessionContext] = [:]
    @State private var sharedEndMinute: Int = 17 * 60
    @State private var useCurrentTime = false
    @State private var didManuallyEditSharedEnd = false
    @State private var customEndOverridesBySessionId: [UUID: Int] = [:]
    @State private var unresolvedSubmissions: [UnresolvedCheckOutSubmission] = []
    @State private var failedMessagesBySessionId: [UUID: String] = [:]
    @State private var revalidationConflicts: [CheckOutDraftConflict] = []
    @State private var reconciledIntentSessionIds: Set<UUID> = []
    @State private var isReconcilingRemote = false
    @State private var reconciliationError: String? = nil
    @State private var draftStorageError: String? = nil
    private enum BulkCheckOutActiveSheet: Identifiable {
        case cancelConfirm(UUID)
        case sessionEndTime(UUID, DisplaySessionRow)

        var id: String {
            switch self {
            case .cancelConfirm(let token): return "co-cancel-\(token.uuidString)"
            case .sessionEndTime(let token, let row): return "co-end-\(token.uuidString)-\(row.sessionId.uuidString)"
            }
        }
    }

    @State private var activeCheckOutSheet: BulkCheckOutActiveSheet? = nil
    @State private var searchQuery = ""
    @State private var sortOption: CheckOutSortOption = {
        let raw = UserDefaults.standard.string(forKey: CheckOutSortOption.userDefaultsKey) ?? ""
        return CheckOutSortOption(rawValue: raw) ?? .name
    }()
    @State private var isSubmitting = false
    @State private var hasInitialized = false
    @State private var finishedOrDiscarded = false

    private var activeSiteId: UUID? { store.resolvedDefaultSiteId }
    private var isToday: Bool { draftWorkDate == .today() }
    private var isPreviousDayRestoredDraft: Bool { draftWorkDate < .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var maxAuthorizedEndMinute: Int {
        min(MinuteFormatter.suggestedRoundedEndMinute(from: Date()), 23 * 60 + 59)
    }

    private var effectiveFilterShift: WorkShift? {
        unclassifiedOnly ? nil : (draftShift ?? filterShift)
    }

    private var activeItems: [(worker: Worker, session: AttendanceSession)] {
        let siteId = activeSiteId
        let legacySiteId = store.legacyDefaultSiteId
        let targetShift = effectiveFilterShift
        let activeSessions = store.db.sessions.filter { session in
            guard !session.isDeleted && session.state == .active && session.workDate == draftWorkDate else { return false }
            if let siteId, !AttendanceService.sessionMatchesSite(session, siteId: siteId, legacyDefaultSiteId: legacySiteId) {
                return false
            }
            if unclassifiedOnly {
                return session.shift == nil
            }
            if let targetShift {
                return session.shift == targetShift
            }
            return true
        }
        return activeSessions.compactMap { s in
            guard let w = store.worker(by: s.workerId), !w.isDeleted else { return nil }
            return (w, s)
        }.sorted { VietnameseSearch.compareWorkers($0.worker, $1.worker) }
    }

    private struct DisplaySessionRow: Identifiable {
        let sessionId: UUID
        let worker: Worker?
        let session: AttendanceSession?
        let label: String
        let startMinute: Int?
        let equipmentCode: String?
        let isUnresolved: Bool
        let failureMessage: String?
        var id: UUID { sessionId }
    }

    private var displayRows: [DisplaySessionRow] {
        let activeById = Dictionary(uniqueKeysWithValues: activeItems.map { ($0.session.id, $0) })
        let unresolvedSet = Set(unresolvedSubmissions.map(\.sessionId))
        var rows: [DisplaySessionRow] = activeItems.map { item in
            DisplaySessionRow(
                sessionId: item.session.id,
                worker: item.worker,
                session: item.session,
                label: item.worker.displayNameWithBirthYear,
                startMinute: item.session.startMinute,
                equipmentCode: store.equipment(by: item.session.equipmentId)?.code,
                isUnresolved: unresolvedSet.contains(item.session.id),
                failureMessage: failedMessagesBySessionId[item.session.id]
            )
        }
        let orderedExtras = selectedSessionIds + unresolvedSubmissions.map(\.sessionId)
        var seen = Set(rows.map(\.sessionId))
        for sid in orderedExtras where seen.insert(sid).inserted {
            guard activeById[sid] == nil else { continue }
            let ctx = sessionContextBySessionId[sid]
            let sub = unresolvedSubmissions.first(where: { $0.sessionId == sid })
            let worker = (sub?.workerId ?? ctx?.workerId).flatMap { store.worker(by: $0) }
            rows.append(DisplaySessionRow(
                sessionId: sid,
                worker: worker,
                session: store.db.sessions.first(where: { $0.id == sid }),
                label: worker?.displayNameWithBirthYear ?? sub?.workerLabel ?? ctx?.workerLabel ?? "Nhân công",
                startMinute: sub?.startMinute ?? ctx?.startMinute,
                equipmentCode: sub?.equipmentCode ?? ctx?.equipmentCode,
                isUnresolved: unresolvedSet.contains(sid),
                failureMessage: failedMessagesBySessionId[sid]
            ))
        }
        return rows
    }

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredDisplayRows: [DisplaySessionRow] {
        let q = trimmedSearchQuery
        let matching: [DisplaySessionRow]
        if q.isEmpty {
            matching = displayRows
        } else {
            matching = displayRows.filter { row in
                if let worker = row.worker, VietnameseSearch.matches(query: q, target: worker.searchableText) {
                    return true
                }
                if VietnameseSearch.matches(query: q, target: row.label) {
                    return true
                }
                if let eq = row.equipmentCode, !eq.isEmpty, VietnameseSearch.matches(query: q, target: eq) {
                    return true
                }
                return false
            }
        }
        return VietnameseSearch.sortCheckOutRows(
            matching.map {
                CheckOutSortableRow(
                    sessionId: $0.sessionId,
                    worker: $0.worker,
                    label: $0.label,
                    equipmentCode: $0.equipmentCode,
                    payload: $0
                )
            },
            by: sortOption
        )
    }

    private var hiddenSelectedCount: Int {
        guard !trimmedSearchQuery.isEmpty else { return 0 }
        let visibleIds = Set(filteredDisplayRows.map(\.sessionId))
        return selectedSessionIds.filter { !visibleIds.contains($0) }.count
    }

    private var hiddenUnresolvedCount: Int {
        guard !trimmedSearchQuery.isEmpty else { return 0 }
        let visibleIds = Set(filteredDisplayRows.map(\.sessionId))
        return unresolvedSubmissions.filter { !visibleIds.contains($0.sessionId) }.count
    }

    private var hasUnresolvedSubmissions: Bool { !unresolvedSubmissions.isEmpty }

    private var hasMeaningfulChanges: Bool {
        !selectedSessionIds.isEmpty ||
        didManuallyEditSharedEnd ||
        !customEndOverridesBySessionId.isEmpty ||
        !unresolvedSubmissions.isEmpty
    }

    private func effectiveTargetEndMinute(for sessionId: UUID) -> Int {
        if let customMin = customEndOverridesBySessionId[sessionId] {
            return customMin
        }
        return (isToday && useCurrentTime) ? nowMinute : sharedEndMinute
    }

    private func isScheduledSelection(for sessionId: UUID) -> Bool {
        guard isToday else { return false }
        return effectiveTargetEndMinute(for: sessionId) > nowMinute
    }

    private var scheduledSelectionCount: Int {
        selectedSessionIds.filter { isScheduledSelection(for: $0) }.count
    }

    private var immediateSelectionCount: Int {
        max(0, selectedSessionIds.count - scheduledSelectionCount)
    }

    private var confirmButtonTitle: String {
        selectedSessionIds.isEmpty ? "Xong" : "Xong (\(selectedSessionIds.count))"
    }

    private var canSubmit: Bool {
        !selectedSessionIds.isEmpty && !isPreviousDayRestoredDraft && !isSubmitting && !isReconcilingRemote
    }

    private var draftSignature: String {
        let sel = selectedSessionIds.map(\.uuidString).joined(separator: ",")
        let ov = customEndOverridesBySessionId.keys.sorted { $0.uuidString < $1.uuidString }
            .map { "\($0.uuidString)=\(customEndOverridesBySessionId[$0] ?? -1)" }
            .joined(separator: ",")
        let unres = unresolvedSubmissions.map { "\($0.sessionId.uuidString):\($0.sessionOperationId.uuidString):\($0.targetEndMinute)" }.joined(separator: ",")
        return "\(draftWorkDate.isoString)|\(sharedEndMinute)|\(useCurrentTime)|\(didManuallyEditSharedEnd)|\(sel)|\(ov)|\(unres)"
    }

    private func buildCurrentDraft() -> CheckOutDraft {
        // NEVER overwrite an existing baseline sessionContextBySessionId[sid] with live data!
        // Only capture initial context the first time a session is selected so remote edits
        // (start time, equipment/custody, revision) remain reliably detectable until reviewed.
        var contexts = sessionContextBySessionId
        for sid in selectedSessionIds {
            if contexts[sid] == nil,
               let captured = CheckOutDraftStore.captureSessionContext(sessionId: sid, in: store.db) {
                contexts[sid] = captured
            }
        }
        return CheckOutDraft(
            draftId: draftId,
            workflowType: "checkout",
            siteId: activeSiteId,
            workDate: draftWorkDate,
            shift: effectiveFilterShift,
            selectedSessionIds: selectedSessionIds,
            sessionContextBySessionId: contexts,
            sharedEndMinute: sharedEndMinute,
            useCurrentTime: useCurrentTime,
            didManuallyEditSharedEnd: didManuallyEditSharedEnd,
            customEndOverridesBySessionId: customEndOverridesBySessionId,
            unresolvedSubmissions: unresolvedSubmissions,
            failedMessagesBySessionId: failedMessagesBySessionId,
            validationMessage: revalidationConflicts.isEmpty ? nil : revalidationConflicts.map(\.message).joined(separator: "\n"),
            createdAt: draftCreatedAt,
            updatedAt: Date()
        )
    }

    @discardableResult
    private func persistDraftIfNeeded() -> Bool {
        guard hasInitialized, !finishedOrDiscarded else { return true }
        let draft = buildCurrentDraft()
        if draft.hasMeaningfulChanges {
            if case .failure(let err) = store.saveCheckOutDraft(draft) {
                draftStorageError = "Không thể lưu bản nháp Ra ca: \(err.localizedDescription). Vui lòng thử lưu lại hoặc tiếp tục thao tác."
                return false
            } else {
                draftStorageError = nil
                return true
            }
        } else {
            _ = store.clearCheckOutDraft(forSiteId: activeSiteId)
            draftStorageError = nil
            return true
        }
    }

    private func runLiveRevalidation() {
        guard hasInitialized, !finishedOrDiscarded else { return }
        let draft = buildCurrentDraft()
        guard !draft.selectedSessionIds.isEmpty || !draft.unresolvedSubmissions.isEmpty else {
            revalidationConflicts = []
            return
        }
        let reval = CheckOutDraftStore.revalidate(draft: draft, against: store.db)
        revalidationConflicts = reval.conflicts
    }

    private func acknowledgeMaterialChangesForActiveSessions() {
        let materialKinds: Set<CheckOutDraftConflictKind> = [.equipmentCustodyChanged, .sessionEditedRemotely]
        let affectedIds = Set(revalidationConflicts.compactMap { materialKinds.contains($0.kind) ? $0.sessionId : nil })
        for sid in affectedIds {
            // Bind acknowledgment strictly to the EXACT currently reviewed live session & custody state.
            // Never record a permanent session-ID bypass so any subsequent remote edit is immediately caught!
            if let captured = CheckOutDraftStore.captureSessionContext(sessionId: sid, in: store.db) {
                sessionContextBySessionId[sid] = captured
                failedMessagesBySessionId.removeValue(forKey: sid)
            }
        }
        runLiveRevalidation()
        persistDraftIfNeeded()
    }

    private func reconcileUnresolvedBeforeIntentChange() async {
        isReconcilingRemote = true
        reconciliationError = nil
        defer { isReconcilingRemote = false }

        let outcome = await store.reconcileCheckOutUnresolvedForIntentChange(siteId: activeSiteId)
        if let failureMsg = outcome.failureMessage {
            // Offline or sync error: NEVER authorize replacing an unresolved checkout intent!
            reconciliationError = failureMsg
            if let preserved = outcome.updatedDraft {
                unresolvedSubmissions = preserved.unresolvedSubmissions
            }
            return
        }

        if let reconciled = outcome.updatedDraft {
            selectedSessionIds = reconciled.selectedSessionIds
            sessionContextBySessionId = reconciled.sessionContextBySessionId
            unresolvedSubmissions = reconciled.unresolvedSubmissions
            failedMessagesBySessionId = reconciled.failedMessagesBySessionId
            for sid in outcome.authorizedNewIntentSessionIds {
                reconciledIntentSessionIds.insert(sid)
                failedMessagesBySessionId.removeValue(forKey: sid)
            }
            runLiveRevalidation()
        } else {
            finishedOrDiscarded = true
            dismiss()
        }
    }

    private func requestClose() {
        if hasMeaningfulChanges {
            activeCheckOutSheet = .cancelConfirm(UUID())
        } else {
            finishedOrDiscarded = true
            _ = store.clearCheckOutDraft(forSiteId: activeSiteId)
            dismiss()
        }
    }

    private var checkoutSortBar: some View {
        HStack(spacing: 4) {
            ForEach(CheckOutSortOption.allCases, id: \.self) { option in
                checkoutSortOptionButton(option)
            }
        }
        .padding(3)
        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(DSColor.border, lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sắp xếp danh sách ra ca")
    }

    private func checkoutSortOptionButton(_ option: CheckOutSortOption) -> some View {
        let isActive = sortOption == option
        return Button {
            DSHaptics.selection()
            sortOption = option
            UserDefaults.standard.set(option.rawValue, forKey: CheckOutSortOption.userDefaultsKey)
        } label: {
            Text(option.displayTitle)
                .font(.caption.weight(isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? DSColor.primaryText : DSColor.inkSecondary)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 34)
                .background(
                    isActive ? DSColor.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isActive ? DSColor.primaryBorder : Color.clear, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .frame(minHeight: 38)
        .contentShape(Rectangle())
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
        .accessibilityIdentifier(option == .name ? "bulk-checkout-sort-name" : "bulk-checkout-sort-equipment")
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    if let draftStorageError {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: draftStorageError,
                            tone: .warning
                        )
                    }

                    if let reconciliationError {
                        DSBanner(
                            icon: "wifi.exclamationmark",
                            title: reconciliationError,
                            tone: .destructive
                        )
                    }

                    if isPreviousDayRestoredDraft {
                        DSBanner(
                            icon: "clock.badge.exclamationmark",
                            title: "Bản nháp Ra ca ngày \(draftWorkDate.displayDDMMYYYY)",
                            message: "Ngày cũ không còn phiên đang chạy. Bổ sung giờ ra trong Chi tiết chấm công ngày \(draftWorkDate.displayDDMMYYYY) hoặc hủy bản nháp cũ.",
                            tone: .warning
                        )
                    }

                    if !revalidationConflicts.isEmpty {
                        let hasMaterialActiveChange = revalidationConflicts.contains {
                            $0.kind == .equipmentCustodyChanged || $0.kind == .sessionEditedRemotely
                        }
                        DSCard(padding: DSSpacing.md, borderColor: DSColor.warning.opacity(0.45)) {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Cần kiểm tra \(revalidationConflicts.count) thay đổi từ khi lưu nháp", systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(DSColor.warning)
                                ForEach(revalidationConflicts) { conflict in
                                    Text("• \(conflict.message)")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if hasMaterialActiveChange {
                                    Button {
                                        DSHaptics.selection()
                                        acknowledgeMaterialChangesForActiveSessions()
                                    } label: {
                                        Label("Đã kiểm tra — dùng dữ liệu mới", systemImage: "checkmark.circle.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.primaryText)
                                            .padding(.horizontal, 10)
                                            .frame(minHeight: 34)
                                            .background(DSColor.primarySoft, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if hasUnresolvedSubmissions {
                        DSCard(padding: DSSpacing.md, borderColor: DSColor.warning.opacity(0.45)) {
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Đang có \(unresolvedSubmissions.count) thao tác ra ca chờ đối chiếu", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(DSColor.warning)
                                Text("Giờ ra đã gửi được giữ nguyên để tránh gửi trùng mã thao tác. Nếu muốn đổi sang giờ khác, hãy đối chiếu lần gửi trước.")
                                    .font(.caption)
                                    .foregroundStyle(DSColor.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button {
                                    Task { await reconcileUnresolvedBeforeIntentChange() }
                                } label: {
                                    HStack(spacing: 6) {
                                        if isReconcilingRemote {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "arrow.clockwise")
                                                .font(.caption.weight(.semibold))
                                        }
                                        Text(isReconcilingRemote ? "Đang đối chiếu..." : "Đối chiếu lần gửi trước")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(DSColor.primaryText)
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 34)
                                    .background(DSColor.primarySoft, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .disabled(isReconcilingRemote)
                            }
                        }
                    }

                    DSCard(padding: DSSpacing.md) {
                        VStack(alignment: .leading, spacing: DSSpacing.sm) {
                            DSTimeMinuteDropdown(
                                title: "Giờ ra chung",
                                minute: $sharedEndMinute,
                                minMinute: 1,
                                maxMinute: 23 * 60 + 55,
                                onUserChanged: {
                                    useCurrentTime = false
                                    didManuallyEditSharedEnd = true
                                }
                            )

                            if isToday && !useCurrentTime && sharedEndMinute > nowMinute {
                                HStack(alignment: .top, spacing: 7) {
                                    Image(systemName: "clock.badge.checkmark")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(DSColor.primaryText)
                                    Text("Giờ ra sau hiện tại (\(MinuteFormatter.formatWallClockVietnamese(sharedEndMinute))) sẽ đặt lịch tự ra ca — phiên vẫn đang làm và giữ máy cho đến đúng giờ hẹn.")
                                        .font(.caption)
                                        .foregroundStyle(DSColor.inkSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(DSColor.primarySoft, in: RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous))
                            }
                        }
                    }

                    if !displayRows.isEmpty {
                        DSSearchFieldBar(
                            placeholder: "Tìm tên, năm sinh, CCCD, mã máy…",
                            text: $searchQuery
                        )
                        .accessibilityIdentifier("bulk-checkout-search")

                        checkoutSortBar
                    }

                    if hiddenUnresolvedCount > 0 {
                        DSBanner(
                            icon: "exclamationmark.triangle.fill",
                            title: "Còn \(hiddenUnresolvedCount) thao tác chờ đối chiếu đang ẩn bởi bộ lọc tìm kiếm",
                            tone: .warning,
                            actionTitle: "Xem tất cả",
                            action: { searchQuery = "" }
                        )
                    }

                    let visibleRows = filteredDisplayRows
                    let selectedSet = Set(selectedSessionIds)
                    let isFiltering = !trimmedSearchQuery.isEmpty
                    let visibleIds = visibleRows.map(\.sessionId)
                    let allVisibleSelected = !visibleRows.isEmpty && visibleIds.allSatisfy { selectedSet.contains($0) }

                    HStack {
                        DSSectionHeader(
                            title: isFiltering ? "Kết quả (\(visibleRows.count)/\(displayRows.count))" : "Đang làm việc",
                            trailingText: hiddenSelectedCount > 0
                                ? "\(selectedSessionIds.count) đã chọn (\(hiddenSelectedCount) ẩn)"
                                : "\(selectedSessionIds.count)/\(displayRows.count)"
                        )
                        if !visibleRows.isEmpty {
                            Button(
                                isFiltering
                                    ? (allVisibleSelected ? "Bỏ chọn kết quả" : "Chọn kết quả (\(visibleRows.count))")
                                    : (allVisibleSelected ? "Bỏ chọn hết" : "Chọn tất cả")
                            ) {
                                DSHaptics.selection()
                                let unresolvedSet = Set(unresolvedSubmissions.map(\.sessionId))
                                if allVisibleSelected {
                                    if isFiltering {
                                        let visibleRemovable = Set(visibleIds.filter { !unresolvedSet.contains($0) })
                                        selectedSessionIds.removeAll { visibleRemovable.contains($0) }
                                        for sid in visibleRemovable {
                                            sessionContextBySessionId.removeValue(forKey: sid)
                                            customEndOverridesBySessionId.removeValue(forKey: sid)
                                            failedMessagesBySessionId.removeValue(forKey: sid)
                                        }
                                    } else {
                                        selectedSessionIds = selectedSessionIds.filter { unresolvedSet.contains($0) }
                                        for sid in Array(customEndOverridesBySessionId.keys) where !unresolvedSet.contains(sid) {
                                            customEndOverridesBySessionId.removeValue(forKey: sid)
                                        }
                                    }
                                } else {
                                    for sid in visibleIds where !selectedSet.contains(sid) {
                                        selectedSessionIds.append(sid)
                                        if sessionContextBySessionId[sid] == nil,
                                           let captured = CheckOutDraftStore.captureSessionContext(sessionId: sid, in: store.db) {
                                            sessionContextBySessionId[sid] = captured
                                        }
                                    }
                                }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }

                    if displayRows.isEmpty {
                        DSEmptyState(
                            icon: "checkmark.circle",
                            title: "Không có nhân công đang làm",
                            message: "Tất cả nhân công ngày \(draftWorkDate.displayDDMMYYYY) tại \(store.activeSiteName) đã ra ca."
                        )
                    } else if visibleRows.isEmpty {
                        DSEmptyState(
                            icon: "magnifyingglass",
                            title: "Không tìm thấy kết quả",
                            message: "Không có phiên đang làm nào khớp \"\(trimmedSearchQuery)\". Các phiên bạn đã chọn trước đó vẫn được giữ nguyên."
                        )
                    } else {
                        LazyVStack(spacing: 8) {
                            ForEach(visibleRows) { row in
                                bulkCheckoutSessionRow(row: row)
                            }
                        }
                    }
                }
                .padding(DSSpacing.lg)
            }
            .background(DSColor.canvas)
            .navigationTitle(
                unclassifiedOnly
                    ? "Ra ca · Chưa phân ca"
                    : (effectiveFilterShift.map { "Ra ca · \($0.displayNameVietnamese)" } ?? "Ra ca")
            )
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(hasMeaningfulChanges)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { requestClose() }
                        .accessibilityIdentifier("bulk-checkout-cancel-btn")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmButtonTitle) { submit() }
                        .fontWeight(.semibold)
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("bulk-checkout-confirm-btn")
                }
            }
            .sheet(item: $activeCheckOutSheet) { sheet in
                switch sheet {
                case .cancelConfirm:
                    CheckOutCancelConfirmSheet(
                        selectedCount: selectedSessionIds.count,
                        hasUnresolvedSubmissions: hasUnresolvedSubmissions,
                        onContinue: { activeCheckOutSheet = nil },
                        onSaveAndExit: {
                            activeCheckOutSheet = nil
                            // P1-3: NEVER dismiss checkout when draft persistence fails!
                            if persistDraftIfNeeded() {
                                dismiss()
                            }
                        },
                        onDiscard: {
                            activeCheckOutSheet = nil
                            finishedOrDiscarded = true
                            _ = store.clearCheckOutDraft(forSiteId: activeSiteId)
                            dismiss()
                        }
                    )
                case .sessionEndTime(_, let row):
                    let sid = row.sessionId
                    let itemStartMin = row.startMinute ?? 0
                    let currentEffEnd = effectiveTargetEndMinute(for: sid)
                    let hasOverride = customEndOverridesBySessionId[sid] != nil
                    DSTwoColumnTimePickerSheet(
                        title: "Giờ ra · \(row.worker?.fullName ?? row.label)",
                        initialMinute: currentEffEnd,
                        existingExactMinute: (currentEffEnd % 5 != 0) ? currentEffEnd : nil,
                        allowActive: false,
                        isCurrentlyActive: false,
                        resetToSharedAction: hasOverride ? {
                            customEndOverridesBySessionId.removeValue(forKey: sid)
                        } : nil,
                        fiveMinuteProvider: { hour in
                            DSTimeMenuCatalog.validStartMinutes(
                                forHour: hour,
                                minMinute: min(itemStartMin + 1, 23 * 60 + 55),
                                maxMinute: 23 * 60 + 55,
                                blocked: []
                            )
                        },
                        onSelectActive: nil,
                        onCommitMinute: { picked in
                            if !selectedSessionIds.contains(sid) {
                                selectedSessionIds.append(sid)
                                if sessionContextBySessionId[sid] == nil,
                                   let captured = CheckOutDraftStore.captureSessionContext(sessionId: sid, in: store.db) {
                                    sessionContextBySessionId[sid] = captured
                                }
                            }
                            if picked == sharedEndMinute && !useCurrentTime {
                                customEndOverridesBySessionId.removeValue(forKey: sid)
                            } else {
                                customEndOverridesBySessionId[sid] = picked
                            }
                        }
                    )
                }
            }
            .onChange(of: draftSignature) { _, _ in
                _ = persistDraftIfNeeded()
            }
            .onChange(of: store.db.sessions) { _, _ in
                runLiveRevalidation()
            }
            .onChange(of: store.db.equipmentAssignments) { _, _ in
                runLiveRevalidation()
            }
            .onAppear {
                guard !hasInitialized else { return }
                let existing = restoredDraft ?? store.loadCheckOutDraft(forSiteId: activeSiteId)
                if let existing, existing.hasMeaningfulChanges,
                   (unclassifiedOnly ? existing.shift == nil : (filterShift == nil || existing.shift == filterShift)) {
                    draftId = existing.draftId
                    draftWorkDate = existing.workDate
                    draftShift = existing.shift
                    draftCreatedAt = existing.createdAt
                    selectedSessionIds = existing.selectedSessionIds
                    sessionContextBySessionId = existing.sessionContextBySessionId
                    sharedEndMinute = existing.sharedEndMinute
                    useCurrentTime = existing.useCurrentTime
                    didManuallyEditSharedEnd = existing.didManuallyEditSharedEnd
                    customEndOverridesBySessionId = existing.customEndOverridesBySessionId
                    unresolvedSubmissions = existing.unresolvedSubmissions
                    failedMessagesBySessionId = existing.failedMessagesBySessionId
                    let reval = CheckOutDraftStore.revalidate(draft: existing, against: store.db)
                    revalidationConflicts = reval.conflicts
                } else {
                    draftId = UUID()
                    draftWorkDate = workDate
                    draftShift = unclassifiedOnly ? nil : filterShift
                    draftCreatedAt = Date()
                    selectedSessionIds = []
                    sessionContextBySessionId = [:]
                    customEndOverridesBySessionId = [:]
                    unresolvedSubmissions = []
                    failedMessagesBySessionId = [:]
                    revalidationConflicts = []
                    didManuallyEditSharedEnd = false
                    useCurrentTime = false
                    if workDate == .today() {
                        let shiftRange = (!unclassifiedOnly ? filterShift : nil).map { store.activeSiteShiftConfig.range(for: $0) }
                        sharedEndMinute = ShiftEngine.clampedSuggestedCheckoutMinute(
                            nowMinute: nowMinute,
                            startMinute: shiftRange?.startMinute ?? 0,
                            shiftEndMinute: shiftRange?.endMinute
                        )
                    } else if let sh = filterShift, !unclassifiedOnly {
                        sharedEndMinute = store.activeSiteShiftConfig.range(for: sh).endMinute
                    } else {
                        sharedEndMinute = 17 * 60
                    }
                }
                hasInitialized = true
            }
        }
    }

    private func bulkCheckoutSessionRow(row: DisplaySessionRow) -> some View {
        let sid = row.sessionId
        let isSelected = selectedSessionIds.contains(sid)
        let customMinute = customEndOverridesBySessionId[sid]
        let effectiveEnd = effectiveTargetEndMinute(for: sid)

        return DSCard(
            padding: 10,
            borderColor: row.isUnresolved
                ? DSColor.warning.opacity(0.6)
                : (isSelected ? DSColor.primaryBorder : DSColor.border)
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        DSHaptics.selection()
                        if isSelected {
                            // Never silently strip an unresolved submission by unchecking
                            guard !row.isUnresolved else { return }
                            selectedSessionIds.removeAll { $0 == sid }
                            sessionContextBySessionId.removeValue(forKey: sid)
                            customEndOverridesBySessionId.removeValue(forKey: sid)
                            failedMessagesBySessionId.removeValue(forKey: sid)
                        } else {
                            selectedSessionIds.append(sid)
                            if sessionContextBySessionId[sid] == nil,
                               let captured = CheckOutDraftStore.captureSessionContext(sessionId: sid, in: store.db) {
                                sessionContextBySessionId[sid] = captured
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? DSColor.primary : DSColor.inkMuted)
                            VStack(alignment: .leading, spacing: 2.5) {
                                HStack(spacing: 6) {
                                    Text(row.label)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DSColor.inkPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if row.isUnresolved {
                                        Text("Chờ đối chiếu")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(DSColor.warning)
                                    }
                                }
                                HStack(spacing: 8) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "clock")
                                            .font(.system(size: 10.5, weight: .medium))
                                            .foregroundStyle(DSColor.inkMuted)
                                        Text(row.startMinute.map { MinuteFormatter.formatWallClockVietnamese($0) } ?? "?")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(DSColor.inkSecondary)
                                    }
                                    if let startMin = row.startMinute,
                                       let liveSess = row.session,
                                       !AttendanceService.hasSessionStartArrived(workDate: liveSess.workDate, startMinute: startMin) {
                                        Text("Chưa đến giờ vào")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(DSColor.destructive)
                                    }
                                    if let eqCode = row.equipmentCode {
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
                                if isSelected && isScheduledSelection(for: sid) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "clock.badge.checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text("Tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(effectiveTargetEndMinute(for: sid)))")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                    }
                                    .foregroundStyle(DSColor.primaryText)
                                } else if let existingSched = row.session?.scheduledEndMinute {
                                    HStack(spacing: 4) {
                                        Image(systemName: "clock.badge.checkmark")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text("Đã hẹn lúc \(MinuteFormatter.formatWallClockVietnamese(existingSched))")
                                            .font(.caption2.weight(.semibold).monospacedDigit())
                                    }
                                    .foregroundStyle(DSColor.inkSecondary)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                    }
                    .buttonStyle(.plain)

                    HStack(spacing: 4) {
                        Button {
                            DSHaptics.selection()
                            if !isSelected {
                                selectedSessionIds.append(sid)
                                if sessionContextBySessionId[sid] == nil,
                                   let captured = CheckOutDraftStore.captureSessionContext(sessionId: sid, in: store.db) {
                                    sessionContextBySessionId[sid] = captured
                                }
                            }
                            activeCheckOutSheet = .sessionEndTime(UUID(), row)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: customMinute != nil ? "clock.fill" : "clock")
                                    .font(.caption2.weight(.semibold))
                                Text(MinuteFormatter.formatWallClockVietnamese(effectiveEnd))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(customMinute != nil ? DSColor.primaryText : (isSelected ? DSColor.inkPrimary : DSColor.inkSecondary))
                            .padding(.horizontal, 9)
                            .frame(height: 36)
                            .background(
                                customMinute != nil ? DSColor.primarySoft : DSColor.surfaceMuted,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(customMinute != nil ? DSColor.primaryBorder : DSColor.border, lineWidth: 0.5)
                            )
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Giờ ra của \(row.label): \(MinuteFormatter.formatWallClockVietnamese(effectiveEnd))")
                        .accessibilityIdentifier("checkout-time-btn-\(sid.uuidString)")

                        if customMinute != nil {
                            Button {
                                DSHaptics.selection()
                                customEndOverridesBySessionId.removeValue(forKey: sid)
                            } label: {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.inkSecondary)
                                    .frame(width: 30, height: 36)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Về giờ chung cho \(row.label)")
                            .accessibilityIdentifier("checkout-reset-btn-\(sid.uuidString)")
                        }
                    }
                }

                if let failureMsg = row.failureMessage {
                    Text(failureMsg)
                        .font(.caption)
                        .foregroundStyle(DSColor.destructive)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func submit() {
        guard !isSubmitting && !isReconcilingRemote && !selectedSessionIds.isEmpty && !isPreviousDayRestoredDraft else {
            return
        }
        isSubmitting = true
        defer { isSubmitting = false }
        let draft = buildCurrentDraft()
        let outcome = store.submitCheckOutDraft(
            draft,
            allowEquipmentTimeOverlap: true,
            reconciledIntentSessionIds: reconciledIntentSessionIds
        )
        if outcome.didClearDraft && outcome.failures.isEmpty {
            finishedOrDiscarded = true
            DSHaptics.success()
            dismiss()
        } else if let remaining = outcome.remainingDraft {
            selectedSessionIds = remaining.selectedSessionIds
            sessionContextBySessionId = remaining.sessionContextBySessionId
            customEndOverridesBySessionId = remaining.customEndOverridesBySessionId
            unresolvedSubmissions = remaining.unresolvedSubmissions
            failedMessagesBySessionId = remaining.failedMessagesBySessionId
            draftStorageError = outcome.draftStorageError
            runLiveRevalidation()
            if outcome.failures.isEmpty && outcome.draftStorageError == nil {
                finishedOrDiscarded = true
                DSHaptics.success()
                dismiss()
            }
        }
    }
}

/// Compact native bottom confirmation sheet when cancelling an unfinished `Ra ca` draft.
/// Mirrors `CheckInCancelConfirmSheet` with owner-approved `Xác nhận hủy` wording.
private struct CheckOutCancelConfirmSheet: View {
    let selectedCount: Int
    let hasUnresolvedSubmissions: Bool
    let onContinue: () -> Void
    let onSaveAndExit: () -> Void
    let onDiscard: () -> Void

    private var contextSubtitle: String {
        if hasUnresolvedSubmissions {
            return "Đang có thao tác ra ca đã gửi chờ đối chiếu kết quả"
        }
        if selectedCount > 0 {
            return "\(selectedCount) phiên đang làm đã chọn để ra ca"
        }
        return "Đang có giờ ra ca đã chỉnh dở"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Chưa hoàn tất ra ca")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(DSColor.inkPrimary)
                Text(contextSubtitle)
                    .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(DSColor.inkSecondary)
            }

            VStack(spacing: 9) {
                Button {
                    DSHaptics.selection()
                    onContinue()
                } label: {
                    Text("Tiếp tục nhập")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(DSColor.primaryInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(DSColor.primary, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    DSHaptics.selection()
                    onSaveAndExit()
                } label: {
                    Text("Lưu nháp và thoát")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(DSColor.inkPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(DSColor.surface, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                                .strokeBorder(DSColor.borderStrong, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                if !hasUnresolvedSubmissions {
                    Button {
                        DSHaptics.selection()
                        onDiscard()
                    } label: {
                        Text("Xác nhận hủy")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DSColor.destructive)
                            .frame(maxWidth: .infinity)
                            .frame(height: 42)
                            .background(DSColor.destructiveBg, in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(
                hasUnresolvedSubmissions
                    ? "Không thể hủy khi còn thao tác ra ca đã gửi chưa đối chiếu."
                    : "Bản nháp ra ca sẽ bị bỏ. Các phiên đã ra ca trước đó không bị hoàn tác."
            )
            .font(.system(size: 12))
            .foregroundStyle(DSColor.inkMuted)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(DSColor.canvas.ignoresSafeArea())
        .presentationDetents([.height(hasUnresolvedSubmissions ? 245 : 292)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(20)
    }
}

// MARK: - 5. Compact Returning-Worker Add Session Popup (`Thêm phiên mới` from Daily Card `+`)

struct QuickAddWorkerSessionSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    let worker: Worker
    let workDate: WorkDate
    var initialShift: WorkShift? = nil
    var defaultSiteId: UUID? = nil

    @State private var selectedShift: WorkShift = .morning
    @State private var startMinute: Int = 7 * 60
    @State private var useCurrentTimeForStart = false
    @State private var endMinute: Int? = 11 * 60
    @State private var selectedEquipmentId: UUID? = nil
    @State private var showEquipmentPicker = false
    @State private var selectedSiteId: UUID? = nil
    @State private var transferAlertInfo: (equipmentId: UUID, code: String, holder: String, allowFutureStartToday: Bool)? = nil
    @State private var pendingFutureStartConfirm: FutureStartConfirmPayload? = nil
    @State private var isSubmitting = false
    @State private var localErrorMessage: String? = nil

    private var isToday: Bool { workDate == .today() }
    private var nowMinute: Int { MinuteFormatter.minuteOfDay(from: Date()) }
    private var activeShiftWindow: ShiftTimeRange {
        store.activeSiteShiftConfig.range(for: selectedShift)
    }
    private var isActiveEntry: Bool { endMinute == nil }
    private var requiresLiveCustody: Bool {
        guard isToday else { return false }
        if endMinute == nil { return true }
        return (endMinute ?? 0) > nowMinute
    }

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
        let validRange = endMinute.map { $0 > effectiveStartMinute } ?? true
        guard isToday, effectiveStartMinute > nowMinute, validRange else { return nil }
        return (effectiveStartMinute, nowMinute)
    }

    private var validationError: String? {
        if workDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        let effStart = effectiveStartMinute
        let win = activeShiftWindow
        guard let end = endMinute else {
            return "Phiên \(selectedShift.displayNameVietnamese) phải có giờ ra trong khung \(win.formattedRangeVietnamese)."
        }
        if let boundErr = ShiftEngine.validateShiftBounds(
            startMinute: effStart,
            endMinute: end,
            shift: selectedShift,
            window: win,
            requireConcreteEnd: true
        ) {
            return boundErr
        }
        if isToday && end > nowMinute {
            if selectedEquipmentId == nil {
                return "Vui lòng chọn mã máy."
            }
            if hasExistingActiveToday {
                return "Nhân công đang có phiên chạy. Hãy chọn giờ ra cụ thể không đặt lịch trùng."
            }
        }
        for b in blockedIntervals where effStart < b.endMinute && end > b.startMinute {
            return "Trùng giờ với phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
        }
        return nil
    }

    private var canApproveFutureStart: Bool {
        validationError == nil && (!requiresLiveCustody || selectedEquipmentId != nil)
    }

    private var canSave: Bool {
        canApproveFutureStart && !isSubmitting
    }

    private func quickAddIntentFingerprint() -> String {
        let effStart = effectiveStartMinute
        let win = activeShiftWindow
        return "\(workDate.isoString)|\(selectedShift.rawValue)|\(win.startMinute)-\(win.endMinute)|\(effStart)|\(endMinute.map(String.init) ?? "active")|\(selectedEquipmentId?.uuidString ?? "none")"
    }

    private func handleSaveTap() {
        guard !isSubmitting else { return }
        localErrorMessage = nil
        if let err = validationError {
            localErrorMessage = err
            return
        }
        let liveNow = MinuteFormatter.minuteOfDay(from: Date())
        let effStart = (isToday && useCurrentTimeForStart) ? liveNow : startMinute
        let validRange = endMinute.map { $0 > effStart } ?? true
        if isToday && effStart > liveNow && validRange {
            let schedEnd: Int? = (endMinute != nil && endMinute! > liveNow) ? endMinute : nil
            let msg = FutureStartConfirmationCopy.buildMessage(
                entries: [.init(workerName: worker.fullName, startMinute: effStart, scheduledEndMinute: schedEnd)],
                nowMinute: liveNow,
                isEditing: false
            )
            pendingFutureStartConfirm = FutureStartConfirmPayload(
                message: msg,
                confirmTitle: "Vẫn thêm",
                reviewedFingerprint: quickAddIntentFingerprint(),
                affectedWorkerIds: [worker.id]
            )
            return
        }
        save(allowFutureStartToday: false)
    }

    private func applyShiftWindow(_ shift: WorkShift) {
        selectedShift = shift
        let win = store.activeSiteShiftConfig.range(for: shift)
        startMinute = win.startMinute
        endMinute = win.endMinute
        useCurrentTimeForStart = false
        localErrorMessage = nil
    }

    private func applyDefaults() {
        let targetShift = initialShift ?? ShiftEngine.suggestedShift(at: Date(), config: store.activeSiteShiftConfig)
        applyShiftWindow(targetShift)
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

                    // Fixed 3-shift selector
                    HStack(spacing: 6) {
                        ForEach(WorkShift.allCases, id: \.self) { shift in
                            let isChosen = (shift == selectedShift)
                            let range = store.activeSiteShiftConfig.range(for: shift)
                            Button {
                                DSHaptics.selection()
                                applyShiftWindow(shift)
                            } label: {
                                VStack(spacing: 2) {
                                    Text(shift.shortNameVietnamese)
                                        .font(.system(size: 13, weight: isChosen ? .bold : .semibold))
                                        .foregroundStyle(isChosen ? DSColor.primaryText : DSColor.inkPrimary)
                                    Text("\(MinuteFormatter.formatWallClockVietnamese(range.startMinute))–\(MinuteFormatter.formatWallClockVietnamese(range.endMinute))")
                                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                                        .foregroundStyle(isChosen ? DSColor.primaryText.opacity(0.9) : DSColor.inkMuted)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                                        .fill(isChosen ? DSColor.primarySoft : DSColor.surface)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                                        .strokeBorder(isChosen ? DSColor.primaryBorder : DSColor.border, lineWidth: isChosen ? 1.25 : 0.75)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if let err = localErrorMessage ?? validationError {
                        DSBanner(icon: "exclamationmark.triangle.fill", title: err, tone: localErrorMessage != nil ? .destructive : .warning)
                    }

                    // Giờ vào + Giờ ra (bounded to selected shift window)
                    DSCard(padding: DSSpacing.md) {
                        VStack(spacing: DSSpacing.sm) {
                            DSTimeMinuteDropdown(
                                title: "Giờ vào",
                                minute: $startMinute,
                                minMinute: activeShiftWindow.startMinute,
                                maxMinute: max(activeShiftWindow.startMinute, activeShiftWindow.endMinute - 5),
                                blockedIntervals: blockedIntervals,
                                onUserChanged: {
                                    useCurrentTimeForStart = false
                                    localErrorMessage = nil
                                }
                            )

                            Divider()

                            DSEndTimeDropdown(
                                title: "Giờ ra",
                                endMinute: $endMinute,
                                startMinute: max(activeShiftWindow.startMinute, (isToday && useCurrentTimeForStart) ? nowMinute : startMinute),
                                maxMinute: activeShiftWindow.endMinute,
                                blockedIntervals: blockedIntervals,
                                allowActiveOption: false,
                                defaultConcreteMinute: activeShiftWindow.endMinute,
                                onUserChanged: {
                                    localErrorMessage = nil
                                    if endMinute != nil && useCurrentTimeForStart {
                                        useCurrentTimeForStart = false
                                    }
                                }
                            )
                        }
                    }

                    // Unified Smart Equipment Picker trigger
                    DSCard(padding: DSSpacing.md) {
                        Button {
                            DSHaptics.selection()
                            if !ShiftEngine.staleActiveSessions(in: store.db).isEmpty {
                                _ = store.reconcileStaleSessionsIfNeeded()
                            }
                            showEquipmentPicker = true
                        } label: {
                            HStack(spacing: 8) {
                                Label(requiresLiveCustody ? "Mã máy (bắt buộc)" : "Mã máy", systemImage: "camera.fill")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(DSColor.inkPrimary)
                                Spacer()
                                let chosenCode = selectedEquipmentId.flatMap { store.equipment(by: $0)?.code }
                                Text(chosenCode ?? (requiresLiveCustody ? "Chọn máy" : "Không chọn"))
                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(chosenCode != nil ? DSColor.primaryText : DSColor.inkSecondary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(DSColor.inkMuted)
                            }
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Chọn mã máy cho \(worker.fullName)")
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
                        handleSaveTap()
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
            .sheet(isPresented: $showEquipmentPicker) {
                let siteEq = store.db.equipment.filter { eq in
                    effectiveSiteScopeId == nil || eq.siteId == effectiveSiteScopeId
                }
                let occupiedMap = Dictionary(
                    uniqueKeysWithValues: liveAvailability.occupied.map { ($0.equipment.id, ($0.holder.fullName, $0.session.id)) }
                )
                let isActiveOrScheduledToday = requiresLiveCustody
                DSEquipmentQuickPickerSheet(
                    workerName: worker.fullName,
                    currentWorkerId: worker.id,
                    currentEquipmentId: selectedEquipmentId,
                    siteEquipment: siteEq,
                    occupiedTodayByEquipmentId: occupiedMap,
                    allowTransferOccupied: isActiveOrScheduledToday,
                    allowSelectingOccupied: !isActiveOrScheduledToday,
                    onSelect: { chosenId in
                        selectedEquipmentId = chosenId
                        localErrorMessage = nil
                    },
                    onCreateOrRestoreCode: { rawCode in
                        store.findOrCreateEquipmentResult(code: rawCode, siteId: effectiveSiteScopeId)
                    },
                    onRequestTransfer: { eq, holderName in
                        transferAlertInfo = (eq.id, eq.code, holderName, futureStartWarning != nil)
                    }
                )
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
            .alert("Giờ vào lớn hơn giờ hiện tại", isPresented: Binding(
                get: { pendingFutureStartConfirm != nil },
                set: { if !$0 { pendingFutureStartConfirm = nil } }
            )) {
                Button(pendingFutureStartConfirm?.confirmTitle ?? "Vẫn thêm") {
                    guard let confirm = pendingFutureStartConfirm else { return }
                    pendingFutureStartConfirm = nil
                    guard !isSubmitting else { return }
                    guard quickAddIntentFingerprint() == confirm.reviewedFingerprint else {
                        handleSaveTap()
                        return
                    }
                    save(allowFutureStartToday: true)
                }
                Button("Quay lại sửa giờ", role: .cancel) {
                    pendingFutureStartConfirm = nil
                }
            } message: {
                if let confirm = pendingFutureStartConfirm {
                    Text(confirm.message)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save(allowFutureStartToday: Bool = false) {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        localErrorMessage = nil
        guard let concreteEnd = endMinute else {
            localErrorMessage = "Phiên \(selectedShift.displayNameVietnamese) phải có giờ ra trong khung \(activeShiftWindow.formattedRangeVietnamese)."
            return
        }
        let effStart = (isToday && useCurrentTimeForStart) ? MinuteFormatter.minuteOfDay(from: Date()) : startMinute
        switch store.upsertStructuredSessionResult(
            sessionId: nil,
            workerId: worker.id,
            workDate: workDate,
            startMinute: effStart,
            endMinute: concreteEnd,
            crossesMidnight: false,
            shift: selectedShift,
            updateShift: true,
            equipmentId: selectedEquipmentId,
            siteId: selectedSiteId,
            requireEquipmentForNewActive: true,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        ) {
        case .success:
            DSHaptics.success()
            dismiss()
        case .failure(let error):
            if case let DomainError.equipmentOccupied(code, holder) = error, let eqId = selectedEquipmentId, requiresLiveCustody {
                transferAlertInfo = (eqId, code, holder, allowFutureStartToday)
                return
            }
            localErrorMessage = error.localizedDescription
        }
    }

    private func performTransfer(equipmentId: UUID, allowFutureStartToday: Bool = false) {
        localErrorMessage = nil
        guard requiresLiveCustody, let concreteEnd = endMinute else {
            localErrorMessage = "Không thể chuyển máy đang sử dụng khi phiên đã kết thúc hoặc thuộc ngày cũ. Hãy chọn mã máy trực tiếp."
            return
        }
        let startDate: Date? = (isToday && useCurrentTimeForStart)
            ? nil
            : workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
        switch store.transferActiveEquipmentResult(
            equipmentId: equipmentId,
            toWorkerId: worker.id,
            siteId: selectedSiteId,
            shift: selectedShift,
            scheduledEndMinute: concreteEnd,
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
    var initialShift: WorkShift? = nil

    private enum DayDetailEquipmentPickerTarget: Identifiable {
        case addSession(UUID)
        case quickText(UUID)

        var id: String {
            switch self {
            case .addSession(let token): return "add-\(token.uuidString)"
            case .quickText(let token): return "quick-\(token.uuidString)"
            }
        }
    }

    @State private var editingSession: AttendanceSession? = nil
    @State private var dayDetailEquipmentPicker: DayDetailEquipmentPickerTarget? = nil
    @State private var addSessionTransferInfo: (equipmentId: UUID, code: String, holder: String, allowFutureStartToday: Bool)? = nil
    @State private var pendingDayFutureConfirm: (mode: String, payload: FutureStartConfirmPayload)? = nil
    @State private var isSubmittingDayAction = false

    // Local collapsible "Thêm phiên mới" state (X discards & collapses; Checkmark validates & saves immediately)
    @State private var showAddSession = false
    @State private var structShift: WorkShift = .morning
    @State private var structStartMinute: Int = 7 * 60
    @State private var structEndMinute: Int? = 11 * 60
    @State private var structEquipmentId: UUID? = nil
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
    private var structShiftWindow: ShiftTimeRange {
        store.activeSiteShiftConfig.range(for: structShift)
    }
    private var structRequiresLiveCustody: Bool {
        guard isToday else { return false }
        if structEndMinute == nil { return true }
        return (structEndMinute ?? 0) > nowMinute
    }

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
        let validRange = structEndMinute.map { $0 > structStartMinute } ?? true
        guard isToday, structStartMinute > nowMinute, validRange else { return nil }
        return (structStartMinute, nowMinute)
    }

    private var structAddValidationError: String? {
        if workDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        let win = structShiftWindow
        guard let end = structEndMinute else {
            return "Phiên \(structShift.displayNameVietnamese) phải có giờ ra trong khung \(win.formattedRangeVietnamese)."
        }
        if let boundErr = ShiftEngine.validateShiftBounds(
            startMinute: structStartMinute,
            endMinute: end,
            shift: structShift,
            window: win,
            requireConcreteEnd: true
        ) {
            return boundErr
        }
        if isToday && end > nowMinute {
            if structEquipmentId == nil {
                return "Vui lòng chọn mã máy cho phiên hẹn giờ."
            }
            if hasExistingActiveSession {
                return "Nhân công đã có phiên đang làm. Hãy chọn giờ ra cụ thể."
            }
        }
        for b in blockedIntervals where structStartMinute < b.endMinute && end > b.startMinute {
            return "Khoảng giờ bị trùng với phiên \(MinuteFormatter.formatClockColon(b.startMinute))–\(MinuteFormatter.formatClockColon(b.endMinute))."
        }
        return nil
    }

    private var quickTextFutureStartWarning: (startMinute: Int, nowMinute: Int)? {
        guard isToday, quickParsePreview.errors.isEmpty else { return nil }
        for token in quickParsePreview.tokens where !token.isExplicitIncompleteMarker {
            guard let st = token.startMinute, st > nowMinute else { continue }
            let isOpenOrScheduledRange = token.isStartOnlyOpen || (token.endMinute.map { $0 > st && $0 <= 23 * 60 + 55 } ?? false)
            guard isOpenOrScheduledRange else { continue }
            let unchanged = orderedSessions.contains { $0.state == .active && $0.startMinute == st && $0.endMinute == nil && $0.scheduledEndMinute == token.endMinute }
            if !unchanged {
                return (st, nowMinute)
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

    private func applyStructShiftWindow(_ shift: WorkShift) {
        structShift = shift
        let win = store.activeSiteShiftConfig.range(for: shift)
        structStartMinute = win.startMinute
        structEndMinute = win.endMinute
        addErrorMessage = nil
    }

    private func prepareAddSessionDefaults() {
        let targetShift = initialShift ?? ShiftEngine.suggestedShift(at: Date(), config: store.activeSiteShiftConfig)
        applyStructShiftWindow(targetShift)
        structEquipmentId = (distinctEquipmentIds.count == 1 ? distinctEquipmentIds.first ?? nil : nil)
        structSiteId = (distinctSiteIds.count == 1 ? distinctSiteIds.first ?? nil : nil) ?? worker.siteId ?? store.ensureDefaultSiteId()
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

                            let dayRule = PayrollEngine.rule(for: workDate, rules: store.db.payrollRules)
                            let rateLabel = summary.totalCompletedMinutes >= dayRule.thresholdMinutes
                                ? "Mức ≥\(dayRule.thresholdMinutes / 60)h (\(CurrencyFormatter.formatVND(dayRule.rateAtOrAboveThresholdVND, includeSymbol: false))đ/h)"
                                : "Mức <\(dayRule.thresholdMinutes / 60)h (\(CurrencyFormatter.formatVND(dayRule.rateBelowThresholdVND, includeSymbol: false))đ/h)"
                            Divider()
                            DSLedgerMetricStrip(items: [
                                DSLedgerMetric(
                                    id: "hours",
                                    label: "Tổng giờ · \(rateLabel)",
                                    value: MinuteFormatter.formatDurationHMM(summary.totalCompletedMinutes),
                                    tone: .completed
                                ),
                                DSLedgerMetric(
                                    id: "wage",
                                    label: "Làm tròn lên \(CurrencyFormatter.formatVND(dayRule.roundingStepVND))",
                                    value: CurrencyFormatter.formatVND(summary.dailyWageVND),
                                    tone: .active
                                )
                            ])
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
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 8) {
                                                HStack(spacing: 3.5) {
                                                    Image(systemName: "clock")
                                                        .font(.system(size: 11.5, weight: .medium))
                                                        .foregroundStyle(DSColor.inkMuted)
                                                    Text(
                                                        session.state == .active
                                                            ? "\(MinuteFormatter.formatWallClockVietnamese(session.startMinute ?? 0)) · Đang làm"
                                                            : MinuteFormatter.formatWallClockRangeVietnamese(startMinute: session.startMinute, endMinute: session.endMinute)
                                                    )
                                                    .font(.subheadline.weight(.semibold).monospacedDigit())
                                                    .foregroundStyle(DSColor.inkPrimary)
                                                }
                                                if let dur = session.durationMinutes {
                                                    HStack(spacing: 3) {
                                                        Image(systemName: "stopwatch")
                                                            .font(.system(size: 11, weight: .semibold))
                                                            .foregroundStyle(DSColor.durationAccent)
                                                        Text(MinuteFormatter.formatDurationHMM(dur))
                                                            .font(.caption.weight(.semibold).monospacedDigit())
                                                            .foregroundStyle(DSColor.durationAccent)
                                                    }
                                                }
                                            }
                                            HStack(spacing: 6) {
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
                                            if session.state == .active, let schedEnd = session.scheduledEndMinute {
                                                HStack(spacing: 4) {
                                                    Image(systemName: "clock.badge.checkmark")
                                                        .font(.system(size: 10.5, weight: .semibold))
                                                    Text("Tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(schedEnd))")
                                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                                }
                                                .foregroundStyle(DSColor.primaryText)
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
                                        handleAddSessionSaveTap()
                                    } label: {
                                        let canCheckSave = structAddValidationError == nil && !isSubmittingDayAction
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 36, height: 36)
                                            .background(canCheckSave ? DSColor.primary : DSColor.inkMuted.opacity(0.4), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(structAddValidationError != nil || isSubmittingDayAction)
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

                                HStack(spacing: 6) {
                                    ForEach(WorkShift.allCases, id: \.self) { shift in
                                        let isChosen = (shift == structShift)
                                        let range = store.activeSiteShiftConfig.range(for: shift)
                                        Button {
                                            DSHaptics.selection()
                                            applyStructShiftWindow(shift)
                                        } label: {
                                            VStack(spacing: 2) {
                                                Text(shift.shortNameVietnamese)
                                                    .font(.system(size: 12.5, weight: isChosen ? .bold : .semibold))
                                                    .foregroundStyle(isChosen ? DSColor.primaryText : DSColor.inkPrimary)
                                                Text("\(MinuteFormatter.formatWallClockVietnamese(range.startMinute))–\(MinuteFormatter.formatWallClockVietnamese(range.endMinute))")
                                                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                                    .foregroundStyle(isChosen ? DSColor.primaryText.opacity(0.9) : DSColor.inkMuted)
                                            }
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(
                                                RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous)
                                                    .fill(isChosen ? DSColor.primarySoft : DSColor.surfaceMuted)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: DSRadius.xs, style: .continuous)
                                                    .strokeBorder(isChosen ? DSColor.primaryBorder : DSColor.border, lineWidth: isChosen ? 1.2 : 0.75)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                DSTimeMinuteDropdown(
                                    title: "Giờ vào",
                                    minute: $structStartMinute,
                                    minMinute: structShiftWindow.startMinute,
                                    maxMinute: max(structShiftWindow.startMinute, structShiftWindow.endMinute - 5),
                                    blockedIntervals: blockedIntervals,
                                    onUserChanged: {
                                        addErrorMessage = nil
                                    }
                                )

                                DSEndTimeDropdown(
                                    title: "Giờ ra",
                                    endMinute: $structEndMinute,
                                    startMinute: max(structShiftWindow.startMinute, structStartMinute),
                                    maxMinute: structShiftWindow.endMinute,
                                    blockedIntervals: blockedIntervals,
                                    allowActiveOption: false,
                                    defaultConcreteMinute: structShiftWindow.endMinute,
                                    onUserChanged: {
                                        addErrorMessage = nil
                                    }
                                )

                                Button {
                                    DSHaptics.selection()
                                    if !ShiftEngine.staleActiveSessions(in: store.db).isEmpty {
                                        _ = store.reconcileStaleSessionsIfNeeded()
                                    }
                                    dayDetailEquipmentPicker = .addSession(UUID())
                                } label: {
                                    HStack(spacing: 8) {
                                        Label(structRequiresLiveCustody ? "Mã máy (bắt buộc)" : "Mã máy", systemImage: "camera.fill")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(DSColor.inkPrimary)
                                        Spacer()
                                        let chosenCode = structEquipmentId.flatMap { store.equipment(by: $0)?.code }
                                        Text(chosenCode ?? (structRequiresLiveCustody ? "Chọn máy" : "Không chọn"))
                                            .font(.subheadline.weight(.semibold).monospacedDigit())
                                            .foregroundStyle(chosenCode != nil ? DSColor.primaryText : DSColor.inkSecondary)
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(DSColor.inkMuted)
                                    }
                                    .padding(.horizontal, 10)
                                    .frame(minHeight: 42)
                                    .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Chọn mã máy cho phiên mới")

                                if let err = addErrorMessage ?? structAddValidationError {
                                    DSBanner(
                                        icon: "exclamationmark.triangle.fill",
                                        title: err,
                                        tone: addErrorMessage != nil ? .destructive : .warning
                                    )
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
                                        handleQuickTextSaveTap()
                                    } label: {
                                        let canQuickSave = quickParsePreview.errors.isEmpty && !isQuickTextBaselineStale && !isSubmittingDayAction
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 36, height: 36)
                                            .background(canQuickSave ? DSColor.primary : DSColor.inkMuted.opacity(0.4), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!quickParsePreview.errors.isEmpty || isQuickTextBaselineStale || isSubmittingDayAction)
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
                                                    ? "\(quickParsePreview.tokens.count) phiên (\(activeCount) đang làm) · \(MinuteFormatter.formatDurationHMM(mins))"
                                                    : "\(quickParsePreview.tokens.count) phiên · \(MinuteFormatter.formatDurationHMM(mins))"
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
                                    Button {
                                        DSHaptics.selection()
                                        dayDetailEquipmentPicker = .quickText(UUID())
                                    } label: {
                                        HStack(spacing: 8) {
                                            Label("Mã máy mặc định", systemImage: "camera.fill")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(DSColor.inkPrimary)
                                            Spacer()
                                            let qCode = quickEquipmentId.flatMap { store.equipment(by: $0)?.code }
                                            Text(qCode ?? "Không chọn")
                                                .font(.caption.weight(.semibold).monospacedDigit())
                                                .foregroundStyle(qCode != nil ? DSColor.primaryText : DSColor.inkSecondary)
                                            Image(systemName: "chevron.up.chevron.down")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(DSColor.inkMuted)
                                        }
                                        .padding(.horizontal, 10)
                                        .frame(minHeight: 38)
                                        .background(DSColor.surfaceMuted, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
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
            .sheet(item: $dayDetailEquipmentPicker) { target in
                let targetSiteId: UUID? = {
                    switch target {
                    case .addSession: return structSiteId ?? effectiveSiteScopeId
                    case .quickText: return quickSiteId ?? effectiveSiteScopeId
                    }
                }()
                let siteEq = store.db.equipment.filter { eq in
                    targetSiteId == nil || eq.siteId == targetSiteId
                }
                let avail = AttendanceService.equipmentAvailability(in: store.db, siteId: targetSiteId)
                let occupiedMap = Dictionary(
                    uniqueKeysWithValues: avail.occupied.map { ($0.equipment.id, ($0.holder.fullName, $0.session.id)) }
                )
                switch target {
                case .addSession:
                    let isAddActiveOrScheduledToday = structRequiresLiveCustody
                    DSEquipmentQuickPickerSheet(
                        workerName: worker.fullName,
                        currentWorkerId: worker.id,
                        currentEquipmentId: structEquipmentId,
                        siteEquipment: siteEq,
                        occupiedTodayByEquipmentId: occupiedMap,
                        allowTransferOccupied: isAddActiveOrScheduledToday,
                        allowSelectingOccupied: !isAddActiveOrScheduledToday,
                        onSelect: { chosenId in
                            structEquipmentId = chosenId
                            addErrorMessage = nil
                        },
                        onCreateOrRestoreCode: { rawCode in
                            store.findOrCreateEquipmentResult(code: rawCode, siteId: targetSiteId)
                        },
                        onRequestTransfer: { eq, holderName in
                            addSessionTransferInfo = (eq.id, eq.code, holderName, structAddFutureStartWarning != nil)
                        }
                    )
                case .quickText:
                    DSEquipmentQuickPickerSheet(
                        workerName: worker.fullName,
                        currentWorkerId: worker.id,
                        currentEquipmentId: quickEquipmentId,
                        siteEquipment: siteEq,
                        occupiedTodayByEquipmentId: occupiedMap,
                        allowTransferOccupied: false,
                        allowSelectingOccupied: true,
                        onSelect: { chosenId in
                            quickEquipmentId = chosenId
                            quickTextErrorMessage = nil
                        },
                        onCreateOrRestoreCode: { rawCode in
                            store.findOrCreateEquipmentResult(code: rawCode, siteId: targetSiteId)
                        }
                    )
                }
            }
            .alert("Chuyển máy đang sử dụng?", isPresented: Binding(
                get: { addSessionTransferInfo != nil },
                set: { if !$0 { addSessionTransferInfo = nil } }
            )) {
                Button("Chuyển máy & vào ca") {
                    if let info = addSessionTransferInfo {
                        addSessionTransferInfo = nil
                        performAddSessionTransfer(equipmentId: info.equipmentId, allowFutureStartToday: info.allowFutureStartToday)
                    }
                }
                Button("Hủy", role: .cancel) { addSessionTransferInfo = nil }
            } message: {
                if let info = addSessionTransferInfo {
                    Text("Mã máy \(info.code) đang được \(info.holder) giữ hôm nay. Chuyển máy sẽ gỡ mã máy khỏi phiên đang làm của \(info.holder) và giao cho \(worker.displayNameWithBirthYear).")
                }
            }
            .alert("Giờ vào lớn hơn giờ hiện tại", isPresented: Binding(
                get: { pendingDayFutureConfirm != nil },
                set: { if !$0 { pendingDayFutureConfirm = nil } }
            )) {
                Button(pendingDayFutureConfirm?.payload.confirmTitle ?? "Vẫn thêm") {
                    guard let confirm = pendingDayFutureConfirm else { return }
                    pendingDayFutureConfirm = nil
                    guard !isSubmittingDayAction else { return }
                    if confirm.mode == "add" {
                        guard addSessionIntentFingerprint() == confirm.payload.reviewedFingerprint else {
                            handleAddSessionSaveTap()
                            return
                        }
                        saveNewSessionImmediately(allowFutureStartToday: true)
                    } else {
                        guard quickTextIntentFingerprint() == confirm.payload.reviewedFingerprint else {
                            handleQuickTextSaveTap()
                            return
                        }
                        saveQuickTextImmediately(allowFutureStartToday: true)
                    }
                }
                Button("Quay lại sửa giờ", role: .cancel) {
                    pendingDayFutureConfirm = nil
                }
            } message: {
                if let confirm = pendingDayFutureConfirm {
                    Text(confirm.payload.message)
                }
            }
        }
    }

    private func performAddSessionTransfer(equipmentId: UUID, allowFutureStartToday: Bool) {
        addErrorMessage = nil
        guard structRequiresLiveCustody, let concreteEnd = structEndMinute else {
            addErrorMessage = "Không thể chuyển máy đang sử dụng khi phiên đã kết thúc hoặc thuộc ngày cũ. Hãy chọn mã máy trực tiếp."
            return
        }
        let startDate = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(structStartMinute * 60))
        switch store.transferActiveEquipmentResult(
            equipmentId: equipmentId,
            toWorkerId: worker.id,
            siteId: structSiteId ?? effectiveSiteScopeId,
            shift: structShift,
            scheduledEndMinute: concreteEnd,
            startTime: startDate,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        ) {
        case .success:
            DSHaptics.success()
            showAddSession = false
            syncQuickTextAfterLocalChange()
        case .failure(let error):
            addErrorMessage = error.localizedDescription
        }
    }

    private func addSessionIntentFingerprint() -> String {
        let win = structShiftWindow
        return "\(workDate.isoString)|\(structShift.rawValue)|\(win.startMinute)-\(win.endMinute)|\(structStartMinute)|\(structEndMinute.map(String.init) ?? "active")|\(structEquipmentId?.uuidString ?? "none")"
    }

    private func quickTextIntentFingerprint() -> String {
        "\(workDate.isoString)|\(quickText)|\(quickEquipmentId?.uuidString ?? "none")|\(quickSiteId?.uuidString ?? "none")"
    }

    private func handleAddSessionSaveTap() {
        guard !isSubmittingDayAction else { return }
        addErrorMessage = nil
        if let err = structAddValidationError {
            addErrorMessage = err
            return
        }
        let liveNow = MinuteFormatter.minuteOfDay(from: Date())
        let validRange = structEndMinute.map { $0 > structStartMinute } ?? true
        if isToday && structStartMinute > liveNow && validRange {
            let schedEnd: Int? = (structEndMinute != nil && structEndMinute! > liveNow) ? structEndMinute : nil
            let msg = FutureStartConfirmationCopy.buildMessage(
                entries: [.init(workerName: worker.fullName, startMinute: structStartMinute, scheduledEndMinute: schedEnd)],
                nowMinute: liveNow,
                isEditing: false
            )
            pendingDayFutureConfirm = (
                mode: "add",
                payload: FutureStartConfirmPayload(
                    message: msg,
                    confirmTitle: "Vẫn thêm",
                    reviewedFingerprint: addSessionIntentFingerprint(),
                    affectedWorkerIds: [worker.id]
                )
            )
            return
        }
        saveNewSessionImmediately(allowFutureStartToday: false)
    }

    private func handleQuickTextSaveTap() {
        guard !isSubmittingDayAction else { return }
        quickTextErrorMessage = nil
        guard quickParsePreview.errors.isEmpty, !isQuickTextBaselineStale else { return }
        let liveNow = MinuteFormatter.minuteOfDay(from: Date())
        if isToday {
            for token in quickParsePreview.tokens where !token.isExplicitIncompleteMarker {
                guard let st = token.startMinute, st > liveNow else { continue }
                let isOpenOrScheduledRange = token.isStartOnlyOpen || (token.endMinute.map { $0 > st && $0 <= 23 * 60 + 55 } ?? false)
                guard isOpenOrScheduledRange else { continue }
                let unchanged = orderedSessions.contains { $0.state == .active && $0.startMinute == st && $0.endMinute == nil && $0.scheduledEndMinute == token.endMinute }
                if !unchanged {
                    let schedEnd: Int? = (token.endMinute != nil && token.endMinute! > liveNow) ? token.endMinute : nil
                    let msg = FutureStartConfirmationCopy.buildMessage(
                        entries: [.init(workerName: worker.fullName, startMinute: st, scheduledEndMinute: schedEnd)],
                        nowMinute: liveNow,
                        isEditing: true
                    )
                    pendingDayFutureConfirm = (
                        mode: "quick",
                        payload: FutureStartConfirmPayload(
                            message: msg,
                            confirmTitle: "Vẫn lưu",
                            reviewedFingerprint: quickTextIntentFingerprint(),
                            affectedWorkerIds: [worker.id]
                        )
                    )
                    return
                }
            }
        }
        saveQuickTextImmediately(allowFutureStartToday: false)
    }

    private func saveNewSessionImmediately(allowFutureStartToday: Bool = false) {
        guard !isSubmittingDayAction else { return }
        isSubmittingDayAction = true
        defer { isSubmittingDayAction = false }
        addErrorMessage = nil
        if let err = structAddValidationError {
            addErrorMessage = err
            return
        }
        guard let concreteEnd = structEndMinute else {
            addErrorMessage = "Phiên \(structShift.displayNameVietnamese) phải có giờ ra trong khung \(structShiftWindow.formattedRangeVietnamese)."
            return
        }
        let result: Result<Void, Error>
        switch store.upsertStructuredSessionResult(
            sessionId: nil,
            workerId: worker.id,
            workDate: workDate,
            startMinute: structStartMinute,
            endMinute: concreteEnd,
            crossesMidnight: false,
            shift: structShift,
            updateShift: true,
            equipmentId: structEquipmentId,
            siteId: structSiteId,
            requireEquipmentForNewActive: true,
            allowEquipmentTimeOverlap: true,
            allowFutureStartToday: allowFutureStartToday
        ) {
        case .success: result = .success(())
        case .failure(let err):
            if case let DomainError.equipmentOccupied(code, holder) = err, let eqId = structEquipmentId, structRequiresLiveCustody {
                addSessionTransferInfo = (eqId, code, holder, allowFutureStartToday)
                return
            }
            result = .failure(err)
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
        guard !isSubmittingDayAction else { return }
        isSubmittingDayAction = true
        defer { isSubmittingDayAction = false }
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
    @State private var showEquipmentPicker = false
    @State private var pendingFutureStartConfirm: FutureStartConfirmPayload? = nil
    @State private var isSubmitting = false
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
        let validRange = endMinute.map { $0 > startMinute } ?? true
        guard isToday, startMinute > nowMinute, validRange else { return nil }
        if session.state == .completed && endMinute != nil { return nil }
        if session.state == .active && session.startMinute == startMinute {
            return nil
        }
        return (startMinute, nowMinute)
    }

    private var isFixedShiftBound: Bool {
        session.shift != nil
            && session.shiftWindowStartMinute != nil
            && session.shiftWindowEndMinute != nil
    }

    private var boundWindow: ShiftTimeRange? {
        guard isFixedShiftBound,
              let wStart = session.shiftWindowStartMinute,
              let wEnd = session.shiftWindowEndMinute else { return nil }
        return ShiftTimeRange(startMinute: wStart, endMinute: wEnd)
    }

    private var editValidationError: String? {
        if session.workDate > .today() {
            return "Không thể chấm công cho ngày trong tương lai."
        }
        if let shift = session.shift, let win = boundWindow {
            if let boundErr = ShiftEngine.validateShiftBounds(
                startMinute: startMinute,
                endMinute: endMinute,
                shift: shift,
                window: win,
                requireConcreteEnd: true
            ) {
                return boundErr
            }
        }
        if let end = endMinute {
            if end <= startMinute {
                return "Giờ ra phải sau giờ vào."
            }
            if end > 23 * 60 + 55 {
                return "Giờ ra muộn nhất là 23h55 trong ngày."
            }
            if isToday && end > nowMinute && session.state == .completed {
                return "Không thể ghi nhận giờ ra tương lai trên phiên đã hoàn tất."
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

                Section("Phiên làm việc · \(worker.displayNameWithBirthYear)") {
                    LabeledContent("Ngày", value: session.workDate.displayDDMMYYYY)
                    if let sh = session.shift {
                        LabeledContent(
                            "Ca làm",
                            value: boundWindow.map { "\(sh.displayNameVietnamese) (\($0.formattedRangeVietnamese))" } ?? sh.displayNameVietnamese
                        )
                    }

                    DSTimeMinuteDropdown(
                        title: "Giờ vào",
                        minute: $startMinute,
                        minMinute: boundWindow?.startMinute ?? 0,
                        maxMinute: boundWindow.map { max($0.startMinute, $0.endMinute - 5) } ?? (23 * 60 + 55),
                        blockedIntervals: effectiveBlockedIntervals,
                        onUserChanged: {
                            localErrorMessage = nil
                        }
                    )

                    DSEndTimeDropdown(
                        title: "Giờ ra",
                        endMinute: $endMinute,
                        startMinute: max(boundWindow?.startMinute ?? 0, startMinute),
                        maxMinute: boundWindow?.endMinute ?? (23 * 60 + 55),
                        blockedIntervals: effectiveBlockedIntervals,
                        allowActiveOption: !isFixedShiftBound && !effectiveBlockedIntervals.contains(where: { $0.isActive }),
                        defaultConcreteMinute: boundWindow?.endMinute ?? (isToday ? MinuteFormatter.safeSuggestedCheckoutMinute(fromMinute: nowMinute, startMinute: startMinute, maxAllowedMinute: 23 * 60 + 55) : nil),
                        onUserChanged: {
                            localErrorMessage = nil
                        }
                    )

                    if isToday, let end = endMinute, end > nowMinute, session.state == .active {
                        HStack(spacing: 6) {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DSColor.primaryText)
                            Text("Sẽ đặt lịch tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(end)) (vẫn đang làm & giữ máy đến giờ hẹn).")
                                .font(.caption)
                                .foregroundStyle(DSColor.inkSecondary)
                        }
                    }

                    if !isFixedShiftBound, session.state == .active, let existingSched = session.scheduledEndMinute, onDraftCommit == nil {
                        Button(role: .destructive) {
                            switch store.cancelScheduledCheckoutResult(sessionId: session.id) {
                            case .success:
                                endMinute = nil
                                onSaved()
                                dismiss()
                            case .failure(let error):
                                localErrorMessage = error.localizedDescription
                            }
                        } label: {
                            Label("Hủy lịch tự ra ca (\(MinuteFormatter.formatWallClockVietnamese(existingSched)))", systemImage: "calendar.badge.minus")
                                .font(.subheadline.weight(.medium))
                        }
                    }
                }

                Section("Mã máy & Site của riêng phiên này") {
                    Button {
                        DSHaptics.selection()
                        if !ShiftEngine.staleActiveSessions(in: store.db).isEmpty {
                            _ = store.reconcileStaleSessionsIfNeeded()
                        }
                        showEquipmentPicker = true
                    } label: {
                        HStack(spacing: 8) {
                            Label("Mã máy", systemImage: "camera.fill")
                                .foregroundStyle(DSColor.inkPrimary)
                            Spacer()
                            let chosenCode = equipmentId.flatMap { store.equipment(by: $0)?.code }
                            Text(chosenCode ?? "Chọn hoặc tạo mã máy")
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(chosenCode != nil ? DSColor.primaryText : DSColor.inkMuted)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(DSColor.inkMuted)
                        }
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Chọn mã máy cho phiên này")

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
            .sheet(isPresented: $showEquipmentPicker) {
                let effectiveTargetSiteId = siteId ?? session.siteId ?? worker.siteId ?? store.resolvedDefaultSiteId
                let siteEq = store.db.equipment.filter { eq in
                    effectiveTargetSiteId == nil || eq.siteId == effectiveTargetSiteId
                }
                let avail = AttendanceService.equipmentAvailability(in: store.db, siteId: effectiveTargetSiteId)
                // Exclude the current session itself so its own active equipment shows as "Đang chọn", not "Đang bận"
                let occupiedMap: [UUID: (holderName: String, sessionId: UUID)] = Dictionary(
                    uniqueKeysWithValues: avail.occupied
                        .filter { $0.session.id != session.id }
                        .map { ($0.equipment.id, ($0.holder.fullName, $0.session.id)) }
                )
                let isEditingActiveSession = (endMinute == nil && isToday) || (session.state == .active && isToday && endMinute.map { $0 > nowMinute } == true)
                DSEquipmentQuickPickerSheet(
                    workerName: worker.fullName,
                    currentWorkerId: worker.id,
                    currentEquipmentId: equipmentId,
                    siteEquipment: siteEq,
                    occupiedTodayByEquipmentId: occupiedMap,
                    allowTransferOccupied: false,
                    allowSelectingOccupied: !isEditingActiveSession,
                    onSelect: { chosenId in
                        equipmentId = chosenId
                        localErrorMessage = nil
                    },
                    onCreateOrRestoreCode: { rawCode in
                        store.findOrCreateEquipmentResult(code: rawCode, siteId: effectiveTargetSiteId)
                    }
                )
            }
            .onAppear {
                // Preserve exact untouched timestamps (e.g. 08:03, 10:08, 10:17) verbatim!
                startMinute = session.startMinute ?? 7 * 60 + 30
                if initialForceCompleted {
                    if let existingEnd = session.endMinute {
                        endMinute = existingEnd
                    } else if isToday {
                        endMinute = MinuteFormatter.safeSuggestedCheckoutMinute(
                            fromMinute: nowMinute,
                            startMinute: startMinute,
                            maxAllowedMinute: 23 * 60 + 55
                        )
                    } else {
                        endMinute = min(startMinute + 60, 23 * 60 + 55)
                    }
                } else if session.state == .active {
                    endMinute = session.scheduledEndMinute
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
                        handleSaveEditTap()
                    }
                    .fontWeight(.semibold)
                    .disabled(editValidationError != nil || isSubmitting)
                }
            }
            .alert("Giờ vào lớn hơn giờ hiện tại", isPresented: Binding(
                get: { pendingFutureStartConfirm != nil },
                set: { if !$0 { pendingFutureStartConfirm = nil } }
            )) {
                Button(pendingFutureStartConfirm?.confirmTitle ?? "Vẫn lưu") {
                    guard let confirm = pendingFutureStartConfirm else { return }
                    pendingFutureStartConfirm = nil
                    guard !isSubmitting else { return }
                    guard editIntentFingerprint() == confirm.reviewedFingerprint else {
                        handleSaveEditTap()
                        return
                    }
                    saveEdit(allowFutureStartToday: true)
                }
                Button("Quay lại sửa giờ", role: .cancel) {
                    pendingFutureStartConfirm = nil
                }
            } message: {
                if let confirm = pendingFutureStartConfirm {
                    Text(confirm.message)
                }
            }
        }
    }

    private func editIntentFingerprint() -> String {
        "\(session.id.uuidString)|\(startMinute)|\(endMinute.map(String.init) ?? "active")|\(equipmentId?.uuidString ?? "none")|\(siteId?.uuidString ?? "none")"
    }

    private func handleSaveEditTap() {
        guard !isSubmitting else { return }
        localErrorMessage = nil
        if let err = editValidationError {
            localErrorMessage = err
            return
        }
        let liveNow = MinuteFormatter.minuteOfDay(from: Date())
        let validRange = endMinute.map { $0 > startMinute } ?? true
        let needsFutureConfirm = isToday
            && startMinute > liveNow
            && validRange
            && !(session.state == .completed && endMinute != nil)
            && !(session.state == .active && session.startMinute == startMinute)
        if needsFutureConfirm {
            let schedEnd: Int? = (endMinute != nil && endMinute! > liveNow) ? endMinute : nil
            let msg = FutureStartConfirmationCopy.buildMessage(
                entries: [.init(workerName: worker.fullName, startMinute: startMinute, scheduledEndMinute: schedEnd)],
                nowMinute: liveNow,
                isEditing: true
            )
            pendingFutureStartConfirm = FutureStartConfirmPayload(
                message: msg,
                confirmTitle: "Vẫn lưu",
                reviewedFingerprint: editIntentFingerprint(),
                affectedWorkerIds: [worker.id]
            )
            return
        }
        saveEdit(allowFutureStartToday: false)
    }

    private func saveEdit(allowFutureStartToday: Bool = false) {
        guard !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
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
