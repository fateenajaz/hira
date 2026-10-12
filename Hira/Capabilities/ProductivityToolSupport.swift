import Foundation

enum ProductivityToolError: LocalizedError {
    case invalidDate(String), invalidDateOnly, conflictingDueDates
    var errorDescription: String? {
        switch self {
        case .invalidDate(let field): "\(field) must be an explicit ISO-8601 date and time including an offset."
        case .invalidDateOnly: "A date-only due value must use YYYY-MM-DD."
        case .conflictingDueDates: "Provide either an exact due time or a date-only due date, not both."
        }
    }
}

enum ProductivityToolSupport {
    static func date(_ value: String, field: String) throws -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: value) else { throw ProductivityToolError.invalidDate(field) }
        return date
    }

    static func optionalDate(_ value: String?, field: String) throws -> Date? {
        guard let value, !value.isEmpty else { return nil }
        return try date(value, field: field)
    }

    static func due(timestamp: String?, dateOnly: String?, timeZoneID: String?) throws -> (Date?, Bool, String?) {
        guard timestamp == nil || dateOnly == nil else { throw ProductivityToolError.conflictingDueDates }
        if let timestamp { return (try date(timestamp, field: "Due time"), false, timeZoneID) }
        guard let dateOnly else { return (nil, false, nil) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = timeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        guard let value = formatter.date(from: dateOnly) else { throw ProductivityToolError.invalidDateOnly }
        return (value, true, timeZoneID)
    }
}
