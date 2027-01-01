import XCTest
@testable import PortsKiller

final class DesignSystemTests: XCTestCase {
    func testAutoFitColumnsScalesWithAvailableWidth() {
        XCTAssertEqual(
            DSIntrinsicMath.autoFitColumns(availableWidth: 300, minItemWidth: 200, spacing: 12, itemCount: 4),
            1
        )
        XCTAssertEqual(
            DSIntrinsicMath.autoFitColumns(availableWidth: 412, minItemWidth: 200, spacing: 12, itemCount: 4),
            2
        )
        XCTAssertEqual(
            DSIntrinsicMath.autoFitColumns(availableWidth: 900, minItemWidth: 200, spacing: 12, itemCount: 3),
            3
        )
        XCTAssertEqual(
            DSIntrinsicMath.autoFitColumns(availableWidth: 900, minItemWidth: 200, spacing: 12, itemCount: 6, maxColumns: 3),
            3
        )
    }

    func testAutoFitColumnsHandlesEdgeInputs() {
        XCTAssertEqual(
            DSIntrinsicMath.autoFitColumns(availableWidth: 0, minItemWidth: 200, spacing: 12, itemCount: 4),
            1
        )
        XCTAssertEqual(
            DSIntrinsicMath.autoFitColumns(availableWidth: .nan, minItemWidth: 200, spacing: 12, itemCount: 4),
            1
        )
        XCTAssertEqual(
            DSIntrinsicMath.autoFitColumns(availableWidth: 600, minItemWidth: 200, spacing: 12, itemCount: 0),
            1
        )
    }

    func testSplitFitsHorizontallyThreshold() {
        XCTAssertFalse(
            DSIntrinsicMath.splitFitsHorizontally(availableWidth: 533, primaryMinWidth: 300, secondaryMinWidth: 220, spacing: 14)
        )
        XCTAssertTrue(
            DSIntrinsicMath.splitFitsHorizontally(availableWidth: 534, primaryMinWidth: 300, secondaryMinWidth: 220, spacing: 14)
        )
        XCTAssertTrue(
            DSIntrinsicMath.splitFitsHorizontally(availableWidth: .infinity, primaryMinWidth: 300, secondaryMinWidth: 220, spacing: 14)
        )
    }

    func testClampedRatioSanitizesBoundsAndNonFiniteValues() {
        XCTAssertEqual(DSIntrinsicMath.clampedRatio(-0.5), 0)
        XCTAssertEqual(DSIntrinsicMath.clampedRatio(0), 0)
        XCTAssertEqual(DSIntrinsicMath.clampedRatio(0.42), 0.42, accuracy: 0.0001)
        XCTAssertEqual(DSIntrinsicMath.clampedRatio(1.8), 1)
        XCTAssertEqual(DSIntrinsicMath.clampedRatio(.nan), 0)
        XCTAssertEqual(DSIntrinsicMath.clampedRatio(.infinity), 1)
    }

    func testTokenScalesRemainStrictlyMonotonic() {
        XCTAssertLessThan(DSTokens.Space.xxs, DSTokens.Space.xs)
        XCTAssertLessThan(DSTokens.Space.xs, DSTokens.Space.sm)
        XCTAssertLessThan(DSTokens.Space.sm, DSTokens.Space.md)
        XCTAssertLessThan(DSTokens.Space.md, DSTokens.Space.lg)
        XCTAssertLessThan(DSTokens.Space.lg, DSTokens.Space.xl)
        XCTAssertLessThan(DSTokens.Space.xl, DSTokens.Space.xxl)
        XCTAssertLessThan(DSTokens.Space.xxl, DSTokens.Space.gutter)

        XCTAssertLessThan(DSTokens.Radius.xs, DSTokens.Radius.sm)
        XCTAssertLessThan(DSTokens.Radius.sm, DSTokens.Radius.md)
        XCTAssertLessThan(DSTokens.Radius.md, DSTokens.Radius.well)
        XCTAssertLessThan(DSTokens.Radius.well, DSTokens.Radius.group)
    }
}
