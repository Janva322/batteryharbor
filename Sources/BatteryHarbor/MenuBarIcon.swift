import AppKit

enum MenuBarIconStyle: String, CaseIterable {
    case monochrome
    case color
    case macBattery

    var title: String {
        switch self {
        case .monochrome: "黑白"
        case .color: "彩色"
        case .macBattery: "本机电量"
        }
    }
}

struct MenuBarIcon: Equatable {
    let style: MenuBarIconStyle
    let needsCharge: Bool
    let macBattery: MacBatteryState?

    init(style: MenuBarIconStyle, status: PanelBatteryStatus?, macBattery: MacBatteryState? = nil) {
        self.style = style
        self.macBattery = macBattery
        if case .urgent = status {
            needsCharge = true
        } else {
            needsCharge = false
        }
    }

    var usesVariableLength: Bool {
        style == .macBattery && macBattery != nil
    }

    var accessibilityLabel: String {
        if style == .macBattery, let macBattery {
            var parts = ["Mac 电池 \(macBattery.percent)%"]
            if macBattery.isCharging {
                parts.append("正在充电")
            } else if macBattery.isPluggedIn {
                parts.append("已接通电源")
            }
            if macBattery.isLowPowerMode {
                parts.append("低电量模式")
            }
            return parts.joined(separator: "，")
        }
        return needsCharge ? "BatteryHarbor，设备电量低于 20%" : "BatteryHarbor"
    }

    @MainActor var image: NSImage? {
        switch (style, needsCharge) {
        case (.monochrome, false): return Self.normal
        case (.monochrome, true): return Self.warning
        case (.color, false): return Self.green
        case (.color, true): return Self.peach
        case (.macBattery, _):
            guard let macBattery else {
                return needsCharge ? Self.warning : Self.normal
            }
            return Self.macBatteryImage(for: macBattery)
        }
    }

    private static let size = NSSize(width: 18, height: 18)
    @MainActor private static let normal = template(named: "MenuBarIcon", fallback: "battery.75percent")
    @MainActor private static let warning = template(named: "MenuBarWarningIcon", fallback: "exclamationmark.triangle.fill")
    @MainActor private static let green = colored(tint: .adaptive(light: 0x16804F, dark: 0x68D5A0))
    @MainActor private static let peach = colored(tint: .adaptive(light: 0xD45C50, dark: 0xFF9382))

    @MainActor private static func template(named name: String, fallback: String) -> NSImage? {
        let asset = Bundle.main.url(forResource: name, withExtension: "png").flatMap(NSImage.init(contentsOf:))
        let image = asset ?? NSImage(systemSymbolName: fallback, accessibilityDescription: "BatteryHarbor")
        image?.size = size
        image?.isTemplate = true
        return image
    }

    @MainActor private static func colored(tint: NSColor) -> NSImage? {
        guard let normal else { return nil }
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            normal.draw(in: rect)
            tint.setFill()
            rect.fill(using: .sourceIn)
            context.endTransparencyLayer()
            return true
        }
        // Resolve the color against the menu bar's drawing appearance on each redraw.
        image.cacheMode = .never
        return image
    }

    @MainActor static func macBatteryImage(for state: MacBatteryState) -> NSImage {
        let percent = max(0, min(100, state.percent))
        let hasThreeDigits = percent >= 100
        let showsBolt = state.showsBolt

        let bodyHeight: CGFloat = 13.0
        let cornerRadius: CGFloat = 3.5
        let capGap: CGFloat = 1.2
        let capWidth: CGFloat = 1.6
        let capHeight: CGFloat = 4.6
        let horizontalPadding: CGFloat = 1.0

        let bodyWidth: CGFloat = switch (hasThreeDigits, showsBolt) {
        case (false, false): 23.0
        case (true, false): 27.0
        case (false, true): 27.5
        case (true, true): 31.5
        }

        let totalWidth = horizontalPadding + bodyWidth + capGap + capWidth + horizontalPadding
        let imageSize = NSSize(width: ceil(totalWidth), height: 18)

        let bodyY = (imageSize.height - bodyHeight) / 2
        let bodyRect = NSRect(x: horizontalPadding, y: bodyY, width: bodyWidth, height: bodyHeight)
        let capRect = NSRect(
            x: bodyRect.maxX + capGap,
            y: (imageSize.height - capHeight) / 2,
            width: capWidth,
            height: capHeight
        )

        enum Palette {
            case template
            case colored(fill: NSColor, track: NSColor)
        }

        let palette: Palette
        if state.isLowPowerMode {
            palette = .colored(
                fill: .adaptive(light: 0xF5B800, dark: 0xFFD60A),
                track: .adaptive(light: 0x000000, dark: 0xFFFFFF, alpha: 0.36)
            )
        } else if percent <= 20 && !showsBolt {
            palette = .colored(
                fill: .adaptive(light: 0xFF3B30, dark: 0xFF453A),
                track: .adaptive(light: 0x000000, dark: 0xFFFFFF, alpha: 0.36)
            )
        } else {
            palette = .template
        }

        let image = NSImage(size: imageSize, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            let fillColor: NSColor
            let trackColor: NSColor
            switch palette {
            case .template:
                fillColor = .black
                trackColor = NSColor.black.withAlphaComponent(0.42)
            case let .colored(fill, track):
                fillColor = fill
                trackColor = track
            }

            let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: cornerRadius, yRadius: cornerRadius)
            let capPath = terminalCapPath(in: capRect)

            context.beginTransparencyLayer(auxiliaryInfo: nil)

            // Draw the translucent unfilled shell + terminal nub first.
            trackColor.setFill()
            bodyPath.fill()
            if percent == 100 {
                fillColor.setFill()
            }
            capPath.fill()

            // Overlay the filled portion clipped to the capsule body.
            if percent > 0 {
                context.saveGState()
                bodyPath.addClip()
                let fillWidth = bodyRect.width * CGFloat(percent) / 100.0
                let fillRect = NSRect(x: bodyRect.minX, y: bodyRect.minY, width: fillWidth, height: bodyRect.height)
                fillColor.setFill()
                fillRect.fill()
                context.restoreGState()
            }

            // Cut out percentage digits and optional bolt using destinationOut.
            drawCutoutContent(percent: percent, showsBolt: showsBolt, in: bodyRect, context: context)

            context.endTransparencyLayer()
            return true
        }

        switch palette {
        case .template:
            image.isTemplate = true
        case .colored:
            image.isTemplate = false
            image.cacheMode = .never
        }
        return image
    }

    private static func terminalCapPath(in rect: NSRect) -> NSBezierPath {
        // Right side rounded like macOS's battery terminal nub, flat edge facing the body.
        let path = NSBezierPath()
        let r = min(rect.width, rect.height / 2)
        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - r, y: rect.minY))
        path.appendArc(
            withCenter: NSPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r,
            startAngle: 270,
            endAngle: 0
        )
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - r))
        path.appendArc(
            withCenter: NSPoint(x: rect.maxX - r, y: rect.maxY - r),
            radius: r,
            startAngle: 0,
            endAngle: 90
        )
        path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.close()
        return path
    }

    @MainActor private static func drawCutoutContent(percent: Int, showsBolt: Bool, in bodyRect: NSRect,
                                                     context: CGContext) {
        let text = "\(percent)"
        let fontSize: CGFloat = percent >= 100 ? 9.0 : 10.0
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black,
            .kern: percent >= 100 ? -0.4 : -0.2
        ]
        let attrText = NSAttributedString(string: text, attributes: attributes)
        let textSize = attrText.size()

        let boltSymbol = showsBolt
            ? NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: percent >= 100 ? 7.6 : 8.2, weight: .semibold))
            : nil
        let boltHeight: CGFloat = percent >= 100 ? 8.2 : 8.8
        let boltWidth: CGFloat = if let boltSymbol, boltSymbol.size.height > 0 {
            boltHeight * (boltSymbol.size.width / boltSymbol.size.height)
        } else {
            5.4
        }
        let boltSize = NSSize(width: boltWidth, height: boltHeight)
        let boltSpacing: CGFloat = showsBolt ? (percent >= 100 ? 0.5 : 0.7) : 0
        let contentWidth = textSize.width + (showsBolt ? boltSpacing + boltSize.width : 0)
        let startX = bodyRect.midX - contentWidth / 2

        context.saveGState()
        context.setBlendMode(.destinationOut)

        // In non-flipped coordinates, draw(at:) places (baseline + descender) at origin.y,
        // so setting origin.y = midY - capHeight/2 + descender centers the digits' capHeight.
        let textY = bodyRect.midY - font.capHeight / 2 + font.descender
        attrText.draw(at: NSPoint(x: startX, y: textY))

        if showsBolt {
            let boltOrigin = NSPoint(
                x: startX + textSize.width + boltSpacing,
                y: bodyRect.midY - boltSize.height / 2
            )
            let boltRect = NSRect(origin: boltOrigin, size: boltSize)
            if let boltSymbol {
                boltSymbol.draw(in: boltRect, from: .zero, operation: .destinationOut, fraction: 1)
            } else {
                NSColor.black.setFill()
                fallbackBoltPath(in: boltRect).fill()
            }
        }

        context.restoreGState()
    }

    private static func fallbackBoltPath(in rect: NSRect) -> NSBezierPath {
        let path = NSBezierPath()
        func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        path.move(to: pt(0.62, 1.0))
        path.line(to: pt(0.05, 0.42))
        path.line(to: pt(0.46, 0.42))
        path.line(to: pt(0.35, 0.0))
        path.line(to: pt(0.95, 0.58))
        path.line(to: pt(0.54, 0.58))
        path.close()
        return path
    }
}
