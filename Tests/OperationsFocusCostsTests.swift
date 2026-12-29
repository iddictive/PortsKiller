import Foundation
import XCTest
@testable import PortsKiller

final class OperationsFocusCostsTests: XCTestCase {
    private let header = "BilledCost,EffectiveCost,BillingCurrency,BillingPeriodStart,BillingPeriodEnd,ProviderName"
    private let december = "2026-12-01T00:00:00Z,2027-01-01T00:00:00Z"

    func testCostsRemainSeparateAndIdenticalRowsAreNotDropped() throws {
        let line = "2.05,1.7,USD,\(december),\"Cloudflare, Inc.\""
        let snapshot = try OperationsFocusCosts.parseCSV("\u{FEFF}" + [header, line, line, "-1,0,USD,\(december),Vercel"].joined(separator: "\r\n"))
        XCTAssertEqual(snapshot.rowCount, 3)
        XCTAssertEqual(snapshot.currency, "USD")
        XCTAssertEqual(snapshot.billedCost, Decimal(string: "3.10"))
        XCTAssertEqual(snapshot.effectiveCost, Decimal(string: "3.40"))
        XCTAssertEqual(snapshot.providers, ["Cloudflare, Inc.", "Vercel"])
    }

    func testRejectsMixedCurrencyAndPeriods() {
        let first = "2,1,USD,\(december),Cloudflare"
        for second in ["2,1,EUR,\(december),Cloudflare",
                       "2,1,USD,2026-11-01T00:00:00Z,2026-12-01T00:00:00Z,Vercel"] {
            XCTAssertThrowsError(try OperationsFocusCosts.parseCSV([header, first, second].joined(separator: "\n")))
        }
    }

    func testRejectsEmptyAndMalformedRecords() {
        for sample in [header, header + "\n2,,USD,\(december),Vercel", header + "\n2,1,USD,\(december),\"broken"] {
            XCTAssertThrowsError(try OperationsFocusCosts.parseCSV(sample))
        }
    }
}
