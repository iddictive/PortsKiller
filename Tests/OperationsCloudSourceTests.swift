import Foundation
import XCTest
@testable import PortsKiller

final class OperationsCloudSourceTests: XCTestCase {
    func testReportPreservesQuotedLabelsAndCredits() throws {
        let snapshot = try OperationsCloudSource.parseCSV(
            "\u{feff}Project,Service,Usage cost,Savings programs,Other savings,Subtotal,Currency\r\n" +
            "\"Studio, Inc.\",Cloud Run,\"$1,234.56\",-$12.00,($2.56),1220.00,USD\r\n" +
            "Totals,Total,1234.56,-12,-2.56,1220,USD\r\n",
            filename: "Google Billing, 2026-12-01 - 2026-12-16")
        XCTAssertEqual(snapshot.rows.count, 1)
        XCTAssertEqual(snapshot.rows[0].project, "Studio, Inc.")
        XCTAssertEqual(snapshot.totalUsageCost, Decimal(string: "1234.56"))
        XCTAssertEqual(snapshot.totalSavings, Decimal(string: "-14.56"))
        XCTAssertEqual(snapshot.totalNet, 1220)
        XCTAssertEqual(snapshot.periodLabel, "2026-12-01 - 2026-12-16")
        XCTAssertEqual(snapshot.currency, "USD")
    }

    func testSKUReportWithCurrencyInCostHeadings() throws {
        let report = try OperationsCloudSource.parseCSV(
            "SKU,Service,SKU ID,Usage,Usage cost (USD),Savings programs (USD),Other savings (USD),Subtotal (USD),% Change\n" +
            "Gemini Model,Vertex AI,ABC-123,12,8.88,-1,-3,4.88,5%\n" +
            "Container CPU,Cloud Run,ZYX-789,4,2.43,0,-2.43,0,-4%\n")
        XCTAssertEqual(report.currency, "USD")
        XCTAssertEqual(report.rows.first?.sku, "Gemini Model")
        XCTAssertEqual(report.totalUsageCost, Decimal(string: "11.31"))
        XCTAssertEqual(report.totalNet, Decimal(string: "4.88"))
    }

    func testMalformedAndMixedCurrencyInputsDoNotShowZero() {
        XCTAssertThrowsError(try OperationsCloudSource.parseCSV("Service,Usage cost\nCloud Run,sixty\n"))
        XCTAssertThrowsError(try OperationsCloudSource.parseCSV("Service,Usage cost,Currency\nA,1,USD\nB,1,EUR\n"))
    }

    func testExportOnlyAcceptsSingleQualifiedTableAndMonthWindow() throws {
        XCTAssertThrowsError(try OperationsCloudSource.exportQuery("project.dataset.table`; DROP TABLE x;"))
        let query = try OperationsCloudSource.exportQuery("example-project.billing.gcp_export")
        XCTAssertTrue(query.contains("FROM `example-project.billing.gcp_export`"))
        XCTAssertTrue(query.contains("DATE_TRUNC(CURRENT_DATE(), MONTH)"))
    }
}
