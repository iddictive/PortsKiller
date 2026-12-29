import Foundation
import XCTest
@testable import PortsKiller

final class OperationsProviderCostsTests: XCTestCase {
    func testDigitalOceanUsesCurrentUsageNotAccountBalance() throws {
        let blob = Data(#"{"account_balance":"4.99","month_to_date_balance":"16.20","month_to_date_usage":"11.21","generated_at":"2019-07-09T15:01:12.125Z"}"#.utf8)
        let snapshot = try OperationsProviderCosts.decodeDigitalOcean(blob)
        XCTAssertEqual(snapshot.amount, Decimal(string: "11.21"))
        XCTAssertEqual(snapshot.kind, .currentPeriodUsage)
        XCTAssertEqual(snapshot.currency, "USD")
        XCTAssertNil(snapshot.periodStart)
    }

    func testMalformedDigitalOceanUsageIsNotZero() {
        for field in [#""11.21oops""#, "null"] {
            let blob = Data(("{\"month_to_date_usage\":" + field + ",\"generated_at\":\"2019-07-09T15:01:12Z\"}").utf8)
            XCTAssertThrowsError(try OperationsProviderCosts.decodeDigitalOcean(blob))
        }
    }

    func testOpenAISumsReportedRowsExactly() throws {
        let blob = Data(#"{"has_more":false,"data":[{"results":[]},{"results":[{"amount":{"value":1.01,"currency":"usd"}},{"amount":{"value":-0.01,"currency":"USD"}}]}]}"#.utf8)
        let start = Date(timeIntervalSince1970: 0)
        let snapshot = try OperationsProviderCosts.decodeOpenAI(blob, start: start, fetchedAt: .now)
        XCTAssertEqual(snapshot.amount, 1)
        XCTAssertEqual(snapshot.kind, .reportedUsageCosts)
        XCTAssertEqual(snapshot.periodStart, start)
    }

    func testOpenAIRejectsEmptyPartialAndMixedCurrency() {
        for sample in [
            #"{"has_more":false,"data":[]}"#,
            #"{"has_more":true,"data":[{"results":[{"amount":{"value":1,"currency":"usd"}}]}]}"#,
            #"{"has_more":false,"data":[{"results":[{"amount":{"value":1,"currency":"usd"}},{"amount":{"value":2,"currency":"eur"}}]}]}"#
        ] {
            XCTAssertThrowsError(try OperationsProviderCosts.decodeOpenAI(Data(sample.utf8), start: .now, fetchedAt: .now))
        }
    }
}
