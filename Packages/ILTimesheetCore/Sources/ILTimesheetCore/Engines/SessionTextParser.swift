import Foundation

public struct ParsedSessionToken: Sendable, Equatable {
    public let startMinute: Int?
    public let endMinute: Int?
    public let crossesMidnight: Bool
    public let isIncomplete: Bool
    /// True when the token specifies a valid start time with no end time (e.g. "13h", "13h-", "13h-?", "13h-đang làm").
    public let isStartOnlyOpen: Bool
    /// True when the token explicitly states active status (e.g. "13h-đang làm" or "13h – Đang làm").
    public let isExplicitActive: Bool
    /// True when the token explicitly marks missing end time with "?" (e.g. "13h-?"), keeping it `.incomplete`.
    public let isExplicitIncompleteMarker: Bool
    public let rawText: String
    public let validationIssue: String?

    public init(
        startMinute: Int?,
        endMinute: Int?,
        crossesMidnight: Bool = false,
        isIncomplete: Bool = false,
        isStartOnlyOpen: Bool = false,
        isExplicitActive: Bool = false,
        isExplicitIncompleteMarker: Bool = false,
        rawText: String,
        validationIssue: String? = nil
    ) {
        self.startMinute = startMinute
        self.endMinute = endMinute
        self.crossesMidnight = crossesMidnight
        self.isIncomplete = isIncomplete
        self.isStartOnlyOpen = isStartOnlyOpen
        self.isExplicitActive = isExplicitActive
        self.isExplicitIncompleteMarker = isExplicitIncompleteMarker
        self.rawText = rawText
        self.validationIssue = validationIssue
    }

    public var durationMinutes: Int? {
        guard !isIncomplete, validationIssue == nil, let s = startMinute, let e = endMinute else {
            return nil
        }
        if crossesMidnight {
            return (1440 - s) + e
        }
        return e > s ? (e - s) : nil
    }
}

public struct SessionParseResult: Sendable, Equatable {
    public let tokens: [ParsedSessionToken]
    public let errors: [String]
    public let warnings: [String]

    public var isValidForCompletePayroll: Bool {
        errors.isEmpty && warnings.isEmpty && tokens.allSatisfy { !$0.isIncomplete && $0.validationIssue == nil }
    }

    public var totalCompletedMinutes: Int {
        tokens.compactMap(\.durationMinutes).reduce(0, +)
    }

    public init(tokens: [ParsedSessionToken], errors: [String], warnings: [String]) {
        self.tokens = tokens
        self.errors = errors
        self.warnings = warnings
    }
}

public enum SessionTextParser {
    /// Parses flexible multi-session Vietnamese/general attendance strings such as:
    /// - "6h-9h30, 10h-11h, 11h30-12h15"
    /// - "06:00 - 09:30 / 10:00-11:00; 11:30–12:15"
    /// - "6h-9h30 10h-11h"
    /// - "22h-2h+1" (explicit overnight crossing)
    /// - "17h" or "18h50" (incomplete single timestamp; never invents missing time)
    public static func parse(_ rawInput: String) -> SessionParseResult {
        let normalizedDashes = rawInput
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: " đến ", with: "-", options: .caseInsensitive)
            .replacingOccurrences(of: " to ", with: "-", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if normalizedDashes.isEmpty {
            return SessionParseResult(tokens: [], errors: [], warnings: [])
        }

        let rawChunks = splitIntoChunks(normalizedDashes)
        var parsedTokens: [ParsedSessionToken] = []
        var errors: [String] = []
        var warnings: [String] = []

        for chunk in rawChunks {
            let token = parseSingleChunk(chunk)
            parsedTokens.append(token)
            if let issue = token.validationIssue {
                if token.isIncomplete {
                    warnings.append(issue)
                } else {
                    errors.append(issue)
                }
            }
        }

        // Check same-day overlaps across valid completed tokens
        let completeIntervals: [(Int, Int, String)] = parsedTokens.compactMap { token in
            guard !token.isIncomplete, token.validationIssue == nil,
                  let s = token.startMinute, let e = token.endMinute else {
                return nil
            }
            let effectiveEnd = token.crossesMidnight ? 1440 : e
            return (s, effectiveEnd, token.rawText)
        }.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 < rhs.1
        }

        if completeIntervals.count > 1 {
            for idx in 1..<completeIntervals.count {
                let prev = completeIntervals[idx - 1]
                let curr = completeIntervals[idx]
                if curr.0 < prev.1 {
                    errors.append("Phiên bị chồng lấn giờ: \"\(prev.2)\" và \"\(curr.2)\"")
                }
            }
        }

        return SessionParseResult(tokens: parsedTokens, errors: errors, warnings: warnings)
    }

    /// Formats sessions for a single date into clean read-only Vietnamese text (comma-separated).
    public static func formatSessions(_ sessions: [AttendanceSession]) -> String {
        let activeOrValid = sessions
            .filter { !$0.isDeleted }
            .sorted { lhs, rhs in
                let ls = lhs.startMinute ?? Int.max
                let rs = rhs.startMinute ?? Int.max
                if ls != rs { return ls < rs }
                return (lhs.endMinute ?? Int.max) < (rhs.endMinute ?? Int.max)
            }

        return activeOrValid.map(\.formattedRangeVietnamese).joined(separator: ", ")
    }

    /// Formats sessions for a single date into concise multi-line editable text (one session per line)
    /// that guarantees 100% lossless round-tripping through `SessionTextParser.parse`.
    public static func formatSessionsForEditing(_ sessions: [AttendanceSession]) -> String {
        let activeOrValid = sessions
            .filter { !$0.isDeleted }
            .sorted { lhs, rhs in
                let ls = lhs.startMinute ?? Int.max
                let rs = rhs.startMinute ?? Int.max
                if ls != rs { return ls < rs }
                return (lhs.endMinute ?? Int.max) < (rhs.endMinute ?? Int.max)
            }

        return activeOrValid.map(\.formattedEditableVietnamese).joined(separator: "\n")
    }

    /// Checks whether a candidate interval [start, end) overlaps any existing non-deleted completed session.
    public static func findOverlap(
        startMinute: Int,
        endMinute: Int,
        existingSessions: [AttendanceSession],
        excludingSessionId: UUID? = nil
    ) -> AttendanceSession? {
        for session in existingSessions where !session.isDeleted && session.id != excludingSessionId {
            guard let es = session.startMinute, let ee = session.endMinute, ee > es else { continue }
            if startMinute < ee && endMinute > es {
                return session
            }
        }
        return nil
    }

    private static func splitIntoChunks(_ text: String) -> [String] {
        // First split on explicit delimiters: comma, semicolon, slash, newline, pipe.
        let primaryDelims = CharacterSet(charactersIn: ",;/|\n\r")
        let primaryParts = text
            .components(separatedBy: primaryDelims)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        // Then split space-separated ranges like "6h-9h30 10h-11h" while keeping "6h - 9h30" intact.
        var chunks: [String] = []
        for part in primaryParts {
            // Collapse spaces around hyphens so "6h - 9h30 10h - 11h" becomes "6h-9h30 10h-11h"
            // and "13h – Đang làm" becomes "13h-Đang làm".
            var compact = part
            while compact.contains(" -") {
                compact = compact.replacingOccurrences(of: " -", with: "-")
            }
            while compact.contains("- ") {
                compact = compact.replacingOccurrences(of: "- ", with: "-")
            }
            compact = compact
                .replacingOccurrences(of: " (+1)", with: "+1")
                .replacingOccurrences(of: " +1", with: "+1")
            // Preserve two-word "-đang làm" / "-dang lam" active suffix across whitespace splitting!
            let activeSuffixPatterns = ["-đang làm", "-Đang làm", "-ĐANG LÀM", "-dang lam", "-Dang lam", "-DANG LAM"]
            for pattern in activeSuffixPatterns {
                compact = compact.replacingOccurrences(of: pattern, with: "-__ACTIVE__", options: .caseInsensitive)
            }
            let subParts = compact
                .components(separatedBy: .whitespaces)
                .filter { !$0.isEmpty }
                .map { $0.replacingOccurrences(of: "-__ACTIVE__", with: "-đang làm") }
            chunks.append(contentsOf: subParts)
        }
        return chunks
    }

    private static func parseSingleChunk(_ chunk: String) -> ParsedSessionToken {
        let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)

        // Detect explicit overnight marker (+1)
        var working = trimmed
        var explicitOvernight = false
        if working.hasSuffix("(+1)") {
            explicitOvernight = true
            working = String(working.dropLast(4)).trimmingCharacters(in: .whitespaces)
        } else if working.hasSuffix("+1") {
            explicitOvernight = true
            working = String(working.dropLast(2)).trimmingCharacters(in: .whitespaces)
        }

        // Single timestamp without hyphen -> valid start-only open session (never invent missing end time!)
        if !working.contains("-") {
            if let singleMinute = parseTimePoint(working, allow24Hour: false) {
                return ParsedSessionToken(
                    startMinute: singleMinute,
                    endMinute: nil,
                    crossesMidnight: false,
                    isIncomplete: true,
                    isStartOnlyOpen: true,
                    isExplicitActive: false,
                    rawText: trimmed,
                    validationIssue: "Thiếu giờ kết thúc cho mốc \"\(trimmed)\""
                )
            }
            return ParsedSessionToken(
                startMinute: nil,
                endMinute: nil,
                crossesMidnight: false,
                isIncomplete: false,
                rawText: trimmed,
                validationIssue: "Định dạng giờ không hợp lệ: \"\(trimmed)\""
            )
        }

        let sides = working.split(separator: "-", maxSplits: 2, omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }

        guard sides.count == 2 else {
            return ParsedSessionToken(
                startMinute: nil,
                endMinute: nil,
                crossesMidnight: false,
                isIncomplete: false,
                rawText: trimmed,
                validationIssue: "Định dạng phiên không hợp lệ: \"\(trimmed)\""
            )
        }

        let left = sides[0]
        let right = sides[1]
        let foldedRight = VietnameseSearch.fold(right)

        // Open / active start-only session: "13h-", "13h-?", "13h-đang làm"
        if !left.isEmpty && (right.isEmpty || right == "?" || foldedRight == "dang lam") {
            if let startMin = parseTimePoint(left, allow24Hour: false) {
                let explicitActive = (foldedRight == "dang lam")
                let explicitIncomplete = (right == "?")
                return ParsedSessionToken(
                    startMinute: startMin,
                    endMinute: nil,
                    crossesMidnight: false,
                    isIncomplete: !explicitActive,
                    isStartOnlyOpen: !explicitIncomplete,
                    isExplicitActive: explicitActive,
                    isExplicitIncompleteMarker: explicitIncomplete,
                    rawText: trimmed,
                    validationIssue: explicitActive ? nil : "Thiếu giờ kết thúc cho \"\(trimmed)\""
                )
            }
        }

        // Missing check-in: "-18h"
        if left.isEmpty && !right.isEmpty {
            if let endMin = parseTimePoint(right, allow24Hour: true) {
                return ParsedSessionToken(
                    startMinute: nil,
                    endMinute: endMin,
                    crossesMidnight: false,
                    isIncomplete: true,
                    rawText: trimmed,
                    validationIssue: "Thiếu giờ bắt đầu cho \"\(trimmed)\""
                )
            }
        }

        guard let startMin = parseTimePoint(left, allow24Hour: false) else {
            return ParsedSessionToken(
                startMinute: nil,
                endMinute: nil,
                crossesMidnight: false,
                isIncomplete: false,
                rawText: trimmed,
                validationIssue: "Giờ bắt đầu không hợp lệ trong \"\(trimmed)\""
            )
        }

        guard let endMin = parseTimePoint(right, allow24Hour: true) else {
            return ParsedSessionToken(
                startMinute: startMin,
                endMinute: nil,
                crossesMidnight: false,
                isIncomplete: false,
                rawText: trimmed,
                validationIssue: "Giờ kết thúc không hợp lệ trong \"\(trimmed)\""
            )
        }

        if explicitOvernight {
            guard endMin > 0 && endMin < 1440 else {
                return ParsedSessionToken(
                    startMinute: startMin,
                    endMinute: endMin,
                    crossesMidnight: true,
                    isIncomplete: false,
                    rawText: trimmed,
                    validationIssue: "Giờ qua đêm không hợp lệ trong \"\(trimmed)\""
                )
            }
            return ParsedSessionToken(
                startMinute: startMin,
                endMinute: endMin,
                crossesMidnight: true,
                isIncomplete: false,
                rawText: trimmed,
                validationIssue: nil
            )
        }

        if endMin <= startMin {
            return ParsedSessionToken(
                startMinute: startMin,
                endMinute: endMin,
                crossesMidnight: false,
                isIncomplete: false,
                rawText: trimmed,
                validationIssue: "Giờ kết thúc phải sau giờ bắt đầu trong \"\(trimmed)\" (nếu làm qua đêm, thêm +1)"
            )
        }

        return ParsedSessionToken(
            startMinute: startMin,
            endMinute: endMin,
            crossesMidnight: false,
            isIncomplete: false,
            rawText: trimmed,
            validationIssue: nil
        )
    }

    /// Parses time strings like "6h", "9h30", "09:30", "9:05", "9.30", "24h", "24:00".
    public static func parseTimePoint(_ raw: String, allow24Hour: Bool) -> Int? {
        let s = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "giờ", with: "h")
            .replacingOccurrences(of: "g", with: "h")
            .replacingOccurrences(of: " ", with: "")

        guard !s.isEmpty else { return nil }

        let hourStr: String
        let minuteStr: String

        if let idx = s.firstIndex(where: { $0 == "h" || $0 == ":" || $0 == "." }) {
            hourStr = String(s[..<idx])
            let after = s[s.index(after: idx)...]
            minuteStr = after.isEmpty ? "0" : String(after)
        } else {
            // Bare integer hour like "6" or "17" only if 1-2 digits
            guard s.allSatisfy(\.isNumber), (1...2).contains(s.count) else { return nil }
            hourStr = s
            minuteStr = "0"
        }

        guard !hourStr.isEmpty,
              hourStr.allSatisfy(\.isNumber),
              minuteStr.allSatisfy(\.isNumber),
              minuteStr.count <= 2,
              let hour = Int(hourStr),
              let minute = Int(minuteStr) else {
            return nil
        }

        if hour == 24 && minute == 0 && allow24Hour {
            return 1440
        }

        guard (0...23).contains(hour), (0...59).contains(minute) else {
            return nil
        }
        return hour * 60 + minute
    }
}
