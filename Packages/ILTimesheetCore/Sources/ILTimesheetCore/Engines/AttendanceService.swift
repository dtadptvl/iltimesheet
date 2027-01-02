import Foundation

public enum DomainError: LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case workerNotFound(UUID)
    case equipmentNotFound(UUID)
    case equipmentRequired
    case sessionNotFound(UUID)
    case paymentNotFound(UUID)
    case equipmentOccupied(equipmentCode: String, holderName: String)
    case equipmentTimeConflict(equipmentCode: String, holderName: String, existingRange: String)
    case ambiguousMultiEquipmentTextEdit(equipmentCodes: [String])
    case ambiguousSessionTextEdit(reason: String)
    case overlappingSession(existingRange: String)
    case activeSessionAlreadyExists(workerName: String)
    case duplicatePaymentBlocked(String)
    case noActiveSessionToClose

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let msg): return msg
        case .workerNotFound: return "Không tìm thấy nhân công."
        case .equipmentNotFound: return "Không tìm thấy mã máy."
        case .equipmentRequired: return "Vui lòng chọn mã máy trước khi bắt đầu phiên làm việc."
        case .sessionNotFound: return "Không tìm thấy phiên chấm công."
        case .paymentNotFound: return "Không tìm thấy bản ghi thanh toán."
        case .equipmentOccupied(let code, let holder):
            return "Mã máy \(code) đang được \(holder) sử dụng trong phiên hiện tại. Hãy kết thúc phiên đó để trả máy trước."
        case .equipmentTimeConflict(let code, let holder, let existingRange):
            return "Mã máy \(code) bị trùng giờ với \(holder) (\(existingRange))."
        case .ambiguousMultiEquipmentTextEdit(let codes):
            let list = codes.joined(separator: ", ")
            return "Ngày này có nhiều mã máy khác nhau (\(list)). Không thể tự ghép khi thay đổi số phiên bằng chuỗi giờ — hãy sửa trực tiếp từng phiên để bảo toàn lịch sử mã máy."
        case .ambiguousSessionTextEdit(let reason):
            return reason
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
    /// Worker IDs whose operation failed specifically due to an unapproved `DomainError.equipmentTimeConflict`,
    /// enabling clean UI confirmation and targeted retry of ONLY those eligible failed workers.
    public let equipmentOverlapConflictWorkerIds: [UUID]

    public init(
        succeededWorkerIds: [UUID],
        failures: [(workerId: UUID, message: String)],
        equipmentOverlapConflictWorkerIds: [UUID] = []
    ) {
        self.succeededWorkerIds = succeededWorkerIds
        self.failures = failures
        self.equipmentOverlapConflictWorkerIds = equipmentOverlapConflictWorkerIds
    }

    public static func == (lhs: BulkOperationResult, rhs: BulkOperationResult) -> Bool {
        lhs.succeededWorkerIds == rhs.succeededWorkerIds &&
        lhs.equipmentOverlapConflictWorkerIds == rhs.equipmentOverlapConflictWorkerIds &&
        lhs.failures.count == rhs.failures.count &&
        zip(lhs.failures, rhs.failures).allSatisfy { $0.workerId == $1.workerId && $0.message == $1.message }
    }
}

/// Pure domain state coordinator operating on `DatabaseSnapshot`.
/// Enforces mandatory per-session equipment handover (assign on start, return on end),
/// temporal & equipment conflict validation, audit logging, and deterministic outbox recording.
public enum AttendanceService {
    // MARK: - Workers

    @discardableResult
    public static func createWorker(
        in db: inout DatabaseSnapshot,
        fullName: String,
        birthYear: Int?,
        cccd: String? = nil,
        siteId: UUID? = nil,
        notes: String = "",
        plannedWorkerId: UUID? = nil,
        plannedOperationId: UUID? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkerCreationResult {
        if let plannedWorkerId,
           let existing = db.workers.first(where: { $0.id == plannedWorkerId && !$0.isDeleted }) {
            return WorkerCreationResult(worker: existing, duplicateWarnings: [])
        }
        let trimmed = VietnameseSearch.normalizeWorkerNameOnSave(fullName)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput("Họ và tên không được để trống.")
        }
        if let birthYear, !(1920...2026).contains(birthYear) {
            throw DomainError.invalidInput("Năm sinh không hợp lệ (\(birthYear)).")
        }
        let normalizedCccd = Worker.normalizeCCCD(cccd)
        if let normalizedCccd {
            guard Worker.isValidCCCD(normalizedCccd) else {
                throw DomainError.invalidInput("Số CCCD phải gồm đúng 12 chữ số.")
            }
            // Site-local CCCD uniqueness: same CCCD is independent across different Sites,
            // unique within the same Site, and restores a soft-deleted identity in the same Site.
            if let existing = db.workers.first(where: { !$0.isDeleted && $0.siteId == siteId && $0.cccd == normalizedCccd }) {
                throw DomainError.invalidInput("Số CCCD \(Worker.maskCCCD(normalizedCccd)) đã thuộc về nhân công \(existing.fullName) trong Site này.")
            }
            if let deletedIdx = db.workers.firstIndex(where: { $0.isDeleted && $0.siteId == siteId && $0.cccd == normalizedCccd }) {
                let before = db.workers[deletedIdx]
                var restored = before
                restored.fullName = trimmed
                if let birthYear { restored.birthYear = birthYear }
                if !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { restored.notes = notes }
                restored.deletedAt = nil
                restored.isActive = true
                restored.lastUsedAt = now
                restored.updatedAt = now
                restored.revision += 1
                db.workers[deletedIdx] = restored
                recordMutation(in: &db, entity: .worker, entityId: restored.id, baseRevision: before.revision, now: now, workerId: restored.id, operationId: plannedOperationId)
                recordAudit(
                    in: &db,
                    entityType: "worker",
                    entityId: restored.id.uuidString,
                    action: "restore",
                    now: now,
                    source: source,
                    summary: "Khôi phục nhân công \(restored.displayNameWithBirthYear)",
                    before: before.redactedForAudit,
                    after: restored.redactedForAudit
                )
                return WorkerCreationResult(worker: restored, duplicateWarnings: [])
            }
        }

        try ensureOperationalSite(siteId, in: db)

        let duplicates = VietnameseSearch.potentialDuplicates(
            fullName: trimmed,
            birthYear: birthYear,
            cccd: normalizedCccd,
            siteId: siteId,
            in: db.workers
        )

        let worker = Worker(
            id: plannedWorkerId ?? UUID(),
            fullName: trimmed,
            birthYear: birthYear,
            cccd: normalizedCccd,
            siteId: siteId,
            notes: notes,
            isActive: true,
            lastUsedAt: now,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.workers.append(worker)
        recordMutation(in: &db, entity: .worker, entityId: worker.id, baseRevision: 0, now: now, workerId: worker.id, operationId: plannedOperationId)
        recordAudit(
            in: &db,
            entityType: "worker",
            entityId: worker.id.uuidString,
            action: "create",
            now: now,
            source: source,
            summary: "Thêm nhân công \(worker.displayNameWithBirthYear)",
            before: Optional<Worker>.none,
            after: worker.redactedForAudit
        )
        return WorkerCreationResult(worker: worker, duplicateWarnings: duplicates)
    }

    public static func updateWorker(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        fullName: String,
        birthYear: Int?,
        cccd: String? = nil,
        updateCCCD: Bool = false,
        notes: String,
        isActive: Bool,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Worker {
        guard let idx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        let trimmed = VietnameseSearch.normalizeWorkerNameOnSave(fullName)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput("Họ và tên không được để trống.")
        }
        if let birthYear, !(1920...2026).contains(birthYear) {
            throw DomainError.invalidInput("Năm sinh không hợp lệ (\(birthYear)).")
        }

        let before = db.workers[idx]
        let targetCccd = updateCCCD ? Worker.normalizeCCCD(cccd) : before.cccd
        if let targetCccd {
            guard Worker.isValidCCCD(targetCccd) else {
                throw DomainError.invalidInput("Số CCCD phải gồm đúng 12 chữ số.")
            }
            if let existing = db.workers.first(where: { $0.id != workerId && $0.siteId == before.siteId && $0.cccd == targetCccd }) {
                let statusSuffix = existing.isDeleted ? " (trong danh sách đã xóa của Site này)" : " trong Site này"
                throw DomainError.invalidInput("Số CCCD \(Worker.maskCCCD(targetCccd)) đã thuộc về nhân công \(existing.fullName)\(statusSuffix).")
            }
        }

        var updated = before
        updated.fullName = trimmed
        updated.birthYear = birthYear
        updated.cccd = targetCccd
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
            before: before.redactedForAudit,
            after: updated.redactedForAudit
        )
        return updated
    }

    /// Soft-deletes a worker while preserving ALL historical attendance, payroll, payments, and equipment history.
    /// If the worker currently holds an active session, transitions that session to `.incomplete` (without
    /// fabricating an end time) and releases its active camera custody lock so equipment is never stranded.
    @discardableResult
    public static func softDeleteWorker(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Worker {
        guard let idx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        // Release any open active sessions cleanly without inventing checkout times
        let openSessionIds = db.sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.state == .active }
            .map(\.id)
        for sid in openSessionIds {
            _ = try? transitionStaleSessionToIncomplete(
                in: &db,
                sessionId: sid,
                reason: "Chưa chốt giờ ra (nhân công đã xóa khỏi danh sách)",
                now: now,
                source: source
            )
        }

        let before = db.workers[idx]
        var updated = before
        updated.deletedAt = now
        updated.isActive = false
        updated.updatedAt = now
        updated.revision += 1
        db.workers[idx] = updated

        recordMutation(in: &db, entity: .worker, entityId: updated.id, baseRevision: before.revision, now: now, workerId: updated.id)
        recordAudit(
            in: &db,
            entityType: "worker",
            entityId: updated.id.uuidString,
            action: "soft_delete",
            now: now,
            source: source,
            summary: "Xóa nhân công \(updated.displayNameWithBirthYear) (giữ nguyên lịch sử công & lương)",
            before: before,
            after: updated
        )
        return updated
    }

    @discardableResult
    public static func restoreWorker(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Worker {
        guard let idx = db.workers.firstIndex(where: { $0.id == workerId && $0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        let before = db.workers[idx]
        if let cccd = before.cccd,
           let conflict = db.workers.first(where: { $0.id != workerId && !$0.isDeleted && $0.siteId == before.siteId && $0.cccd == cccd }) {
            throw DomainError.invalidInput("Số CCCD \(Worker.maskCCCD(cccd)) đang thuộc về nhân công \(conflict.fullName) trong Site này.")
        }
        var updated = before
        updated.deletedAt = nil
        updated.isActive = true
        updated.updatedAt = now
        updated.revision += 1
        db.workers[idx] = updated

        recordMutation(in: &db, entity: .worker, entityId: updated.id, baseRevision: before.revision, now: now, workerId: updated.id)
        recordAudit(
            in: &db,
            entityType: "worker",
            entityId: updated.id.uuidString,
            action: "restore",
            now: now,
            source: source,
            summary: "Khôi phục nhân công \(updated.displayNameWithBirthYear)",
            before: before,
            after: updated
        )
        return updated
    }

    /// Assigns an operational Site to a legacy unassigned worker (`siteId == nil`) without blocking active sessions.
    @discardableResult
    public static func assignUnassignedWorkerSite(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        toSiteId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Worker {
        guard let idx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        guard let destSite = db.sites.first(where: { $0.id == toSiteId && !$0.isDeleted && $0.isActive }) else {
            throw DomainError.invalidInput("Site đích không tồn tại hoặc đã ngừng hoạt động.")
        }
        let before = db.workers[idx]
        if before.siteId == toSiteId { return before }
        guard before.siteId == nil else {
            throw DomainError.invalidInput("Nhân công \(before.fullName) đã thuộc một Site khác. Mỗi Site quản lý danh sách nhân công độc lập.")
        }
        if let cccd = before.cccd,
           let dup = db.workers.first(where: { $0.id != workerId && $0.siteId == toSiteId && $0.cccd == cccd }) {
            throw DomainError.invalidInput("Số CCCD \(Worker.maskCCCD(cccd)) đã thuộc về nhân công \(dup.fullName) trong Site \(destSite.name).")
        }
        var updated = before
        updated.siteId = toSiteId
        updated.updatedAt = now
        updated.revision += 1
        db.workers[idx] = updated
        recordMutation(in: &db, entity: .worker, entityId: updated.id, baseRevision: before.revision, now: now, workerId: updated.id)
        recordAudit(
            in: &db,
            entityType: "worker",
            entityId: updated.id.uuidString,
            action: "assign_site",
            now: now,
            source: source,
            summary: "Gán nhân công \(updated.fullName) vào Site \(destSite.name)",
            before: before.redactedForAudit,
            after: updated.redactedForAudit
        )
        return updated
    }

    /// Assigns an operational Site to a legacy unassigned equipment record (`siteId == nil`) without blocking active custody.
    @discardableResult
    public static func assignUnassignedEquipmentSite(
        in db: inout DatabaseSnapshot,
        equipmentId: UUID,
        toSiteId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Equipment {
        guard let idx = db.equipment.firstIndex(where: { $0.id == equipmentId && !$0.isDeleted }) else {
            throw DomainError.equipmentNotFound(equipmentId)
        }
        guard let destSite = db.sites.first(where: { $0.id == toSiteId && !$0.isDeleted && $0.isActive }) else {
            throw DomainError.invalidInput("Site đích không tồn tại hoặc đã ngừng hoạt động.")
        }
        let before = db.equipment[idx]
        if before.siteId == toSiteId { return before }
        guard before.siteId == nil else {
            throw DomainError.invalidInput("Mã máy \(before.code) đã thuộc một Site khác. Mỗi Site quản lý danh sách mã máy độc lập.")
        }
        let canonical = Equipment.normalize(before.code)
        if db.equipment.contains(where: {
            $0.id != equipmentId && $0.siteId == toSiteId &&
            (Equipment.normalize($0.code) == canonical || Equipment.normalize($0.normalizedCode) == canonical)
        }) {
            throw DomainError.invalidInput("Mã máy \(canonical) đã tồn tại trong Site \(destSite.name).")
        }
        var updated = before
        updated.siteId = toSiteId
        updated.updatedAt = now
        updated.revision += 1
        db.equipment[idx] = updated
        recordMutation(in: &db, entity: .equipment, entityId: updated.id, baseRevision: before.revision, now: now)
        recordAudit(
            in: &db,
            entityType: "equipment",
            entityId: updated.id.uuidString,
            action: "assign_site",
            now: now,
            source: source,
            summary: "Gán mã máy \(updated.code) vào Site \(destSite.name)",
            before: before,
            after: updated
        )
        return updated
    }

    /// Resolves the canonical legacy Site (originally "Trịnh Xá") using its immutable `isLegacyDefault`
    /// marker so historical sessions with `siteId == nil` remain permanently associated with the original
    /// Site across rename, archive, restore, synchronization, reinstall, and former-name reuse.
    /// Falls back to folded name `"Trịnh Xá"` ONLY when no Site in `sites` carries `isLegacyDefault == true`.
    public static func canonicalLegacyDefaultSiteId(in sites: [WorkSite]) -> UUID? {
        if let anchored = sites.first(where: { !$0.isDeleted && $0.isLegacyDefault == true }) {
            return anchored.id
        }
        let foldedDefault = VietnameseSearch.fold("Trịnh Xá")
        return sites.first(where: { !$0.isDeleted && $0.normalizedName == foldedDefault })?.id
    }

    /// Matches a session against an operational Site filter using the session's recorded `siteId`.
    /// Legacy sessions with `siteId == nil` appear only under the original default Site (if any),
    /// never under newly created empty Sites.
    public static func sessionMatchesSite(
        _ session: AttendanceSession,
        siteId: UUID,
        legacyDefaultSiteId: UUID?
    ) -> Bool {
        if let recorded = session.siteId {
            return recorded == siteId
        }
        guard let legacyDefaultSiteId else { return false }
        return siteId == legacyDefaultSiteId
    }

    // MARK: - Equipment & Work Sites (Auto-Save, Deduplicate, Soft Delete)

    @discardableResult
    public static func findOrCreateEquipment(
        in db: inout DatabaseSnapshot,
        code: String,
        siteId: UUID? = nil,
        plannedEquipmentId: UUID? = nil,
        plannedOperationId: UUID? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Equipment {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(","), !trimmed.contains(";") else {
            throw DomainError.invalidInput("Mã máy không được chứa dấu phẩy hoặc chấm phẩy (chỉ nhập một mã máy cho mỗi phiên).")
        }
        let normalized = Equipment.normalize(trimmed)
        guard !normalized.isEmpty else {
            throw DomainError.invalidInput("Mã máy không được để trống.")
        }
        try ensureOperationalSite(siteId, in: db)
        // Site-local equipment uniqueness: reuse active or restore soft-deleted record ONLY within the SAME Site.
        // Identical equipment codes in different Sites are completely independent records with distinct UUIDs.
        if let idx = db.equipment.firstIndex(where: {
            !$0.isDeleted && $0.siteId == siteId && (Equipment.normalize($0.code) == normalized || Equipment.normalize($0.normalizedCode) == normalized)
        }) {
            db.equipment[idx].code = normalized
            db.equipment[idx].normalizedCode = normalized
            db.equipment[idx].lastUsedAt = now
            db.equipment[idx].isActive = true
            return db.equipment[idx]
        }
        // Restore previously soft-deleted canonical code within the SAME Site instead of creating a duplicate UUID!
        if let deletedIdx = db.equipment.firstIndex(where: {
            $0.isDeleted && $0.siteId == siteId && (Equipment.normalize($0.code) == normalized || Equipment.normalize($0.normalizedCode) == normalized)
        }) {
            let before = db.equipment[deletedIdx]
            var restored = before
            restored.code = normalized
            restored.normalizedCode = normalized
            restored.deletedAt = nil
            restored.isActive = true
            restored.lastUsedAt = now
            restored.updatedAt = now
            restored.revision += 1
            db.equipment[deletedIdx] = restored
            recordMutation(in: &db, entity: .equipment, entityId: restored.id, baseRevision: before.revision, now: now, operationId: plannedOperationId)
            recordAudit(
                in: &db,
                entityType: "equipment",
                entityId: restored.id.uuidString,
                action: "restore",
                now: now,
                source: source,
                summary: "Khôi phục mã máy \(restored.code)",
                before: before,
                after: restored
            )
            return restored
        }
        if let plannedEquipmentId,
           let existing = db.equipment.first(where: { $0.id == plannedEquipmentId && !$0.isDeleted }) {
            return existing
        }

        let eq = Equipment(
            id: plannedEquipmentId ?? UUID(),
            code: normalized,
            siteId: siteId,
            isActive: true,
            lastUsedAt: now,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.equipment.append(eq)
        recordMutation(in: &db, entity: .equipment, entityId: eq.id, baseRevision: 0, now: now, operationId: plannedOperationId)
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

    /// Soft-deletes an equipment code while preserving ALL historical session and handover records.
    /// Prevents deletion while the equipment is actively held by a running session.
    @discardableResult
    public static func softDeleteEquipment(
        in db: inout DatabaseSnapshot,
        equipmentId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Equipment {
        guard let idx = db.equipment.firstIndex(where: { $0.id == equipmentId && !$0.isDeleted }) else {
            throw DomainError.equipmentNotFound(equipmentId)
        }
        let eq = db.equipment[idx]
        if let holderSession = activeSession(forEquipment: equipmentId, in: db, now: now) {
            let holderName = db.workers.first(where: { $0.id == holderSession.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
            throw DomainError.equipmentOccupied(equipmentCode: eq.code, holderName: holderName)
        }

        let before = eq
        var updated = before
        updated.deletedAt = now
        updated.isActive = false
        updated.updatedAt = now
        updated.revision += 1
        db.equipment[idx] = updated

        recordMutation(in: &db, entity: .equipment, entityId: updated.id, baseRevision: before.revision, now: now)
        recordAudit(
            in: &db,
            entityType: "equipment",
            entityId: updated.id.uuidString,
            action: "soft_delete",
            now: now,
            source: source,
            summary: "Xóa mã máy \(updated.code) (giữ nguyên lịch sử sử dụng)",
            before: before,
            after: updated
        )
        return updated
    }

    @discardableResult
    public static func restoreEquipment(
        in db: inout DatabaseSnapshot,
        equipmentId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> Equipment {
        guard let idx = db.equipment.firstIndex(where: { $0.id == equipmentId && $0.isDeleted }) else {
            throw DomainError.equipmentNotFound(equipmentId)
        }
        let before = db.equipment[idx]
        let canonical = Equipment.normalize(before.code)
        if db.equipment.contains(where: {
            $0.id != equipmentId && !$0.isDeleted && $0.siteId == before.siteId
                && (Equipment.normalize($0.code) == canonical || Equipment.normalize($0.normalizedCode) == canonical)
        }) {
            throw DomainError.invalidInput("Mã máy \(canonical) đã tồn tại trong danh sách đang hoạt động của Site này.")
        }
        var updated = before
        updated.code = canonical
        updated.normalizedCode = canonical
        updated.deletedAt = nil
        updated.isActive = true
        updated.updatedAt = now
        updated.revision += 1
        db.equipment[idx] = updated

        recordMutation(in: &db, entity: .equipment, entityId: updated.id, baseRevision: before.revision, now: now)
        recordAudit(
            in: &db,
            entityType: "equipment",
            entityId: updated.id.uuidString,
            action: "restore",
            now: now,
            source: source,
            summary: "Khôi phục mã máy \(updated.code)",
            before: before,
            after: updated
        )
        return updated
    }

    @discardableResult
    public static func findOrCreateSite(
        in db: inout DatabaseSnapshot,
        name: String,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkSite {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(","), !trimmed.contains(";") else {
            throw DomainError.invalidInput("Tên Site không được chứa dấu phẩy hoặc chấm phẩy.")
        }
        let normalized = VietnameseSearch.fold(trimmed)
        guard !normalized.isEmpty else {
            throw DomainError.invalidInput("Tên Site không được để trống.")
        }
        if let idx = db.sites.firstIndex(where: { !$0.isDeleted && $0.normalizedName == normalized }) {
            if !db.sites[idx].isActive {
                throw DomainError.invalidInput("Site \"\(db.sites[idx].name)\" đang được lưu trữ. Vui lòng khôi phục trong Quản lý Site.")
            }
            db.sites[idx].lastUsedAt = now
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
            summary: "Thêm Site \(site.name)",
            before: Optional<WorkSite>.none,
            after: site
        )
        return site
    }

    // MARK: - Site Lifecycle Management (v2.7.0: Rename, Archive, Restore, Empty-Only Delete)

    /// Verifies that a supplied (or legacy-resolved) `siteId` refers to an existing, non-deleted, non-archived operational Site.
    /// Resolves the active three-shift schedule configuration for `siteId` (falling back to `.default`).
    public static func siteShiftConfig(in db: DatabaseSnapshot, siteId: UUID?) -> SiteShiftConfig {
        if let siteId, let site = db.sites.first(where: { $0.id == siteId && !$0.isDeleted }) {
            return site.effectiveShiftConfig
        }
        return .default
    }

    /// Updates a Site's configurable three-shift working hours (`Giờ làm việc theo ca`, v2.12.0).
    /// Enforces 5-minute increments, same-day ordering, and non-overlapping ranges; never modifies historical sessions.
    @discardableResult
    public static func updateSiteShiftConfig(
        in db: inout DatabaseSnapshot,
        siteId: UUID,
        config: SiteShiftConfig,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkSite {
        if let err = config.validationError() {
            throw DomainError.invalidInput(err)
        }
        guard let idx = db.sites.firstIndex(where: { $0.id == siteId && !$0.isDeleted }) else {
            throw DomainError.invalidInput("Không tìm thấy Site cần cập nhật giờ ca.")
        }
        let before = db.sites[idx]
        var after = before
        after.shiftConfig = config
        after.updatedAt = now
        after.revision += 1
        db.sites[idx] = after
        recordMutation(in: &db, entity: .workSite, entityId: after.id, baseRevision: before.revision, now: now)
        recordAudit(
            in: &db,
            entityType: "work_site",
            entityId: after.id.uuidString,
            action: "update_shift_config",
            now: now,
            source: source,
            summary: "Cập nhật giờ làm việc theo ca Site \(after.name): Sáng \(config.morning.formattedRangeVietnamese), Chiều \(config.afternoon.formattedRangeVietnamese), Tối \(config.evening.formattedRangeVietnamese)",
            before: before,
            after: after
        )
        return after
    }

    public static func ensureOperationalSite(_ siteId: UUID?, in db: DatabaseSnapshot) throws {
        guard let effectiveSiteId = siteId ?? canonicalLegacyDefaultSiteId(in: db.sites) else { return }
        guard let site = db.sites.first(where: { $0.id == effectiveSiteId && !$0.isDeleted }) else {
            throw DomainError.invalidInput("Site đã chọn không tồn tại hoặc đã bị xóa.")
        }
        guard site.isActive else {
            throw DomainError.invalidInput("Site \"\(site.name)\" đã được lưu trữ. Vui lòng khôi phục Site trước khi chấm công hoặc thêm mới.")
        }
    }

    /// Computes live operational counts, active blockers, and complete historical references (including soft-deleted records)
    /// for a Site so deletion is strictly restricted to genuinely empty Sites while archival preserves all history.
    public static func siteUsageStats(for siteId: UUID, in db: DatabaseSnapshot) -> SiteUsageStats {
        let isLegacyDefault = (canonicalLegacyDefaultSiteId(in: db.sites) == siteId)

        let activeWorkersCount = db.workers.filter {
            !$0.isDeleted && $0.isActive && ($0.siteId == siteId || (isLegacyDefault && $0.siteId == nil))
        }.count
        let activeEquipmentCount = db.equipment.filter {
            !$0.isDeleted && $0.isActive && ($0.siteId == siteId || (isLegacyDefault && $0.siteId == nil))
        }.count

        let allWorkerIdsForSite = Set(db.workers.filter {
            $0.siteId == siteId || (isLegacyDefault && $0.siteId == nil)
        }.map(\.id))
        let allEquipmentIdsForSite = Set(db.equipment.filter {
            $0.siteId == siteId || (isLegacyDefault && $0.siteId == nil)
        }.map(\.id))
        let allSessionIdsForSite = Set(db.sessions.filter {
            $0.siteId == siteId || (isLegacyDefault && $0.siteId == nil)
        }.map(\.id))

        let allAssignmentsForSite = db.equipmentAssignments.filter { a in
            if let sid = a.sessionId, allSessionIdsForSite.contains(sid) { return true }
            if allEquipmentIdsForSite.contains(a.equipmentId) { return true }
            if a.siteId == siteId { return true }
            return isLegacyDefault && a.siteId == nil && allWorkerIdsForSite.contains(a.workerId)
        }
        let allPaymentsForSite = db.payments.filter { p in
            allWorkerIdsForSite.contains(p.workerId)
        }

        let activeSessionsCount = db.sessions.filter {
            !$0.isDeleted && $0.state == .active && ($0.siteId == siteId || (isLegacyDefault && $0.siteId == nil))
        }.count
        let activeCustodyCount = allAssignmentsForSite.filter { $0.isActiveCustody }.count

        let otherActiveSitesCount = db.sites.filter {
            !$0.isDeleted && $0.isActive && $0.id != siteId
        }.count

        let totalHistoricalRefs =
            allWorkerIdsForSite.count +
            allEquipmentIdsForSite.count +
            allSessionIdsForSite.count +
            allAssignmentsForSite.count +
            allPaymentsForSite.count

        return SiteUsageStats(
            activeWorkersCount: activeWorkersCount,
            activeEquipmentCount: activeEquipmentCount,
            activeSessionsCount: activeSessionsCount,
            activeCustodyCount: activeCustodyCount,
            totalHistoricalReferences: totalHistoricalRefs,
            otherActiveSitesCount: otherActiveSitesCount
        )
    }

    @discardableResult
    public static func renameSite(
        in db: inout DatabaseSnapshot,
        siteId: UUID,
        newName: String,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkSite {
        guard let idx = db.sites.firstIndex(where: { $0.id == siteId && !$0.isDeleted }) else {
            throw DomainError.invalidInput("Không tìm thấy Site để đổi tên.")
        }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DomainError.invalidInput("Tên Site không được để trống.")
        }
        guard !trimmed.contains(","), !trimmed.contains(";") else {
            throw DomainError.invalidInput("Tên Site không được chứa dấu phẩy hoặc chấm phẩy.")
        }
        let normalized = VietnameseSearch.fold(trimmed)
        guard !normalized.isEmpty else {
            throw DomainError.invalidInput("Tên Site không được để trống.")
        }
        if db.sites.contains(where: { !$0.isDeleted && $0.id != siteId && $0.normalizedName == normalized }) {
            throw DomainError.invalidInput("Tên Site \"\(trimmed)\" đã tồn tại.")
        }

        let before = db.sites[idx]
        if before.name == trimmed && before.normalizedName == normalized {
            return before
        }
        let isLegacy = before.isLegacyDefault == true || canonicalLegacyDefaultSiteId(in: db.sites) == siteId
        var updated = before
        updated.name = trimmed
        updated.normalizedName = normalized
        if isLegacy { updated.isLegacyDefault = true }
        updated.updatedAt = now
        updated.revision += 1
        db.sites[idx] = updated
        recordMutation(in: &db, entity: .workSite, entityId: updated.id, baseRevision: before.revision, now: now)
        recordAudit(
            in: &db,
            entityType: "site",
            entityId: updated.id.uuidString,
            action: "rename",
            now: now,
            source: source,
            summary: "Đổi tên Site \(before.name) → \(updated.name)",
            before: before,
            after: updated
        )
        return updated
    }

    @discardableResult
    public static func archiveSite(
        in db: inout DatabaseSnapshot,
        siteId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkSite {
        guard let idx = db.sites.firstIndex(where: { $0.id == siteId && !$0.isDeleted }) else {
            throw DomainError.invalidInput("Không tìm thấy Site để lưu trữ.")
        }
        let before = db.sites[idx]
        if !before.isActive {
            return before
        }
        let stats = siteUsageStats(for: siteId, in: db)
        if stats.hasActiveBlockers {
            throw DomainError.invalidInput("Không thể lưu trữ Site \"\(before.name)\" khi còn \(stats.activeSessionsCount) phiên đang làm hoặc \(stats.activeCustodyCount) máy đang giao. Vui lòng chốt ca và thu hồi máy trước.")
        }
        if stats.otherActiveSitesCount == 0 {
            throw DomainError.invalidInput("Cần giữ ít nhất một Site đang hoạt động. Hãy tạo hoặc khôi phục Site khác trước.")
        }

        let isLegacy = before.isLegacyDefault == true || canonicalLegacyDefaultSiteId(in: db.sites) == siteId
        var updated = before
        updated.isActive = false
        if isLegacy { updated.isLegacyDefault = true }
        updated.updatedAt = now
        updated.revision += 1
        db.sites[idx] = updated
        recordMutation(in: &db, entity: .workSite, entityId: updated.id, baseRevision: before.revision, now: now)
        recordAudit(
            in: &db,
            entityType: "site",
            entityId: updated.id.uuidString,
            action: "archive",
            now: now,
            source: source,
            summary: "Lưu trữ Site \(updated.name)",
            before: before,
            after: updated
        )
        return updated
    }

    @discardableResult
    public static func restoreSite(
        in db: inout DatabaseSnapshot,
        siteId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkSite {
        guard let idx = db.sites.firstIndex(where: { $0.id == siteId && !$0.isDeleted }) else {
            throw DomainError.invalidInput("Site đã bị xóa vĩnh viễn hoặc không tồn tại nên không thể khôi phục.")
        }
        let before = db.sites[idx]
        if before.isActive {
            return before
        }
        if db.sites.contains(where: { !$0.isDeleted && $0.id != siteId && $0.normalizedName == before.normalizedName }) {
            throw DomainError.invalidInput("Đã có Site khác trùng tên \"\(before.name)\".")
        }
        let isLegacy = before.isLegacyDefault == true || canonicalLegacyDefaultSiteId(in: db.sites) == siteId
        var updated = before
        updated.isActive = true
        if isLegacy { updated.isLegacyDefault = true }
        updated.updatedAt = now
        updated.revision += 1
        db.sites[idx] = updated
        recordMutation(in: &db, entity: .workSite, entityId: updated.id, baseRevision: before.revision, now: now, explicitSiteRestore: true)
        recordAudit(
            in: &db,
            entityType: "site",
            entityId: updated.id.uuidString,
            action: "restore",
            now: now,
            source: source,
            summary: "Khôi phục Site \(updated.name)",
            before: before,
            after: updated
        )
        return updated
    }

    @discardableResult
    public static func deleteEmptySite(
        in db: inout DatabaseSnapshot,
        siteId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> WorkSite {
        guard let idx = db.sites.firstIndex(where: { $0.id == siteId && !$0.isDeleted }) else {
            throw DomainError.invalidInput("Không tìm thấy Site để xóa.")
        }
        let before = db.sites[idx]
        let stats = siteUsageStats(for: siteId, in: db)
        if stats.hasActiveBlockers {
            throw DomainError.invalidInput("Không thể xóa Site \"\(before.name)\" khi còn nhân công đang làm hoặc máy đang được giao.")
        }
        if !stats.isGenuinelyEmpty {
            throw DomainError.invalidInput("Site \"\(before.name)\" đã có dữ liệu lịch sử nên không thể xóa. Hãy dùng Lưu trữ để bảo toàn dữ liệu.")
        }
        if before.isActive && stats.otherActiveSitesCount == 0 {
            throw DomainError.invalidInput("Cần giữ ít nhất một Site đang hoạt động. Hãy tạo hoặc khôi phục Site khác trước.")
        }

        var updated = before
        updated.isActive = false
        updated.deletedAt = now
        updated.updatedAt = now
        updated.revision += 1
        db.sites[idx] = updated
        recordMutation(in: &db, entity: .workSite, entityId: updated.id, baseRevision: before.revision, now: now)
        recordAudit(
            in: &db,
            entityType: "site",
            entityId: updated.id.uuidString,
            action: "delete",
            now: now,
            source: source,
            summary: "Xóa Site trống \(updated.name)",
            before: before,
            after: updated
        )
        return updated
    }

    /// Resolves the canonical default Site (defaulting to "Trịnh Xá"), reusing any existing record
    /// without creating duplicates and creating it only if absent.
    @discardableResult
    public static func ensureDefaultSite(
        in db: inout DatabaseSnapshot,
        preferredName: String = "Trịnh Xá",
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> WorkSite {
        let normalized = VietnameseSearch.fold(preferredName)
        if let existing = db.sites.first(where: { !$0.isDeleted && $0.normalizedName == normalized }) {
            return existing
        }
        if let deletedIdx = db.sites.firstIndex(where: { $0.isDeleted && $0.normalizedName == normalized }) {
            let before = db.sites[deletedIdx]
            var restored = before
            restored.deletedAt = nil
            restored.isActive = true
            restored.updatedAt = now
            restored.revision += 1
            db.sites[deletedIdx] = restored
            recordMutation(in: &db, entity: .workSite, entityId: restored.id, baseRevision: before.revision, now: now)
            return restored
        }
        if let created = try? findOrCreateSite(in: &db, name: preferredName, now: now, source: source) {
            if normalized == VietnameseSearch.fold("Trịnh Xá"),
               !db.sites.contains(where: { !$0.isDeleted && $0.isLegacyDefault == true }),
               let idx = db.sites.firstIndex(where: { $0.id == created.id }) {
                db.sites[idx].isLegacyDefault = true
                return db.sites[idx]
            }
            return created
        }
        return WorkSite(name: preferredName, isLegacyDefault: normalized == VietnameseSearch.fold("Trịnh Xá") ? true : nil, createdAt: now, updatedAt: now)
    }

    // MARK: - Per-Session Equipment Availability & Conflict Prevention

    /// Returns the currently active (same-day / non-stale) session holding `equipmentId`, if any.
    /// Previous-day `.active` sessions are treated as expired under the no-overnight-work policy.
    public static func activeSession(
        forEquipment equipmentId: UUID,
        in db: DatabaseSnapshot,
        now: Date = Date()
    ) -> AttendanceSession? {
        let today = WorkDate(date: now)
        return db.sessions.first {
            !$0.isDeleted && $0.state == .active && $0.equipmentId == equipmentId && $0.workDate >= today && $0.effectiveShiftDate >= today
        }
    }

    /// Returns the active unreturned `EquipmentAssignment` for `equipmentId` (if tied to a current-day active session).
    public static func activeAssignment(
        forEquipment equipmentId: UUID,
        in db: DatabaseSnapshot,
        now: Date = Date()
    ) -> EquipmentAssignment? {
        let today = WorkDate(date: now)
        let activeSessionIds = Set(
            db.sessions
                .filter { !$0.isDeleted && $0.state == .active && $0.workDate >= today && $0.effectiveShiftDate >= today }
                .map(\.id)
        )
        return db.equipmentAssignments.first { a in
            guard a.isActiveCustody && a.equipmentId == equipmentId && a.workDate >= today else { return false }
            if let sid = a.sessionId {
                return activeSessionIds.contains(sid)
            }
            return db.sessions.contains {
                !$0.isDeleted && $0.state == .active && $0.workDate >= today && $0.workerId == a.workerId && $0.equipmentId == equipmentId
            }
        }
    }

    /// Returns all currently available equipment and all equipment actively occupied by a running today work session.
    /// Previous-day unfinished sessions are never treated as blocking equipment locks.
    public static func equipmentAvailability(
        in db: DatabaseSnapshot,
        siteId: UUID? = nil,
        now: Date = Date()
    ) -> (available: [Equipment], occupied: [(equipment: Equipment, holder: Worker, session: AttendanceSession, assignment: EquipmentAssignment?)]) {
        let today = WorkDate(date: now)
        let workersById = Dictionary(uniqueKeysWithValues: db.workers.map { ($0.id, $0) })
        let activeSessionsByEq = Dictionary(
            db.sessions.filter { !$0.isDeleted && $0.state == .active && $0.equipmentId != nil && $0.workDate >= today && $0.effectiveShiftDate >= today }
                .compactMap { s -> (UUID, AttendanceSession)? in
                    guard let eqId = s.equipmentId else { return nil }
                    return (eqId, s)
                },
            uniquingKeysWith: { first, second in first.updatedAt >= second.updatedAt ? first : second }
        )
        let activeAssignBySession = Dictionary(
            db.equipmentAssignments.filter { $0.isActiveCustody && $0.sessionId != nil && $0.workDate >= today }
                .compactMap { a -> (UUID, EquipmentAssignment)? in
                    guard let sid = a.sessionId else { return nil }
                    return (sid, a)
                },
            uniquingKeysWith: { first, second in first.assignedAt >= second.assignedAt ? first : second }
        )

        var available: [Equipment] = []
        var occupied: [(Equipment, Worker, AttendanceSession, EquipmentAssignment?)] = []

        for eq in db.equipment where !eq.isDeleted && eq.isActive && (siteId == nil || eq.siteId == siteId) {
            if let session = activeSessionsByEq[eq.id], let holder = workersById[session.workerId] {
                let assignment = activeAssignBySession[session.id] ?? activeAssignment(forEquipment: eq.id, in: db, now: now)
                occupied.append((eq, holder, session, assignment))
            } else {
                available.append(eq)
            }
        }
        available.sort { VietnameseSearch.compareEquipment($0, $1) }
        occupied.sort { VietnameseSearch.compareEquipment($0.0, $1.0) }
        return (available, occupied)
    }

    public static func isEquipmentAvailable(_ equipmentId: UUID, in db: DatabaseSnapshot, now: Date = Date()) -> Bool {
        activeSession(forEquipment: equipmentId, in: db, now: now) == nil
    }

    /// Suggests previously used equipment IDs for a specific worker **only when currently available**.
    /// Workers are never permanently bound to one equipment code and previous equipment is never auto-assigned without confirmation.
    public static func preferredEquipmentIds(for workerId: UUID, in db: DatabaseSnapshot, now: Date = Date()) -> [UUID] {
        let today = WorkDate(date: now)
        let occupiedEqIds = Set(
            db.sessions
                .filter { !$0.isDeleted && $0.state == .active && $0.workDate >= today && $0.effectiveShiftDate >= today }
                .compactMap(\.equipmentId)
        )
        var ordered: [UUID] = []
        let recent = db.sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.equipmentId != nil }
            .sorted { $0.updatedAt > $1.updatedAt }
        for s in recent {
            if let eq = s.equipmentId, !occupiedEqIds.contains(eq), !ordered.contains(eq) {
                ordered.append(eq)
            }
        }
        return ordered
    }

    /// Returns ALL unapproved temporal overlaps for `equipmentId` on `workDate`,
    /// excluding `excludingSessionId` and any specific session IDs explicitly approved for `equipmentId`.
    public static func findEquipmentTimeConflicts(
        equipmentId: UUID,
        workDate: WorkDate,
        startMinute: Int,
        endMinute: Int,
        in db: DatabaseSnapshot,
        excludingSessionId: UUID? = nil,
        approvedConflictSessionIds: Set<UUID> = []
    ) -> [AttendanceSession] {
        var conflicts: [AttendanceSession] = []
        for session in db.sessions where !session.isDeleted && session.id != excludingSessionId && !approvedConflictSessionIds.contains(session.id) && session.workDate == workDate && session.equipmentId == equipmentId {
            switch session.state {
            case .completed:
                guard let es = session.startMinute, let ee = session.endMinute, ee > es else { continue }
                if startMinute < ee && endMinute > es {
                    conflicts.append(session)
                }
            case .active:
                guard let es = session.startMinute else { continue }
                // An active session occupies the equipment from es onward on workDate
                if endMinute > es {
                    conflicts.append(session)
                }
            case .incomplete:
                continue
            }
        }
        return conflicts
    }

    /// Validates whether `equipmentId` has any unapproved temporal overlap with another session on `workDate`.
    public static func findEquipmentTimeConflict(
        equipmentId: UUID,
        workDate: WorkDate,
        startMinute: Int,
        endMinute: Int,
        in db: DatabaseSnapshot,
        excludingSessionId: UUID? = nil,
        approvedConflictSessionIds: Set<UUID> = []
    ) -> AttendanceSession? {
        findEquipmentTimeConflicts(
            equipmentId: equipmentId,
            workDate: workDate,
            startMinute: startMinute,
            endMinute: endMinute,
            in: db,
            excludingSessionId: excludingSessionId,
            approvedConflictSessionIds: approvedConflictSessionIds
        ).first
    }

    private static func mergeOverlapApprovals(
        existing: [EquipmentOverlapApproval]?,
        newlyApprovedSessions: [AttendanceSession],
        equipmentId: UUID,
        now: Date
    ) -> [EquipmentOverlapApproval]? {
        guard !newlyApprovedSessions.isEmpty else { return existing }
        var list = existing ?? []
        var seen = Set(list.map { "\($0.conflictingSessionId.uuidString)|\($0.equipmentId.uuidString)" })
        for s in newlyApprovedSessions {
            let key = "\(s.id.uuidString)|\(equipmentId.uuidString)"
            if !seen.contains(key) {
                seen.insert(key)
                list.append(EquipmentOverlapApproval(
                    conflictingSessionId: s.id,
                    equipmentId: equipmentId,
                    approvedAt: now
                ))
            }
        }
        return list.isEmpty ? nil : list
    }

    // MARK: - Minute-Level Future Time Guard (Asia/Ho_Chi_Minh)

    /// Returns `true` if `date` falls strictly after `now` at minute granularity in `Asia/Ho_Chi_Minh`.
    /// Used uniformly across check-in, single/bulk checkout, checkout previews, structured editing, and quick-text completion.
    public static func isFutureMinute(_ date: Date, relativeTo now: Date) -> Bool {
        let targetDay = WorkDate(date: date)
        let today = WorkDate(date: now)
        if targetDay != today {
            return targetDay > today
        }
        return MinuteFormatter.minuteOfDay(from: date) > MinuteFormatter.minuteOfDay(from: now)
    }

    /// Returns `true` if a proposed payable checkout/end timestamp exceeds the authorized worker-friendly
    /// rounded checkout ceiling for `now` (e.g. at 16:45, payable end up to 17:00 is allowed; 17:05 is rejected).
    public static func isFuturePayableEnd(_ date: Date, relativeTo now: Date) -> Bool {
        let maxAllowed = MinuteFormatter.maxAuthorizedPayableEndDate(relativeTo: now)
        let targetDay = WorkDate(date: date)
        let maxDay = WorkDate(date: maxAllowed)
        if targetDay != maxDay {
            return targetDay > maxDay
        }
        return MinuteFormatter.minuteOfDay(from: date) > MinuteFormatter.minuteOfDay(from: maxAllowed)
    }

    /// Computes the universal default start minute (15-minute intervals with 4-minute forward tolerance,
    /// capped at `23:55` for today) that NEVER overlaps an existing completed session for the same worker on `workDate`.
    public static func suggestedRoundedStartMinute(
        forWorker workerId: UUID?,
        on workDate: WorkDate,
        in db: DatabaseSnapshot,
        now: Date = Date()
    ) -> Int {
        let today = WorkDate(date: now)
        let actualMinute = MinuteFormatter.minuteOfDay(from: now)
        let baseStart = (workDate == today)
            ? MinuteFormatter.suggestedRoundedStartMinute(fromMinute: actualMinute)
            : 7 * 60 + 30

        guard let workerId else { return baseStart }
        let completed = db.sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate && $0.state == .completed }
            .compactMap { s -> (start: Int, end: Int)? in
                guard let st = s.startMinute, let en = s.endMinute, en > st else { return nil }
                return (st, en)
            }
            .sorted { $0.start < $1.start }

        guard !completed.isEmpty else { return baseStart }

        // If baseStart falls inside or before the end of an existing completed session, advance past it so we never double-count.
        if let latestEnd = completed.map(\.end).max(), baseStart < latestEnd {
            let safeCandidate = max(baseStart, latestEnd)
            return min(safeCandidate, 23 * 60 + 55)
        }
        return baseStart
    }

    // MARK: - Stale Previous-Day Active Session Transition & Equipment Transfer

    public struct StaleReconciliationResult: Sendable, Equatable {
        public let transitionedSessionIds: [UUID]
        public let releasedAssignmentIds: [UUID]
        public let orphanedAssignmentIds: [UUID]
        public let executedScheduledSessionIds: [UUID]

        public var didMutate: Bool {
            !transitionedSessionIds.isEmpty || !releasedAssignmentIds.isEmpty || !executedScheduledSessionIds.isEmpty
        }

        public init(
            transitionedSessionIds: [UUID] = [],
            releasedAssignmentIds: [UUID] = [],
            orphanedAssignmentIds: [UUID] = [],
            executedScheduledSessionIds: [UUID] = []
        ) {
            self.transitionedSessionIds = transitionedSessionIds
            self.releasedAssignmentIds = releasedAssignmentIds
            self.orphanedAssignmentIds = orphanedAssignmentIds
            self.executedScheduledSessionIds = executedScheduledSessionIds
        }
    }

    public struct ScheduledCheckoutExecutionResult: Sendable, Equatable {
        public let executedSessionIds: [UUID]
        public let releasedAssignmentIds: [UUID]
        public var didMutate: Bool { !executedSessionIds.isEmpty || !releasedAssignmentIds.isEmpty }

        public init(executedSessionIds: [UUID] = [], releasedAssignmentIds: [UUID] = []) {
            self.executedSessionIds = executedSessionIds
            self.releasedAssignmentIds = releasedAssignmentIds
        }
    }

    public enum CheckoutActionOutcome: Sendable, Equatable {
        case completedImmediately([AttendanceSession])
        case scheduled(AttendanceSession)
    }

    /// Reconciles all locally due or overdue authorized scheduled checkouts (`scheduledEndMinute <= nowMinute`
    /// on today OR `workDate < todayVN`), completing each session with its EXACT authorized `scheduledEndMinute`
    /// and releasing ONLY open assignments strictly bound to that `sessionId` with `releaseReason = "auto_scheduled_checkout"`.
    /// Must always execute BEFORE previous-day incomplete rollover so valid overdue schedules are never misclassified as `.incomplete`.
    @discardableResult
    public static func reconcileDueScheduledCheckouts(
        in db: inout DatabaseSnapshot,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> ScheduledCheckoutExecutionResult {
        let today = WorkDate(date: now)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)

        let dueIds = db.sessions
            .filter { s in
                guard !s.isDeleted, s.state == .active, let sched = s.scheduledEndMinute else { return false }
                return s.workDate < today || (s.workDate == today && sched <= nowMinute)
            }
            .sorted { lhs, rhs in
                if lhs.workDate != rhs.workDate { return lhs.workDate < rhs.workDate }
                return (lhs.scheduledEndMinute ?? 0) < (rhs.scheduledEndMinute ?? 0)
            }
            .map(\.id)

        var executedIds: [UUID] = []
        var releasedAssignIds: [UUID] = []

        for sid in dueIds {
            guard let idx = db.sessions.firstIndex(where: { $0.id == sid && !$0.isDeleted && $0.state == .active }) else { continue }
            let before = db.sessions[idx]
            guard let startMin = before.startMinute,
                  let scheduledEnd = before.scheduledEndMinute,
                  scheduledEnd > startMin,
                  scheduledEnd <= 23 * 60 + 55 else {
                var cleared = before
                cleared.scheduledEndMinute = nil
                cleared.scheduledCheckoutAt = nil
                cleared.updatedAt = now
                cleared.revision += 1
                db.sessions[idx] = cleared
                recordMutation(in: &db, entity: .session, entityId: cleared.id, baseRevision: before.revision, now: now, workDate: cleared.workDate, workerId: cleared.workerId)
                continue
            }

            let isOverdue = before.workDate < today || (before.workDate == today && nowMinute > scheduledEnd)
            var updated = before
            updated.endMinute = scheduledEnd
            updated.state = .completed
            updated.scheduledEndMinute = nil
            updated.scheduledCheckoutExecutedAt = now
            updated.updatedAt = now
            updated.revision += 1
            db.sessions[idx] = updated

            recordMutation(
                in: &db,
                entity: .session,
                entityId: updated.id,
                baseRevision: before.revision,
                now: now,
                workDate: updated.workDate,
                workerId: updated.workerId,
                preserveScheduledAuthorization: true
            )

            let adminNote = "Tự động giải phóng máy theo lịch ra ca lúc \(MinuteFormatter.formatClockColon(scheduledEnd)) (xử lý lúc \(MinuteFormatter.formatClockColon(nowMinute)))"
            for aIdx in db.equipmentAssignments.indices {
                let aBefore = db.equipmentAssignments[aIdx]
                guard aBefore.isActiveCustody && aBefore.sessionId == sid else { continue }
                var aAfter = aBefore
                aAfter.returnedAt = now
                aAfter.releaseReason = "auto_scheduled_checkout"
                aAfter.notes = aBefore.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? adminNote
                    : "\(aBefore.notes) · \(adminNote)"
                aAfter.updatedAt = now
                aAfter.revision += 1
                db.equipmentAssignments[aIdx] = aAfter
                recordMutation(
                    in: &db,
                    entity: .equipmentAssignment,
                    entityId: aAfter.id,
                    baseRevision: aBefore.revision,
                    now: now,
                    workDate: aAfter.workDate,
                    workerId: aAfter.workerId
                )
                recordAudit(
                    in: &db,
                    entityType: "equipment_assignment",
                    entityId: aAfter.id.uuidString,
                    action: "auto_scheduled_checkout_release",
                    now: now,
                    source: source,
                    summary: adminNote,
                    before: aBefore,
                    after: aAfter
                )
                releasedAssignIds.append(aAfter.id)
            }

            recordAudit(
                in: &db,
                entityType: "session",
                entityId: updated.id.uuidString,
                action: isOverdue ? "auto_scheduled_checkout_overdue" : "auto_scheduled_checkout",
                now: now,
                source: source,
                summary: isOverdue
                    ? "Tự động ra ca quá hạn theo lịch \(MinuteFormatter.formatClockColon(scheduledEnd)) (xử lý lúc \(MinuteFormatter.formatClockColon(nowMinute)))"
                    : "Tự động ra ca theo lịch \(MinuteFormatter.formatClockColon(scheduledEnd))",
                before: before,
                after: updated
            )
            executedIds.append(sid)
        }

        return ScheduledCheckoutExecutionResult(
            executedSessionIds: executedIds,
            releasedAssignmentIds: releasedAssignIds
        )
    }

    /// Schedules (or modifies) an automatic future same-day checkout on an active session.
    /// Keeps session `.active` and equipment custody occupied until `scheduledEndMinute` arrives.
    @discardableResult
    public static func scheduleCheckout(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        scheduledEndMinute: Int,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        plannedSessionOperationId: UUID? = nil
    ) throws -> AttendanceSession {
        guard let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted && $0.state == .active }) else {
            throw DomainError.noActiveSessionToClose
        }
        let before = db.sessions[idx]
        let today = WorkDate(date: now)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)

        guard before.workDate == today else {
            throw DomainError.invalidInput("Chỉ có thể đặt lịch tự ra ca trong cùng ngày hôm nay (không qua đêm).")
        }
        guard let startMinute = before.startMinute else {
            throw DomainError.invalidInput("Phiên đang hoạt động thiếu giờ bắt đầu.")
        }
        guard scheduledEndMinute > startMinute else {
            throw DomainError.invalidInput("Giờ hẹn tự ra ca phải lớn hơn giờ vào.")
        }
        guard scheduledEndMinute <= 23 * 60 + 55 else {
            throw DomainError.invalidInput("Giờ hẹn tự ra ca muộn nhất là 23h55 trong ngày.")
        }
        guard scheduledEndMinute > nowMinute else {
            throw DomainError.invalidInput("Giờ hẹn tự ra ca phải sau giờ hiện tại.")
        }
        if let shift = before.shift,
           let wStart = before.shiftWindowStartMinute,
           let wEnd = before.shiftWindowEndMinute {
            if let boundErr = ShiftEngine.validateShiftBounds(
                startMinute: startMinute,
                endMinute: scheduledEndMinute,
                shift: shift,
                window: ShiftTimeRange(startMinute: wStart, endMinute: wEnd)
            ) {
                throw DomainError.invalidInput(boundErr)
            }
        }

        let sameDay = db.sessions.filter { !$0.isDeleted && $0.workerId == before.workerId && $0.workDate == before.workDate }
        if let overlap = SessionTextParser.findOverlap(
            startMinute: startMinute,
            endMinute: scheduledEndMinute,
            existingSessions: sameDay,
            excludingSessionId: before.id
        ) {
            throw DomainError.overlappingSession(existingRange: overlap.formattedRangeVietnamese)
        }

        let previousSched = before.scheduledEndMinute
        var updated = before
        updated.scheduledEndMinute = scheduledEndMinute
        updated.scheduledCheckoutAt = now
        updated.updatedAt = now
        updated.revision += 1
        db.sessions[idx] = updated

        let offlineAuth = OfflineScheduledCheckoutAuthorization(
            authorizationId: UUID(),
            workDate: before.workDate,
            scheduledEndMinute: scheduledEndMinute,
            authorizedAt: now
        )
        recordMutation(
            in: &db,
            entity: .session,
            entityId: updated.id,
            baseRevision: before.revision,
            now: now,
            workDate: updated.workDate,
            workerId: updated.workerId,
            operationId: plannedSessionOperationId,
            scheduledAuthorization: offlineAuth
        )
        recordAudit(
            in: &db,
            entityType: "session",
            entityId: updated.id.uuidString,
            action: previousSched == nil ? "schedule_checkout" : "modify_scheduled_checkout",
            now: now,
            source: source,
            summary: previousSched == nil
                ? "Đặt lịch tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(scheduledEndMinute))"
                : "Đổi lịch tự ra ca từ \(MinuteFormatter.formatWallClockVietnamese(previousSched!)) sang \(MinuteFormatter.formatWallClockVietnamese(scheduledEndMinute))",
            before: before,
            after: updated
        )
        return updated
    }

    /// Cancels an active session's scheduled checkout while keeping the session `.active` and equipment occupied.
    /// Blocked on fixed-shift sessions with snapshotted bounds (v2.12.1): fixed-shift sessions must keep a concrete
    /// end time within their shift window (operator may check out early instead of turning a fixed shift open-ended).
    @discardableResult
    public static func cancelScheduledCheckout(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        plannedSessionOperationId: UUID? = nil
    ) throws -> AttendanceSession {
        guard let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted && $0.state == .active }) else {
            throw DomainError.noActiveSessionToClose
        }
        let before = db.sessions[idx]
        if let shift = before.shift,
           before.shiftWindowStartMinute != nil,
           before.shiftWindowEndMinute != nil {
            throw DomainError.invalidInput(
                "Phiên \(shift.displayNameVietnamese) luôn tự động ra ca khi hết ca. Bạn có thể chọn Ra ca sớm hơn nếu nhân công về sớm."
            )
        }
        guard let prevSched = before.scheduledEndMinute else { return before }
        var updated = before
        updated.scheduledEndMinute = nil
        updated.scheduledCheckoutAt = nil
        updated.updatedAt = now
        updated.revision += 1
        db.sessions[idx] = updated

        recordMutation(
            in: &db,
            entity: .session,
            entityId: updated.id,
            baseRevision: before.revision,
            now: now,
            workDate: updated.workDate,
            workerId: updated.workerId,
            operationId: plannedSessionOperationId
        )
        recordAudit(
            in: &db,
            entityType: "session",
            entityId: updated.id.uuidString,
            action: "cancel_scheduled_checkout",
            now: now,
            source: source,
            summary: "Hủy lịch tự ra ca lúc \(MinuteFormatter.formatWallClockVietnamese(prevSched))",
            before: before,
            after: updated
        )
        return updated
    }

    /// Unified checkout entry point (v2.11.0):
    /// - If `targetEndMinute` is in the future on today (`workDate == today && targetEndMinute > nowMinute`),
    ///   authorizes a durable Scheduled Checkout (keeping session active & equipment occupied).
    /// - Otherwise completes checkout immediately and returns equipment right away (retiring any prior schedule).
    @discardableResult
    public static func checkoutOrScheduleSession(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        targetEndMinute: Int,
        allowEquipmentTimeOverlap: Bool = true,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        plannedSessionOperationId: UUID? = nil,
        plannedAssignmentOperationId: UUID? = nil
    ) throws -> CheckoutActionOutcome {
        guard let live = db.sessions.first(where: { $0.id == sessionId && !$0.isDeleted && $0.state == .active }) else {
            throw DomainError.noActiveSessionToClose
        }
        let today = WorkDate(date: now)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)

        if live.workDate == today && targetEndMinute > nowMinute {
            let scheduled = try scheduleCheckout(
                in: &db,
                sessionId: sessionId,
                scheduledEndMinute: targetEndMinute,
                now: now,
                source: source,
                plannedSessionOperationId: plannedSessionOperationId
            )
            return .scheduled(scheduled)
        } else {
            let anchoredEndDate = live.workDate
                .toStartOfDayDate()
                .addingTimeInterval(TimeInterval(targetEndMinute * 60))
            let completed = try endRealTimeSession(
                in: &db,
                sessionId: sessionId,
                endTime: anchoredEndDate,
                allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                now: now,
                source: source,
                plannedSessionOperationId: plannedSessionOperationId,
                plannedAssignmentOperationId: plannedAssignmentOperationId
            )
            return .completedImmediately(completed)
        }
    }

    /// Authoritatively and idempotently reconciles ALL due/overdue scheduled checkouts FIRST,
    /// then transitions remaining unscheduled previous-day `.active` sessions
    /// (`workDate < todayVN` in `Asia/Ho_Chi_Minh`) into `.incomplete` (`Chưa chốt giờ`) without
    /// fabricating end times or overnight wages, and releases their active equipment custody locks
    /// (plus any orphaned open custody assignments whose session is missing, deleted, or no longer active)
    /// with explicit administrative provenance distinct from verified physical return.
    @discardableResult
    public static func reconcileStalePreviousDaySessions(
        in db: inout DatabaseSnapshot,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> StaleReconciliationResult {
        // STEP 0: Always execute due/overdue scheduled checkouts FIRST before rolling over unscheduled sessions!
        let scheduledExec = reconcileDueScheduledCheckouts(in: &db, now: now, source: source)

        let today = WorkDate(date: now)
        let staleIds = db.sessions
            .filter { ShiftEngine.isStalePreviousDayActive($0, schedules: db.shiftSchedules, now: now) }
            .map(\.id)

        var transitioned: [UUID] = []
        var released: [UUID] = scheduledExec.releasedAssignmentIds
        var orphaned: [UUID] = []

        for sid in staleIds {
            if let _ = try? transitionStaleSessionToIncomplete(
                in: &db,
                sessionId: sid,
                reason: "Chưa chốt giờ ra (tự động chuyển khi qua ngày)",
                releaseReason: "auto_day_rollover",
                now: now,
                source: source
            ) {
                transitioned.append(sid)
                let newlyReleased = db.equipmentAssignments
                    .filter { $0.sessionId == sid && $0.releaseReason == "auto_day_rollover" && $0.returnedAt == now }
                    .map(\.id)
                released.append(contentsOf: newlyReleased)
            }
        }

        // Release any remaining open custody assignments from prior dates or orphaned from inactive/deleted/missing sessions
        let liveActiveSessionIds = Set(
            db.sessions
                .filter { !$0.isDeleted && $0.state == .active && $0.workDate >= today && $0.effectiveShiftDate >= today }
                .map(\.id)
        )
        for aIdx in db.equipmentAssignments.indices {
            let before = db.equipmentAssignments[aIdx]
            guard before.isActiveCustody else { continue }
            let isPriorDate = before.workDate < today
            let isOrphan = before.sessionId.map { !liveActiveSessionIds.contains($0) } ?? true
            guard isPriorDate || isOrphan else { continue }

            var updated = before
            let code = isPriorDate ? "auto_day_rollover" : "auto_orphan_release"
            let adminNote = isPriorDate
                ? "Tự động giải phóng khóa máy qua ngày (chưa chốt giờ ra)"
                : "Tự động giải phóng khóa máy không còn phiên đang làm tương ứng"
            updated.returnedAt = now
            updated.releaseReason = code
            updated.notes = before.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? adminNote
                : "\(before.notes) · \(adminNote)"
            updated.updatedAt = now
            updated.revision += 1
            db.equipmentAssignments[aIdx] = updated

            recordMutation(
                in: &db,
                entity: .equipmentAssignment,
                entityId: updated.id,
                baseRevision: before.revision,
                now: now,
                workDate: updated.workDate,
                workerId: updated.workerId
            )
            recordAudit(
                in: &db,
                entityType: "equipment_assignment",
                entityId: updated.id.uuidString,
                action: isOrphan ? "stale_custody_released" : "stale_active_to_incomplete",
                now: now,
                source: source,
                summary: adminNote,
                before: before,
                after: updated
            )
            released.append(updated.id)
            if isOrphan { orphaned.append(updated.id) }
        }

        return StaleReconciliationResult(
            transitionedSessionIds: transitioned,
            releasedAssignmentIds: released,
            orphanedAssignmentIds: orphaned,
            executedScheduledSessionIds: scheduledExec.executedSessionIds
        )
    }

    /// Safely converts an unresolved stale previous-day `.active` session into `.incomplete`
    /// WITHOUT fabricating an end time, and releases its active equipment custody lock so today's
    /// check-ins and equipment reuse are never blocked by yesterday's unclosed session.
    @discardableResult
    public static func transitionStaleSessionToIncomplete(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        reason: String = "Chưa chốt giờ ra (tự động chuyển khi qua ngày)",
        releaseReason: String = "auto_day_rollover",
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> AttendanceSession {
        guard let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted && $0.state == .active }) else {
            throw DomainError.sessionNotFound(sessionId)
        }
        let before = db.sessions[idx]
        var updated = before
        updated.state = .incomplete
        updated.endMinute = nil
        updated.validationIssue = reason
        updated.updatedAt = now
        updated.revision += 1
        db.sessions[idx] = updated

        recordMutation(in: &db, entity: .session, entityId: updated.id, baseRevision: before.revision, now: now, workDate: updated.workDate, workerId: updated.workerId)

        // Release active custody lock on the equipment assignment with explicit administrative provenance
        // while keeping session.equipmentId intact for historical auditability.
        let adminNote = "Tự động giải phóng khóa máy qua ngày (chưa chốt giờ ra)"
        for aIdx in db.equipmentAssignments.indices where db.equipmentAssignments[aIdx].isActiveCustody && db.equipmentAssignments[aIdx].sessionId == sessionId {
            let aBefore = db.equipmentAssignments[aIdx]
            var aUpdated = aBefore
            aUpdated.returnedAt = now
            aUpdated.releaseReason = releaseReason
            aUpdated.notes = aBefore.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? adminNote
                : "\(aBefore.notes) · \(adminNote)"
            aUpdated.updatedAt = now
            aUpdated.revision += 1
            db.equipmentAssignments[aIdx] = aUpdated
            recordMutation(in: &db, entity: .equipmentAssignment, entityId: aUpdated.id, baseRevision: aBefore.revision, now: now, workDate: aUpdated.workDate, workerId: aUpdated.workerId)
        }

        recordAudit(
            in: &db,
            entityType: "session",
            entityId: updated.id.uuidString,
            action: "stale_active_to_incomplete",
            now: now,
            source: source,
            summary: "Chuyển phiên cũ ngày \(updated.workDate.displayDDMM) sang Chưa chốt giờ (không tự bịa giờ ra · tự động giải phóng khóa máy)",
            before: before,
            after: updated
        )
        return updated
    }

    /// Explicitly transfers an actively held equipment code from its current active holder to `toWorkerId`
    /// without fabricating a checkout time on the prior worker's session.
    /// Executes atomically on a working snapshot so validation failures never leave partial custody changes.
    /// Pre-planned stable identities persisted into the durable check-in draft BEFORE committing
    /// local attendance + outbox mutations so crashes at any boundary never create duplicates or
    /// regenerate synchronization operation IDs.
    public struct PlannedSubmissionIdentities: Sendable, Equatable {
        public let sessionId: UUID
        public let assignmentId: UUID?
        public let sessionOperationId: UUID
        public let assignmentOperationId: UUID?

        public init(
            sessionId: UUID = UUID(),
            assignmentId: UUID? = UUID(),
            sessionOperationId: UUID = UUID(),
            assignmentOperationId: UUID? = UUID()
        ) {
            self.sessionId = sessionId
            self.assignmentId = assignmentId
            self.sessionOperationId = sessionOperationId
            self.assignmentOperationId = assignmentOperationId
        }
    }

    @discardableResult
    public static func transferActiveEquipment(
        in db: inout DatabaseSnapshot,
        equipmentId: UUID,
        toWorkerId: UUID,
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        shiftDate: WorkDate? = nil,
        scheduledEndMinute: Int? = nil,
        notes: String = "",
        startTime: Date? = nil,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        plannedIdentities: PlannedSubmissionIdentities? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> AttendanceSession {
        if let planned = plannedIdentities,
           let existing = db.sessions.first(where: { $0.id == planned.sessionId && !$0.isDeleted }) {
            return existing
        }
        var working = db
        guard let eq = working.equipment.first(where: { $0.id == equipmentId && !$0.isDeleted }) else {
            throw DomainError.equipmentNotFound(equipmentId)
        }
        guard let targetWorker = working.workers.first(where: { $0.id == toWorkerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(toWorkerId)
        }

        if let holderIdx = working.sessions.firstIndex(where: { !$0.isDeleted && $0.state == .active && $0.equipmentId == equipmentId }) {
            let holderSession = working.sessions[holderIdx]
            if ShiftEngine.isStalePreviousDayActive(holderSession, schedules: working.shiftSchedules, now: now) {
                _ = try transitionStaleSessionToIncomplete(in: &working, sessionId: holderSession.id, now: now, source: source)
            } else {
                // Genuine active holder: detach equipment cleanly WITHOUT ending their active session!
                var detached = holderSession
                detached.equipmentId = nil
                let transferNote = "Đã chuyển máy \(eq.code) sang \(targetWorker.fullName)"
                detached.notes = detached.notes.isEmpty ? transferNote : "\(detached.notes) · \(transferNote)"
                detached.updatedAt = now
                detached.revision += 1
                working.sessions[holderIdx] = detached
                recordMutation(in: &working, entity: .session, entityId: detached.id, baseRevision: holderSession.revision, now: now, workDate: detached.workDate, workerId: detached.workerId)

                for aIdx in working.equipmentAssignments.indices where working.equipmentAssignments[aIdx].isActiveCustody && working.equipmentAssignments[aIdx].sessionId == holderSession.id {
                    let aBefore = working.equipmentAssignments[aIdx]
                    var aUpdated = aBefore
                    aUpdated.returnedAt = now
                    aUpdated.releaseReason = "equipment_transfer"
                    aUpdated.notes = transferNote
                    aUpdated.updatedAt = now
                    aUpdated.revision += 1
                    working.equipmentAssignments[aIdx] = aUpdated
                    recordMutation(in: &working, entity: .equipmentAssignment, entityId: aUpdated.id, baseRevision: aBefore.revision, now: now, workDate: aUpdated.workDate, workerId: aUpdated.workerId)
                }

                let priorName = working.workers.first(where: { $0.id == holderSession.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                recordAudit(
                    in: &working,
                    entityType: "equipment_transfer",
                    entityId: eq.id.uuidString,
                    action: "equipment_transfer",
                    now: now,
                    source: source,
                    summary: "Chuyển máy \(eq.code) từ \(priorName) sang \(targetWorker.displayNameWithBirthYear)",
                    before: holderSession,
                    after: detached
                )
            }
        }

        var created = try startRealTimeSession(
            in: &working,
            workerId: toWorkerId,
            equipmentId: equipmentId,
            siteId: siteId,
            shift: shift,
            shiftDate: shiftDate,
            notes: notes,
            startTime: startTime,
            allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
            allowFutureStartToday: allowFutureStartToday,
            enforceFixedShiftBounds: scheduledEndMinute != nil && shift != nil,
            plannedIdentities: plannedIdentities,
            now: now,
            source: source
        )
        if let schedEnd = scheduledEndMinute {
            created = try scheduleCheckout(
                in: &working,
                sessionId: created.id,
                scheduledEndMinute: schedEnd,
                now: now,
                source: source,
                plannedSessionOperationId: plannedIdentities?.sessionOperationId
            )
        }
        db = working
        return created
    }

    // MARK: - Real-time Attendance (Mandatory Equipment Handover Per Session)

    /// Starts a new real-time work session using either the current time (`startTime == nil`)
    /// or a user-selected earlier custom start time (`startTime != nil`).
    /// - REQUIRES an explicit, currently available `equipmentId`.
    /// - Automatically transitions stale previous-day active sessions (never genuine overnight shifts) to `.incomplete`
    ///   without fabricating end times so yesterday's unresolved attendance never blocks today's check-in.
    /// - Supports explicit operator-confirmed historical equipment-time overlap via `allowEquipmentTimeOverlap`.
    @discardableResult
    public static func startRealTimeSession(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        equipmentId: UUID?,
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        shiftDate: WorkDate? = nil,
        notes: String = "",
        startTime: Date? = nil,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        enforceFixedShiftBounds: Bool = false,
        shiftWindowOverride: ShiftTimeRange? = nil,
        plannedIdentities: PlannedSubmissionIdentities? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> AttendanceSession {
        if let planned = plannedIdentities,
           let existing = db.sessions.first(where: { $0.id == planned.sessionId && !$0.isDeleted }) {
            return existing
        }
        guard let workerIdx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        guard let eqId = equipmentId else {
            throw DomainError.equipmentRequired
        }
        guard let eqIdx = db.equipment.firstIndex(where: { $0.id == eqId && !$0.isDeleted }) else {
            throw DomainError.equipmentNotFound(eqId)
        }
        let worker = db.workers[workerIdx]
        let eq = db.equipment[eqIdx]
        try ensureOperationalSite(siteId ?? worker.siteId, in: db)

        let effectiveStart = startTime ?? now
        let todayDate = WorkDate(date: now)
        let workDate = WorkDate(date: effectiveStart)
        let startMinute = MinuteFormatter.minuteOfDay(from: effectiveStart)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)
        if workDate > todayDate {
            throw DomainError.invalidInput("Không thể chấm công cho ngày trong tương lai.")
        }
        if workDate < todayDate {
            throw DomainError.invalidInput("Không thể đặt trạng thái Đang làm cho ngày trước hôm nay. Hãy chọn giờ ra để ghi nhận phiên đã hoàn tất.")
        }
        let isSameDayFutureStart = (workDate == todayDate && startMinute > nowMinute)
        if isSameDayFutureStart && !allowFutureStartToday {
            throw DomainError.invalidInput("Giờ vào không được lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute))).")
        }

        // 1. Check worker active sessions: any previous-day active session is transitioned cleanly on commit,
        //    while same-day active sessions block duplicates.
        let existingWorkerActive = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.state == .active }
        var staleSessionsToTransition: [UUID] = []
        for s in existingWorkerActive {
            if ShiftEngine.isStalePreviousDayActive(s, schedules: db.shiftSchedules, now: now) {
                staleSessionsToTransition.append(s.id)
            } else {
                throw DomainError.activeSessionAlreadyExists(workerName: worker.displayNameWithBirthYear)
            }
        }

        // 2. Check equipment custody: any previous-day lock is released cleanly on commit;
        //    genuine same-day active holders throw `equipmentOccupied` (offering explicit transfer in UI).
        let rawOccupyingSessions = db.sessions.filter { !$0.isDeleted && $0.state == .active && $0.equipmentId == eqId }
        for occupyingSession in rawOccupyingSessions {
            if ShiftEngine.isStalePreviousDayActive(occupyingSession, schedules: db.shiftSchedules, now: now) {
                if !staleSessionsToTransition.contains(occupyingSession.id) {
                    staleSessionsToTransition.append(occupyingSession.id)
                }
            } else {
                let holderName = db.workers.first(where: { $0.id == occupyingSession.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                throw DomainError.equipmentOccupied(equipmentCode: eq.code, holderName: holderName)
            }
        }

        // 3. Active session starting at `startMinute` cannot overlap already-completed sessions on `workDate`
        let todayCompleted = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate && $0.state == .completed }
        if let conflicting = todayCompleted.first(where: { s in
            guard let en = s.endMinute else { return false }
            return startMinute < en
        }) {
            throw DomainError.overlappingSession(existingRange: conflicting.formattedRangeVietnamese)
        }

        // 4. Historical/same-day equipment-time overlap check (can be explicitly overridden by operator
        //    and persisted durably per conflicting session ID so subsequent checkout succeeds cleanly!)
        let eqConflicts = findEquipmentTimeConflicts(
            equipmentId: eqId,
            workDate: workDate,
            startMinute: startMinute,
            endMinute: 1440,
            in: db
        )
        if let firstConflict = eqConflicts.first, !allowEquipmentTimeOverlap {
            let holderName = db.workers.first(where: { $0.id == firstConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
            throw DomainError.equipmentTimeConflict(
                equipmentCode: eq.code,
                holderName: holderName,
                existingRange: firstConflict.formattedRangeVietnamese
            )
        }

        // All validations passed — now transition any stale previous-day sessions safely before creating today's session!
        for staleId in staleSessionsToTransition {
            _ = try transitionStaleSessionToIncomplete(in: &db, sessionId: staleId, now: now, source: source)
        }

        let persistedApprovals: [EquipmentOverlapApproval]?
        if !eqConflicts.isEmpty && allowEquipmentTimeOverlap {
            persistedApprovals = mergeOverlapApprovals(
                existing: nil,
                newlyApprovedSessions: eqConflicts,
                equipmentId: eqId,
                now: now
            )
            for eqConflict in eqConflicts {
                let holderName = db.workers.first(where: { $0.id == eqConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                recordAudit(
                    in: &db,
                    entityType: "equipment_overlap",
                    entityId: eq.id.uuidString,
                    action: "equipment_overlap_override",
                    now: now,
                    source: source,
                    summary: "Quản lý xác nhận cấp máy \(eq.code) cho \(worker.displayNameWithBirthYear) dù trùng giờ với \(holderName) (\(eqConflict.formattedRangeVietnamese))",
                    before: eqConflict,
                    after: Optional<AttendanceSession>.none
                )
            }
        } else {
            persistedApprovals = nil
        }

        // Validate and snapshot fixed-shift bounds when fixed-shift enforcement is active (v2.12.1 / v2.12.3)
        let resolvedShiftWindow: ShiftTimeRange? = (enforceFixedShiftBounds ? shift : nil).map { sh in
            shiftWindowOverride ?? siteShiftConfig(in: db, siteId: siteId ?? worker.siteId).range(for: sh)
        }
        if let sh = shift, let win = resolvedShiftWindow {
            if let boundErr = ShiftEngine.validateShiftBounds(
                startMinute: startMinute,
                endMinute: nil,
                shift: sh,
                window: win,
                requireConcreteEnd: false
            ) {
                throw DomainError.invalidInput(boundErr)
            }
        }

        // Close any stale legacy unreturned assignment for this equipment (not attached to an active session)
        closeStaleAssignments(in: &db, equipmentId: eqId, now: now)

        let resolvedShiftDate: WorkDate? = shiftDate ?? (shift != nil ? workDate : nil)
        let session = AttendanceSession(
            id: plannedIdentities?.sessionId ?? UUID(),
            workerId: workerId,
            workDate: workDate,
            startMinute: startMinute,
            endMinute: nil,
            state: .active,
            shift: shift,
            shiftDate: resolvedShiftDate,
            shiftWindowStartMinute: resolvedShiftWindow?.startMinute,
            shiftWindowEndMinute: resolvedShiftWindow?.endMinute,
            equipmentId: eqId,
            siteId: siteId,
            approvedEquipmentOverlaps: persistedApprovals,
            source: source,
            notes: notes,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        let assignment = EquipmentAssignment(
            id: plannedIdentities?.assignmentId ?? UUID(),
            equipmentId: eqId,
            workerId: workerId,
            workDate: workDate,
            sessionId: session.id,
            assignedAt: effectiveStart > now ? now : effectiveStart,
            returnedAt: nil,
            siteId: siteId,
            updatedAt: now,
            revision: 1
        )

        db.sessions.append(session)
        db.equipmentAssignments.append(assignment)
        db.equipment[eqIdx].lastUsedAt = now
        if let siteId, let siteIdx = db.sites.firstIndex(where: { $0.id == siteId }) {
            db.sites[siteIdx].lastUsedAt = now
        }
        db.workers[workerIdx].lastUsedAt = now

        let shouldPersistFutureApproval = (workDate == todayDate && allowFutureStartToday)
        recordMutation(
            in: &db,
            entity: .session,
            entityId: session.id,
            baseRevision: 0,
            now: now,
            workDate: workDate,
            workerId: workerId,
            allowFutureStartToday: shouldPersistFutureApproval ? true : false,
            approvedFutureStartWorkDate: shouldPersistFutureApproval ? workDate : nil,
            approvedFutureStartMinute: shouldPersistFutureApproval ? startMinute : nil,
            operationId: plannedIdentities?.sessionOperationId
        )
        recordMutation(
            in: &db,
            entity: .equipmentAssignment,
            entityId: assignment.id,
            baseRevision: 0,
            now: now,
            workDate: workDate,
            workerId: workerId,
            operationId: plannedIdentities?.assignmentOperationId
        )
        let shiftTag = shift.map { " · \($0.displayNameVietnamese)" } ?? ""
        let futureTag = isSameDayFutureStart ? " (xác nhận giờ vào sau hiện tại)" : ""
        recordAudit(
            in: &db,
            entityType: "session",
            entityId: session.id.uuidString,
            action: "check_in",
            now: now,
            source: source,
            summary: "Vào ca \(worker.displayNameWithBirthYear)\(shiftTag) · máy \(eq.code) lúc \(MinuteFormatter.formatClockVietnamese(startMinute))\(futureTag)",
            before: Optional<AttendanceSession>.none,
            after: session
        )
        return session
    }

    /// Returns `true` when actual current time `now` has reached or passed the recorded session start `(workDate, startMinute)`.
    /// Used to prevent completing/checking out an approved future-start session before its start time arrives,
    /// regardless of checkout rounding ceiling.
    public static func hasSessionStartArrived(
        workDate: WorkDate,
        startMinute: Int,
        relativeTo now: Date = Date()
    ) -> Bool {
        let today = WorkDate(date: now)
        if workDate > today { return false }
        if workDate == today {
            return MinuteFormatter.minuteOfDay(from: now) >= startMinute
        }
        return true
    }

    /// Ends an active session using `endTime ?? now` and **ALWAYS returns the assigned equipment immediately**
    /// so another worker can receive that equipment right away.
    /// If the session crosses midnight in `Asia/Ho_Chi_Minh`, automatically splits at `24:00` into linked day-bounded sessions.
    @discardableResult
    public static func endRealTimeSession(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        endTime: Date? = nil,
        allowEquipmentTimeOverlap: Bool = true,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        plannedSessionOperationId: UUID? = nil,
        plannedAssignmentOperationId: UUID? = nil
    ) throws -> [AttendanceSession] {
        guard let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted && $0.state == .active }) else {
            throw DomainError.noActiveSessionToClose
        }

        let before = db.sessions[idx]
        guard let startMinute = before.startMinute else {
            throw DomainError.invalidInput("Phiên đang hoạt động thiếu giờ bắt đầu.")
        }
        if !hasSessionStartArrived(workDate: before.workDate, startMinute: startMinute, relativeTo: now) {
            throw DomainError.invalidInput("Chưa đến giờ vào ca (\(MinuteFormatter.formatClockColon(startMinute))). Không thể ra ca trước giờ vào.")
        }

        let effectiveEnd = endTime ?? now
        if isFuturePayableEnd(effectiveEnd, relativeTo: now) {
            let maxClock = MinuteFormatter.formatClockColon(MinuteFormatter.suggestedRoundedEndMinute(from: now))
            throw DomainError.invalidInput("Không thể ghi nhận giờ ra trong tương lai (tối đa hiện tại là \(maxClock)).")
        }
        let endDate = WorkDate(date: effectiveEnd)
        let endMinute = MinuteFormatter.minuteOfDay(from: effectiveEnd)

        var resultingSessions: [AttendanceSession] = []

        if endDate == before.workDate {
            guard endMinute > startMinute else {
                throw DomainError.invalidInput("Thời gian kết thúc phải lớn hơn thời gian bắt đầu (ít nhất 1 phút).")
            }
            if let shift = before.shift,
               let wStart = before.shiftWindowStartMinute,
               let wEnd = before.shiftWindowEndMinute {
                if let boundErr = ShiftEngine.validateShiftBounds(
                    startMinute: startMinute,
                    endMinute: endMinute,
                    shift: shift,
                    window: ShiftTimeRange(startMinute: wStart, endMinute: wEnd)
                ) {
                    throw DomainError.invalidInput(boundErr)
                }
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
            var newlyApprovedOverlaps: [AttendanceSession] = []
            if let eqId = before.equipmentId {
                let alreadyApprovedIds = before.approvedConflictSessionIds(for: eqId)
                let unapprovedConflicts = findEquipmentTimeConflicts(
                    equipmentId: eqId,
                    workDate: before.workDate,
                    startMinute: startMinute,
                    endMinute: endMinute,
                    in: db,
                    excludingSessionId: before.id,
                    approvedConflictSessionIds: alreadyApprovedIds
                )
                if let firstNewConflict = unapprovedConflicts.first, !allowEquipmentTimeOverlap {
                    let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                    let holder = db.workers.first(where: { $0.id == firstNewConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: firstNewConflict.formattedRangeVietnamese)
                }
                newlyApprovedOverlaps = unapprovedConflicts
            }

            var updated = before
            let priorScheduled = before.scheduledEndMinute
            updated.endMinute = endMinute
            updated.state = .completed
            updated.scheduledEndMinute = nil
            updated.scheduledCheckoutAt = nil
            if let eqId = before.equipmentId, !newlyApprovedOverlaps.isEmpty {
                updated.approvedEquipmentOverlaps = mergeOverlapApprovals(
                    existing: before.approvedEquipmentOverlaps,
                    newlyApprovedSessions: newlyApprovedOverlaps,
                    equipmentId: eqId,
                    now: now
                )
                let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                let workerName = db.workers.first(where: { $0.id == before.workerId })?.displayNameWithBirthYear ?? "Nhân công"
                for c in newlyApprovedOverlaps {
                    let holder = db.workers.first(where: { $0.id == c.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    recordAudit(
                        in: &db,
                        entityType: "equipment_overlap",
                        entityId: eqId.uuidString,
                        action: "equipment_overlap_override",
                        now: now,
                        source: source,
                        summary: "Quản lý xác nhận ra ca cho \(workerName) với máy \(code) dù trùng giờ mới với \(holder) (\(c.formattedRangeVietnamese))",
                        before: c,
                        after: Optional<AttendanceSession>.none
                    )
                }
            }
            updated.updatedAt = now
            updated.revision += 1
            db.sessions[idx] = updated
            resultingSessions.append(updated)

            recordMutation(in: &db, entity: .session, entityId: updated.id, baseRevision: before.revision, now: now, workDate: updated.workDate, workerId: updated.workerId, operationId: plannedSessionOperationId)
            let eqLabel = updated.equipmentId.flatMap { id in db.equipment.first(where: { $0.id == id })?.code }.map { " · trả máy \($0)" } ?? ""
            let earlyTag = priorScheduled.map { " (ra ca sớm, hủy lịch \(MinuteFormatter.formatWallClockVietnamese($0)))" } ?? ""
            recordAudit(
                in: &db,
                entityType: "session",
                entityId: updated.id.uuidString,
                action: priorScheduled != nil ? "early_checkout" : "check_out",
                now: now,
                source: source,
                summary: "Kết thúc phiên \(updated.formattedRangeVietnamese)\(eqLabel)\(earlyTag)",
                before: before,
                after: updated
            )
        } else if endDate > before.workDate {
            // Midnight crossing: pre-validate overlaps on day 1 and subsequent days BEFORE mutating anything!
            let sameDay = db.sessions.filter { !$0.isDeleted && $0.workerId == before.workerId && $0.workDate == before.workDate }
            if let overlap = SessionTextParser.findOverlap(
                startMinute: startMinute,
                endMinute: 1440,
                existingSessions: sameDay,
                excludingSessionId: before.id
            ) {
                throw DomainError.overlappingSession(existingRange: overlap.formattedRangeVietnamese)
            }
            var newlyApprovedOverlaps: [AttendanceSession] = []
            if let eqId = before.equipmentId {
                let alreadyApprovedIds = before.approvedConflictSessionIds(for: eqId)
                let day1Conflicts = findEquipmentTimeConflicts(
                    equipmentId: eqId,
                    workDate: before.workDate,
                    startMinute: startMinute,
                    endMinute: 1440,
                    in: db,
                    excludingSessionId: before.id,
                    approvedConflictSessionIds: alreadyApprovedIds
                )
                if let firstConflict = day1Conflicts.first, !allowEquipmentTimeOverlap {
                    let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                    let holder = db.workers.first(where: { $0.id == firstConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: firstConflict.formattedRangeVietnamese)
                }
                newlyApprovedOverlaps.append(contentsOf: day1Conflicts)
            }

            if endMinute > 0 {
                let endDaySessions = db.sessions.filter { !$0.isDeleted && $0.workerId == before.workerId && $0.workDate == endDate }
                if let overlap = SessionTextParser.findOverlap(
                    startMinute: 0,
                    endMinute: endMinute,
                    existingSessions: endDaySessions,
                    excludingSessionId: before.id
                ) {
                    throw DomainError.overlappingSession(existingRange: "\(endDate.displayDDMM): \(overlap.formattedRangeVietnamese)")
                }
                if let eqId = before.equipmentId {
                    let alreadyApprovedIds = before.approvedConflictSessionIds(for: eqId)
                    let day2Conflicts = findEquipmentTimeConflicts(
                        equipmentId: eqId,
                        workDate: endDate,
                        startMinute: 0,
                        endMinute: endMinute,
                        in: db,
                        excludingSessionId: before.id,
                        approvedConflictSessionIds: alreadyApprovedIds
                    )
                    if let firstConflict = day2Conflicts.first, !allowEquipmentTimeOverlap {
                        let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                        let holder = db.workers.first(where: { $0.id == firstConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                        throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: "\(endDate.displayDDMM): \(firstConflict.formattedRangeVietnamese)")
                    }
                    newlyApprovedOverlaps.append(contentsOf: day2Conflicts)
                }
            }

            let mergedApprovals: [EquipmentOverlapApproval]?
            if let eqId = before.equipmentId, !newlyApprovedOverlaps.isEmpty {
                mergedApprovals = mergeOverlapApprovals(
                    existing: before.approvedEquipmentOverlaps,
                    newlyApprovedSessions: newlyApprovedOverlaps,
                    equipmentId: eqId,
                    now: now
                )
                let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                let workerName = db.workers.first(where: { $0.id == before.workerId })?.displayNameWithBirthYear ?? "Nhân công"
                for c in newlyApprovedOverlaps {
                    let holder = db.workers.first(where: { $0.id == c.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    recordAudit(
                        in: &db,
                        entityType: "equipment_overlap",
                        entityId: eqId.uuidString,
                        action: "equipment_overlap_override",
                        now: now,
                        source: source,
                        summary: "Quản lý xác nhận ra ca qua đêm cho \(workerName) với máy \(code) dù trùng giờ mới với \(holder) (\(c.formattedRangeVietnamese))",
                        before: c,
                        after: Optional<AttendanceSession>.none
                    )
                }
            } else {
                mergedApprovals = before.approvedEquipmentOverlaps
            }

            // Midnight crossing: split cleanly at 24:00 across calendar days in Asia/Ho_Chi_Minh,
            // preserving the original shift classification and operational shift date on EVERY segment!
            let operationalShiftDate = before.effectiveShiftDate
            let splitGroupId = UUID()
            var firstDay = before
            firstDay.endMinute = 1440
            firstDay.state = .completed
            firstDay.shiftDate = operationalShiftDate
            firstDay.splitGroupId = splitGroupId
            firstDay.approvedEquipmentOverlaps = mergedApprovals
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
                    shift: before.shift,
                    shiftDate: operationalShiftDate,
                    equipmentId: before.equipmentId,
                    siteId: before.siteId,
                    splitGroupId: splitGroupId,
                    approvedEquipmentOverlaps: mergedApprovals,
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
                    shift: before.shift,
                    shiftDate: operationalShiftDate,
                    equipmentId: before.equipmentId,
                    siteId: before.siteId,
                    splitGroupId: splitGroupId,
                    approvedEquipmentOverlaps: mergedApprovals,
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
                summary: "Kết thúc phiên qua đêm (tách ngày tại 24h00) & trả máy",
                before: before,
                after: firstDay
            )
        } else {
            throw DomainError.invalidInput("Thời gian kết thúc không được trước ngày bắt đầu.")
        }

        // Mandatory immediate equipment return on session end!
        returnEquipmentForSession(
            in: &db,
            sessionId: before.id,
            equipmentId: before.equipmentId,
            workerId: before.workerId,
            now: now,
            source: source,
            plannedOperationId: plannedAssignmentOperationId
        )

        return resultingSessions
    }

    /// Bulk check-in with explicit per-worker equipment assignments, optional shared shift,
    /// shared check-in time, and per-worker time overrides (`startTimeByWorker`).
    /// Prevents missing equipment and duplicate equipment assignments across workers.
    /// Reports every partial failure explicitly in `BulkOperationResult`.
    public static func bulkCheckIn(
        in db: inout DatabaseSnapshot,
        workerIds: [UUID],
        equipmentByWorker: [UUID: UUID],
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        startTime: Date? = nil,
        startTimeByWorker: [UUID: Date] = [:],
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> BulkOperationResult {
        var succeeded: [UUID] = []
        var failures: [(UUID, String)] = []
        var overlapConflictWorkerIds: [UUID] = []

        for workerId in workerIds {
            do {
                guard let eqId = equipmentByWorker[workerId] else {
                    throw DomainError.equipmentRequired
                }
                let workerStart = startTimeByWorker[workerId] ?? startTime
                _ = try startRealTimeSession(
                    in: &db,
                    workerId: workerId,
                    equipmentId: eqId,
                    siteId: siteId,
                    shift: shift,
                    startTime: workerStart,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    allowFutureStartToday: allowFutureStartToday,
                    now: now,
                    source: source
                )
                succeeded.append(workerId)
            } catch {
                if case DomainError.equipmentTimeConflict = error {
                    overlapConflictWorkerIds.append(workerId)
                }
                failures.append((workerId, error.localizedDescription))
            }
        }
        return BulkOperationResult(
            succeededWorkerIds: succeeded,
            failures: failures,
            equipmentOverlapConflictWorkerIds: overlapConflictWorkerIds
        )
    }

    /// Unified bulk attendance entry for BOTH active check-ins (`endMinute == nil`, "Đang làm")
    /// AND completed intervals (`endMinute != nil`, e.g. historical date or completed same-day shift).
    /// - Completed entries call `upsertStructuredSession` directly without ever creating a temporary
    ///   active session and without interfering with today's live active sessions or live equipment custody.
    /// - Rejects future dates and future actual timestamps cleanly.
    public static func bulkRecordAttendance(
        in db: inout DatabaseSnapshot,
        workerIds: [UUID],
        workDate: WorkDate,
        equipmentByWorker: [UUID: UUID],
        siteId: UUID? = nil,
        shift: WorkShift? = nil,
        startMinute: Int,
        useCurrentTimeForStart: Bool = false,
        endMinute: Int? = nil,
        startMinuteByWorker: [UUID: Int] = [:],
        endMinuteByWorker: [UUID: Int?] = [:],
        requireEquipment: Bool = true,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        allowFutureStartByWorker: [UUID: Bool] = [:],
        shiftWindowOverrideByWorker: [UUID: ShiftTimeRange] = [:],
        plannedIdentitiesByWorker: [UUID: PlannedSubmissionIdentities] = [:],
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> BulkOperationResult {
        var succeeded: [UUID] = []
        var failures: [(UUID, String)] = []
        var overlapConflictWorkerIds: [UUID] = []

        let today = WorkDate(date: now)
        if workDate > today {
            let msg = "Không thể chấm công cho ngày trong tương lai (\(workDate.displayDDMMYYYY))."
            return BulkOperationResult(
                succeededWorkerIds: [],
                failures: workerIds.map { ($0, msg) },
                equipmentOverlapConflictWorkerIds: []
            )
        }

        for workerId in workerIds {
            do {
                let planned = plannedIdentitiesByWorker[workerId]
                let workerFutureApproved = allowFutureStartByWorker[workerId] ?? allowFutureStartToday
                let workerShiftWindowOverride = shiftWindowOverrideByWorker[workerId]
                let eqId = equipmentByWorker[workerId]
                let hasCustomStart = startMinuteByWorker[workerId] != nil
                let effectiveStartMin = startMinuteByWorker[workerId] ?? startMinute
                let effectiveEndMin: Int? = endMinuteByWorker.keys.contains(workerId)
                    ? (endMinuteByWorker[workerId] ?? nil)
                    : endMinute

                if let resolvedEnd = effectiveEndMin {
                    if requireEquipment && eqId == nil {
                        throw DomainError.equipmentRequired
                    }
                    let finalStart = (!hasCustomStart && useCurrentTimeForStart && workDate == today)
                        ? MinuteFormatter.minuteOfDay(from: now)
                        : effectiveStartMin
                    _ = try upsertStructuredSession(
                        in: &db,
                        sessionId: nil,
                        workerId: workerId,
                        workDate: workDate,
                        startMinute: finalStart,
                        endMinute: resolvedEnd,
                        crossesMidnight: false,
                        shift: shift,
                        updateShift: true,
                        equipmentId: eqId,
                        siteId: siteId,
                        notes: "",
                        requireEquipmentForNewActive: requireEquipment,
                        allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                        allowFutureStartToday: workerFutureApproved,
                        shiftWindowOverride: workerShiftWindowOverride,
                        plannedIdentities: planned,
                        now: now,
                        source: source
                    )
                } else {
                    guard let requiredEq = eqId else {
                        throw DomainError.equipmentRequired
                    }
                    let startDate: Date? = (!hasCustomStart && useCurrentTimeForStart && workDate == today)
                        ? nil
                        : workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(effectiveStartMin * 60))
                    _ = try startRealTimeSession(
                        in: &db,
                        workerId: workerId,
                        equipmentId: requiredEq,
                        siteId: siteId,
                        shift: shift,
                        startTime: startDate,
                        allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                        allowFutureStartToday: workerFutureApproved,
                        shiftWindowOverride: workerShiftWindowOverride,
                        plannedIdentities: planned,
                        now: now,
                        source: source
                    )
                }
                succeeded.append(workerId)
            } catch {
                if case DomainError.equipmentTimeConflict = error {
                    overlapConflictWorkerIds.append(workerId)
                }
                failures.append((workerId, error.localizedDescription))
            }
        }
        return BulkOperationResult(
            succeededWorkerIds: succeeded,
            failures: failures,
            equipmentOverlapConflictWorkerIds: overlapConflictWorkerIds
        )
    }

    /// Suggests a clean 5-minute non-overlapping start minute for adding a new session for `workerId`
    /// on `workDate` (e.g. after an existing completed `07:00–10:08` session, suggests `10:10` rather
    /// than overlapping `07:30`, while never exceeding `now` on today).
    public static func suggestedNonOverlappingStartMinute(
        workerId: UUID,
        workDate: WorkDate,
        shift: WorkShift?,
        in db: DatabaseSnapshot,
        now: Date = Date()
    ) -> Int {
        let today = WorkDate(date: now)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)
        let maxMinute = (workDate == today) ? nowMinute : (23 * 60 + 55)
        let targetShift = shift ?? ShiftEngine.suggestedShift(at: now, schedules: db.shiftSchedules)
        let window = ShiftEngine.window(for: targetShift, on: workDate, schedules: db.shiftSchedules)
        let defaultStart = min(window.startMinute, maxMinute)

        let existing = db.sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate && $0.state != .incomplete }
            .sorted { ($0.startMinute ?? 0) < ($1.startMinute ?? 0) }

        guard !existing.isEmpty else {
            return (defaultStart / 5) * 5
        }

        // Check if `defaultStart` falls inside any existing completed interval [s, e)
        var candidate = defaultStart
        for s in existing {
            guard let st = s.startMinute else { continue }
            if let en = s.endMinute {
                if candidate >= st && candidate < en {
                    candidate = en
                }
            }
        }

        // Round candidate UP to the next 5-minute increment if it isn't already a multiple of 5,
        // unless rounding up would exceed `now` on today (in which case keep exact boundary `candidate`).
        if candidate != defaultStart {
            let roundedUp = min(23 * 60 + 55, ((candidate + 4) / 5) * 5)
            candidate = (roundedUp <= maxMinute) ? roundedUp : min(candidate, maxMinute)
            // Ensure the rounded-up candidate still doesn't fall inside another later session
            for s in existing {
                guard let st = s.startMinute, let en = s.endMinute else { continue }
                if candidate >= st && candidate < en {
                    let nextUp = min(23 * 60 + 55, ((en + 4) / 5) * 5)
                    candidate = (nextUp <= maxMinute) ? nextUp : min(en, maxMinute)
                }
            }
        } else {
            candidate = (candidate / 5) * 5
        }

        return min(max(candidate, 0), maxMinute)
    }

    /// Bulk check-out: ends each selected worker's active session scoped to optional `operationalDate` and `shift`,
    /// supporting a shared checkout time plus individual per-worker time overrides,
    /// AND returns each worker's assigned equipment immediately.
    /// When `operationalDate` is supplied, strictly scopes to `session.effectiveShiftDate == operationalDate`
    /// so previous-day unresolved sessions are NEVER accidentally swept into today's bulk checkout,
    /// while genuine overnight evening continuations belonging to `operationalDate` remain included!
    public static func bulkCheckOut(
        in db: inout DatabaseSnapshot,
        workerIds: [UUID],
        operationalDate: WorkDate? = nil,
        shift: WorkShift? = nil,
        endTime: Date? = nil,
        endTimeByWorker: [UUID: Date] = [:],
        allowEquipmentTimeOverlap: Bool = true,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> BulkOperationResult {
        var succeeded: [UUID] = []
        var failures: [(UUID, String)] = []
        var overlapConflictWorkerIds: [UUID] = []

        for workerId in workerIds {
            guard let activeSession = db.sessions.first(where: { session in
                guard !session.isDeleted && session.workerId == workerId && session.state == .active else { return false }
                if let operationalDate, session.effectiveShiftDate != operationalDate {
                    return false
                }
                if let shift {
                    return ShiftEngine.resolvedShift(for: session, schedules: db.shiftSchedules) == shift
                }
                return true
            }) else {
                failures.append((workerId, DomainError.noActiveSessionToClose.localizedDescription))
                continue
            }
            do {
                let workerEnd = endTimeByWorker[workerId] ?? endTime
                _ = try endRealTimeSession(
                    in: &db,
                    sessionId: activeSession.id,
                    endTime: workerEnd,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    now: now,
                    source: source
                )
                succeeded.append(workerId)
            } catch {
                if case DomainError.equipmentTimeConflict = error {
                    overlapConflictWorkerIds.append(workerId)
                }
                failures.append((workerId, error.localizedDescription))
            }
        }
        return BulkOperationResult(
            succeededWorkerIds: succeeded,
            failures: failures,
            equipmentOverlapConflictWorkerIds: overlapConflictWorkerIds
        )
    }

    // MARK: - Evening Shift Schedule Configuration (Per-Date, Non-Retroactive, Overnight & Synchronized)

    /// Persists and enqueues synchronization for the shared Evening Shift (`Ca tối`) schedule on `workDate`.
    /// Automatically suggests a full 4-hour end time (`startMinute + 240`), supporting overnight shifts crossing midnight
    /// (e.g., 20:30 -> 00:30 (+1 ngày)). Never modifies other dates or historical payroll.
    @discardableResult
    public static func setEveningShiftSchedule(
        in db: inout DatabaseSnapshot,
        workDate: WorkDate,
        startMinute: Int,
        endMinute: Int? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> ShiftScheduleConfig {
        guard (12 * 60...23 * 60 + 45).contains(startMinute) else {
            throw DomainError.invalidInput("Giờ bắt đầu ca tối phải trong khoảng 12:00 đến 23:45.")
        }
        let suggestedEnd = startMinute + 240
        let maxAllowedEnd = startMinute + 12 * 60
        let resolvedEnd = endMinute ?? suggestedEnd
        guard resolvedEnd > startMinute && resolvedEnd <= maxAllowedEnd else {
            throw DomainError.invalidInput("Giờ kết thúc ca tối phải sau giờ bắt đầu và không vượt quá 12 giờ làm việc.")
        }

        if let idx = db.shiftSchedules.firstIndex(where: { !$0.isDeleted && $0.workDate == workDate }) {
            let before = db.shiftSchedules[idx]
            if before.eveningStartMinute == startMinute && before.eveningEndMinute == resolvedEnd {
                return before
            }
            var updated = before
            updated.eveningStartMinute = startMinute
            updated.eveningEndMinute = resolvedEnd
            updated.updatedAt = now
            updated.revision += 1
            db.shiftSchedules[idx] = updated
            recordMutation(
                in: &db,
                entity: .shiftSchedule,
                entityId: updated.id,
                baseRevision: before.revision,
                now: now,
                workDate: workDate
            )
            recordAudit(
                in: &db,
                entityType: "shift_schedule",
                entityId: updated.id.uuidString,
                action: "update",
                now: now,
                source: source,
                summary: "Cấu hình Ca tối ngày \(workDate.displayDDMMYYYY): \(updated.formattedRangeClock)",
                before: before,
                after: updated
            )
            return updated
        } else {
            let created = ShiftScheduleConfig(
                workDate: workDate,
                eveningStartMinute: startMinute,
                eveningEndMinute: resolvedEnd,
                updatedAt: now,
                revision: 1
            )
            db.shiftSchedules.append(created)
            recordMutation(
                in: &db,
                entity: .shiftSchedule,
                entityId: created.id,
                baseRevision: 0,
                now: now,
                workDate: workDate
            )
            recordAudit(
                in: &db,
                entityType: "shift_schedule",
                entityId: created.id.uuidString,
                action: "create",
                now: now,
                source: source,
                summary: "Cấu hình Ca tối ngày \(workDate.displayDDMMYYYY): \(created.formattedRangeClock)",
                before: Optional<ShiftScheduleConfig>.none,
                after: created
            )
            return created
        }
    }

    // MARK: - Manual Attendance (Text & Structured)

    /// Updates a worker's sessions for a specific calendar date from flexible text input
    /// (e.g. "6h-9h30, 10h-11h, 11h30-12h15").
    /// - Preserves stable session IDs, equipment codes, and sites for unaffected or 1-to-1 matched sessions.
    /// - Refuses ambiguous bulk text edits that change session counts on days with multiple distinct equipment codes
    ///   or sites so historical equipment handover records are NEVER silently corrupted.
    /// - Validates worker overlaps AND historical equipment overlaps before mutating state.
    @discardableResult
    public static func saveDaySessionsFromText(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        workDate: WorkDate,
        text: String,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        allowIncomplete: Bool = false,
        treatStartOnlyAsActive: Bool? = nil,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        enforceFixedShiftForNewSessions: Bool = false,
        expectedBaselineRevisions: [UUID: Int]? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> [AttendanceSession] {
        guard let workerIdx = db.workers.firstIndex(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }
        let todayDate = WorkDate(date: now)
        let nowMinute = MinuteFormatter.minuteOfDay(from: now)
        if source != .xlsxImport && workDate > todayDate {
            throw DomainError.invalidInput("Không thể chấm công cho ngày trong tương lai.")
        }
        if source != .xlsxImport {
            try ensureOperationalSite(siteId ?? db.workers[workerIdx].siteId, in: db)
        }

        let parsed = SessionTextParser.parse(text)
        if !parsed.errors.isEmpty {
            throw DomainError.invalidInput(parsed.errors.joined(separator: "\n"))
        }

        let previousSessions = db.sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate }
            .sorted { lhs, rhs in
                let ls = lhs.startMinute ?? Int.max
                let rs = rhs.startMinute ?? Int.max
                if ls != rs { return ls < rs }
                return (lhs.endMinute ?? Int.max) < (rhs.endMinute ?? Int.max)
            }
        let previousIds = Set(previousSessions.map(\.id))

        if let expectedBaseline = expectedBaselineRevisions {
            let currentRevisions = Dictionary(uniqueKeysWithValues: previousSessions.map { ($0.id, $0.revision) })
            if currentRevisions != expectedBaseline {
                throw DomainError.invalidInput(
                    "Dữ liệu chấm công ngày \(workDate.displayDDMM) đã thay đổi sau khi mở Nhập nhanh (do đồng bộ hoặc chỉnh sửa khác). Nội dung bạn đang nhập vẫn được giữ lại — vui lòng kiểm tra hoặc tải lại giờ mới nhất trước khi lưu."
                )
            }
        }

        // Deliberately entered start-only sessions for today's active work (or explicitly marked "đang làm",
        // or matching an already-active session) represent a currently working (.active) session;
        // explicit "?" markers ("13h-?"), missing-start tokens ("-18h"), and historical/XLSX imports remain .incomplete.
        let activateStartOnly = treatStartOnlyAsActive ?? (source != .xlsxImport && workDate == WorkDate(date: now))

        // Include nil as a distinct value so a mix of known and unknown equipment/sites is treated as heterogeneous.
        // Distinct per-session notes and shifts also require preserving session identity.
        let distinctExistingEquipment = Set(previousSessions.map(\.equipmentId))
        let distinctExistingSites = Set(previousSessions.map(\.siteId))
        let distinctExistingNotes = Set(previousSessions.map(\.notes))
        let distinctExistingShifts = Set(previousSessions.map { ShiftEngine.resolvedShift(for: $0, schedules: db.shiftSchedules) })
        let hasHeterogeneousMetadata = distinctExistingEquipment.count > 1
            || distinctExistingSites.count > 1
            || distinctExistingNotes.count > 1
            || distinctExistingShifts.count > 1

        // 1. Refuse ambiguous text edits when the day has heterogeneous metadata or an active scheduled checkout AND session count changes
        let hasScheduledActiveSession = previousSessions.contains { $0.state == .active && $0.scheduledEndMinute != nil }
        if hasScheduledActiveSession && !parsed.tokens.isEmpty && parsed.tokens.count != previousSessions.count {
            throw DomainError.ambiguousSessionTextEdit(
                reason: "Ngày này đang có phiên đặt lịch tự ra ca. Hãy dùng Thêm phiên mới hoặc xóa trực tiếp từng phiên để giữ nguyên lịch tự ra ca và mã máy."
            )
        }
        if hasHeterogeneousMetadata && !parsed.tokens.isEmpty && parsed.tokens.count != previousSessions.count {
            let codes = previousSessions
                .compactMap { $0.equipmentId }
                .compactMap { id in db.equipment.first(where: { $0.id == id })?.code }
            var uniqueLabels = Array(Set(codes)).sorted()
            if previousSessions.contains(where: { $0.equipmentId == nil }) && !uniqueLabels.isEmpty {
                uniqueLabels.append("chưa gắn mã máy")
            }
            throw DomainError.ambiguousMultiEquipmentTextEdit(equipmentCodes: uniqueLabels.isEmpty ? ["nhiều Site/ghi chú"] : uniqueLabels)
        }

        // 2. Order-independent session identity matching (never maps by array position!)
        let isOneToOneCandidate = !previousSessions.isEmpty
            && parsed.tokens.count == previousSessions.count
            && !parsed.tokens.contains(where: \.crossesMidnight)

        var matchedSessionByTokenIdx: [Int: AttendanceSession] = [:]
        var isOneToOneUpdate = false

        if isOneToOneCandidate {
            let matchResult = matchTokensOrderIndependently(
                tokens: parsed.tokens,
                existingSessions: previousSessions,
                activateStartOnly: activateStartOnly,
                hasHeterogeneousMetadata: hasHeterogeneousMetadata
            )
            switch matchResult {
            case .matched(let mapping):
                matchedSessionByTokenIdx = mapping
                isOneToOneUpdate = true
            case .ambiguous(let reason):
                throw DomainError.ambiguousSessionTextEdit(reason: reason)
            }
        }

        let isScheduledFutureTokenAt: (Int, ParsedSessionToken) -> Bool = { _, token in
            guard source != .xlsxImport, workDate == todayDate, !token.crossesMidnight,
                  let s = token.startMinute, let e = token.endMinute, e > s, e > nowMinute, e <= 23 * 60 + 55 else {
                return false
            }
            return true
        }

        let isActiveTokenAt: (Int, ParsedSessionToken) -> Bool = { idx, token in
            if isScheduledFutureTokenAt(idx, token) { return true }
            guard token.isStartOnlyOpen && !token.isExplicitIncompleteMarker else { return false }
            if token.isExplicitActive || activateStartOnly { return true }
            if let matched = matchedSessionByTokenIdx[idx], matched.state == .active { return true }
            return false
        }

        let genuineIncompleteTokens = parsed.tokens.enumerated().filter { idx, token in
            token.isIncomplete && !isActiveTokenAt(idx, token)
        }
        if !allowIncomplete && !genuineIncompleteTokens.isEmpty {
            throw DomainError.invalidInput(parsed.warnings.joined(separator: "\n"))
        }

        // Enforce single active session per worker and non-overlap with completed sessions on the same day
        let activeTokens = parsed.tokens.enumerated().filter { idx, token in isActiveTokenAt(idx, token) }
        if activeTokens.count > 1 {
            throw DomainError.activeSessionAlreadyExists(workerName: db.workers[workerIdx].displayNameWithBirthYear)
        }
        if let (activeIdx, activeToken) = activeTokens.first, let activeStart = activeToken.startMinute {
            let activeEnd = isScheduledFutureTokenAt(activeIdx, activeToken) ? (activeToken.endMinute ?? 1440) : 1440
            let otherActive = db.sessions.filter { !$0.isDeleted && !previousIds.contains($0.id) && $0.workerId == workerId && $0.state == .active }
            for other in otherActive {
                if other.effectiveShiftDate == workDate || !ShiftEngine.isStalePreviousDayActive(other, schedules: db.shiftSchedules, now: now) {
                    throw DomainError.activeSessionAlreadyExists(workerName: db.workers[workerIdx].displayNameWithBirthYear)
                }
            }
            for (otherIdx, other) in parsed.tokens.enumerated() where otherIdx != activeIdx && !other.isIncomplete && !isActiveTokenAt(otherIdx, other) {
                guard let os = other.startMinute, let oe = other.endMinute else { continue }
                let effectiveEnd = other.crossesMidnight ? 1440 : oe
                if activeStart < effectiveEnd && os < activeEnd {
                    throw DomainError.overlappingSession(existingRange: other.rawText)
                }
            }
        }

        // 2b. Determine target per-token equipment & site from matched session identity (never positional!)
        var resolvedTokenMetadata: [(equipmentId: UUID?, siteId: UUID?, matchedExisting: AttendanceSession?)] = []
        for (idx, _) in parsed.tokens.enumerated() {
            if isOneToOneUpdate, let prev = matchedSessionByTokenIdx[idx] {
                // On heterogeneous days, ALWAYS preserve each matched session's own equipment & site.
                // On homogeneous days, keep previous equipment/site unless caller explicitly supplied a replacement.
                let resolvedEq = hasHeterogeneousMetadata ? prev.equipmentId : (equipmentId ?? prev.equipmentId)
                let resolvedSite = hasHeterogeneousMetadata ? prev.siteId : (siteId ?? prev.siteId)
                resolvedTokenMetadata.append((resolvedEq, resolvedSite, prev))
            } else {
                resolvedTokenMetadata.append((equipmentId, siteId, nil))
            }
        }

        // 3. Pre-validate worker overlaps, fixed-shift bounds & equipment conflicts BEFORE mutating anything
        let effectiveSiteForShift = siteId ?? db.workers[workerIdx].siteId
        let currentSiteShiftConfig = siteShiftConfig(in: db, siteId: effectiveSiteForShift)
        var inferredShiftByTokenIdx: [Int: (shift: WorkShift, window: ShiftTimeRange)] = [:]
        var futureStartApprovedTokenIndices = Set<Int>()
        for (idx, token) in parsed.tokens.enumerated() {
            let tokenEqId = resolvedTokenMetadata[idx].equipmentId
            let matchedPrev = resolvedTokenMetadata[idx].matchedExisting
            if let existing = matchedPrev,
               let exShift = existing.shift,
               let wStart = existing.shiftWindowStartMinute,
               let wEnd = existing.shiftWindowEndMinute {
                let win = ShiftTimeRange(startMinute: wStart, endMinute: wEnd)
                if isActiveTokenAt(idx, token) && !isScheduledFutureTokenAt(idx, token) {
                    throw DomainError.invalidInput(
                        "Phiên \(exShift.displayNameVietnamese) luôn cần giờ kết thúc dự kiến trong khung \(win.formattedRangeVietnamese) (không thể bỏ lịch tự ra ca)."
                    )
                }
                if !token.isIncomplete, let s = token.startMinute {
                    let plannedEnd = token.endMinute
                    if let boundErr = ShiftEngine.validateShiftBounds(
                        startMinute: s,
                        endMinute: plannedEnd,
                        shift: exShift,
                        window: win,
                        requireConcreteEnd: true
                    ) {
                        throw DomainError.invalidInput(boundErr)
                    }
                }
            } else if matchedPrev == nil && enforceFixedShiftForNewSessions && source != .xlsxImport && !token.isIncomplete {
                if token.crossesMidnight {
                    throw DomainError.invalidInput("Phiên mới phải nằm trong khung giờ của một ca cố định (Sáng, Chiều hoặc Tối) trong cùng ngày.")
                }
                guard let s = token.startMinute, let e = token.endMinute, e > s else {
                    throw DomainError.invalidInput("Nhập nhanh phiên mới phải có cả giờ vào và giờ ra nằm trong một ca cố định (Sáng, Chiều hoặc Tối).")
                }
                let matchingShifts = WorkShift.allCases.compactMap { sh -> (shift: WorkShift, window: ShiftTimeRange)? in
                    let w = currentSiteShiftConfig.range(for: sh)
                    return (s >= w.startMinute && e <= w.endMinute) ? (sh, w) : nil
                }
                guard matchingShifts.count == 1, let onlyMatch = matchingShifts.first else {
                    let rangesText = WorkShift.allCases.map { "\($0.shortNameVietnamese) \(currentSiteShiftConfig.range(for: $0).formattedRangeVietnamese)" }.joined(separator: ", ")
                    throw DomainError.invalidInput(
                        "Khoảng giờ \(token.rawText) không thuộc duy nhất một ca cố định (\(rangesText)). Hãy dùng Vào ca hoặc Thêm phiên mới để chọn ca."
                    )
                }
                inferredShiftByTokenIdx[idx] = onlyMatch
            }
            if isActiveTokenAt(idx, token) {
                if source != .xlsxImport && workDate == todayDate, let activeStart = token.startMinute, activeStart > nowMinute {
                    let unchangedStart = matchedPrev != nil && matchedPrev!.workDate == workDate && matchedPrev!.startMinute == activeStart
                    if !unchangedStart && !allowFutureStartToday {
                        throw DomainError.invalidInput("Giờ vào không được lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute))).")
                    }
                    futureStartApprovedTokenIndices.insert(idx)
                }
                if let eqId = tokenEqId,
                   let holderSession = db.sessions.first(where: { !$0.isDeleted && !previousIds.contains($0.id) && $0.state == .active && $0.equipmentId == eqId }) {
                    let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                    let holder = db.workers.first(where: { $0.id == holderSession.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    throw DomainError.equipmentOccupied(equipmentCode: code, holderName: holder)
                }
                if !allowEquipmentTimeOverlap,
                   let eqId = tokenEqId, let activeStart = token.startMinute,
                   let eqConflict = findEquipmentTimeConflict(
                    equipmentId: eqId,
                    workDate: workDate,
                    startMinute: activeStart,
                    endMinute: 1440,
                    in: db,
                    excludingSessionId: resolvedTokenMetadata[idx].matchedExisting?.id
                   ) {
                    if !previousIds.contains(eqConflict.id) {
                        let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                        let holder = db.workers.first(where: { $0.id == eqConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                        throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: eqConflict.formattedRangeVietnamese)
                    }
                }
                continue
            }
            guard !token.isIncomplete, let s = token.startMinute, let e = token.endMinute else { continue }
            if source != .xlsxImport {
                if !hasSessionStartArrived(workDate: workDate, startMinute: s, relativeTo: now) {
                    throw DomainError.invalidInput("Chưa đến giờ vào ca (\(MinuteFormatter.formatClockColon(s))). Không thể ra ca trước giờ vào.")
                }
                let endDay = token.crossesMidnight ? workDate.addingDays(1) : workDate
                let proposedEndDate = endDay.toStartOfDayDate().addingTimeInterval(TimeInterval(e * 60))
                if isFuturePayableEnd(proposedEndDate, relativeTo: now) {
                    let maxClock = MinuteFormatter.formatClockColon(MinuteFormatter.suggestedRoundedEndMinute(from: now))
                    throw DomainError.invalidInput("Không thể ghi nhận giờ ra trong tương lai (\(token.rawText); tối đa hiện tại là \(maxClock)).")
                }
            }
            let day1End = token.crossesMidnight ? 1440 : e

            if !allowEquipmentTimeOverlap, let eqId = tokenEqId {
                for other in db.sessions where !other.isDeleted && !previousIds.contains(other.id) && other.workDate == workDate && other.equipmentId == eqId {
                    if other.state == .completed, let es = other.startMinute, let ee = other.endMinute, ee > es, s < ee && day1End > es {
                        let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                        let holder = db.workers.first(where: { $0.id == other.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                        throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: other.formattedRangeVietnamese)
                    }
                    if other.state == .active, let es = other.startMinute, day1End > es {
                        let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                        let holder = db.workers.first(where: { $0.id == other.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                        throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: other.formattedRangeVietnamese)
                    }
                }
            }

            if token.crossesMidnight {
                let nextDay = workDate.addingDays(1)
                let nextDayExisting = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == nextDay }
                if let overlap = SessionTextParser.findOverlap(startMinute: 0, endMinute: e, existingSessions: nextDayExisting) {
                    throw DomainError.overlappingSession(existingRange: "\(nextDay.displayDDMM): \(overlap.formattedRangeVietnamese)")
                }
                if !allowEquipmentTimeOverlap,
                   let eqId = tokenEqId,
                   let eqConflict = findEquipmentTimeConflict(equipmentId: eqId, workDate: nextDay, startMinute: 0, endMinute: e, in: db) {
                    let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                    let holder = db.workers.first(where: { $0.id == eqConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: "\(nextDay.displayDDMM): \(eqConflict.formattedRangeVietnamese)")
                }
            }
        }

        // 4. In-place 1-to-1 update path: preserves stable IDs, equipment, sites, and generates ZERO mutations if unchanged!
        if isOneToOneUpdate {
            var resulting: [AttendanceSession] = []
            var anyChanged = false
            for (idx, token) in parsed.tokens.enumerated() {
                let meta = resolvedTokenMetadata[idx]
                guard let existing = meta.matchedExisting,
                      let dbIdx = db.sessions.firstIndex(where: { $0.id == existing.id }) else { continue }

                let targetIsActive = isActiveTokenAt(idx, token)
                let targetIsScheduledFuture = isScheduledFutureTokenAt(idx, token)
                let targetState: SessionState = targetIsActive ? .active : (token.isIncomplete ? .incomplete : .completed)
                let targetStart = token.startMinute
                let targetEnd = targetIsActive ? nil : token.endMinute
                let targetScheduledEnd: Int? = targetIsScheduledFuture ? token.endMinute : nil
                let targetRaw = (targetState == .incomplete) ? token.rawText : nil
                let targetIssue = (targetState == .incomplete) ? token.validationIssue : nil

                let unchanged = existing.state == targetState &&
                    existing.startMinute == targetStart &&
                    existing.endMinute == targetEnd &&
                    existing.scheduledEndMinute == targetScheduledEnd &&
                    existing.equipmentId == meta.equipmentId &&
                    existing.siteId == meta.siteId &&
                    existing.rawInputText == targetRaw &&
                    existing.validationIssue == targetIssue

                if unchanged {
                    resulting.append(existing)
                    continue
                }

                anyChanged = true
                var updated = existing
                updated.startMinute = targetStart
                updated.endMinute = targetEnd
                updated.scheduledEndMinute = targetScheduledEnd
                if targetIsScheduledFuture {
                    updated.scheduledCheckoutAt = (existing.scheduledEndMinute == targetScheduledEnd) ? (existing.scheduledCheckoutAt ?? now) : now
                } else {
                    updated.scheduledCheckoutAt = nil
                }
                updated.state = targetState
                updated.equipmentId = meta.equipmentId
                updated.siteId = meta.siteId
                updated.rawInputText = targetRaw
                updated.validationIssue = targetIssue
                updated.updatedAt = now
                updated.revision += 1
                db.sessions[dbIdx] = updated
                resulting.append(updated)

                let shouldApproveQuickFuture = targetIsActive && workDate == todayDate && allowFutureStartToday
                let isUnchangedActiveStart = targetIsActive && existing.workDate == workDate && existing.startMinute == targetStart
                let quickApprovalFlag: Bool? = shouldApproveQuickFuture ? true : (isUnchangedActiveStart ? nil : false)
                let quickSchedAuth = targetScheduledEnd.map {
                    OfflineScheduledCheckoutAuthorization(
                        authorizationId: UUID(),
                        workDate: workDate,
                        scheduledEndMinute: $0,
                        authorizedAt: now
                    )
                }
                recordMutation(
                    in: &db,
                    entity: .session,
                    entityId: updated.id,
                    baseRevision: existing.revision,
                    now: now,
                    workDate: workDate,
                    workerId: workerId,
                    allowFutureStartToday: quickApprovalFlag,
                    approvedFutureStartWorkDate: shouldApproveQuickFuture ? workDate : nil,
                    approvedFutureStartMinute: shouldApproveQuickFuture ? targetStart : nil,
                    scheduledAuthorization: quickSchedAuth
                )
                // Updates active or historical EquipmentAssignment IN PLACE so server session_id + equipment_id stay 100% consistent!
                syncEquipmentAssignment(in: &db, for: updated, now: now, source: source)
            }

            let orderedResult = resulting.sorted { lhs, rhs in
                let ls = lhs.startMinute ?? Int.max
                let rs = rhs.startMinute ?? Int.max
                if ls != rs { return ls < rs }
                return (lhs.endMinute ?? Int.max) < (rhs.endMinute ?? Int.max)
            }

            if anyChanged {
                db.workers[workerIdx].lastUsedAt = now
                recordAudit(
                    in: &db,
                    entityType: "day_attendance",
                    entityId: "\(workerId.uuidString)|\(workDate.isoString)",
                    action: "edit",
                    now: now,
                    source: source,
                    summary: "Cập nhật chấm công ngày \(workDate.displayDDMM) (giữ nguyên mã máy từng phiên): \(text)",
                    before: previousSessions,
                    after: orderedResult
                )
            }
            return orderedResult
        }

        // 5. Full replace path (only reached when day had no heterogeneous equipment/site metadata OR clearing the day)
        for idx in db.sessions.indices {
            if !db.sessions[idx].isDeleted && db.sessions[idx].workerId == workerId && db.sessions[idx].workDate == workDate {
                let prevRev = db.sessions[idx].revision
                db.sessions[idx].deletedAt = now
                db.sessions[idx].updatedAt = now
                db.sessions[idx].revision += 1
                let deletedSession = db.sessions[idx]
                recordMutation(in: &db, entity: .session, entityId: deletedSession.id, baseRevision: prevRev, now: now, workDate: workDate, workerId: workerId)
                syncEquipmentAssignment(in: &db, for: deletedSession, now: now, source: source)
            }
        }

        var created: [AttendanceSession] = []
        for (idx, token) in parsed.tokens.enumerated() {
            let inferred = inferredShiftByTokenIdx[idx]
            if isActiveTokenAt(idx, token), let s = token.startMinute {
                let targetScheduledEnd: Int? = isScheduledFutureTokenAt(idx, token) ? token.endMinute : nil
                let active = AttendanceSession(
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: s,
                    endMinute: nil,
                    state: .active,
                    shift: inferred?.shift,
                    shiftDate: inferred != nil ? workDate : nil,
                    shiftWindowStartMinute: inferred?.window.startMinute,
                    shiftWindowEndMinute: inferred?.window.endMinute,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    scheduledEndMinute: targetScheduledEnd,
                    scheduledCheckoutAt: targetScheduledEnd != nil ? now : nil,
                    source: source,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(active)
                created.append(active)
                let shouldApproveCreatedQuickFuture = (workDate == todayDate && allowFutureStartToday)
                let quickSchedAuth = targetScheduledEnd.map {
                    OfflineScheduledCheckoutAuthorization(
                        authorizationId: UUID(),
                        workDate: workDate,
                        scheduledEndMinute: $0,
                        authorizedAt: now
                    )
                }
                recordMutation(
                    in: &db,
                    entity: .session,
                    entityId: active.id,
                    baseRevision: 0,
                    now: now,
                    workDate: workDate,
                    workerId: workerId,
                    allowFutureStartToday: shouldApproveCreatedQuickFuture ? true : false,
                    approvedFutureStartWorkDate: shouldApproveCreatedQuickFuture ? workDate : nil,
                    approvedFutureStartMinute: shouldApproveCreatedQuickFuture ? s : nil,
                    scheduledAuthorization: quickSchedAuth
                )
                syncEquipmentAssignment(in: &db, for: active, now: now, source: source)
            } else if token.isIncomplete {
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
                    shift: s >= 17 * 60 ? .evening : nil,
                    shiftDate: workDate,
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
                    shift: s >= 17 * 60 ? .evening : nil,
                    shiftDate: workDate,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    splitGroupId: groupId,
                    source: source,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(part1)
                db.sessions.append(part2)
                created.append(part1)
                created.append(part2)
                recordMutation(in: &db, entity: .session, entityId: part1.id, baseRevision: 0, now: now, workDate: workDate, workerId: workerId)
                recordMutation(in: &db, entity: .session, entityId: part2.id, baseRevision: 0, now: now, workDate: nextDay, workerId: workerId)
                syncHistoricalEquipmentAssignment(in: &db, for: part1, now: now, source: source)
                syncHistoricalEquipmentAssignment(in: &db, for: part2, now: now, source: source)
            } else if let s = token.startMinute, let e = token.endMinute {
                let session = AttendanceSession(
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: s,
                    endMinute: e,
                    state: .completed,
                    shift: inferred?.shift,
                    shiftDate: inferred != nil ? workDate : nil,
                    shiftWindowStartMinute: inferred?.window.startMinute,
                    shiftWindowEndMinute: inferred?.window.endMinute,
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
                syncHistoricalEquipmentAssignment(in: &db, for: session, now: now, source: source)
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

    /// Adds or updates a single structured session in either `.active` (`endMinute == nil`) or `.completed` (`endMinute != nil`) state.
    /// - Enforces worker overlap prevention, single active session per worker, equipment availability/overlap checks,
    ///   mandatory equipment on new active check-ins (while preserving unknown equipment when editing imported/historical records),
    ///   and in-place `EquipmentAssignment` updates so active equipment corrections stay 100% consistent with SQLite.
    @discardableResult
    public static func upsertStructuredSession(
        in db: inout DatabaseSnapshot,
        sessionId: UUID? = nil,
        workerId: UUID,
        workDate: WorkDate,
        startMinute: Int,
        endMinute: Int?,
        crossesMidnight: Bool = false,
        shift: WorkShift? = nil,
        updateShift: Bool = false,
        equipmentId: UUID? = nil,
        siteId: UUID? = nil,
        notes: String = "",
        requireEquipmentForNewActive: Bool = true,
        allowEquipmentTimeOverlap: Bool = true,
        allowFutureStartToday: Bool = false,
        enforceFixedShiftForNewSessions: Bool = false,
        shiftWindowOverride: ShiftTimeRange? = nil,
        plannedIdentities: PlannedSubmissionIdentities? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> [AttendanceSession] {
        if sessionId == nil,
           let planned = plannedIdentities,
           let existing = db.sessions.first(where: { $0.id == planned.sessionId && !$0.isDeleted }) {
            return [existing]
        }
        guard let workerIdx = db.workers.firstIndex(where: { $0.id == workerId }) else {
            throw DomainError.workerNotFound(workerId)
        }
        // Only reject soft-deleted workers when creating a brand-new active check-in;
        // allow editing existing historical sessions of a soft-deleted worker!
        if db.workers[workerIdx].isDeleted && sessionId == nil && endMinute == nil {
            throw DomainError.workerNotFound(workerId)
        }
        guard (0...1439).contains(startMinute) else {
            throw DomainError.invalidInput("Giờ bắt đầu không hợp lệ.")
        }

        let worker = db.workers[workerIdx]
        let isActiveTarget = (endMinute == nil)
        let effectiveSiteIdForShift = siteId ?? worker.siteId
        if sessionId == nil || isActiveTarget {
            try ensureOperationalSite(effectiveSiteIdForShift, in: db)
        }

        // Authoritative fixed-shift boundary validation (v2.12.0 / v2.12.1):
        // - Brand-new shift-bound sessions validate against the Site's current `shiftConfig[shift]`, require a concrete
        //   end time within bounds, and snapshot bounds onto the session.
        // - Existing shift-bound sessions (`existingHasBounds`) preserve immutable shift & bounds and cannot clear
        //   `scheduledEndMinute` while remaining `.active`.
        // - Legacy unclassified (`shift == nil`) and legacy classified-without-bounds sessions remain editable without
        //   retroactively imposing new bounds.
        let existingForShiftBounds = sessionId.flatMap { sid in db.sessions.first(where: { $0.id == sid && !$0.isDeleted }) }
        let existingHasBounds = existingForShiftBounds?.shift != nil
            && existingForShiftBounds?.shiftWindowStartMinute != nil
            && existingForShiftBounds?.shiftWindowEndMinute != nil
        if existingHasBounds && updateShift && shift == nil {
            throw DomainError.invalidInput("Không thể gỡ ca cố định khỏi phiên chấm công đã phân ca.")
        }
        if existingForShiftBounds == nil && enforceFixedShiftForNewSessions && source != .xlsxImport && shift == nil {
            throw DomainError.invalidInput("Phiên chấm công mới bắt buộc phải thuộc một ca cố định (Sáng, Chiều hoặc Tối).")
        }
        let resolvedEffectiveShift: WorkShift? = updateShift ? shift : (shift ?? existingForShiftBounds?.shift)
        var resolvedShiftWindowStart: Int? = existingForShiftBounds?.shiftWindowStartMinute
        var resolvedShiftWindowEnd: Int? = existingForShiftBounds?.shiftWindowEndMinute
        if let activeShift = resolvedEffectiveShift {
            let isNewShiftBound = (existingForShiftBounds == nil) || (existingForShiftBounds?.shift != activeShift)
            if isNewShiftBound {
                let win = shiftWindowOverride ?? siteShiftConfig(in: db, siteId: effectiveSiteIdForShift).range(for: activeShift)
                resolvedShiftWindowStart = win.startMinute
                resolvedShiftWindowEnd = win.endMinute
                if let boundErr = ShiftEngine.validateShiftBounds(
                    startMinute: startMinute,
                    endMinute: endMinute,
                    shift: activeShift,
                    window: win,
                    requireConcreteEnd: enforceFixedShiftForNewSessions
                ) {
                    throw DomainError.invalidInput(boundErr)
                }
            } else if let wStart = existingForShiftBounds?.shiftWindowStartMinute,
                      let wEnd = existingForShiftBounds?.shiftWindowEndMinute {
                if let boundErr = ShiftEngine.validateShiftBounds(
                    startMinute: startMinute,
                    endMinute: endMinute,
                    shift: activeShift,
                    window: ShiftTimeRange(startMinute: wStart, endMinute: wEnd),
                    requireConcreteEnd: true
                ) {
                    throw DomainError.invalidInput(boundErr)
                }
            }
        } else {
            resolvedShiftWindowStart = nil
            resolvedShiftWindowEnd = nil
        }

        if isActiveTarget {
            let todayDate = WorkDate(date: now)
            let nowMinute = MinuteFormatter.minuteOfDay(from: now)
            if workDate > todayDate {
                throw DomainError.invalidInput("Không thể chấm công cho ngày trong tương lai.")
            }
            if workDate < todayDate {
                throw DomainError.invalidInput("Không thể đặt trạng thái Đang làm cho ngày trước hôm nay. Hãy nhập giờ ra để hoàn tất phiên ngày cũ.")
            }
            let existingBeforeForStartCheck = sessionId.flatMap { sid in db.sessions.first(where: { $0.id == sid && !$0.isDeleted }) }
            let startUnchangedOnEdit = existingBeforeForStartCheck != nil &&
                existingBeforeForStartCheck!.workDate == workDate &&
                existingBeforeForStartCheck!.startMinute == startMinute
            let isSameDayFutureStart = (workDate == todayDate && startMinute > nowMinute)
            if isSameDayFutureStart && !startUnchangedOnEdit && !allowFutureStartToday {
                throw DomainError.invalidInput("Giờ vào không được lớn hơn giờ hiện tại (\(MinuteFormatter.formatClockColon(nowMinute))).")
            }
            let shouldApproveActiveFuture = (workDate == todayDate && allowFutureStartToday)
            let markFutureStartApproved: Bool? = shouldApproveActiveFuture ? true : (startUnchangedOnEdit ? nil : false)

            // Require equipment for ordinary new active check-ins; allow nil when editing an existing imported/historical session
            if sessionId == nil && requireEquipmentForNewActive && equipmentId == nil {
                throw DomainError.equipmentRequired
            }

            // Prevent multiple simultaneous active sessions on today,
            // while transitioning any stale previous-day active sessions cleanly to `.incomplete`.
            var staleToTransition: [UUID] = []
            for s in db.sessions where !s.isDeleted && s.id != sessionId && s.workerId == workerId && s.state == .active {
                if ShiftEngine.isStalePreviousDayActive(s, schedules: db.shiftSchedules, now: now) {
                    staleToTransition.append(s.id)
                } else {
                    throw DomainError.activeSessionAlreadyExists(workerName: worker.displayNameWithBirthYear)
                }
            }

            // Active session starting at `startMinute` cannot overlap completed sessions on `workDate`
            let sameDayCompleted = db.sessions.filter { !$0.isDeleted && $0.id != sessionId && $0.workerId == workerId && $0.workDate == workDate && $0.state == .completed }
            if let overlap = sameDayCompleted.first(where: { s in
                guard let ee = s.endMinute else { return false }
                return startMinute < ee
            }) {
                throw DomainError.overlappingSession(existingRange: overlap.formattedRangeVietnamese)
            }

            let existingSessionForActive = sessionId.flatMap { sid in db.sessions.first(where: { $0.id == sid && !$0.isDeleted }) }
            var newlyApprovedActiveConflicts: [AttendanceSession] = []
            if let eqId = equipmentId {
                guard let eq = db.equipment.first(where: { $0.id == eqId && !$0.isDeleted }) else {
                    throw DomainError.equipmentNotFound(eqId)
                }
                for holder in db.sessions where !holder.isDeleted && holder.id != sessionId && holder.state == .active && holder.equipmentId == eqId {
                    if ShiftEngine.isStalePreviousDayActive(holder, schedules: db.shiftSchedules, now: now) {
                        if !staleToTransition.contains(holder.id) { staleToTransition.append(holder.id) }
                    } else {
                        let holderName = db.workers.first(where: { $0.id == holder.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                        throw DomainError.equipmentOccupied(equipmentCode: eq.code, holderName: holderName)
                    }
                }
                let alreadyApproved = existingSessionForActive?.approvedConflictSessionIds(for: eqId) ?? []
                let unapproved = findEquipmentTimeConflicts(
                    equipmentId: eqId,
                    workDate: workDate,
                    startMinute: startMinute,
                    endMinute: 1440,
                    in: db,
                    excludingSessionId: sessionId,
                    approvedConflictSessionIds: alreadyApproved
                )
                if let firstConflict = unapproved.first, !allowEquipmentTimeOverlap {
                    let holderName = db.workers.first(where: { $0.id == firstConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    throw DomainError.equipmentTimeConflict(equipmentCode: eq.code, holderName: holderName, existingRange: firstConflict.formattedRangeVietnamese)
                }
                newlyApprovedActiveConflicts = unapproved
            }

            for staleId in staleToTransition {
                _ = try transitionStaleSessionToIncomplete(in: &db, sessionId: staleId, now: now, source: source)
            }
            if !newlyApprovedActiveConflicts.isEmpty, let eqId = equipmentId {
                let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                for c in newlyApprovedActiveConflicts {
                    let holderName = db.workers.first(where: { $0.id == c.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    recordAudit(
                        in: &db,
                        entityType: "equipment_overlap",
                        entityId: eqId.uuidString,
                        action: "equipment_overlap_override",
                        now: now,
                        source: source,
                        summary: "Quản lý xác nhận cấp máy \(code) cho \(worker.displayNameWithBirthYear) dù trùng giờ với \(holderName) (\(c.formattedRangeVietnamese))",
                        before: c,
                        after: Optional<AttendanceSession>.none
                    )
                }
            }

            db.workers[workerIdx].lastUsedAt = now
            if let eqId = equipmentId, let eqIdx = db.equipment.firstIndex(where: { $0.id == eqId }) {
                db.equipment[eqIdx].lastUsedAt = now
            }
            if let siteId, let sIdx = db.sites.firstIndex(where: { $0.id == siteId }) {
                db.sites[sIdx].lastUsedAt = now
            }

            if let sessionId, let idx = db.sessions.firstIndex(where: { $0.id == sessionId && !$0.isDeleted }) {
                let before = db.sessions[idx]
                let targetShift: WorkShift? = updateShift ? shift : (shift ?? before.shift)
                let mergedApprovals: [EquipmentOverlapApproval]? = {
                    guard let eqId = equipmentId else { return nil }
                    let base = (before.equipmentId == eqId) ? before.approvedEquipmentOverlaps : nil
                    return mergeOverlapApprovals(existing: base, newlyApprovedSessions: newlyApprovedActiveConflicts, equipmentId: eqId, now: now)
                }()
                let unchanged = before.workDate == workDate &&
                    before.startMinute == startMinute &&
                    before.endMinute == nil &&
                    before.scheduledEndMinute == nil &&
                    before.state == .active &&
                    before.shift == targetShift &&
                    before.equipmentId == equipmentId &&
                    before.siteId == siteId &&
                    before.notes == notes &&
                    before.approvedEquipmentOverlaps == mergedApprovals
                if unchanged {
                    return [before]
                }

                var updated = before
                updated.workDate = workDate
                updated.startMinute = startMinute
                updated.endMinute = nil
                updated.scheduledEndMinute = nil
                updated.scheduledCheckoutAt = nil
                updated.state = .active
                updated.shift = targetShift
                updated.equipmentId = equipmentId
                updated.siteId = siteId
                updated.rawInputText = nil
                updated.validationIssue = nil
                updated.splitGroupId = nil
                updated.approvedEquipmentOverlaps = mergedApprovals
                updated.notes = notes
                updated.updatedAt = now
                updated.revision += 1
                db.sessions[idx] = updated

                recordMutation(
                    in: &db,
                    entity: .session,
                    entityId: updated.id,
                    baseRevision: before.revision,
                    now: now,
                    workDate: workDate,
                    workerId: workerId,
                    allowFutureStartToday: markFutureStartApproved,
                    approvedFutureStartWorkDate: shouldApproveActiveFuture ? workDate : nil,
                    approvedFutureStartMinute: shouldApproveActiveFuture ? startMinute : nil
                )
                syncEquipmentAssignment(in: &db, for: updated, now: now, source: source)
                recordAudit(
                    in: &db,
                    entityType: "session",
                    entityId: updated.id.uuidString,
                    action: before.equipmentId != equipmentId ? "correct_equipment" : "edit",
                    now: now,
                    source: source,
                    summary: "Cập nhật phiên đang làm \(updated.formattedRangeVietnamese)",
                    before: before,
                    after: updated
                )
                return [updated]
            } else {
                let createdApprovals: [EquipmentOverlapApproval]? = equipmentId.flatMap {
                    mergeOverlapApprovals(existing: nil, newlyApprovedSessions: newlyApprovedActiveConflicts, equipmentId: $0, now: now)
                }
                let created = AttendanceSession(
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: startMinute,
                    endMinute: nil,
                    state: .active,
                    shift: shift,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    approvedEquipmentOverlaps: createdApprovals,
                    source: source,
                    notes: notes,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(created)
                recordMutation(
                    in: &db,
                    entity: .session,
                    entityId: created.id,
                    baseRevision: 0,
                    now: now,
                    workDate: workDate,
                    workerId: workerId,
                    allowFutureStartToday: markFutureStartApproved,
                    approvedFutureStartWorkDate: shouldApproveActiveFuture ? workDate : nil,
                    approvedFutureStartMinute: shouldApproveActiveFuture ? startMinute : nil
                )
                syncEquipmentAssignment(in: &db, for: created, now: now, source: source)
                recordAudit(
                    in: &db,
                    entityType: "session",
                    entityId: created.id.uuidString,
                    action: "create",
                    now: now,
                    source: source,
                    summary: "Thêm phiên đang làm \(created.formattedRangeVietnamese)",
                    before: Optional<AttendanceSession>.none,
                    after: created
                )
                return [created]
            }
        }

        // Completed session path (endMinute != nil)
        let resolvedEndMinute = endMinute!
        if !crossesMidnight {
            guard (1...1440).contains(resolvedEndMinute), resolvedEndMinute > startMinute else {
                throw DomainError.invalidInput("Giờ kết thúc phải sau giờ bắt đầu.")
            }
        } else {
            guard (1...1439).contains(resolvedEndMinute) else {
                throw DomainError.invalidInput("Giờ kết thúc ngày hôm sau không hợp lệ.")
            }
        }

        if source != .xlsxImport {
            let todayDate = WorkDate(date: now)
            if workDate > todayDate {
                throw DomainError.invalidInput("Không thể chấm công cho ngày trong tương lai.")
            }
            // Same-day future checkout end time (v2.11.0 / v2.11.7): NEVER mark future minutes as already completed!
            // Supports BOTH ongoing active sessions and authorized complete same-day future attendance ranges
            // (e.g. creating 07:30–11:30 at 00:06 with explicit future-start approval):
            // creates/keeps session `.active` with `scheduledEndMinute = resolvedEndMinute` and reserves custody immediately.
            if workDate == todayDate && !crossesMidnight && resolvedEndMinute > MinuteFormatter.minuteOfDay(from: now) {
                guard resolvedEndMinute <= 23 * 60 + 55 else {
                    throw DomainError.invalidInput("Giờ hẹn tự ra ca muộn nhất là 23h55 trong ngày.")
                }
                if let existingId = sessionId,
                   let existing = db.sessions.first(where: { $0.id == existingId && !$0.isDeleted }),
                   existing.state == .active {
                    // Apply startMinute / equipment / site / notes edits in place WITHOUT stripping scheduledEndMinute
                    // on shift-bound active sessions, then update scheduledCheckout to resolvedEndMinute.
                    let existingIndex = db.sessions.firstIndex(where: { $0.id == existingId })!
                    var working = db
                    // Validate worker/equipment conflicts via non-shift-bound active update helper path:
                    let temporarilyClearedBounds = (existing.shift != nil && existing.shiftWindowStartMinute != nil && existing.shiftWindowEndMinute != nil)
                    if temporarilyClearedBounds {
                        working.sessions[existingIndex].shiftWindowStartMinute = nil
                        working.sessions[existingIndex].shiftWindowEndMinute = nil
                    }
                    _ = try upsertStructuredSession(
                        in: &working,
                        sessionId: existingId,
                        workerId: workerId,
                        workDate: workDate,
                        startMinute: startMinute,
                        endMinute: nil,
                        crossesMidnight: false,
                        shift: resolvedEffectiveShift,
                        updateShift: updateShift,
                        equipmentId: equipmentId,
                        siteId: siteId,
                        notes: notes,
                        allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                        allowFutureStartToday: allowFutureStartToday,
                        now: now,
                        source: source
                    )
                    if let ws = resolvedShiftWindowStart, let we = resolvedShiftWindowEnd,
                       let updatedIdx = working.sessions.firstIndex(where: { $0.id == existingId }) {
                        working.sessions[updatedIdx].shiftWindowStartMinute = ws
                        working.sessions[updatedIdx].shiftWindowEndMinute = we
                    }
                    let scheduled = try scheduleCheckout(
                        in: &working,
                        sessionId: existingId,
                        scheduledEndMinute: resolvedEndMinute,
                        now: now,
                        source: source
                    )
                    db = working
                    return [scheduled]
                } else if sessionId == nil {
                    guard let eqId = equipmentId else {
                        throw DomainError.equipmentRequired
                    }
                    let anchoredStart = workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMinute * 60))
                    var activeCreated = try startRealTimeSession(
                        in: &db,
                        workerId: workerId,
                        equipmentId: eqId,
                        siteId: siteId,
                        shift: shift,
                        notes: notes,
                        startTime: anchoredStart,
                        allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                        allowFutureStartToday: allowFutureStartToday,
                        plannedIdentities: plannedIdentities,
                        now: now,
                        source: source
                    )
                    if let ws = resolvedShiftWindowStart, let we = resolvedShiftWindowEnd,
                       let createdIdx = db.sessions.firstIndex(where: { $0.id == activeCreated.id }) {
                        db.sessions[createdIdx].shiftWindowStartMinute = ws
                        db.sessions[createdIdx].shiftWindowEndMinute = we
                        activeCreated = db.sessions[createdIdx]
                    }
                    let scheduled = try scheduleCheckout(
                        in: &db,
                        sessionId: activeCreated.id,
                        scheduledEndMinute: resolvedEndMinute,
                        now: now,
                        source: source,
                        plannedSessionOperationId: plannedIdentities?.sessionOperationId
                    )
                    return [scheduled]
                } else {
                    throw DomainError.invalidInput("Không thể ghi nhận giờ ra tương lai trên phiên đã hoàn tất.")
                }
            }
            if !hasSessionStartArrived(workDate: workDate, startMinute: startMinute, relativeTo: now) {
                throw DomainError.invalidInput("Chưa đến giờ vào ca (\(MinuteFormatter.formatClockColon(startMinute))). Không thể ra ca trước giờ vào.")
            }
            let endDay = crossesMidnight ? workDate.addingDays(1) : workDate
            let proposedEndDate = endDay.toStartOfDayDate().addingTimeInterval(TimeInterval(resolvedEndMinute * 60))
            if isFuturePayableEnd(proposedEndDate, relativeTo: now) {
                let maxClock = MinuteFormatter.formatClockColon(MinuteFormatter.suggestedRoundedEndMinute(from: now))
                throw DomainError.invalidInput("Không thể ghi nhận giờ ra trong tương lai (tối đa hiện tại là \(maxClock)).")
            }
        }

        let effectiveDay1End = crossesMidnight ? 1440 : resolvedEndMinute
        let sameDay = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate }
        if let overlap = SessionTextParser.findOverlap(
            startMinute: startMinute,
            endMinute: effectiveDay1End,
            existingSessions: sameDay,
            excludingSessionId: sessionId
        ) {
            throw DomainError.overlappingSession(existingRange: overlap.formattedRangeVietnamese)
        }
        // Also ensure completed session doesn't overlap an active session on the same day
        if let activeConflict = sameDay.first(where: { $0.id != sessionId && $0.state == .active && ($0.startMinute ?? Int.max) < effectiveDay1End }) {
            throw DomainError.overlappingSession(existingRange: activeConflict.formattedRangeVietnamese)
        }

        let existingSessionForCompleted = sessionId.flatMap { sid in db.sessions.first(where: { $0.id == sid && !$0.isDeleted }) }
        var newlyApprovedCompletedConflicts: [AttendanceSession] = []
        if let eqId = equipmentId {
            // Allow preserving an already-assigned soft-deleted equipment on existing historical edits
            let existingEqId = existingSessionForCompleted?.equipmentId
            guard db.equipment.contains(where: { $0.id == eqId && (!$0.isDeleted || eqId == existingEqId) }) else {
                throw DomainError.equipmentNotFound(eqId)
            }
            let alreadyApproved = existingSessionForCompleted?.approvedConflictSessionIds(for: eqId) ?? []
            let day1Conflicts = findEquipmentTimeConflicts(
                equipmentId: eqId,
                workDate: workDate,
                startMinute: startMinute,
                endMinute: effectiveDay1End,
                in: db,
                excludingSessionId: sessionId,
                approvedConflictSessionIds: alreadyApproved
            )
            if let firstConflict = day1Conflicts.first, !allowEquipmentTimeOverlap {
                let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                let holder = db.workers.first(where: { $0.id == firstConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: firstConflict.formattedRangeVietnamese)
            }
            newlyApprovedCompletedConflicts.append(contentsOf: day1Conflicts)
        }

        if crossesMidnight {
            let nextDay = workDate.addingDays(1)
            let nextDayExisting = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == nextDay }
            if let overlap = SessionTextParser.findOverlap(startMinute: 0, endMinute: resolvedEndMinute, existingSessions: nextDayExisting) {
                throw DomainError.overlappingSession(existingRange: "\(nextDay.displayDDMM): \(overlap.formattedRangeVietnamese)")
            }
            if let eqId = equipmentId {
                let alreadyApproved = existingSessionForCompleted?.approvedConflictSessionIds(for: eqId) ?? []
                let day2Conflicts = findEquipmentTimeConflicts(
                    equipmentId: eqId,
                    workDate: nextDay,
                    startMinute: 0,
                    endMinute: resolvedEndMinute,
                    in: db,
                    excludingSessionId: sessionId,
                    approvedConflictSessionIds: alreadyApproved
                )
                if let firstConflict = day2Conflicts.first, !allowEquipmentTimeOverlap {
                    let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                    let holder = db.workers.first(where: { $0.id == firstConflict.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                    throw DomainError.equipmentTimeConflict(equipmentCode: code, holderName: holder, existingRange: "\(nextDay.displayDDMM): \(firstConflict.formattedRangeVietnamese)")
                }
                newlyApprovedCompletedConflicts.append(contentsOf: day2Conflicts)
            }
        }

        if !newlyApprovedCompletedConflicts.isEmpty, let eqId = equipmentId {
            let code = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
            for c in newlyApprovedCompletedConflicts {
                let holder = db.workers.first(where: { $0.id == c.workerId })?.displayNameWithBirthYear ?? "Nhân công khác"
                recordAudit(
                    in: &db,
                    entityType: "equipment_overlap",
                    entityId: eqId.uuidString,
                    action: "equipment_overlap_override",
                    now: now,
                    source: source,
                    summary: "Quản lý xác nhận ghi nhận máy \(code) cho \(worker.displayNameWithBirthYear) dù trùng giờ với \(holder) (\(c.formattedRangeVietnamese))",
                    before: c,
                    after: Optional<AttendanceSession>.none
                )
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
            let targetShift: WorkShift? = updateShift ? shift : (shift ?? before.shift)
            let operationalDate = before.effectiveShiftDate
            let mergedApprovals: [EquipmentOverlapApproval]? = {
                guard let eqId = equipmentId else { return nil }
                let base = (before.equipmentId == eqId) ? before.approvedEquipmentOverlaps : nil
                return mergeOverlapApprovals(existing: base, newlyApprovedSessions: newlyApprovedCompletedConflicts, equipmentId: eqId, now: now)
            }()

            var updated = before
            updated.workDate = workDate
            updated.startMinute = startMinute
            updated.endMinute = effectiveDay1End
            updated.state = .completed
            updated.shift = targetShift
            updated.shiftDate = crossesMidnight ? operationalDate : before.shiftDate
            updated.shiftWindowStartMinute = resolvedShiftWindowStart
            updated.shiftWindowEndMinute = resolvedShiftWindowEnd
            updated.equipmentId = equipmentId
            updated.siteId = siteId
            updated.rawInputText = nil
            updated.validationIssue = nil
            updated.splitGroupId = groupId
            updated.approvedEquipmentOverlaps = mergedApprovals
            updated.notes = notes
            updated.updatedAt = now
            updated.revision += 1
            db.sessions[idx] = updated
            recordMutation(in: &db, entity: .session, entityId: updated.id, baseRevision: before.revision, now: now, workDate: workDate, workerId: workerId, allowFutureStartToday: false)
            syncEquipmentAssignment(in: &db, for: updated, now: now, source: source)

            var out = [updated]
            if crossesMidnight {
                let nextDay = workDate.addingDays(1)
                let part2 = AttendanceSession(
                    workerId: workerId,
                    workDate: nextDay,
                    startMinute: 0,
                    endMinute: resolvedEndMinute,
                    state: .completed,
                    shift: targetShift,
                    shiftDate: operationalDate,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    splitGroupId: groupId,
                    approvedEquipmentOverlaps: mergedApprovals,
                    source: source,
                    notes: notes,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(part2)
                out.append(part2)
                recordMutation(in: &db, entity: .session, entityId: part2.id, baseRevision: 0, now: now, workDate: nextDay, workerId: workerId)
                syncEquipmentAssignment(in: &db, for: part2, now: now, source: source)
            }
            recordAudit(
                in: &db,
                entityType: "session",
                entityId: updated.id.uuidString,
                action: before.state == .active ? "check_out" : "edit",
                now: now,
                source: source,
                summary: before.state == .active ? "Kết thúc phiên \(updated.formattedRangeVietnamese)" : "Chỉnh sửa phiên \(updated.formattedRangeVietnamese)",
                before: before,
                after: updated
            )
            return out
        } else {
            let createdApprovals: [EquipmentOverlapApproval]? = equipmentId.flatMap {
                mergeOverlapApprovals(existing: nil, newlyApprovedSessions: newlyApprovedCompletedConflicts, equipmentId: $0, now: now)
            }
            let created = AttendanceSession(
                id: plannedIdentities?.sessionId ?? UUID(),
                workerId: workerId,
                workDate: workDate,
                startMinute: startMinute,
                endMinute: effectiveDay1End,
                state: .completed,
                shift: shift,
                shiftDate: crossesMidnight ? workDate : (shift != nil ? workDate : nil),
                shiftWindowStartMinute: resolvedShiftWindowStart,
                shiftWindowEndMinute: resolvedShiftWindowEnd,
                equipmentId: equipmentId,
                siteId: siteId,
                splitGroupId: groupId,
                approvedEquipmentOverlaps: createdApprovals,
                source: source,
                notes: notes,
                createdAt: now,
                updatedAt: now,
                revision: 1
            )
            db.sessions.append(created)
            recordMutation(
                in: &db,
                entity: .session,
                entityId: created.id,
                baseRevision: 0,
                now: now,
                workDate: workDate,
                workerId: workerId,
                operationId: plannedIdentities?.sessionOperationId
            )
            syncEquipmentAssignment(
                in: &db,
                for: created,
                now: now,
                source: source,
                plannedAssignmentId: plannedIdentities?.assignmentId,
                plannedAssignmentOperationId: plannedIdentities?.assignmentOperationId
            )

            var out = [created]
            if crossesMidnight {
                let nextDay = workDate.addingDays(1)
                let part2 = AttendanceSession(
                    workerId: workerId,
                    workDate: nextDay,
                    startMinute: 0,
                    endMinute: resolvedEndMinute,
                    state: .completed,
                    shift: shift,
                    shiftDate: workDate,
                    equipmentId: equipmentId,
                    siteId: siteId,
                    splitGroupId: groupId,
                    approvedEquipmentOverlaps: createdApprovals,
                    source: source,
                    notes: notes,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                )
                db.sessions.append(part2)
                out.append(part2)
                recordMutation(in: &db, entity: .session, entityId: part2.id, baseRevision: 0, now: now, workDate: nextDay, workerId: workerId)
                syncEquipmentAssignment(in: &db, for: part2, now: now, source: source)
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

    /// Atomically commits a unified day-attendance draft (`draftSessions`) for `(workerId, workDate)`.
    /// - Executes against an isolated working copy of `db` so ANY validation failure (overlap, future time,
    ///   missing equipment, unapproved equipment conflict, or concurrent remote sync change) leaves `db`
    ///   100% unmodified with ZERO partial commits or stray outbox mutations.
    /// - Preserves stable session IDs, equipment, Site, notes, `approvedEquipmentOverlaps`, exact timestamps,
    ///   and existing shift classifications when a session's times are unchanged.
    /// - Automatically classifies newly created sessions via `ShiftEngine.classifyShift` when `shift == nil`.
    @discardableResult
    public static func applyWorkerDayDraft(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        workDate: WorkDate,
        draftSessions: [AttendanceSession],
        baselineRevisions: [UUID: Int],
        allowEquipmentTimeOverlap: Bool = true,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> [AttendanceSession] {
        guard db.workers.contains(where: { $0.id == workerId && !$0.isDeleted }) else {
            throw DomainError.workerNotFound(workerId)
        }

        // 1. Protect against silent overwrite of concurrent background sync updates while editor was open
        let currentPersisted = db.sessions.filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate }
        let currentRevMap = Dictionary(uniqueKeysWithValues: currentPersisted.map { ($0.id, $0.revision) })
        if currentRevMap != baselineRevisions {
            throw DomainError.invalidInput("Dữ liệu chấm công ngày \(workDate.displayDDMM) vừa được đồng bộ mới từ máy chủ. Vui lòng bấm Hủy và mở lại để tránh ghi đè dữ liệu mới.")
        }

        // 2. Validate pairwise non-overlap across the full draft BEFORE mutating anything
        var completedIntervals: [(start: Int, end: Int, label: String)] = []
        var activeStarts: [(start: Int, label: String)] = []
        for s in draftSessions {
            guard let st = s.startMinute else { continue }
            if s.state == .active || (s.state != .incomplete && s.endMinute == nil) {
                activeStarts.append((st, s.formattedRangeVietnamese))
            } else if let en = s.endMinute {
                guard en > st else {
                    throw DomainError.invalidInput("Giờ ra phải sau giờ vào (\(s.formattedRangeVietnamese)).")
                }
                completedIntervals.append((st, en, s.formattedRangeVietnamese))
            }
        }
        if activeStarts.count > 1 {
            throw DomainError.invalidInput("Mỗi nhân công chỉ có thể có một phiên đang làm trong cùng thời điểm.")
        }
        completedIntervals.sort { $0.start < $1.start }
        if completedIntervals.count >= 2 {
            for i in 1..<completedIntervals.count {
                if completedIntervals[i].start < completedIntervals[i - 1].end {
                    throw DomainError.overlappingSession(existingRange: completedIntervals[i - 1].label)
                }
            }
        }
        if let active = activeStarts.first {
            if let conflict = completedIntervals.first(where: { active.start < $0.end }) {
                throw DomainError.overlappingSession(existingRange: conflict.label)
            }
        }

        // 3. Apply all deletes, updates, and creates atomically on a working copy
        var working = db
        let originalById = Dictionary(uniqueKeysWithValues: currentPersisted.map { ($0.id, $0) })
        let draftIds = Set(draftSessions.map(\.id))

        for orig in currentPersisted where !draftIds.contains(orig.id) {
            try deleteSession(in: &working, sessionId: orig.id, now: now, source: source)
        }

        let orderedDrafts = draftSessions.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
        for draft in orderedDrafts {
            if let orig = originalById[draft.id] {
                let unchanged = orig.startMinute == draft.startMinute &&
                    orig.endMinute == draft.endMinute &&
                    orig.state == draft.state &&
                    orig.shift == draft.shift &&
                    orig.equipmentId == draft.equipmentId &&
                    orig.siteId == draft.siteId &&
                    orig.notes == draft.notes
                if unchanged { continue }
                if draft.state == .incomplete && draft.endMinute == nil {
                    continue
                }
                guard let st = draft.startMinute else {
                    throw DomainError.invalidInput("Thiếu giờ bắt đầu cho phiên làm việc.")
                }
                let effectiveShift: WorkShift? = draft.shift ?? orig.shift
                _ = try upsertStructuredSession(
                    in: &working,
                    sessionId: orig.id,
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: st,
                    endMinute: draft.state == .active ? nil : draft.endMinute,
                    crossesMidnight: false,
                    shift: effectiveShift,
                    updateShift: true,
                    equipmentId: draft.equipmentId,
                    siteId: draft.siteId,
                    notes: draft.notes,
                    requireEquipmentForNewActive: true,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    now: now,
                    source: source
                )
            } else {
                guard let st = draft.startMinute else {
                    throw DomainError.invalidInput("Thiếu giờ bắt đầu cho phiên mới.")
                }
                let effectiveEnd: Int? = (draft.state == .active) ? nil : draft.endMinute
                let autoShift = draft.shift
                _ = try upsertStructuredSession(
                    in: &working,
                    sessionId: nil,
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: st,
                    endMinute: effectiveEnd,
                    crossesMidnight: false,
                    shift: autoShift,
                    updateShift: true,
                    equipmentId: draft.equipmentId,
                    siteId: draft.siteId,
                    notes: draft.notes,
                    requireEquipmentForNewActive: true,
                    allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
                    now: now,
                    source: source
                )
            }
        }

        db = working
        return db.sessions
            .filter { !$0.isDeleted && $0.workerId == workerId && $0.workDate == workDate }
            .sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
    }

    /// Transactional draft commit with durable persistence guarantee:
    /// Applies `applyWorkerDayDraft` on a candidate copy, persists via `persistSnapshot`, and ONLY commits
    /// to `db` if persistence succeeds. If persistence throws, `db`, payroll, and `pendingMutations` remain
    /// 100% untouched.
    @discardableResult
    public static func commitWorkerDayDraft(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        workDate: WorkDate,
        draftSessions: [AttendanceSession],
        baselineRevisions: [UUID: Int],
        allowEquipmentTimeOverlap: Bool = true,
        now: Date = Date(),
        source: RecordSource = .iosApp,
        persistSnapshot: (DatabaseSnapshot) throws -> Void
    ) throws -> [AttendanceSession] {
        var candidate = db
        let saved = try applyWorkerDayDraft(
            in: &candidate,
            workerId: workerId,
            workDate: workDate,
            draftSessions: draftSessions,
            baselineRevisions: baselineRevisions,
            allowEquipmentTimeOverlap: allowEquipmentTimeOverlap,
            now: now,
            source: source
        )
        do {
            try persistSnapshot(candidate)
        } catch {
            throw DomainError.invalidInput("Không thể lưu dữ liệu vào thiết bị. Dữ liệu cũ vẫn được giữ nguyên. (\(error.localizedDescription))")
        }
        db = candidate
        return saved
    }

    /// Reconciles edited quick-text attendance against an in-memory draft session list (order-independent,
    /// preserving stable session IDs, equipment, Site, notes, approved overlaps, and shift metadata)
    /// without mutating `DatabaseSnapshot` until the owner presses `Xong`.
    public static func applyQuickTextToDraft(
        text: String,
        existingDraft: [AttendanceSession],
        workerId: UUID,
        workDate: WorkDate,
        defaultEquipmentId: UUID?,
        defaultSiteId: UUID?,
        schedules: [ShiftScheduleConfig] = [],
        now: Date = Date()
    ) throws -> [AttendanceSession] {
        let parsed = SessionTextParser.parse(text)
        if !parsed.errors.isEmpty {
            throw DomainError.invalidInput(parsed.errors.joined(separator: "\n"))
        }
        let sortedExisting = existingDraft.sorted { lhs, rhs in
            let ls = lhs.startMinute ?? Int.max
            let rs = rhs.startMinute ?? Int.max
            if ls != rs { return ls < rs }
            return (lhs.endMinute ?? Int.max) < (rhs.endMinute ?? Int.max)
        }
        if parsed.tokens.isEmpty {
            return []
        }

        let distinctEq = Set(sortedExisting.map(\.equipmentId))
        let distinctSite = Set(sortedExisting.map(\.siteId))
        let distinctNotes = Set(sortedExisting.map(\.notes))
        let hasHeterogeneousMetadata = distinctEq.count > 1 || distinctSite.count > 1 || distinctNotes.count > 1

        let matched: [Int: AttendanceSession]
        switch matchTokensOrderIndependently(
            tokens: parsed.tokens,
            existingSessions: sortedExisting,
            activateStartOnly: true,
            hasHeterogeneousMetadata: hasHeterogeneousMetadata
        ) {
        case .matched(let m):
            matched = m
        case .ambiguous(let reason):
            throw DomainError.ambiguousSessionTextEdit(reason: reason)
        }

        var result: [AttendanceSession] = []
        for (idx, token) in parsed.tokens.enumerated() {
            let prev = matched[idx]
            let isExplicitIncomplete = token.isExplicitIncompleteMarker || token.startMinute == nil
            let isStartOnly = token.startMinute != nil && token.endMinute == nil && !isExplicitIncomplete
            let resolvedState: SessionState
            if isExplicitIncomplete {
                resolvedState = .incomplete
            } else if isStartOnly {
                if let prev, prev.state == .incomplete {
                    resolvedState = .incomplete
                } else {
                    resolvedState = .active
                }
            } else {
                resolvedState = .completed
            }

            let eqId = prev != nil ? prev!.equipmentId : defaultEquipmentId
            let stId = prev != nil ? prev!.siteId : defaultSiteId
            let note = prev?.notes ?? ""
            let resolvedShift: WorkShift? = prev?.shift

            if var kept = prev {
                kept.startMinute = token.startMinute
                kept.endMinute = token.endMinute
                kept.state = resolvedState
                kept.shift = resolvedShift
                kept.equipmentId = eqId
                kept.siteId = stId
                kept.notes = note
                result.append(kept)
            } else {
                result.append(AttendanceSession(
                    workerId: workerId,
                    workDate: workDate,
                    startMinute: token.startMinute,
                    endMinute: token.endMinute,
                    state: resolvedState,
                    shift: resolvedShift,
                    equipmentId: eqId,
                    siteId: stId,
                    source: .iosApp,
                    notes: note,
                    createdAt: now,
                    updatedAt: now,
                    revision: 1
                ))
            }
        }
        return result.sorted { ($0.startMinute ?? Int.max) < ($1.startMinute ?? Int.max) }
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
        recordMutation(in: &db, entity: .session, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.workDate, workerId: after.workerId, allowFutureStartToday: false)
        syncEquipmentAssignment(in: &db, for: after, now: now, source: source)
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

    // MARK: - Payments (Flexible 7-Day Cycles & Overlap-Safe Day Allocations)

    @discardableResult
    public static func recordPayment(
        in db: inout DatabaseSnapshot,
        workerId: UUID,
        weekStart: WorkDate,
        amountVND: Int,
        note: String = "",
        idempotencyKey: String? = nil,
        allowOverpayment: Bool = false,
        siteId: UUID? = nil,
        expectedOutstandingVND: Int? = nil,
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> PaymentRecord {
        guard let worker = db.workers.first(where: { $0.id == workerId }) else {
            throw DomainError.workerNotFound(workerId)
        }
        guard amountVND > 0 else {
            throw DomainError.invalidInput("Số tiền thanh toán phải lớn hơn 0 đ.")
        }
        let cycleStart = weekStart
        let cycleEnd = cycleStart.cycleEnd
        let effectiveSiteId = siteId ?? worker.siteId
        let legacyDefaultSiteId = canonicalLegacyDefaultSiteId(in: db.sites)

        if let key = idempotencyKey, let existing = db.payments.first(where: { $0.idempotencyKey == key && !$0.isVoided }) {
            return existing
        }

        if db.payments.contains(where: {
            !$0.isVoided &&
            $0.workerId == workerId &&
            $0.weekStart == cycleStart &&
            $0.amountVND == amountVND &&
            abs(now.timeIntervalSince($0.paidAt)) < 15
        }) {
            throw DomainError.duplicatePaymentBlocked("Đã ghi nhận khoản thanh toán giống hệt trong vài giây vừa qua. Vui lòng kiểm tra lịch sử trả lương.")
        }

        let (allocations, currentOutstanding) = PayrollEngine.computeOldestDayFirstAllocations(
            worker: worker,
            cycleStart: cycleStart,
            amountVND: amountVND,
            sessions: db.sessions,
            payments: db.payments,
            rules: db.payrollRules,
            siteId: effectiveSiteId,
            legacyDefaultSiteId: legacyDefaultSiteId
        )

        if let expected = expectedOutstandingVND, expected != currentOutstanding {
            throw DomainError.invalidInput(
                "Số tiền cần trả của \(worker.displayNameWithBirthYear) đã thay đổi (\(CurrencyFormatter.formatVND(max(0, currentOutstanding))) thay vì \(CurrencyFormatter.formatVND(expected))). Vui lòng kiểm tra lại trước khi xác nhận."
            )
        }

        if currentOutstanding <= 0 {
            throw DomainError.duplicatePaymentBlocked("\(worker.displayNameWithBirthYear) đã được thanh toán đủ cho kỳ \(cycleStart.displayDDMM)–\(cycleEnd.displayDDMM).")
        }
        if amountVND > currentOutstanding {
            throw DomainError.invalidInput("Số tiền thanh toán (\(CurrencyFormatter.formatVND(amountVND))) vượt quá số tiền còn nợ (\(CurrencyFormatter.formatVND(currentOutstanding))).")
        }
        _ = allowOverpayment
        let allocSum = allocations.reduce(0) { $0 + $1.amountVND }
        guard !allocations.isEmpty && allocSum == amountVND else {
            throw DomainError.invalidInput("Không thể phân bổ chính xác số tiền thanh toán theo từng ngày còn nợ. Vui lòng kiểm tra lại bảng lương.")
        }

        let confirmedExpectedOutstanding = expectedOutstandingVND ?? currentOutstanding
        let record = PaymentRecord(
            workerId: workerId,
            weekStart: cycleStart,
            cycleEnd: cycleEnd,
            amountVND: amountVND,
            paidAt: now,
            note: note,
            idempotencyKey: idempotencyKey ?? UUID().uuidString,
            allocations: allocations,
            createdAt: now,
            updatedAt: now,
            revision: 1
        )
        db.payments.append(record)
        recordMutation(
            in: &db,
            entity: .payment,
            entityId: record.id,
            baseRevision: 0,
            now: now,
            workDate: cycleStart,
            workerId: workerId,
            expectedOutstandingVND: confirmedExpectedOutstanding
        )
        recordAudit(
            in: &db,
            entityType: "payment",
            entityId: record.id.uuidString,
            action: "pay",
            now: now,
            source: source,
            summary: "Trả lương \(worker.displayNameWithBirthYear) kỳ \(cycleStart.displayDDMM)–\(cycleEnd.displayDDMM): \(CurrencyFormatter.formatVND(amountVND))",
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
        siteId: UUID? = nil,
        expectedAmountsByWorker: [UUID: Int]? = nil,
        note: String = "Trả lương hàng loạt",
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) -> BulkOperationResult {
        let cycleStart = weekStart
        let legacyDefaultSiteId = canonicalLegacyDefaultSiteId(in: db.sites)
        var succeeded: [UUID] = []
        var failures: [(UUID, String)] = []

        for workerId in workerIds {
            guard let worker = db.workers.first(where: { $0.id == workerId }) else {
                failures.append((workerId, "Không tìm thấy nhân công."))
                continue
            }
            let effectiveSiteId = siteId ?? worker.siteId
            let payroll = PayrollEngine.weeklyPayroll(
                worker: worker,
                weekStart: cycleStart,
                sessions: db.sessions,
                payments: db.payments,
                rules: db.payrollRules,
                siteId: effectiveSiteId,
                legacyDefaultSiteId: legacyDefaultSiteId
            )
            if skipWorkersWithIncompleteAttendance && payroll.hasIncompleteAttendance {
                failures.append((workerId, "\(worker.displayNameWithBirthYear) có ngày chấm công chưa hoàn chỉnh."))
                continue
            }
            if let expected = expectedAmountsByWorker?[workerId], expected != payroll.outstandingVND {
                failures.append((workerId, "\(worker.displayNameWithBirthYear): số tiền còn trả đã đổi (\(CurrencyFormatter.formatVND(max(0, payroll.outstandingVND))) thay vì \(CurrencyFormatter.formatVND(expected)))."))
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
                    weekStart: cycleStart,
                    amountVND: payroll.outstandingVND,
                    note: note,
                    siteId: effectiveSiteId,
                    expectedOutstandingVND: expectedAmountsByWorker?[workerId] ?? payroll.outstandingVND,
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

        recordMutation(in: &db, entity: .payment, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.weekStart, workerId: after.workerId)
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
        now: Date = Date(),
        source: RecordSource = .iosApp
    ) throws -> PayrollRule {
        guard thresholdMinutes > 0, rateBelowThresholdVND > 0, rateAtOrAboveThresholdVND > 0 else {
            throw DomainError.invalidInput("Thông số quy tắc lương phải lớn hơn 0.")
        }
        let rule = PayrollRule(
            effectiveFrom: effectiveFrom,
            thresholdMinutes: thresholdMinutes,
            rateBelowThresholdVND: rateBelowThresholdVND,
            rateAtOrAboveThresholdVND: rateAtOrAboveThresholdVND,
            roundingStepVND: PayrollRule.universalRoundingStepVND,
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

    private static func returnEquipmentForSession(
        in db: inout DatabaseSnapshot,
        sessionId: UUID,
        equipmentId: UUID?,
        workerId: UUID,
        now: Date,
        source: RecordSource,
        plannedOperationId: UUID? = nil
    ) {
        var matchedAny = false
        for idx in db.equipmentAssignments.indices {
            if db.equipmentAssignments[idx].isActiveCustody && db.equipmentAssignments[idx].sessionId == sessionId {
                let before = db.equipmentAssignments[idx]
                db.equipmentAssignments[idx].returnedAt = now
                db.equipmentAssignments[idx].updatedAt = now
                db.equipmentAssignments[idx].revision += 1
                let after = db.equipmentAssignments[idx]
                recordMutation(in: &db, entity: .equipmentAssignment, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.workDate, workerId: after.workerId, operationId: matchedAny ? nil : plannedOperationId)
                recordAudit(
                    in: &db,
                    entityType: "equipment_assignment",
                    entityId: after.id.uuidString,
                    action: "return",
                    now: now,
                    source: source,
                    summary: "Trả mã máy khi kết thúc phiên",
                    before: before,
                    after: after
                )
                matchedAny = true
            }
        }
        // Fallback for legacy pre-migration assignments that lacked sessionId
        if !matchedAny, let eqId = equipmentId {
            for idx in db.equipmentAssignments.indices {
                if db.equipmentAssignments[idx].isActiveCustody &&
                    db.equipmentAssignments[idx].sessionId == nil &&
                    db.equipmentAssignments[idx].equipmentId == eqId &&
                    db.equipmentAssignments[idx].workerId == workerId {
                    let before = db.equipmentAssignments[idx]
                    db.equipmentAssignments[idx].returnedAt = now
                    db.equipmentAssignments[idx].updatedAt = now
                    db.equipmentAssignments[idx].revision += 1
                    let after = db.equipmentAssignments[idx]
                    recordMutation(in: &db, entity: .equipmentAssignment, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.workDate, workerId: after.workerId)
                }
            }
        }
    }

    /// Unified 1-to-1 `EquipmentAssignment` synchronizer for active, completed, edited, and deleted sessions.
    /// - Updates the existing non-deleted assignment IN PLACE whenever a session's equipment, time, or state changes
    ///   (never fabricating a physical handover/return + duplicate row on an equipment-code correction!).
    /// - Soft-deletes the assignment when a session is deleted or its equipment is cleared to `nil`.
    /// - Never affects active equipment custody held by any other running session.
    private static func syncEquipmentAssignment(
        in db: inout DatabaseSnapshot,
        for session: AttendanceSession,
        now: Date,
        source: RecordSource,
        plannedAssignmentId: UUID? = nil,
        plannedAssignmentOperationId: UUID? = nil
    ) {
        let existingIdx = db.equipmentAssignments.firstIndex(where: { $0.sessionId == session.id && $0.deletedAt == nil })

        if session.isDeleted || session.equipmentId == nil {
            if let idx = existingIdx {
                let before = db.equipmentAssignments[idx]
                db.equipmentAssignments[idx].deletedAt = now
                if db.equipmentAssignments[idx].returnedAt == nil {
                    db.equipmentAssignments[idx].returnedAt = now
                }
                db.equipmentAssignments[idx].updatedAt = now
                db.equipmentAssignments[idx].revision += 1
                let after = db.equipmentAssignments[idx]
                recordMutation(in: &db, entity: .equipmentAssignment, entityId: after.id, baseRevision: before.revision, now: now, workDate: after.workDate, workerId: after.workerId)
                recordAudit(
                    in: &db,
                    entityType: "equipment_assignment",
                    entityId: after.id.uuidString,
                    action: session.isDeleted ? "delete" : "clear_equipment",
                    now: now,
                    source: source,
                    summary: session.isDeleted ? "Xóa bản ghi giao máy theo phiên đã xóa" : "Gỡ mã máy khỏi phiên chấm công",
                    before: before,
                    after: after
                )
            }
            return
        }

        guard let eqId = session.equipmentId else { return }

        if session.state == .active {
            let startTime: Date
            if let startMin = session.startMinute {
                let scheduledStart = session.workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMin * 60))
                startTime = scheduledStart > now ? now : scheduledStart
            } else {
                startTime = now
            }

            if let idx = existingIdx {
                let before = db.equipmentAssignments[idx]
                let unchanged = before.equipmentId == eqId &&
                    before.workDate == session.workDate &&
                    before.siteId == session.siteId &&
                    before.assignedAt == startTime &&
                    before.returnedAt == nil &&
                    before.notes == session.notes
                if unchanged { return }

                var updated = before
                updated.equipmentId = eqId
                updated.workDate = session.workDate
                updated.assignedAt = startTime
                updated.returnedAt = nil
                updated.siteId = session.siteId
                updated.notes = session.notes
                updated.updatedAt = now
                updated.revision += 1
                db.equipmentAssignments[idx] = updated
                recordMutation(in: &db, entity: .equipmentAssignment, entityId: updated.id, baseRevision: before.revision, now: now, workDate: session.workDate, workerId: session.workerId)
                if before.equipmentId != eqId {
                    let oldCode = db.equipment.first(where: { $0.id == before.equipmentId })?.code ?? "?"
                    let newCode = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                    recordAudit(
                        in: &db,
                        entityType: "equipment_assignment",
                        entityId: updated.id.uuidString,
                        action: "correct_equipment",
                        now: now,
                        source: source,
                        summary: "Đính chính mã máy phiên đang làm: \(oldCode) → \(newCode)",
                        before: before,
                        after: updated
                    )
                }
            } else {
                let created = EquipmentAssignment(
                    equipmentId: eqId,
                    workerId: session.workerId,
                    workDate: session.workDate,
                    sessionId: session.id,
                    assignedAt: startTime,
                    returnedAt: nil,
                    siteId: session.siteId,
                    notes: session.notes,
                    updatedAt: now,
                    revision: 1
                )
                db.equipmentAssignments.append(created)
                recordMutation(in: &db, entity: .equipmentAssignment, entityId: created.id, baseRevision: 0, now: now, workDate: session.workDate, workerId: session.workerId)
            }
            return
        }

        guard session.state == .completed,
              let startMin = session.startMinute,
              let endMin = session.endMinute,
              endMin > startMin else {
            return
        }

        let startTime = session.workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(startMin * 60))
        let endTime = session.workDate.toStartOfDayDate().addingTimeInterval(TimeInterval(endMin * 60))

        if let idx = existingIdx {
            let before = db.equipmentAssignments[idx]
            let unchanged = before.equipmentId == eqId &&
                before.workDate == session.workDate &&
                before.siteId == session.siteId &&
                before.assignedAt == startTime &&
                before.returnedAt == endTime &&
                before.notes == session.notes
            if unchanged { return }

            var updated = before
            updated.equipmentId = eqId
            updated.workDate = session.workDate
            updated.assignedAt = startTime
            updated.returnedAt = endTime
            updated.siteId = session.siteId
            updated.notes = session.notes
            updated.updatedAt = now
            updated.revision += 1
            db.equipmentAssignments[idx] = updated
            recordMutation(in: &db, entity: .equipmentAssignment, entityId: updated.id, baseRevision: before.revision, now: now, workDate: session.workDate, workerId: session.workerId)
            if before.equipmentId != eqId {
                let oldCode = db.equipment.first(where: { $0.id == before.equipmentId })?.code ?? "?"
                let newCode = db.equipment.first(where: { $0.id == eqId })?.code ?? "?"
                recordAudit(
                    in: &db,
                    entityType: "equipment_assignment",
                    entityId: updated.id.uuidString,
                    action: "correct_equipment",
                    now: now,
                    source: source,
                    summary: "Đính chính mã máy phiên chấm công: \(oldCode) → \(newCode)",
                    before: before,
                    after: updated
                )
            }
        } else {
            let created = EquipmentAssignment(
                id: plannedAssignmentId ?? UUID(),
                equipmentId: eqId,
                workerId: session.workerId,
                workDate: session.workDate,
                sessionId: session.id,
                assignedAt: startTime,
                returnedAt: endTime,
                siteId: session.siteId,
                notes: session.notes,
                updatedAt: now,
                revision: 1
            )
            db.equipmentAssignments.append(created)
            recordMutation(
                in: &db,
                entity: .equipmentAssignment,
                entityId: created.id,
                baseRevision: 0,
                now: now,
                workDate: session.workDate,
                workerId: session.workerId,
                operationId: plannedAssignmentOperationId
            )
        }
    }

    private static func syncHistoricalEquipmentAssignment(
        in db: inout DatabaseSnapshot,
        for session: AttendanceSession,
        now: Date,
        source: RecordSource
    ) {
        syncEquipmentAssignment(in: &db, for: session, now: now, source: source)
    }

    private static func closeStaleAssignments(in db: inout DatabaseSnapshot, equipmentId: UUID, now: Date) {
        let activeSessionIds = Set(db.sessions.filter { !$0.isDeleted && $0.state == .active }.map(\.id))
        for idx in db.equipmentAssignments.indices {
            let a = db.equipmentAssignments[idx]
            guard a.isActiveCustody && a.equipmentId == equipmentId else { continue }
            if let sid = a.sessionId, activeSessionIds.contains(sid) { continue }
            let before = a
            db.equipmentAssignments[idx].returnedAt = now
            db.equipmentAssignments[idx].updatedAt = now
            db.equipmentAssignments[idx].revision += 1
            recordMutation(in: &db, entity: .equipmentAssignment, entityId: before.id, baseRevision: before.revision, now: now, workDate: before.workDate, workerId: before.workerId)
        }
    }

    /// Records or updates a pending outbox operation.
    /// Always assigns a NEW `operationId` while preserving the original `baseRevision` from the last
    /// server-acknowledged state, guaranteeing both idempotent retries AND zero lost concurrent edits.
    ///
    /// Future-start approval coalescing semantics (`entity == .session`):
    /// - `allowFutureStartToday == true`: records approval bound strictly to `(approvedFutureStartWorkDate, approvedFutureStartMinute)`.
    /// - `allowFutureStartToday == false`: explicitly clears any prior future-start approval (e.g. start time changed without re-approval, session completed, or deleted).
    /// - `allowFutureStartToday == nil`: preserves existing bound approval ONLY while the live session remains `.active`, non-deleted, and matches the exact authorized `(workDate, startMinute)`.
    static func recordMutation(
        in db: inout DatabaseSnapshot,
        entity: SyncMutationEntity,
        entityId: UUID,
        baseRevision: Int,
        now: Date,
        workDate: WorkDate? = nil,
        workerId: UUID? = nil,
        expectedOutstandingVND: Int? = nil,
        allowFutureStartToday: Bool? = nil,
        approvedFutureStartWorkDate: WorkDate? = nil,
        approvedFutureStartMinute: Int? = nil,
        explicitSiteRestore: Bool? = nil,
        operationId: UUID? = nil,
        scheduledAuthorization: OfflineScheduledCheckoutAuthorization? = nil,
        preserveScheduledAuthorization: Bool = false
    ) {
        let resolvedSession = (entity == .session) ? db.sessions.first(where: { $0.id == entityId }) : nil
        let boundDate = approvedFutureStartWorkDate ?? resolvedSession?.workDate ?? workDate
        let boundMinute = approvedFutureStartMinute ?? resolvedSession?.startMinute

        if let existingIdx = db.pendingMutations.firstIndex(where: { $0.entity == entity && $0.entityId == entityId }) {
            db.pendingMutations[existingIdx].operationId = operationId ?? UUID()
            db.pendingMutations[existingIdx].localUpdatedAt = now
            if let workDate { db.pendingMutations[existingIdx].workDate = workDate }
            if let workerId { db.pendingMutations[existingIdx].workerId = workerId }
            if let expectedOutstandingVND, db.pendingMutations[existingIdx].expectedOutstandingVND == nil {
                db.pendingMutations[existingIdx].expectedOutstandingVND = expectedOutstandingVND
            }
            if entity == .session {
                if allowFutureStartToday == true {
                    db.pendingMutations[existingIdx].allowFutureStartToday = true
                    db.pendingMutations[existingIdx].approvedFutureStartWorkDate = boundDate
                    db.pendingMutations[existingIdx].approvedFutureStartMinute = boundMinute
                } else if allowFutureStartToday == false {
                    db.pendingMutations[existingIdx].allowFutureStartToday = nil
                    db.pendingMutations[existingIdx].approvedFutureStartWorkDate = nil
                    db.pendingMutations[existingIdx].approvedFutureStartMinute = nil
                } else {
                    // Non-material edit coalescing: retain prior approval ONLY if the live session still
                    // matches the exact authorized (workDate, startMinute) and remains active.
                    if let s = resolvedSession, db.pendingMutations[existingIdx].isFutureStartApproved(for: s) {
                        if db.pendingMutations[existingIdx].approvedFutureStartWorkDate == nil {
                            db.pendingMutations[existingIdx].approvedFutureStartWorkDate = s.workDate
                        }
                        if db.pendingMutations[existingIdx].approvedFutureStartMinute == nil {
                            db.pendingMutations[existingIdx].approvedFutureStartMinute = s.startMinute
                        }
                    } else {
                        db.pendingMutations[existingIdx].allowFutureStartToday = nil
                        db.pendingMutations[existingIdx].approvedFutureStartWorkDate = nil
                        db.pendingMutations[existingIdx].approvedFutureStartMinute = nil
                    }
                }

                // Offline Scheduled Checkout authorization lifecycle across outbox coalescing:
                // - Explicit `scheduleCheckout(...)` writes a fresh `OfflineScheduledCheckoutAuthorization`.
                // - Local due execution (`preserveScheduledAuthorization == true`) preserves it ONLY when
                //   the executed session matches the exact `(workDate, endMinute, scheduledCheckoutAt)`.
                // - Every ordinary manual edit, cancel, early checkout, or delete clears it unconditionally.
                if let scheduledAuthorization {
                    db.pendingMutations[existingIdx].offlineScheduledAuthorization = scheduledAuthorization
                } else if preserveScheduledAuthorization {
                    if let s = resolvedSession, db.pendingMutations[existingIdx].isOfflineScheduledAuthorizationValid(for: s) {
                        // Preserve exact authorization proof across local due execution coalescing
                    } else {
                        db.pendingMutations[existingIdx].offlineScheduledAuthorization = nil
                    }
                } else {
                    db.pendingMutations[existingIdx].offlineScheduledAuthorization = nil
                }
            }
            if entity == .workSite {
                if explicitSiteRestore == true {
                    db.pendingMutations[existingIdx].explicitSiteRestore = true
                } else if let s = db.sites.first(where: { $0.id == entityId }), (s.isDeleted || !s.isActive) {
                    db.pendingMutations[existingIdx].explicitSiteRestore = nil
                }
            }
        } else {
            let grantFuture = (entity == .session && allowFutureStartToday == true)
            db.pendingMutations.append(PendingMutation(
                operationId: operationId ?? UUID(),
                entity: entity,
                entityId: entityId,
                baseRevision: baseRevision,
                localUpdatedAt: now,
                workDate: workDate,
                workerId: workerId,
                expectedOutstandingVND: expectedOutstandingVND,
                allowFutureStartToday: grantFuture ? true : nil,
                approvedFutureStartWorkDate: grantFuture ? boundDate : nil,
                approvedFutureStartMinute: grantFuture ? boundMinute : nil,
                explicitSiteRestore: (entity == .workSite && explicitSiteRestore == true) ? true : nil,
                offlineScheduledAuthorization: entity == .session ? scheduledAuthorization : nil
            ))
        }
    }

    private enum TokenMatchOutcome {
        case matched([Int: AttendanceSession])
        case ambiguous(String)
    }

    /// Conservatively maps parsed quick-text tokens to existing sessions on the same day
    /// independently of text-line order. Never assumes equal count implies positional correspondence.
    private static func matchTokensOrderIndependently(
        tokens: [ParsedSessionToken],
        existingSessions: [AttendanceSession],
        activateStartOnly: Bool,
        hasHeterogeneousMetadata: Bool
    ) -> TokenMatchOutcome {
        var matchedByTokenIdx: [Int: AttendanceSession] = [:]
        var usedSessionIds: Set<UUID> = []

        func matchesExact(_ token: ParsedSessionToken, _ session: AttendanceSession) -> Bool {
            if !token.isIncomplete, let ts = token.startMinute, let te = token.endMinute {
                if session.state == .completed && session.startMinute == ts && session.endMinute == te {
                    return true
                }
                if session.state == .active && session.startMinute == ts && session.scheduledEndMinute == te {
                    return true
                }
                return false
            }
            if token.isStartOnlyOpen, let ts = token.startMinute {
                guard session.startMinute == ts && session.endMinute == nil else { return false }
                if token.isExplicitIncompleteMarker {
                    return session.state == .incomplete
                }
                if session.state == .active {
                    return session.scheduledEndMinute == nil
                }
                return session.state == .incomplete && !token.isExplicitActive && !activateStartOnly
            }
            if token.startMinute == nil, let te = token.endMinute {
                return session.state == .incomplete && session.startMinute == nil && session.endMinute == te
            }
            return false
        }

        // Pass 1: Exact normalized interval matching (symmetric 1-to-1 uniqueness, completely order-independent)
        var exactCandidatesForToken: [Int: [AttendanceSession]] = [:]
        var exactCandidatesForSession: [UUID: [Int]] = [:]
        for (idx, token) in tokens.enumerated() {
            let matching = existingSessions.filter { matchesExact(token, $0) }
            exactCandidatesForToken[idx] = matching
            for s in matching {
                exactCandidatesForSession[s.id, default: []].append(idx)
            }
        }
        for (idx, candidates) in exactCandidatesForToken {
            guard candidates.count == 1 else { continue }
            let session = candidates[0]
            if exactCandidatesForSession[session.id]?.count == 1 {
                matchedByTokenIdx[idx] = session
                usedSessionIds.insert(session.id)
            }
        }

        let unmatchedTokenIndices = (0..<tokens.count).filter { matchedByTokenIdx[$0] == nil }
        let unmatchedSessions = existingSessions.filter { !usedSessionIds.contains($0.id) }

        if unmatchedTokenIndices.isEmpty {
            return .matched(matchedByTokenIdx)
        }

        func effectiveInterval(start: Int?, end: Int?, openEnd: Bool) -> (Int, Int)? {
            guard let s = start else { return nil }
            if let e = end { return e > s ? (s, e) : nil }
            return openEnd ? (s, 1440) : nil
        }

        func intervalsOverlap(_ token: ParsedSessionToken, _ session: AttendanceSession) -> Bool {
            let sessionEffEnd = session.endMinute ?? session.scheduledEndMinute
            guard let tRange = effectiveInterval(start: token.startMinute, end: token.endMinute, openEnd: token.isStartOnlyOpen),
                  let sRange = effectiveInterval(start: session.startMinute, end: sessionEffEnd, openEnd: sessionEffEnd == nil) else {
                return false
            }
            return tRange.0 < sRange.1 && sRange.0 < tRange.1
        }

        func sharesSameSideEndpoint(_ token: ParsedSessionToken, _ session: AttendanceSession) -> Bool {
            let sessionEffEnd = session.endMinute ?? session.scheduledEndMinute
            let sameStart = token.startMinute != nil && token.startMinute == session.startMinute
            let sameEnd = token.endMinute != nil && token.endMinute == sessionEffEnd
            return sameStart || sameEnd
        }

        // Pass 2a: Exactly one unmatched token and one unmatched session
        if unmatchedTokenIndices.count == 1 && unmatchedSessions.count == 1 {
            let tIdx = unmatchedTokenIndices[0]
            let token = tokens[tIdx]
            let session = unmatchedSessions[0]

            if existingSessions.count == 1 {
                matchedByTokenIdx[tIdx] = session
                return .matched(matchedByTokenIdx)
            }

            let bothOpenStartOnly = token.isStartOnlyOpen && session.endMinute == nil
            let credibleEdit = sharesSameSideEndpoint(token, session)
                || intervalsOverlap(token, session)
                || bothOpenStartOnly

            if credibleEdit {
                matchedByTokenIdx[tIdx] = session
                return .matched(matchedByTokenIdx)
            }

            return .ambiguous(
                "Không thể xác định chắc chắn khoảng giờ mới khớp với phiên cũ nào để giữ đúng mã máy và Site. Hãy bấm biểu tượng sửa ở từng phiên phía trên để chỉnh chính xác."
            )
        }

        // Pass 2b: Multiple unmatched pairs — only allow a strict, unambiguous 1-to-1 same-side endpoint bijection
        var anchorSessionsForToken: [Int: [AttendanceSession]] = [:]
        var anchorTokensForSession: [UUID: [Int]] = [:]
        for tIdx in unmatchedTokenIndices {
            let token = tokens[tIdx]
            let cands = unmatchedSessions.filter { session in
                guard sharesSameSideEndpoint(token, session) else { return false }
                if token.startMinute != nil && token.endMinute != nil && session.startMinute != nil && session.endMinute != nil {
                    return intervalsOverlap(token, session)
                }
                return true
            }
            anchorSessionsForToken[tIdx] = cands
            for s in cands {
                anchorTokensForSession[s.id, default: []].append(tIdx)
            }
        }

        let allTokensUnique = unmatchedTokenIndices.allSatisfy { anchorSessionsForToken[$0]?.count == 1 }
        let allSessionsUnique = unmatchedSessions.allSatisfy { anchorTokensForSession[$0.id]?.count == 1 }
        if allTokensUnique && allSessionsUnique {
            for tIdx in unmatchedTokenIndices {
                matchedByTokenIdx[tIdx] = anchorSessionsForToken[tIdx]![0]
            }
            return .matched(matchedByTokenIdx)
        }

        _ = hasHeterogeneousMetadata
        return .ambiguous(
            "Bạn đang thay đổi nhiều khoảng giờ cùng lúc nên hệ thống không thể tự ghép an toàn với từng phiên cũ (tránh nhầm mã máy, Site hoặc ghi chú). Hãy bấm biểu tượng sửa ở từng phiên phía trên để chỉnh chính xác."
        )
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
