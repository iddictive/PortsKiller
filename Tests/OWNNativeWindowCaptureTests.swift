import AppKit
import ImageIO
import XCTest
@testable import PortsKiller

final class OWNNativeWindowCaptureTests: XCTestCase {
    @MainActor
    func testGateFailsClosedForMissingPermissionSecureInputStaleProtectedAndBackground() throws {
        func gate(permission: Bool = true, console: Bool = true, secure: Bool = false,
                  target: Bool = true, window: Bool = true, shareable: Bool = true,
                  foreground: Bool = true, fixture: Bool = false) -> OWNNativeWindowCapture.Gate {
            .init(permissionGranted: permission, consoleUsable: console, secureInput: secure,
                  targetUnchanged: target, windowUnchanged: window, windowShareable: shareable,
                  foreground: foreground, backgroundFixture: fixture)
        }
        let denied: [(OWNNativeWindowCapture.Gate, OWNNativeWindowCapture.Failure)] = [
            (gate(permission: false), .permissionUnavailable),
            (gate(console: false), .sessionUnavailable),
            (gate(secure: true), .sessionUnavailable),
            (gate(target: false), .targetChanged),
            (gate(window: false), .windowChanged),
            (gate(shareable: false), .protectedWindow),
            (gate(foreground: false), .backgroundDenied),
            (gate(permission: false, foreground: false, fixture: true), .permissionUnavailable)
        ]
        for (candidate, expected) in denied {
            XCTAssertThrowsError(try candidate.validate()) {
                XCTAssertEqual($0 as? OWNNativeWindowCapture.Failure, expected)
            }
        }
        XCTAssertNoThrow(try gate().validate())
        XCTAssertNoThrow(try gate(foreground: false, fixture: true).validate())
    }

    @MainActor
    func testBoundedDimensionsAndInvalidCropReject() throws {
        let scaled = try OWNNativeWindowCapture.outputDimensions(width: 4_000, height: 2_000, pixelScale: 2)
        XCTAssertEqual(scaled.width, 2_048)
        XCTAssertEqual(scaled.height, 1_024)
        let native = try OWNNativeWindowCapture.outputDimensions(width: 320, height: 160, pixelScale: 2)
        XCTAssertEqual(native.width, 640)
        XCTAssertEqual(native.height, 320)
        XCTAssertThrowsError(try OWNNativeWindowCapture.outputDimensions(width: .infinity, height: 100, pixelScale: 2))
        XCTAssertThrowsError(try OWNNativeWindowCapture.outputDimensions(width: 100, height: 100, pixelScale: 9))
        let invalid = OWNNativeWindowCapture.Crop(x: 0.5, y: 0, width: 0.7, height: 1)
        XCTAssertThrowsError(try invalid.pixelRect(imageWidth: 320, imageHeight: 160))
        let nan = OWNNativeWindowCapture.Crop(x: .nan, y: 0, width: 1, height: 1)
        XCTAssertThrowsError(try nan.pixelRect(imageWidth: 320, imageHeight: 160))
    }

    @MainActor
    func testCropReturnsOnlyApprovedPixelsInMemoryPNG() throws {
        let color = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: color,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 16, y: 0, width: 16, height: 16))
        let raw = try XCTUnwrap(context.makeImage())
        let crop = OWNNativeWindowCapture.Crop(x: 0.5, y: 0, width: 0.5, height: 1)
        let result = try OWNNativeWindowCapture.encode(raw, crop: crop)
        XCTAssertEqual(result.width, 16)
        XCTAssertEqual(result.height, 16)
        XCTAssertLessThanOrEqual(result.png.count, OWNNativeWindowCapture.maximumPNGBytes)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(result.png as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, 16)
        XCTAssertEqual(decoded.height, 16)
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { bytes in
            let reader = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                   bytesPerRow: 4, space: color,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            reader.draw(decoded, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertEqual(pixel[0], 0)
        XCTAssertEqual(pixel[2], 255)
        XCTAssertEqual(pixel[3], 255)
    }
}
