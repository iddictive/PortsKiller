import Foundation
import XCTest
@testable import PortsKiller

@MainActor
final class OWNLocalizerTests: XCTestCase {
    func testMaskingPreservesTechnicalTokensAndFormatSpecifiers() {
        let input = "Requests a stop for %@ (PID %lld) on :3000 via OWN MCP in ~/.codex (⌘1)"
        let masked = OWNTranslationMasker.mask(input)
        XCTAssertFalse(masked.masked.contains("OWN"))
        XCTAssertFalse(masked.masked.contains(":3000"))
        XCTAssertFalse(masked.masked.contains("~/.codex"))
        XCTAssertFalse(masked.masked.contains("%lld"))
        XCTAssertEqual(OWNTranslationMasker.unmask(masked.masked, tokens: masked.tokens), input)
    }

    func testLanguageDetectionHandlesShortCyrillicReliably() {
        XCTAssertEqual(OWNTranslationMasker.detectLanguageCode(for: "Привет мир"), "ru")
        XCTAssertEqual(OWNTranslationMasker.detectLanguageCode(for: "Привіт світ"), "uk")
        XCTAssertEqual(OWNTranslationMasker.detectLanguageCode(for: "Launch at login"), "en")
        XCTAssertEqual(OWNTranslationMasker.detectLanguageCode(for: "こんにちは"), "ja")
    }

    func testLocalizerDiskCacheAndCustomBatchBackend() async throws {
        let suiteName = "com.md.PortsKiller.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("own-localizer-xctest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localizer = OWNLocalizer(defaults: defaults, cacheDirectory: tempDir)
        localizer.customBatchTranslator = { texts, _, target in
            Dictionary(uniqueKeysWithValues: texts.map { ($0, "[\(target)] \($0)") })
        }

        localizer.targetLanguageCode = "de"
        let res = try await localizer.translateOnDemand("Local build ready", sourceCode: "en", targetCode: "de")
        XCTAssertEqual(res.translatedText, "[de] Local build ready")
        XCTAssertFalse(res.fromCache)

        let cached = try await localizer.translateOnDemand("Local build ready", sourceCode: "en", targetCode: "de")
        XCTAssertEqual(cached.translatedText, "[de] Local build ready")
        XCTAssertTrue(cached.fromCache)
    }
}
