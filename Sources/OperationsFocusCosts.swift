import Foundation

struct OperationsFocusCostSnapshot: Codable, Sendable {
    let billedCost: Decimal
    let effectiveCost: Decimal
    let currency: String
    let periodStart: Date
    let periodEnd: Date
    let importedAt: Date
    let rowCount: Int
    let providers: [String]
}

enum OperationsFocusCosts {
    enum Failure: LocalizedError {
        case invalidFile, tooLarge, missingColumns, malformed, empty, mixedCurrency, mixedPeriod

        var errorDescription: String? {
            switch self {
            case .invalidFile: "Choose a UTF-8 FOCUS cost and usage CSV."
            case .tooLarge: "Choose a FOCUS CSV of 8 MB or less."
            case .missingColumns: "The CSV needs BilledCost, EffectiveCost, BillingCurrency, BillingPeriodStart, and BillingPeriodEnd."
            case .malformed: "The CSV has an invalid cost, billing date, or row."
            case .empty: "The CSV contains no cost records."
            case .mixedCurrency: "Export one billing currency at a time."
            case .mixedPeriod: "Export one billing period at a time."
            }
        }
    }

    private static let maxBytes = 8 * 1024 * 1024

    static func importCSV(_ url: URL) throws -> OperationsFocusCostSnapshot {
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            throw Failure.invalidFile
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw Failure.tooLarge }
        guard let csv = String(data: data, encoding: .utf8) else { throw Failure.invalidFile }
        return try parseCSV(csv)
    }

    static func parseCSV(_ csv: String) throws -> OperationsFocusCostSnapshot {
        guard csv.utf8.count <= maxBytes else { throw Failure.tooLarge }

        let required = ["BilledCost", "EffectiveCost", "BillingCurrency", "BillingPeriodStart", "BillingPeriodEnd"]
        var columns: [Int] = []
        var names: [Int] = []
        var width = 0
        var currency: String?
        var period: DateInterval?
        var billed = Decimal.zero
        var effective = Decimal.zero
        var count = 0
        var providers = Set<String>()
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)

        try readRows(csv) { fields in
            if fields.count == 1, fields[0].trimmingCharacters(in: .whitespaces).isEmpty { return }
            if columns.isEmpty {
                let headings = fields.map { $0.trimmingCharacters(in: .whitespaces) }
                let index = required.compactMap { key in
                    let matches = headings.indices.filter { headings[$0] == key }
                    return matches.count == 1 ? matches[0] : nil
                }
                guard index.count == required.count else { throw Failure.missingColumns }
                columns = index
                width = fields.count
                names = ["ServiceProviderName", "ProviderName", "InvoiceIssuerName"].compactMap { headings.firstIndex(of: $0) }
                return
            }
            guard fields.count == width else { throw Failure.malformed }
            let values = columns.map { fields[$0].trimmingCharacters(in: .whitespaces) }
            guard let lineBilled = decimal(values[0]), let lineEffective = decimal(values[1]),
                  values[2].range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil,
                  let start = iso.date(from: values[3]) ?? fractional.date(from: values[3]),
                  let end = iso.date(from: values[4]) ?? fractional.date(from: values[4]),
                  start < end else { throw Failure.malformed }
            if let currency, currency != values[2] { throw Failure.mixedCurrency }
            let interval = DateInterval(start: start, end: end)
            if let period, period != interval { throw Failure.mixedPeriod }
            currency = values[2]
            period = interval
            if let provider = names.lazy.map({ fields[$0].trimmingCharacters(in: .whitespacesAndNewlines) }).first(where: { !$0.isEmpty }) {
                providers.insert(provider)
            }
            billed += lineBilled
            effective += lineEffective
            count += 1
        }
        guard let currency, let period, count > 0 else { throw Failure.empty }
        guard !billed.isNaN, !effective.isNaN else { throw Failure.malformed }
        return .init(billedCost: billed, effectiveCost: effective, currency: currency,
                     periodStart: period.start, periodEnd: period.end, importedAt: .now,
                     rowCount: count, providers: providers.sorted())
    }

    private static func decimal(_ value: String) -> Decimal? {
        guard value.utf8.count <= 39, value.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil else {
            return nil
        }
        return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func readRows(_ csv: String, consume: ([String]) throws -> Void) throws {
        enum Field { case unquoted, quoted, afterQuote }
        var state = Field.unquoted
        var field = ""
        var row: [String] = []
        func finishField() {
            row.append(field)
            field.removeAll(keepingCapacity: true)
            state = .unquoted
        }
        func finishRow() throws {
            finishField()
            try consume(row)
            row.removeAll(keepingCapacity: true)
        }
        let contents = csv.first == "\u{FEFF}" ? csv.dropFirst() : csv[...]
        for character in contents {
            switch (state, character) {
            case (.quoted, "\""): state = .afterQuote
            case (.quoted, _): field.append(character)
            case (.afterQuote, "\""): field.append(character); state = .quoted
            case (_, ","): finishField()
            case (_, "\n"), (_, "\r"), (_, "\r\n"): try finishRow()
            case (.afterQuote, _): throw Failure.malformed
            case (.unquoted, "\""):
                guard field.isEmpty else { throw Failure.malformed }
                state = .quoted
            case (.unquoted, _): field.append(character)
            }
        }
        guard state != .quoted else { throw Failure.malformed }
        if !row.isEmpty || !field.isEmpty || state == .afterQuote { try finishRow() }
    }
}
