import AppKit
import XCTest
@testable import BatteryHarbor

final class MenuBarIconTests: XCTestCase {
    @MainActor func testBlackAndWhiteUsesWarningTemplateOnlyForUrgentStatus() async throws {
        let normal = try XCTUnwrap(MenuBarIcon(style: .monochrome, status: nil).image)
        let attention = try XCTUnwrap(MenuBarIcon(style: .monochrome, status: .attention(1)).image)
        let warning = try XCTUnwrap(MenuBarIcon(style: .monochrome, status: .urgent(1)).image)

        XCTAssertTrue(normal === attention)
        XCTAssertFalse(normal === warning)
        XCTAssertTrue(normal.isTemplate)
        XCTAssertTrue(warning.isTemplate)
        XCTAssertEqual(normal.size, NSSize(width: 18, height: 18))
        XCTAssertEqual(warning.size, normal.size)
    }

    @MainActor func testColorResolvesForTheDrawingAppearanceAndChargeState() async throws {
        let green = try XCTUnwrap(MenuBarIcon(style: .color, status: .healthy).image)
        let peach = try XCTUnwrap(MenuBarIcon(style: .color, status: .urgent(1)).image)
        XCTAssertFalse(green.isTemplate)
        XCTAssertFalse(peach.isTemplate)

        let colors: [(NSImage, NSAppearance.Name, UInt32)] = [
            (green, .aqua, 0x16804F), (green, .darkAqua, 0x68D5A0),
            (peach, .aqua, 0xD45C50), (peach, .darkAqua, 0xFF9382)
        ]
        for (image, name, hex) in colors {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            XCTAssertTrue(try containsColor(in: image, appearance: appearance, color: NSColor(hex: hex)),
                          "Expected #\(String(hex, radix: 16)) in \(name.rawValue)")
        }
    }

    @MainActor func testMacBatteryStyleAdaptsWidthTemplateAndAlertColors() async throws {
        let unplugged = MacBatteryState(percent: 80, isCharging: false, isPluggedIn: false, isCharged: false, isLowPowerMode: false)
        let plugged = MacBatteryState(percent: 80, isCharging: false, isPluggedIn: true, isCharged: false, isLowPowerMode: false)
        let fullPlugged = MacBatteryState(percent: 100, isCharging: false, isPluggedIn: true, isCharged: true, isLowPowerMode: false)
        let lowBattery = MacBatteryState(percent: 15, isCharging: false, isPluggedIn: false, isCharged: false, isLowPowerMode: false)
        let lowPowerMode = MacBatteryState(percent: 50, isCharging: false, isPluggedIn: false, isCharged: false, isLowPowerMode: true)

        let unpluggedIcon = MenuBarIcon(style: .macBattery, status: .healthy, macBattery: unplugged)
        let pluggedIcon = MenuBarIcon(style: .macBattery, status: .healthy, macBattery: plugged)
        let fullIcon = MenuBarIcon(style: .macBattery, status: .healthy, macBattery: fullPlugged)
        let lowIcon = MenuBarIcon(style: .macBattery, status: .healthy, macBattery: lowBattery)
        let lpmIcon = MenuBarIcon(style: .macBattery, status: .healthy, macBattery: lowPowerMode)
        let missingIcon = MenuBarIcon(style: .macBattery, status: .healthy, macBattery: nil)

        XCTAssertTrue(unpluggedIcon.usesVariableLength)
        XCTAssertTrue(pluggedIcon.usesVariableLength)
        XCTAssertFalse(missingIcon.usesVariableLength)

        let unpluggedImg = try XCTUnwrap(unpluggedIcon.image)
        let pluggedImg = try XCTUnwrap(pluggedIcon.image)
        let fullImg = try XCTUnwrap(fullIcon.image)
        let lowImg = try XCTUnwrap(lowIcon.image)
        let lpmImg = try XCTUnwrap(lpmIcon.image)
        let missingImg = try XCTUnwrap(missingIcon.image)

        XCTAssertTrue(unpluggedImg.isTemplate)
        XCTAssertTrue(pluggedImg.isTemplate)
        XCTAssertTrue(fullImg.isTemplate)
        XCTAssertFalse(lowImg.isTemplate)
        XCTAssertFalse(lpmImg.isTemplate)
        XCTAssertTrue(missingImg.isTemplate)

        XCTAssertGreaterThan(unpluggedImg.size.width, 18)
        XCTAssertGreaterThan(pluggedImg.size.width, unpluggedImg.size.width)
        XCTAssertGreaterThan(fullImg.size.width, pluggedImg.size.width)

        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        XCTAssertTrue(try containsColor(in: lowImg, appearance: dark, color: NSColor(hex: 0xFF453A)))
        XCTAssertTrue(try containsColor(in: lowImg, appearance: light, color: NSColor(hex: 0xFF3B30)))
        XCTAssertTrue(try containsColor(in: lpmImg, appearance: dark, color: NSColor(hex: 0xFFD60A)))
        XCTAssertTrue(try containsColor(in: lpmImg, appearance: light, color: NSColor(hex: 0xF5B800)))
    }

    @MainActor private func containsColor(in image: NSImage, appearance: NSAppearance, color: NSColor) throws -> Bool {
        let width = max(36, Int(ceil(image.size.width * 2)))
        let height = max(36, Int(ceil(image.size.height * 2)))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        }
        NSGraphicsContext.restoreGraphicsState()

        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.98 else {
                    continue
                }
                if abs(pixel.redComponent - color.redComponent) < 0.025,
                   abs(pixel.greenComponent - color.greenComponent) < 0.025,
                   abs(pixel.blueComponent - color.blueComponent) < 0.025 { return true }
            }
        }
        return false
    }
}
