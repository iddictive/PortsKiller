import Foundation

struct OperationsBillingRow: Codable, Sendable, Identifiable {
    let id: Int
    let service: String?
    let project: String?
    let sku: String?
    let usageCost: Decimal
    // Savings use a negative sign, as in the Google report.
    let savings: Decimal
    let net: Decimal
}

struct OperationsBillingSnapshot: Codable, Sendable {
    let importedAt: Date
    let currency: String?
    let period: String?
    var periodLabel: String? { period }
    let rows: [OperationsBillingRow]
    var totalUsageCost: Decimal { rows.reduce(0) { $0 + $1.usageCost } }
    var totalSavings: Decimal { rows.reduce(0) { $0 + $1.savings } }
    var totalNet: Decimal { rows.reduce(0) { $0 + $1.net } }
}

struct OperationsCloudProject: Decodable, Sendable, Identifiable {
    let id: String
    let name: String
    private enum CodingKeys: String, CodingKey { case id = "projectId", name }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = try fields.decodeIfPresent(String.self, forKey: .name) ?? id
    }
}

enum OperationsCloudSource {
    enum Failure: LocalizedError {
        case tooLarge, malformed, unrecognized, sdkMissing, disconnected, invalidExport, exportFailed
        var errorDescription: String? {
            switch self {
            case .tooLarge: "The billing report exceeds 8 MB."
            case .malformed: "The report contains a billing amount or CSV row that cannot be read."
            case .unrecognized: "Choose an English Google Cloud Billing Reports CSV grouped by service, project, or SKU."
            case .sdkMissing: "Google Cloud CLI is not installed in a supported location."
            case .invalidExport: "Enter an existing Google Billing export as project.dataset.table."
            case .exportFailed: "The billing export could not be read. Verify table access and the 256 MiB query limit."
            case .disconnected: "Could not read projects with Google Cloud CLI. Sign in with gcloud and retry."
            }
        }
    }

    static func importCSV(_ url: URL) throws -> OperationsBillingSnapshot {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 8 * 1024 * 1024
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Failure.tooLarge }
        guard let csv = String(data: data, encoding: .utf8) else { throw Failure.malformed }
        return try parseCSV(csv, filename: url.deletingPathExtension().lastPathComponent)
    }

    static func parseCSV(_ csv: String, filename: String = "") throws -> OperationsBillingSnapshot {
        let table = try readRows(csv)
        func normalized(_ value: String) -> String {
            value.replacingOccurrences(of: #"\s*\([A-Za-z]{3}\)\s*$"#, with: "", options: .regularExpression)
                .lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let costs = ["usagecost", "cost", "unroundedcost", "grosscost", "costbeforecredits"]
        let groups = ["service", "servicedescription", "product", "project", "projectname", "projectid", "sku", "skudescription"]
        guard let headerIndex = table.firstIndex(where: { line in
            let keys = line.map(normalized)
            return keys.contains(where: costs.contains) && keys.contains(where: groups.contains)
        }) else { throw Failure.unrecognized }
        let headings = table[headerIndex].map(normalized)
        func index(_ options: [String]) -> Int? {
            options.lazy.compactMap { headings.firstIndex(of: $0) }.first
        }
        let gross = index(costs)
        let project = index(["projectname","project","projectid"])
        let service = index(["service","servicedescription","product"])
        let sku = index(["sku","skudescription","skuid"])
        let subtotal = index(["subtotal","netcost","costaftercredits","totalcost"])
        let credits = index(["credits","savings","totalcredits","totalsavings"])
        let program = index(["savingsprograms","savingsprogramcredits"])
        let other = index(["othersavings","othercredits"])
        let currencyIndex = index(["currency","currencycode"])
        let headingCurrencies = table[headerIndex].compactMap { column -> String? in
            guard let found = column.range(of: #"\([A-Z]{3}\)\s*$"#, options: .regularExpression) else { return nil }
            return column[found].filter(\.isLetter).description
        }
        var currencies=Set(headingCurrencies)
        var rows: [OperationsBillingRow] = []
        for line in table.dropFirst(headerIndex + 1) {
            func cell(_ i: Int?) -> String? {
                guard let i, line.indices.contains(i) else { return nil }
                let value = line[i].trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
            let tags = [cell(service), cell(project), cell(sku)].compactMap { $0 }
            let summaries = ["subtotal","total","filteredtotal","grandtotal","tax","adjustments"]
            guard !tags.isEmpty, !tags.contains(where: { summaries.contains(normalized($0)) }) else { continue }
            let values = [gross, subtotal, credits, program, other].compactMap { cell($0) }
            guard !values.isEmpty else { continue }
            if let code = cell(currencyIndex) { currencies.insert(code.uppercased()) }
            let cost = try amount(cell(gross))
            let credit = try credits.map { try amount(cell($0)) } ?? (amount(cell(program)) + amount(cell(other)))
            let net = try cell(subtotal).map { try amount($0) } ?? (cost + credit)
            rows.append(.init(id: rows.count, service: cell(service), project: cell(project), sku: cell(sku),
                              usageCost: cost, savings: subtotal == nil ? credit : net - cost, net: net))
        }
        guard currencies.count <= 1, !rows.isEmpty else { throw Failure.unrecognized }
        let period = filename.range(of: #"[0-9]{4}-[0-9]{2}-[0-9]{2}\s*[-–]\s*[0-9]{4}-[0-9]{2}-[0-9]{2}"#,
                                    options: .regularExpression).map { String(filename[$0]) }
        return .init(importedAt: Date(), currency: currencies.first, period: period, rows: rows)
    }

    private static func amount(_ raw: String?) throws -> Decimal {
        guard var raw, !["—", "–", "-"].contains(raw) else { return 0 }
        raw = raw.replacingOccurrences(of: "−", with: "-")
        let negative = raw.hasPrefix("(") && raw.hasSuffix(")")
        if negative { raw = "-" + raw.dropFirst().dropLast() }
        raw = raw.filter { !($0.isWhitespace || "$€£,".contains($0)) }
        guard raw.range(of: #"^[+-]?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")) else { throw Failure.malformed }
        return value
    }

    private static func readRows(_ csv: String) throws -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, closed = false
        var input = csv.drop(while: { $0 == "\u{feff}" }).makeIterator()
        while let c = input.next() {
            if c == "\"" {
                if quoted { quoted = false; closed = true }
                else if closed { field.append(c); quoted = true; closed = false }
                else if field.isEmpty { quoted = true }
                else { throw Failure.malformed }
            } else if quoted { field.append(c) }
            else if c == "," {
                row.append(field); field = ""; closed = false
            } else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); rows.append(row); row = []; field = ""; closed = false
            } else if closed { throw Failure.malformed }
            else { field.append(c) }
        }
        guard !quoted else { throw Failure.malformed }
        if !row.isEmpty || !field.isEmpty || closed { row.append(field); rows.append(row) }
        return rows
    }

    static func connectedProjects() async throws -> [OperationsCloudProject] {
        let data = try await run("gcloud",
            ["projects", "list", "--quiet", "--limit=200", "--format=json(projectId,name)"],
            failure: .disconnected)
        return try JSONDecoder().decode([OperationsCloudProject].self, from: data)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func exportQuery(_ table: String) throws -> String {
        guard table.range(of: #"^[a-z][a-z0-9-]{4,28}[a-z0-9]\.[A-Za-z_][A-Za-z0-9_]{0,127}\.[A-Za-z_][A-Za-z0-9_]{0,127}$"#,
                          options: .regularExpression) != nil else { throw Failure.invalidExport }
        return """
        SELECT IFNULL(project.id, '') AS project, IFNULL(service.description, '') AS service,
          IFNULL(sku.description, '') AS sku, currency, CAST(SUM(CAST(cost AS NUMERIC)) AS STRING) AS gross,
          CAST(SUM(IFNULL((SELECT SUM(CAST(c.amount AS NUMERIC)) FROM UNNEST(credits) AS c), 0)) AS STRING) AS savings
        FROM `\(table)`
        WHERE usage_start_time >= TIMESTAMP(DATE_TRUNC(CURRENT_DATE(), MONTH))
          AND usage_start_time < TIMESTAMP(DATE_ADD(CURRENT_DATE(), INTERVAL 1 DAY))
        GROUP BY 1, 2, 3, 4
        ORDER BY ABS(SUM(CAST(cost AS NUMERIC))) DESC
        """
    }

    private struct ExportRow: Decodable {
        let project: String
        let service: String
        let sku: String
        let currency: String
        let gross: String
        let savings: String
    }

    static func queryExport(_ table: String) async throws -> OperationsBillingSnapshot {
        let sql = try exportQuery(table)
        let project = String(table.split(separator: ".")[0])
        let data = try await run("bq", ["--quiet", "--format=json", "--project_id=\(project)", "query",
            "--use_legacy_sql=false", "--maximum_bytes_billed=268435456", "--max_rows=10001", sql],
            failure: .exportFailed)
        let export = try JSONDecoder().decode([ExportRow].self, from: data)
        let currencies = Set(export.map(\.currency))
        guard currencies.count <= 1, export.count <= 10_000 else { throw Failure.exportFailed }
        let rows = try export.enumerated().map { i, row in
            let cost = try amount(row.gross), savings = try amount(row.savings)
            return OperationsBillingRow(id: i, service: row.service, project: row.project, sku: row.sku,
                                        usageCost: cost, savings: savings, net: cost + savings)
        }
        return .init(importedAt: Date(), currency: currencies.first, period: "Current month · UTC", rows: rows)
    }

    private static func run(_ command: String, _ args: [String], failure: Failure) async throws -> Data {
        try await Task.detached(priority: .utility) {
            let dirs = ["/opt/homebrew/share/google-cloud-sdk/bin", "/opt/homebrew/bin",
                        "/usr/local/bin", "/usr/local/share/google-cloud-sdk/bin"]
            guard let cli = dirs.map({ $0 + "/" + command }).first(where: FileManager.default.isExecutableFile(atPath:)) else {
                throw Failure.sdkMissing
            }
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = args
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let timeout = DispatchWorkItem {
                if process.isRunning { process.terminate() }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 20, execute: timeout)
            defer { timeout.cancel() }
            let handle = output.fileHandleForReading
            var data = Data()
            while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
                data.append(chunk)
                if data.count > 1_048_576 { process.terminate(); try? handle.close(); throw Failure.tooLarge }
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw failure }
            return data
        }.value
    }
}
