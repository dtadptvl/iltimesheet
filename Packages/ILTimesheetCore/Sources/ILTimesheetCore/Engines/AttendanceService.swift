import Foundation

public enum DomainError: LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case workerNotFound(UUID)
    case equipmentNotFound(UUID)
    case sessionNotFound(UUID)
    case paymentNotFound(UUID)
    case equipmentOccupied(equipmentCode: String, holderName: String)
    case overlappingSession(existingRange: String)
    case activeSessionAlreadyExists(workerName: String)
    case duplicatePaymentBlocked(String)
    case noActiveSessionToClose

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): return msg
        case .workerNotFound: return "Không tìm thấy nhân công."
        case .equipmentNotFound: return "Không tìm thấy mã máy."
        case .sessionNotFound: return "Không tìm thấy phiên chấm công."
        case .paymentNotFound: return "Không tìm thấy bản ghi thanh toán."
        case .equipmentOccupied(let code, let holder):
            return "Mã máy \(code) hiện đang được \(holder) giữ. Hãy thu hồi máy trước khi gán cho người khác."
        case .overlappingSession(let existing):
            return "Phiên làm việc bị chồng lấn với phiên đã có (\(existing))."
        case .activeSessionAlreadyExists(let name):
            return "\(name) đang có phiên làm việc chưa kết thúc."
        case .duplicatePaymentBlocked(let reason):
            return reason
        case .noActiveSessionToClose:
            return "Không có phiên đang làm việc để kết thúc."
        }
    }
}

public struct WorkerCreationResult: Sendable, Equatable {
    public let worker: Worker
    public let duplicateWarnings: [Worker]
}

public struct BulkOperationResult: Sendable, Equatable {
    public let succeededWorkerIds: [UUID]
    public let failures: [(workerId: UUID, message: String)]

    public static func == (lhs: BulkOperationResult, rhs: BulkOperationResult) -> Bool {
        lhs.succeededWorkerIds == rhs.succeededWorkerIds &&
        lhs.failures.count == rhs.failures.count &&
        zip(lhs.failures, rhs.failures).allSatisfy { $0.workerId == $1.workerId && $0.message == $1.message }
    }
}

/// Pure domain state coordinator operating on `DatabaseSnapshot`.
/// Records audit events and pending sync mutations on every write.
public enum AttendanceService {
    // MARK: - Workers

    @discardableResult
    public static func createWorker(
        in db: inout DatabaseSnapshot,
        fullName: String,
        birthYear: Int?,
        notes: String = "",
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkerCreationResult {
        let trimmed = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput("Họ và tên không được để trống.")
        }
        if let birthYear, !(1920...2025).contains(birthYear) {
            throw DomainError.invalidInput("Năm sinh không hợp lệ (\(birthYear)).")
        }

        let duplicates = VietnameseSearch.potentialDuplicates(
            fullName: trimmed,
            birthYear: birthYear,
            in: db.workers
        )

        let worker = Worker(
            fullName: trimmed,
            birthYear: birthYear,
            notes: notes,
            isActive: true,
            lastUsedAt: now,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.workers.append(worker)
        recordMutation(in: &db, entity: .worker, entityId: worker.id, baseRevision: 0, now: now, workerId: worker.id)
        recordAudit(
            in: &db,
            entityType: "worker",
            entityId: worker.id.uuidString,
            action: "create",
            now: now,
            source: source,
            summary: "Thêm nhân công \(worker.displayNameWithBirthYear)",
            before: Optional<Worker>.none,
            after: worker
        )
        return WorkerCreationResult(worker: worker, duplicateWarnings: duplicates)
    }

    public static func updateWorker(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        fullName: String,
        birthYear: Int?,
        notes: String,
        isActive: Bool,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Worker {
        guard let idx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        let trimmed = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput("Họ và tên không được để trống.")
        }
        if let birthYear, !(1920...2025).contains(birthYear) {
            throw DomainError.invalidInput("Năm sinh không hợp lệ (\(birthYear)).")
        }

        let before = db.workers[idx]
        var updated = before
        updated.fullName = trimmed
        updated.birthYear = birthYear
        updated.notes = notes
        updated.isActive = isActive
        updated.updatedAt = now
        updated.revision += 1
        db.workers[idx] = updated

        recordMutation(in: &db, entity: .worker, entityId: updated.id, baseRevision: before.revision, now: now, workerId: updated.id)
        recordAudit(
            in: &db,
            entityType: "worker",
            entityId: updated.id.uuidString,
            action: "update",
            now: now,
            source: source,
            summary: "Cập nhật nhân công \(updated.displayNameWithBirthYear)",
            before: before,
            after: updated
        )
        return updated
    }

    // MARK: - Equipment & Work Sites (Auto-Save & Deduplicate)

    @discardableResult
    public static func findOrCreateEquipment(
        in db: inout DatabaseSnapshot,
        code: String,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Equipment {
        let normalized = Equipment.normalize(code)
        guard !normalized.isEmpty else {
            throw DomainError.invalidInput("Mã máy không được để trống.")
        }
        if let idx = db.equipment.firstIndex(where: { !$0.isDeleted && $0.normalizedCode == normalized }) {
            db.equipment[idx].lastUsedAt = now
            db.equipment[idx].isActive = true
            return db.equipment[idx]
        }

        let eq = Equipment(
            code: code.trimmingCharacters(in: .whitespacesAndNewlines),
            isActive: true,
            lastUsedAt: now,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.equipment.append(eq)
        recordMutation(in: &db, entity: .equipment, entityId: eq.id, baseRevision: 0, now: now)
        recordAudit(
            in: &db,
            entityType: "equipment",
            entityId: eq.id.uuidString,
            action: "create",
            now: now,
            source: source,
            summary: "Thêm mã máy \(eq.code)",
            before: Optional<Equipment>.none,
            after: eq
        )
        return eq
    }

    @discardableResult
    public static func findOrCreateSite(
        in db: inout DatabaseSnapshot,
        name: String,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkSite {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = VietnameseSearch.fold(trimmed)
        guard !normalized.isEmpty else {
            throw DomainError.invalidInput("Tên khu vực / công trình không được để trống.")
        }
        if let idx = db.sites.firstIndex(where: { !$0.isDeleted && $0.normalizedName == normalized }) {
            db.sites[idx].lastUsedAt = now
            db.sites[idx].isActive = true
            return db.sites[idx]
        }

        let site = WorkSite(
            name: trimmed,
            isActive: true,
            lastUsedAt: now,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.sites.append(site)
        recordMutation(in: &db, entity: .workSite, entityId: site.id, baseRevision: 0, now: now)
        recordAudit(
            in: &db,
            entityType: "site",
            entityId: site.id.uuidString,
            action: "create",
            now: now,
            source: source,
            summary: "Thêm công trình \(site.name)",
            before: Optional<WorkSite>.none,
            after: site
        )
        return site
    }

    // MARK: - Equipment Custody & Conflict Prevention

    public static func activeAssignment(forEquipment equipmentId: UUID, in db: DatabaseSnapshot) -> EquipmentAssignment? {
        db.equipmentAssignments.first { $0.isActiveCustody && $0.equipmentId == equipmentId }
    }

    public static func activeAssignments(forWorker workerId: UUID, in db: DatabaseSnapshot) -> [EquipmentAssignment] {
        db.equipmentAssignments.filter { $0.isActiveCustody && $0.workerId == workerId }
    }

    public static func equipmentAvailability(in db: DatabaseSnapshot) -> (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, assignment: EquipmentAssignment)]) {
        let workersById = Dictionary(uniqueKeysWithValues: db.workers.map { ($0.id, $0) })
        let activeByEq = Dictionary(
            db.equipmentAssignments.filter(\.isActiveCustody).map { ($0.equipmentId, $0) },
            uniquingKeysWith: { first, second in first.assignedAt >= second.assignedAt ? first : second }
        )

        var available: [Equipment] = []
        var occupied: [(Equipment, Worker, EquipmentAssignment)] = []

        for eq in db.equipment where !eq.isDeleted && eq.isActive {
            if let assignment = activeByEq[eq.id], let holder = workersById[assignment.workerId] {
                occupied.append((eq, holder, assignment))
            } else {
                available.append(eq)
            }
        }
        return (available, occupied)
    }

    /// Assigns equipment to a worker. Prevents conflicting active assignments to another worker.
    /// If `returnPreviousEquipment` is true, any other equipment currently held by the same worker is returned first.
    @discardableResult
    public static func assignEquipment(
        in db: inout DatabaseSnapshot,
        equipmentId: UUID,
        to workerId: UUID,
        workDate: WorkDate = .today(),
        siteId: UUID? = nil,
        returnPreviousEquipment: Bool = true,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> EquipmentAssignment {
        guard let eqIdx = db.equipment.firstIndex(where: { $0.id == equipmentId && !$0.isDeleted }) else {
            throw DomainError.equipmentNotFound(equipmentId)
        }
        guard db.workers.contains(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }

        // Check active custody conflict
        if let existing = activeAssignment(forEquipment: equipmentId, in: db) {
            if existing.workerId == workerId {
                // Worker already holds this equipment (e.g., resuming after a break)
                return existing
            }
            let holderName = db.workers.first(where: { $0.id == existing.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
            throw DomainError.equipmentOccupied(equipmentCode: db.equipment[eqIdx].code, holderName: holderName)
        }

        if returnPreviousEquipment {
            for idx in db.equipmentAssignments.indices {
                if db.equipmentAssignments[idx].isActiveCustody &&
                    db.equipmentAssignments[idx].workerId == workerId &&
                    db.equipmentAssignments[idx].equipmentId != equipmentId {
                    let prev = db.equipmentAssignments[idx]
                    db.equipmentAssignments[idx].returnedAt = now
                    db.equipmentAssignments[idx].updatedAt = now
                    db.equipmentAssignments[idx].revision += 1
                    recordMutation(in: &db, entity: .equipmentAssignment, entityId: prev.id, baseRevision: prev.revision, now: now, workDate: prev.workDate, workerId: workerId)
                }
            }
        }

        let assignment = EquipmentAssignment(
            equipmentId: equipmentId,
            workerId: workerId,
            workDate: workDate,
            assignedAt: now,
            returnedAt: nil,
            siteId: siteId,
            updatedAt: now,
            revision: 1
        )
        db.equipmentAssignments.append(assignment)
        db.equipment[eqIdx].lastUsedAt = now
        recordMutation(in: &db, entity: .equipmentAssignment, entityId: assignment.id, baseRevision: 0, now: now, workDate: workDate, workerId: workerId)
        recordAudit(
            in: &db,
            entityType: "equipment_assignment",
            entityId: assignment.id.uuidString,
            action: "assign",
            now: now,
            source: source,
            summary: "Gán mã máy \(db.equipment[eqIdx].code)",
            before: Optional<EquipmentAssignment>.none,
            after: assignment
        )
        return assignment
    }

    public static func returnEquipment(
        in db: inout DatabaseSnapshot,
        equipmentId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) {
        for idx in db.equipmentAssignments.indices {
            if db.equipmentAssignments[idx].isActiveCustody && db.equipmentAssignments[idx].equipmentId == equipmentId {
                let before = db.equipmentAssignments[idx]
                db.equipmentAssignments[idx].returnedAt = now
                db.equipmentAssignments[idx].updatedAt = now
                db.equipmentAssignments[idx].revision += 1
                let after = db.equipmentAssignments[idx]
                recordMutation(in: &db, entity: .equipmentAssignment, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.workDate, workerId: after.workerId)
                recordAudit(
                    in: &db,
                    entityType: "equipment_assignment",
                    entityId: after.id.uuidString,
                    action: "return",
                    now: now,
                    source: source,
                    summary: "Thu hồi mã máy",
                    before: before,
                    after: after
                )
            }
        }
    }

    /// Returns the most recently used equipment IDs for a specific worker.
    public static func preferredEquipmentIds(for workerId: UUID, in db: DatabaseSnapshot) -> [UUID] {
        var ordered: [UUID] = []
        // First any currently held equipment
        for a in activeAssignments(forWorker: workerId, in: db) {
            if !ordered.contains(a.equipmentId) { ordered.append(a.equipmentId) }
        }
        // Then recent sessions
        let recent = db.sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.equipmentId != nil }
            .sorted { $0.updatedAt > $1.updatedAt }
        for s in recent {
            if let eq = s.equipmentId, !ordered.contains(eq) {
                ordered.append(eq)
            }
        }
        return ordered
    }

    // MARK: - Real-time Attendance

    @discardableResult
    public static func startRealTimeSession(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        notes: String = "",
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> AttendanceSession {
        guard let workerIdx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        let worker = db.workers[workerIdx]

        // Prevent starting a second active session simultaneously
        if db.sessions.contains(where: { !$0.isDeleted && $0.workerId == workerId && $0.state == .active }) {
            throw DomainError.activeSessionAlreadyExists(workerName: worker.displayNameWithBirthYear)
        }

        let workDate = WorkDate(date: now)
        let startMinute = MinuteFormatter.minuteOfDay(from: now)

        // Check overlap with already-completed sessions on the same day
        let todayCompleted = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate && $0.state == .completed }
        if let conflicting = todayCompleted.first(where: { s in
            guard let st = s.startMinute, let en = s.endMinute else { return false }
            return startMinute >= st && startMinute < en
        }) {
            throw DomainError.overlappingSession(existingRange: conflicting.formattedRangeVietnamese)
        }

        // Resolve equipment: use explicit equipmentId, or retain currently held equipment if none passed
        let effectiveEquipmentId = equipmentId ?? activeAssignments(forWorker: workerId, in: db).first?.equipmentId
        if let eqId = effectiveEquipmentId {
            _ = try assignEquipment(
                in: &db,
                equipmentId: eqId,
                to: workerId,
                workDate: workDate,
                siteId: siteId,
                returnPreviousEquipment: true,
                now: now,
                source: source
            )
        }

        if let siteId, let siteIdx = db.sites.firstIndex(where: { $0.id == siteId }) {
            db.sites[siteIdx].lastUsedAt = now
        }
        db.workers[workerIdx].lastUsedAt = now

        let session = AttendanceSession(
            workerId: workerId,
            workDate: workDate,
            startMinute: startMinute,
            endMinute: nil,
            state: .active,
            equipmentId: effectiveEquipmentId,
            siteId: siteId,
            source: source,
            notes: notes,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.sessions.append(session)
        recordMutation(in: &db, entity: .session, entityId: session.id, baseRevision: 0, now: now, workDate: workDate, workerId: workerId)
        recordAudit(
            in: &db,
            entityType: "session",
            entityId: session.id.uuidString,
            action: "check_in",
            now: now,
            source: source,
            summary: "Bắt đầu làm \(worker.displayNameWithBirthYear) lúc \(MinuteFormatter.formatClockVietnamese(startMinute))",
            before: Optional<AttendanceSession>.none,
            after: session
        )
        return session
    }

    /// Ends an active session using `now`.
    /// - If `returnEquipment` is false (default for breaks), the worker retains custody of their equipment!
    /// - If the session crosses midnight in `Asia/Ho_Chi_Minh`, automatically splits at `24:00` into linked day-bounded sessions.
    @discardableResult
    public static func endRealTimeSession(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        returnEquipment shouldReturnEquipment: Bool = false,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> [AttendanceSession] {
        guard let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted && $0.state == .active }) else {
            throw DomainError.noActiveSessionToClose
        }

        let before = db.sessions[idx]
        guard let startMinute = before.startMinute else {
            throw DomainError.invalidInput("Phiên đang hoạt động thiếu giờ bắt đầu.")
        }

        let endDate = WorkDate(date: now)
        let endMinute = MinuteFormatter.minuteOfDay(from: now)

        var resultingSessions: [AttendanceSession] = []

        if endDate == before.workDate {
            // Same calendar day
            guard endMinute > startMinute else {
                throw DomainError.invalidInput("Thời gian kết thúc phải lớn hơn thời gian bắt đầu (ít nhất 1 phút).")
            }
            let sameDay = db.sessions.filter { !$0.isDeleted && $0.workerId == before.workerId && $0.workDate == before.workDate }
            if let overlap = SessionTextParser.findOverlap(
                startMinute: startMinute,
                endMinute: endMinute,
                existingSessions: sameDay,
                excludingSessionId: before.id
            ) {
                throw DomainError.overlappingSession(existingRange: overlap.formattedRangeVietnamese)
            }

            var updated = before
            updated.endMinute = endMinute
            updated.state = .completed
            updated.updatedAt = now
            updated.revision += 1
            db.sessions[idx] = updated
            resultingSessions.append(updated)

            recordMutation(in: &db, entity: .session, entityId: updated.id, baseRevision: before.revision, now: now, workDate: updated.workDate, workerId: updated.workerId)
            recordAudit(
                in: &db,
                entityType: "session",
                entityId: updated.id.uuidString,
                action: "check_out",
                now: now,
                source: source,
                summary: "Kết thúc phiên \(updated.formattedRangeVietnamese)",
                before: before,
                after: updated
            )
        } else if endDate > before.workDate {
            // Midnight crossing: split cleanly at 24:00 across calendar days in Asia/Ho_Chi_Minh
            let splitGroupId = UUID()
            var firstDay = before
            firstDay.endMinute = 1440
            firstDay.state = .completed
            firstDay.splitGroupId = splitGroupId
            firstDay.updatedAt = now
            firstDay.revision += 1
            db.sessions[idx] = firstDay
            resultingSessions.append(firstDay)
            recordMutation(in: &db, entity: .session, entityId: firstDay.id, baseRevision: before.revision, now: now, workDate: firstDay.workDate, workerId: firstDay.workerId)

            var cursor = before.workDate.addingDays(1)
            while cursor < endDate {
                let fullDay = AttendanceSession(
                    workerId: before.workerId,
                    workDate: cursor,
                    startMinute: 0,
                    endMinute: 1440,
                    state: .completed,
                    equipmentId: before.equipmentId,
                    siteId: before.siteId,
                    splitGroupId: splitGroupId,
                    source: source,
                    notes: before.notes,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(fullDay)
                resultingSessions.append(fullDay)
                recordMutation(in: &db, entity: .session, entityId: fullDay.id, baseRevision: 0, now: now, workDate: cursor, workerId: before.workerId)
                cursor = cursor.addingDays(1)
            }

            if endMinute > 0 {
                let lastDay = AttendanceSession(
                    workerId: before.workerId,
                    workDate: endDate,
                    startMinute: 0,
                    endMinute: endMinute,
                    state: .completed,
                    equipmentId: before.equipmentId,
                    siteId: before.siteId,
                    splitGroupId: splitGroupId,
                    source: source,
                    notes: before.notes,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(lastDay)
                resultingSessions.append(lastDay)
                recordMutation(in: &db, entity: .session, entityId: lastDay.id, baseRevision: 0, now: now, workDate: endDate, workerId: before.workerId)
            }

            recordAudit(
                in: &db,
                entityType: "session",
                entityId: firstDay.id.uuidString,
                action: "check_out_midnight_split",
                now: now,
                source: source,
                summary: "Kết thúc phiên qua đêm (tách ngày tại 24h00)",
                before: before,
                after: firstDay
            )
        } else {
            throw DomainError.invalidInput("Thời gian kết thúc không được trước ngày bắt đầu.")
        }

        if shouldReturnEquipment, let eqId = before.equipmentId {
            returnEquipment(in: &db, equipmentId: eqId, now: now, source: source)
        }

        return resultingSessions
    }

    public static func bulkCheckIn(
        in db: inout DatabaseSnapshot,
        workerIds: [UUID],
        siteId: UUID? = nil,
        equipmentByWorker: [UUID: UUID] = [:],
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> BulkOperationResult {
        var succeeded: [UUID] = []
        var failures: [(UUID, String)] = []

        for workerId in workerIds {
            do {
                _ = try startRealTimeSession(
                    in: &db,
                    workerId: workerId,
                    equipmentId: equipmentByWorker[workerId],
                    siteId: siteId,
                    now: now,
                    source: source
                )
                succeeded.append(workerId)
            } catch {
                failures.append((workerId, error.localizedDescription))
            }
        }
        return BulkOperationResult(succeededWorkerIds: succeeded, failures: failures)
    }

    public static func bulkCheckOut(
        in db: inout DatabaseSnapshot,
        workerIds: [UUID],
        returnEquipment: Bool = false,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> BulkOperationResult {
        var succeeded: [UUID] = []
        var failures: [(UUID, String)] = []

        for workerId in workerIds {
            guard let activeSession = db.sessions.first(where: { !$0.isDeleted && $0.workerId == workerId && $0.state == .active }) else {
                failures.append((workerId, DomainError.noActiveSessionToClose.localizedDescription))
                continue
            }
            do {
                _ = try endRealTimeSession(
                    in: &db,
                    sessionId: activeSession.id,
                    returnEquipment: returnEquipment,
                    now: now,
                    source: source
                )
                succeeded.append(workerId)
            } catch {
                failures.append((workerId, error.localizedDescription))
            }
        }
        return BulkOperationResult(succeededWorkerIds: succeeded, failures: failures)
    }

    // MARK: - Manual Attendance (Text & Structured)

    /// Replaces a worker's sessions for a specific calendar date from flexible text input
    /// (e.g. "6h-9h30, 10h-11h, 11h30-12h15"). Preserves incomplete sessions if `allowIncomplete` is true.
    @discardableResult
    public static func saveDaySessionsFromText(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        workDate: WorkDate,
        text: String,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        allowIncomplete: Bool = false,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> [AttendanceSession] {
        guard let workerIdx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }

        let parsed = SessionTextParser.parse(text)
        if !parsed.errors.isEmpty {
            throw DomainError.invalidInput(parsed.errors.joined(separator: "\n"))
        }
        if !allowIncomplete && parsed.tokens.contains(where: \.isIncomplete) {
            throw DomainError.invalidInput(parsed.warnings.joined(separator: "\n"))
        }

        // Soft-delete existing sessions for this worker & date
        let previousSessions = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate }
        for idx in db.sessions.indices {
            if !db.sessions[idx].isDeleted && db.sessions[idx].workerId == workerId && db.sessions[idx].workDate == workDate {
                let prevRev = db.sessions[idx].revision
                db.sessions[idx].deletedAt = now
                db.sessions[idx].updatedAt = now
                db.sessions[idx].revision += 1
                recordMutation(in: &db, entity: .session, entityId: db.sessions[idx].id, baseRevision: prevRev, now: now, workDate: workDate, workerId: workerId)
            }
        }

        var created: [AttendanceSession] = []
        for token in parsed.tokens {
            if token.isIncomplete {
                let inc = AttendanceSession(
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: token.startMinute,
                    endMinute: token.endMinute,
                    state: .incomplete,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    rawInputText: token.rawText,
                    validationIssue: token.validationIssue,
                    source: source,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(inc)
                created.append(inc)
                recordMutation(in: &db, entity: .session, entityId: inc.id, baseRevision: 0, now: now, workDate: workDate, workerId: workerId)
            } else if token.crossesMidnight, let s = token.startMinute, let e = token.endMinute {
                let groupId = UUID()
                let part1 = AttendanceSession(
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: s,
                    endMinute: 1440,
                    state: .completed,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    splitGroupId: groupId,
                    source: source,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                let nextDay = workDate.addingDays(1)
                let part2 = AttendanceSession(
                    workerId: workerId,
                    workDate: nextDay,
                    startMinute: 0,
                    endMinute: e,
                    state: .completed,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    splitGroupId: groupId,
                    source: source,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                // Validate next-day overlap
                let nextDayExisting = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == nextDay }
                if let overlap = SessionTextParser.findOverlap(startMinute: 0, endMinute: e, existingSessions: nextDayExisting) {
                    throw DomainError.overlappingSession(existingRange: "\(nextDay.displayDDMM): \(overlap.formattedRangeVietnamese)")
                }
                db.sessions.append(part1)
                db.sessions.append(part2)
                created.append(part1)
                created.append(part2)
                recordMutation(in: &db, entity: .session, entityId: part1.id, baseRevision: 0, now: now, workDate: workDate, workerId: workerId)
                recordMutation(in: &db, entity: .session, entityId: part2.id, baseRevision: 0, now: now, workDate: nextDay, workerId: workerId)
            } else if let s = token.startMinute, let e = token.endMinute {
                let session = AttendanceSession(
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: s,
                    endMinute: e,
                    state: .completed,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    source: source,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(session)
                created.append(session)
                recordMutation(in: &db, entity: .session, entityId: session.id, baseRevision: 0, now: now, workDate: workDate, workerId: workerId)
            }
        }

        db.workers[workerIdx].lastUsedAt = now
        if let eqId = equipmentId, let eqIdx = db.equipment.firstIndex(where: { $0.id == eqId }) {
            db.equipment[eqIdx].lastUsedAt = now
        }
        if let siteId, let sIdx = db.sites.firstIndex(where: { $0.id == siteId }) {
            db.sites[sIdx].lastUsedAt = now
        }

        recordAudit(
            in: &db,
            entityType: "day_attendance",
            entityId: "\(workerId.uuidString)|\(workDate.isoString)",
            action: previousSessions.isEmpty ? "create" : "edit",
            now: now,
            source: source,
            summary: "Cập nhật chấm công ngày \(workDate.displayDDMM): \(text.isEmpty ? "(xóa)" : text)",
            before: previousSessions,
            after: created
        )
        return created
    }

    /// Adds or updates a single structured session with strict overlap validation.
    @discardableResult
    public static func upsertStructuredSession(
        in db: inout DatabaseSnapshot,
        sessionId: UUID? = nil,
        workerId: UUID,
        workDate: WorkDate,
        startMinute: Int,
        endMinute: Int,
        crossesMidnight: Bool = false,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        notes: String = "",
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> [AttendanceSession] {
        guard let workerIdx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        guard (0...1439).contains(startMinute) else {
            throw DomainError.invalidInput("Giờ bắt đầu không hợp lệ.")
        }
        if !crossesMidnight {
            guard (1...1440).contains(endMinute), endMinute > startMinute else {
                throw DomainError.invalidInput("Giờ kết thúc phải sau giờ bắt đầu.")
            }
        } else {
            guard (1...1439).contains(endMinute) else {
                throw DomainError.invalidInput("Giờ kết thúc ngày hôm sau không hợp lệ.")
            }
        }

        let effectiveDay1End = crossesMidnight ? 1440 : endMinute
        let sameDay = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate }
        if let overlap = SessionTextParser.findOverlap(
            startMinute: startMinute,
            endMinute: effectiveDay1End,
            existingSessions: sameDay,
            excludingSessionId: sessionId
        ) {
            throw DomainError.overlappingSession(existingRange: overlap.formattedRangeVietnamese)
        }

        if crossesMidnight {
            let nextDay = workDate.addingDays(1)
            let nextDayExisting = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == nextDay }
            if let overlap = SessionTextParser.findOverlap(startMinute: 0, endMinute: endMinute, existingSessions: nextDayExisting) {
                throw DomainError.overlappingSession(existingRange: "\(nextDay.displayDDMM): \(overlap.formattedRangeVietnamese)")
            }
        }

        db.workers[workerIdx].lastUsedAt = now
        if let eqId = equipmentId, let eqIdx = db.equipment.firstIndex(where: { $0.id == eqId }) {
            db.equipment[eqIdx].lastUsedAt = now
        }
        if let siteId, let sIdx = db.sites.firstIndex(where: { $0.id == siteId }) {
            db.sites[sIdx].lastUsedAt = now
        }

        let groupId = crossesMidnight ? UUID() : nil

        if let sessionId, let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted }) {
            let before = db.sessions[idx]
            var updated = before
            updated.workDate = workDate
            updated.startMinute = startMinute
            updated.endMinute = effectiveDay1End
            updated.state = .completed
            updated.equipmentId = equipmentId
            updated.siteId = siteId
            updated.rawInputText = nil
            updated.validationIssue = nil
            updated.splitGroupId = groupId
            updated.notes = notes
            updated.updatedAt = now
            updated.revision += 1
            db.sessions[idx] = updated
            recordMutation(in: &db, entity: .session, entityId: updated.id, baseRevision: before.revision, now: now, workDate: workDate, workerId: workerId)

            var out = [updated]
            if crossesMidnight {
                let nextDay = workDate.addingDays(1)
                let part2 = AttendanceSession(
                    workerId: workerId,
                    workDate: nextDay,
                    startMinute: 0,
                    endMinute: endMinute,
                    state: .completed,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    splitGroupId: groupId,
                    source: source,
                    notes: notes,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(part2)
                out.append(part2)
                recordMutation(in: &db, entity: .session, entityId: part2.id, baseRevision: 0, now: now, workDate: nextDay, workerId: workerId)
            }
            recordAudit(
                in: &db,
                entityType: "session",
                entityId: updated.id.uuidString,
                action: "edit",
                now: now,
                source: source,
                summary: "Chỉnh sửa phiên \(updated.formattedRangeVietnamese)",
                before: before,
                after: updated
            )
            return out
        } else {
            let created = AttendanceSession(
                workerId: workerId,
                workDate: workDate,
                startMinute: startMinute,
                endMinute: effectiveDay1End,
                state: .completed,
                equipmentId: equipmentId,
                siteId: siteId,
                splitGroupId: groupId,
                source: source,
                notes: notes,
                createdAt: now,
                updatedAt: now,
                revision: 1
            )
            db.sessions.append(created)
            recordMutation(in: &db, entity: .session, entityId: created.id, baseRevision: 0, now: now, workDate: workDate, workerId: workerId)

            var out = [created]
            if crossesMidnight {
                let nextDay = workDate.addingDays(1)
                let part2 = AttendanceSession(
                    workerId: workerId,
                    workDate: nextDay,
                    startMinute: 0,
                    endMinute: endMinute,
                    state: .completed,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    splitGroupId: groupId,
                    source: source,
                    notes: notes,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(part2)
                out.append(part2)
                recordMutation(in: &db, entity: .session, entityId: part2.id, baseRevision: 0, now: now, workDate: nextDay, workerId: workerId)
            }
            recordAudit(
                in: &db,
                entityType: "session",
                entityId: created.id.uuidString,
                action: "create",
                now: now,
                source: source,
                summary: "Thêm phiên \(created.formattedRangeVietnamese)",
                before: Optional<AttendanceSession>.none,
                after: created
            )
            return out
        }
    }

    public static func deleteSession(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws {
        guard let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted }) else {
            throw DomainError.sessionNotFound(sessionId)
        }
        let before = db.sessions[idx]
        db.sessions[idx].deletedAt = now
        db.sessions[idx].updatedAt = now
        db.sessions[idx].revision += 1
        let after = db.sessions[idx]
        recordMutation(in: &db, entity: .session, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.workDate, workerId: after.workerId)
        recordAudit(
            in: &db,
            entityType: "session",
            entityId: after.id.uuidString,
            action: "delete",
            now: now,
            source: source,
            summary: "Xóa phiên \(before.formattedRangeVietnamese)",
            before: before,
            after: after
        )
    }

    // MARK: - Payments

    /// Records a weekly payment (full or partial) with duplicate protection.
    /// Historical payments are immutable; post-payment attendance edits create visible adjustments rather than altering paid records.
    @discardableResult
    public static func recordPayment(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        weekStart: WorkDate,
        amountVND: Int,
        note: String = "",
        idempotencyKey: String? = nil,
        allowOverpayment: Bool = false,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> PaymentRecord {
        guard let worker = db.workers.first(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        guard amountVND > 0 else {
            throw DomainError.invalidInput("Số tiền thanh toán phải lớn hơn 0 đ.")
        }
        let monday = weekStart.weekStartMonday()

        // 1. Idempotency key duplicate guard (safe retry / double tap)
        if let key = idempotencyKey, let existing = db.payments.first(where: { $0.idempotencyKey == key && !$0.isVoided }) {
            return existing
        }

        // 2. Short-window identical payment protection (15 seconds)
        if db.payments.contains(where: {
            !$0.isVoided &&
            $0.workerId == workerId &&
            $0.weekStart == monday &&
            $0.amountVND == amountVND &&
            abs(now.timeIntervalSince($0.paidAt)) < 15
        }) {
            throw DomainError.duplicatePaymentBlocked("Đã ghi nhận khoản thanh toán giống hệt trong vài giây vừa qua. Vui lòng kiểm tra lịch sử trả lương.")
        }

        // 3. Guard against accidentally paying an already fully paid week unless explicitly confirmed
        let payroll = PayrollEngine.weeklyPayroll(
            worker: worker,
            weekStart: monday,
            sessions: db.sessions,
            payments: db.payments,
            rules: db.payrollRules
        )
        if !allowOverpayment && payroll.outstandingVND <= 0 {
            throw DomainError.duplicatePaymentBlocked("\(worker.displayNameWithBirthYear) đã được thanh toán đủ cho tuần \(monday.displayDDMM).")
        }
        if !allowOverpayment && amountVND > payroll.outstandingVND {
            throw DomainError.invalidInput("Số tiền thanh toán (\(CurrencyFormatter.formatVND(amountVND))) vượt quá số tiền còn nợ (\(CurrencyFormatter.formatVND(payroll.outstandingVND))).")
        }

        let record = PaymentRecord(
            workerId: workerId,
            weekStart: monday,
            amountVND: amountVND,
            paidAt: now,
            note: note,
            idempotencyKey: idempotencyKey ?? UUID().uuidString,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.payments.append(record)
        recordMutation(in: &db, entity: .payment, entityId: record.id, baseRevision: 0, now: now, workDate: monday, workerId: workerId)
        recordAudit(
            in: &db,
            entityType: "payment",
            entityId: record.id.uuidString,
            action: "pay",
            now: now,
            source: source,
            summary: "Trả lương \(worker.displayNameWithBirthYear) tuần \(monday.displayDDMM): \(CurrencyFormatter.formatVND(amountVND))",
            before: Optional<PaymentRecord>.none,
            after: record
        )
        return record
    }

    public static func bulkPayOutstanding(
        in db: inout DatabaseSnapshot,
        workerIds: [UUID],
        weekStart: WorkDate,
        skipWorkersWithIncompleteAttendance: Bool = true,
        note: String = "Trả lương hàng loạt",
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> BulkOperationResult {
        let monday = weekStart.weekStartMonday()
        var succeeded: [UUID] = []
        var failures: [(UUID, String)] = []

        for workerId in workerIds {
            guard let worker = db.workers.first(where: { $0.id == workerId && !$0.isDeleted }) else {
                failures.append((workerId, "Không tìm thấy nhân công."))
                continue
            }
            let payroll = PayrollEngine.weeklyPayroll(
                worker: worker,
                weekStart: monday,
                sessions: db.sessions,
                payments: db.payments,
                rules: db.payrollRules
            )
            if skipWorkersWithIncompleteAttendance && payroll.hasIncompleteAttendance {
                failures.append((workerId, "\(worker.displayNameWithBirthYear) có ngày chấm công chưa hoàn chỉnh."))
                continue
            }
            guard payroll.outstandingVND > 0 else {
                failures.append((workerId, "\(worker.displayNameWithBirthYear) không có số dư cần trả."))
                continue
            }
            do {
                _ = try recordPayment(
                    in: &db,
                    workerId: workerId,
                    weekStart: monday,
                    amountVND: payroll.outstandingVND,
                    note: note,
                    now: now,
                    source: source
                )
                succeeded.append(workerId)
            } catch {
                failures.append((workerId, error.localizedDescription))
            }
        }
        return BulkOperationResult(succeededWorkerIds: succeeded, failures: failures)
    }

    public static func voidPayment(
        in db: inout DatabaseSnapshot,
        paymentId: UUID,
        reason: String,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws {
        guard let idx = db.payments.firstIndex(where: { $0.id == paymentId && !$0.isVoided }) else {
            throw DomainError.paymentNotFound(paymentId)
        }
        let before = db.payments[idx]
        db.payments[idx].isVoided = true
        db.payments[idx].voidedAt = now
        db.payments[idx].voidReason = reason
        db.payments[idx].updatedAt = now
        db.payments[idx].revision += 1
        let after = db.payments[idx]

        recordMutation(in: &db, entity: .payment, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.workDateFallback, workerId: after.workerId)
        recordAudit(
            in: &db,
            entityType: "payment",
            entityId: after.id.uuidString,
            action: "void",
            now: now,
            source: source,
            summary: "Hủy bản ghi trả lương \(CurrencyFormatter.formatVND(before.amountVND)): \(reason)",
            before: before,
            after: after
        )
    }

    // MARK: - Payroll Rule Versioning

    @discardableResult
    public static func addPayrollRule(
        in db: inout DatabaseSnapshot,
        effectiveFrom: WorkDate,
        thresholdMinutes: Int,
        rateBelowThresholdVND: Int,
        rateAtOrAboveThresholdVND: Int,
        roundingStepVND: Int,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> PayrollRule {
        guard thresholdMinutes > 0, rateBelowThresholdVND > 0, rateAtOrAboveThresholdVND > 0, roundingStepVND > 0 else {
            throw DomainError.invalidInput("Thông số quy tắc lương phải lớn hơn 0.")
        }
        let rule = PayrollRule(
            effectiveFrom: effectiveFrom,
            thresholdMinutes: thresholdMinutes,
            rateBelowThresholdVND: rateBelowThresholdVND,
            rateAtOrAboveThresholdVND: rateAtOrAboveThresholdVND,
            roundingStepVND: roundingStepVND,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.payrollRules.append(rule)
        recordMutation(in: &db, entity: .payrollRule, entityId: rule.id, baseRevision: 0, now: now)
        recordAudit(
            in: &db,
            entityType: "payroll_rule",
            entityId: rule.id.uuidString,
            action: "create",
            now: now,
            source: source,
            summary: "Thêm quy tắc lương áp dụng từ \(effectiveFrom.displayDDMMYYYY)",
            before: Optional<PayrollRule>.none,
            after: rule
        )
        return rule
    }

    // MARK: - Internal Helpers

    private static func recordMutation(
        in db: inout DatabaseSnapshot,
        entity: SyncMutationEntity,
        entityId: UUID,
        baseRevision: Int,
        now: Date,
        workDate: WorkDate? = nil,
        workerId: UUID? = nil
    ) {
        if let existingIdx = db.pendingMutations.firstIndex(where: { $0.entity == entity && $0.entityId == entityId }) {
            // Keep the original baseRevision so conflict detection compares against last synced revision!
            db.pendingMutations[existingIdx].localUpdatedAt = now
            if let workDate { db.pendingMutations[existingIdx].workDate = workDate }
            if let workerId { db.pendingMutations[existingIdx].workerId = workerId }
        } else {
            db.pendingMutations.append(PendingMutation(
                entity: entity,
                entityId: entityId,
                baseRevision: baseRevision,
                localUpdatedAt: now,
                workDate: workDate,
                workerId: workerId
            ))
        }
    }

    private static func recordAudit<T: Encodable>(
        in db: inout DatabaseSnapshot,
        entityType: String,
        entityId: String,
        action: String,
        now: Date,
        source: RecordSource,
        summary: String,
        before: T?,
        after: T?
    ) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let beforeJSON = before.flatMap { try? encoder.encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        let afterJSON = after.flatMap { try? encoder.encode($0) }.flatMap { String(data: $0, encoding: .utf8) }
        db.auditLog.append(AuditEvent(
            entityType: entityType,
            entityId: entityId,
            action: action,
            timestamp: now,
            source: source,
            summary: summary,
            beforeJSON: beforeJSON,
            afterJSON: afterJSON
        ))
    }
}

private extension PaymentRecord {
    var workDateFallback: WorkDate { weekStart }
}
