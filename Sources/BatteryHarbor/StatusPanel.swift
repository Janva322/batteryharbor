import SwiftUI
import BatteryHarborCore

/// The card and its AppKit host share these heights so the first visible frame, scroll
/// viewport and later row updates agree without measuring an already-clipped window.
@MainActor
struct PanelMetrics {
    static let width: CGFloat = 368
    static let cornerRadius: CGFloat = 26
    static let maxHeight: CGFloat = 560
    static let headerHeight: CGFloat = 47
    static let statusHeight: CGFloat = 32
    static let statusBottom: CGFloat = 9
    static let dividerHeight: CGFloat = 1
    static let footerHeight: CGFloat = 38
    static let updateStripHeight: CGFloat = 54
    static let listInset: CGFloat = 11
    static let sectionGap: CGFloat = 9
    static let sectionLabel: CGFloat = 14
    static let rowGap: CGFloat = 1
    static let rowHeight: CGFloat = 42
    static let displayHeight: CGFloat = 52
    static let emptyHeight: CGFloat = 222
    static let recordsButtonHeight: CGFloat = 22
    static let permissionHeight: CGFloat = 36
    static let ddcHintHeight: CGFloat = 27

    let wireless: [UIDevice]
    let bluetooth: [UIDevice]
    let displays: [UIDevice]
    let onlineCount: Int
    let totalCount: Int
    let hiddenCount: Int
    let includesUnconfirmedRecords: Bool
    let savedScope: PanelDeviceScope
    let showsOfflineRecords: Bool
    let needsReadAuthorization: Bool
    let needsShortcutAuthorization: Bool
    let showsUpdateStrip: Bool

    init(store: DeviceStore, updateStore: UpdateStore? = nil) {
        let effectiveScope = store.effectivePanelScope
        func visible(_ devices: [UIDevice]) -> [UIDevice] {
            DeviceOrder.sorted(effectiveScope == .all ? devices : devices.filter(DeviceOrder.isOnline))
        }
        wireless = visible(store.wireless)
        bluetooth = visible(store.bluetooth)
        displays = visible(store.displays)
        let all = store.all
        let hidden = all.filter { !DeviceOrder.isOnline($0) }
        totalCount = all.count
        hiddenCount = hidden.count
        onlineCount = all.count - hidden.count
        includesUnconfirmedRecords = hidden.contains(where: \.linkUnconfirmed)
        let savedScope = store.panelScope
        self.savedScope = savedScope
        showsOfflineRecords = savedScope == .online && store.panelShowsOfflineRecords
        needsReadAuthorization = store.needsReadAuthorization || store.needsClassicHIDAuthorization
        needsShortcutAuthorization = store.needsShortcutAuthorization
        showsUpdateStrip = updateStore?.showsPanelStrip ?? false
    }

    var isEmpty: Bool { wireless.isEmpty && bluetooth.isEmpty && displays.isEmpty }
    var showsRecordsButton: Bool { savedScope == .online && (hiddenCount > 0 || showsOfflineRecords) }
    var showsDDCHint: Bool {
        displays.contains(where: { device in
            guard device.connected, !device.scanning else { return false }
            return PanelDDCControl.brightness.value(for: device) == nil
                || PanelDDCControl.volume.value(for: device) == nil
        })
    }

    var height: CGFloat {
        var sections: [CGFloat] = []
        if needsReadAuthorization { sections.append(Self.permissionHeight) }
        if needsShortcutAuthorization { sections.append(Self.permissionHeight) }
        if isEmpty {
            sections.append(Self.emptyHeight)
        } else {
            if showsRecordsButton { sections.append(Self.recordsButtonHeight) }
            if !wireless.isEmpty { sections.append(Self.groupHeight(wireless.count, row: Self.rowHeight)) }
            if !bluetooth.isEmpty { sections.append(Self.groupHeight(bluetooth.count, row: Self.rowHeight)) }
            if !displays.isEmpty { sections.append(Self.groupHeight(displays.count, row: Self.displayHeight)) }
            if showsDDCHint { sections.append(Self.ddcHintHeight) }
        }
        let chrome = Self.headerHeight + Self.statusHeight + Self.statusBottom
            + 2 * Self.dividerHeight + Self.footerHeight + (showsUpdateStrip ? Self.updateStripHeight : 0)
        let list = sections.reduce(0, +) + CGFloat(sections.count - 1) * Self.sectionGap + 2 * Self.listInset
        return min(Self.maxHeight, chrome + list)
    }

    private static func groupHeight(_ count: Int, row: CGFloat) -> CGFloat {
        sectionLabel + CGFloat(count) * (row + rowGap)
    }
}

enum PanelBatteryStatus: Equatable {
    case urgent(Int)
    case attention(Int)
    case healthy

    init?(devices: [UIDevice]) {
        var urgentCount = 0
        var attentionCount = 0
        var hasHealthyReading = false

        for device in devices where DeviceOrder.isOnline(device) {
            guard let percent = device.currentBatteryPercent else { continue }
            switch percent {
            case ..<20: urgentCount += 1
            case 20..<40: attentionCount += 1
            default: hasHealthyReading = true
            }
        }

        if urgentCount > 0 {
            self = .urgent(urgentCount)
        } else if attentionCount > 0 {
            self = .attention(attentionCount)
        } else if hasHealthyReading {
            self = .healthy
        } else {
            return nil
        }
    }

    fileprivate func badge(in palette: HarborBatteryPalette) -> (title: String, detail: String, symbol: String, tint: Color) {
        switch self {
        case .urgent(let count):
            ("\(count) 台需立即充电", "电量低于 20%", "exclamationmark.circle.fill", palette.ink(for: 0))
        case .attention(let count):
            ("\(count) 台电量需关注", "电量 20%–39%", "exclamationmark.triangle.fill", palette.ink(for: 20))
        case .healthy:
            ("电量健康", "当前读数均 ≥ 40%", "checkmark.circle.fill", palette.ink(for: 80))
        }
    }
}

/// The panel deliberately has no entrance animation of its own: the host animates the
/// whole surface (glass + content) as a single layer, so nothing inside can arrive late.
struct StatusPanel: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var appearance: AppearanceStore
    @ObservedObject var updates: UpdateStore = UpdateStore.shared
    var openWindow: () -> Void
    var openSettings: () -> Void
    var quit: () -> Void
    var previewGlass = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.harborOffscreen) private var offscreen
    @Environment(\.harborMaterialOnly) private var materialOnly
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.harborBatteryPalette) private var batteryPalette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedButton: FocusTarget?

    private enum FocusTarget: Hashable { case refresh, records, read, shortcuts, main, settings, quit }

    var body: some View {
        let layout = PanelMetrics(store: store, updateStore: updates)
        let material = HarborSurfaceMaterial(preference: appearance.interfaceMaterial,
                                             reduceTransparency: reduceTransparency || contrast == .increased,
                                             supportsLiquidGlass: HarborSurfaceMaterial.supportsLiquidGlass
                                                 && !previewGlass && !materialOnly && !offscreen)
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 14)
                .frame(height: PanelMetrics.headerHeight)
            statusStrip(layout)
                .padding(.horizontal, 14)
                .frame(height: PanelMetrics.statusHeight)
                .padding(.bottom, PanelMetrics.statusBottom)
            divider
            deviceList(layout)
                .frame(maxHeight: .infinity)
            if updates.showsPanelStrip {
                UpdatePanelStrip(updates: updates, palette: appearance.palette)
                divider
            }
            footer
                .padding(.horizontal, 14)
                .frame(height: PanelMetrics.footerHeight)
        }
        .frame(width: PanelMetrics.width, height: previewGlass ? layout.height : nil)
        .background {
            let base: Color = scheme == .dark ? Color(nsColor: NSColor(hex: 0x162128)) : .white
            switch material {
            case .solid:
                shape.fill(base)
            case .liquidGlass:
                shape.inset(by: 0.85).fill(base.opacity(scheme == .dark ? 0.24 : 0.28))
            case .classic:
                if previewGlass && !offscreen { shape.fill(.regularMaterial) }
                shape.inset(by: 0.85)
                    .fill(LinearGradient(colors: [base.opacity(scheme == .dark ? 0.77 : 0.70),
                                                  base.opacity(scheme == .dark ? 0.72 : 0.77)],
                                         startPoint: .top, endPoint: .bottom))
            }
        }
        .background {
            if material != .solid && !previewGlass && !offscreen {
                StatusPanelBackdrop(material: material)
                    .id(material)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if material == .classic {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.72), .white.opacity(0.10),
                                                            .black.opacity(0.05)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                   lineWidth: 1)
            } else if contrast == .increased {
                shape.strokeBorder(HarborPanelInk.muted, lineWidth: 1.5)
            }
        }
        .overlay(alignment: .topLeading) {
            if material == .classic {
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0.52), .white.opacity(0)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: 1)
                    .padding(.horizontal, 42).padding(.top, 1)
            }
        }
        .clipShape(shape)
    }

    private var divider: some View {
        Rectangle()
            .fill(contrast == .increased ? HarborPanelInk.muted : HarborColor.hairlineStrong)
            .frame(height: PanelMetrics.dividerHeight)
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
    }

    private var header: some View {
        HStack(spacing: 8) {
            HarborAppMark(size: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("BatteryHarbor")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(HarborPanelInk.title)
                Text("2.4G · 蓝牙 · 显示器")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(HarborPanelInk.text)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            panelButton(.refresh, action: store.refreshAll) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(HarborPanelInk.text)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(HarborColor.surface.opacity(0.42)))
                    .overlay(Circle().strokeBorder(HarborColor.hairline, lineWidth: 0.8))
            }
            .accessibilityLabel("刷新全部设备")
            .help("刷新全部设备")
        }
    }

    private func statusStrip(_ layout: PanelMetrics) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Circle()
                    .fill(layout.onlineCount > 0 ? HarborPanelInk.green : HarborPanelInk.muted)
                    .frame(width: 6, height: 6)
                Text("\(layout.onlineCount)")
                    .font(.system(size: 17, weight: .bold).monospacedDigit())
                    .foregroundStyle(HarborPanelInk.title)
                Text("/ \(layout.totalCount)")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(HarborPanelInk.text)
                Text("在线设备")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HarborPanelInk.text)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("在线设备")
            .accessibilityValue("\(layout.onlineCount) 台在线，共 \(layout.totalCount) 台")
            Spacer(minLength: 8)
            batteryStatus
        }
    }

    @ViewBuilder private var batteryStatus: some View {
        if let status = PanelBatteryStatus(devices: store.all) {
            let badge = status.badge(in: batteryPalette)
            HStack(spacing: 6) {
                Image(systemName: badge.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(badge.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(badge.title)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(badge.tint)
                    Text(badge.detail)
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(HarborPanelInk.text)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 114, alignment: .leading)
            .frame(height: PanelMetrics.statusHeight)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(badge.tint.opacity(0.09)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(badge.tint.opacity(0.18), lineWidth: 0.8))
            .accessibilityElement(children: .combine)
        }
    }

    private func deviceList(_ layout: PanelMetrics) -> some View {
        ScrollViewReader { proxy in
            HarborScrollSurface {
                VStack(alignment: .leading, spacing: PanelMetrics.sectionGap) {
                    if layout.needsReadAuthorization { permissionHint(forRead: true) }
                    if layout.needsShortcutAuthorization { permissionHint(forRead: false) }
                    VStack(alignment: .leading, spacing: PanelMetrics.sectionGap) {
                        if layout.isEmpty { emptyState(layout) }
                        if layout.showsRecordsButton { recordsButton(layout) }
                        group("2.4G 设备", layout.wireless)
                        group("蓝牙设备", layout.bluetooth)
                        displayGroup(layout.displays)
                        if layout.showsDDCHint { ddcHint }
                    }
                    .frame(minHeight: layout.isEmpty ? PanelMetrics.emptyHeight : 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, PanelMetrics.listInset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("panel-list-start")
            }
            .defaultScrollAnchor(.top)
            .onChange(of: store.effectivePanelScope) { _, _ in
                proxy.scrollTo("panel-list-start", anchor: .top)
            }
        }
    }

    private func emptyState(_ layout: PanelMetrics) -> some View {
        let detail = if layout.hiddenCount > 0 && layout.savedScope == .online {
            layout.includesUnconfirmedRecords ? "「仅在线」已隐藏离线或状态未确认的设备。" : "「仅在线」已隐藏离线设备。"
        } else {
            "连接设备后，可在这里查看电量读数。"
        }
        return VStack(spacing: 8) {
            Image(systemName: "tray")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(HarborPanelInk.text)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 11).fill(HarborPanelInk.title.opacity(0.045)))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(HarborColor.hairline, lineWidth: 0.8))
                .accessibilityHidden(true)
            Text("暂无电量读数")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(HarborPanelInk.title)
                .padding(.top, 3)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(HarborPanelInk.text)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func recordsButton(_ layout: PanelMetrics) -> some View {
        let expanded = layout.showsOfflineRecords
        let prominent = layout.isEmpty
        let title = if expanded {
            "恢复仅在线"
        } else if layout.includesUnconfirmedRecords {
            prominent ? "查看 \(layout.hiddenCount) 台设备的记录" : "暂看 \(layout.hiddenCount) 台隐藏设备"
        } else {
            prominent ? "查看 \(layout.hiddenCount) 台设备的离线记录" : "暂看 \(layout.hiddenCount) 台离线记录"
        }
        let accent = appearance.palette.accent
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return panelButton(.records, action: { store.setPanelOfflineRecordsVisible(!expanded) }) {
            HStack(spacing: 6) {
                Text(title)
                Image(systemName: expanded ? "chevron.up" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(.system(size: prominent ? 10.5 : 9.5, weight: .semibold))
            .foregroundStyle(HarborPanelInk.text)
            .padding(.horizontal, prominent ? 14 : 8)
            .frame(height: prominent ? 28 : PanelMetrics.recordsButtonHeight)
            .background(shape.fill(accent.opacity(expanded ? 0.17 : 0.08)))
            .overlay(shape.strokeBorder(accent.opacity(expanded ? 0.35 : 0.24), lineWidth: 0.8))
        }
        .accessibilityHint(expanded ? "恢复已保存的筛选" : "仅在本次打开的面板中显示这些设备记录")
        .frame(maxWidth: .infinity, alignment: prominent ? .center : .leading)
    }

    private func permissionHint(forRead: Bool) -> some View {
        // The pane cannot help while the stored record describes another signature, so after
        // the user has been there and back the panel offers the reset instead.
        let needsReset = forRead && store.readAuthorizationNeedsReset
        return HStack(spacing: 7) {
            Image(systemName: "exclamationmark.shield")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(HarborPanelInk.amber)
                .accessibilityHidden(true)
            Text(forRead ? "需要输入监控权限" : "需要辅助功能权限")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(HarborPanelInk.text)
            Spacer()
            panelButton(forRead ? .read : .shortcuts, action: {
                if needsReset { store.resetReadAuthorization() }
                else if forRead { store.authorizeRead() }
                else { store.authorizeShortcut() }
            }) {
                Text(needsReset ? "重新授权" : (forRead ? "授权" : "设置"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HarborPanelInk.title)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(HarborColor.surface.opacity(0.62)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(HarborColor.hairline, lineWidth: 0.8))
            }
            .accessibilityLabel(needsReset ? "删除旧授权并重新授权"
                                 : forRead ? "授权输入监控" : "打开辅助功能权限设置")
        }
        .padding(.horizontal, 9)
        .frame(height: PanelMetrics.permissionHeight)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(HarborPanelInk.amber.opacity(0.10)))
    }

    @ViewBuilder
    private func group(_ title: String, _ devices: [UIDevice]) -> some View {
        if !devices.isEmpty {
            VStack(alignment: .leading, spacing: PanelMetrics.rowGap) {
                panelLabel(title, count: devices.count)
                ForEach(devices) { device in
                    panelRow(device)
                }
            }
        }
    }

    private func panelRow(_ device: UIDevice) -> some View {
        let current = device.currentBatteryPercent
        // Keep a last-known percentage visible even while the link is up but the reading is
        // stale (a personal device between polls, for example). The status line says
        // "暂无新读数", so the number is not presented as current.
        let percent = current ?? device.percent
        let parts = device.earbudComponents
        return HStack(spacing: parts == nil ? 8 : 0) {
            HarborIconTile(device: device, size: 24, tint: appearance.palette.accent)
                .padding(.trailing, parts == nil ? 0 : 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HarborPanelInk.title)
                    .lineLimit(1)
                if let label = device.runtime?.label {
                    HarborRuntimeCaption(device: device, label: label, age: .timestamp, ink: HarborPanelInk.text)
                } else {
                    Text(updateLine(device))
                        .font(.system(size: 9.5))
                        .foregroundStyle(HarborPanelInk.text)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let parts {
                HarborEarbudReadout(family: parts.family, levels: parts.levels, current: current != nil, placement: .menu)
            } else {
                Text(percent.map(device.batteryText) ?? "—")
                    .font(.system(size: 15.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(batteryPalette.ink(for: current))
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .accessibilityLabel(current != nil ? "电量" : "上次电量")
                    .accessibilityValue([percent.map(device.batteryText) ?? "暂无读数", device.chargeIndicator?.label]
                        .compactMap { $0 }.joined(separator: "，"))
                HarborLevelBar(percent: percent, height: 3, width: 44,
                               charge: device.chargeIndicator, isCurrent: current != nil)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: PanelMetrics.rowHeight)
        .help(DeviceOrder.rowHelp(device))
        .accessibilityElement(children: .combine)
    }

    private func updateLine(_ device: UIDevice) -> String {
        if device.currentBatteryPercent == nil, device.earbudComponents != nil || device.airPodsFamily == .max {
            return DeviceOrder.rowStatus(device) ?? device.caption
        }
        if device.currentBatteryPercent == nil, device.viaAdvertisement {
            if let detail = device.captionDetail { return "上次读数 · \(detail)" }
            return "蓝牙广播 · 上次读数"
        }
        if device.currentBatteryPercent == nil, device.id.hasPrefix("apple:personal:"),
           let offline = DeviceOrder.offlineState(device) {
            return offline.compact
        }
        if device.currentBatteryPercent == nil, let detail = device.captionDetail { return "上次电量 · \(detail)" }
        if let offline = DeviceOrder.offlineState(device) { return offline.compact }
        guard device.currentBatteryPercent != nil else { return "暂无电量读数" }
        if let detail = device.captionDetail { return detail }
        guard let updated = device.updated else { return "当前读数" }
        let clock = DateFormatter.localizedString(from: updated, dateStyle: .none, timeStyle: .short)
        return "\(clock) 更新"
    }

    @ViewBuilder
    private func displayGroup(_ devices: [UIDevice]) -> some View {
        if !devices.isEmpty {
            VStack(alignment: .leading, spacing: PanelMetrics.rowGap) {
                panelLabel("显示器", count: devices.count)
                ForEach(devices) { display in
                    panelDisplayRow(display)
                }
            }
        }
    }

    private func panelDisplayRow(_ device: UIDevice) -> some View {
        HStack(spacing: 8) {
            HarborIconTile(device: device, size: 24, tint: appearance.palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(HarborPanelInk.title)
                    .lineLimit(1)
                Text(device.ddcStatus)
                    .font(.system(size: 9.5))
                    .foregroundStyle(HarborPanelInk.text)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            displayControl(.brightness, for: device)
            displayControl(.volume, for: device)
        }
        .padding(.horizontal, 6)
        .frame(height: PanelMetrics.displayHeight)
    }

    private func displayControl(_ control: PanelDDCControl, for device: UIDevice) -> some View {
        PanelMiniSlider(symbol: control.symbol, name: "\(device.name)的\(control.title)",
                        value: control.value(for: device), unavailableReason: control.reason(for: device),
                        tint: appearance.palette.accent) {
            store.setDisplay(device, code: control.code, percent: $0)
        }
    }

    private var ddcHint: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
                .accessibilityHidden(true)
            Text("检查显示器菜单（OSD）的 DDC/CI 设置，或直连后刷新。")
        }
        .font(.system(size: 9.5))
        .foregroundStyle(HarborPanelInk.text)
        .padding(.horizontal, 5)
        .frame(height: PanelMetrics.ddcHintHeight)
    }

    private func panelLabel(_ title: String, count: Int) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.3)
                .foregroundStyle(HarborPanelInk.text)
            Text("\(count)")
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(HarborPanelInk.muted)
            Spacer()
        }
        .padding(.leading, 4)
        .frame(height: PanelMetrics.sectionLabel)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            panelButton(.main, action: openWindow) {
                HStack(spacing: 5) {
                    Image(systemName: "macwindow").font(.system(size: 10.5, weight: .medium))
                    Text("打开主界面").font(.system(size: 10.5, weight: .medium))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 7.5, weight: .bold))
                        .foregroundStyle(HarborPanelInk.muted)
                }
                .foregroundStyle(HarborPanelInk.title)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Capsule().fill(HarborColor.surface.opacity(0.52)))
                .overlay(Capsule().strokeBorder(HarborColor.hairline, lineWidth: 0.8))
            }
            .accessibilityLabel("打开主界面")
            Spacer()
            panelButton(.settings, action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(HarborPanelInk.text)
                    .frame(width: 24, height: 24)
            }
            .accessibilityLabel("打开通用设置")
            .help("打开通用设置")
            panelButton(.quit, action: quit) {
                Text("退出")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HarborPanelInk.text)
                    .frame(height: 24)
            }
            .accessibilityLabel("退出 BatteryHarbor")
        }
    }

    private func panelButton<Label: View>(_ target: FocusTarget, action: @escaping @MainActor () -> Void,
                                          @ViewBuilder label: () -> Label) -> some View {
        Button(action: action, label: label)
            .buttonStyle(PanelButtonStyle(focused: focusedButton == target, tint: appearance.palette.accent))
            .focused($focusedButton, equals: target)
            .focusEffectDisabled()
    }
}

/// Keep the system button's keyboard activation and accessibility role; style only its label.
private struct PanelButtonStyle: ButtonStyle {
    let focused: Bool
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(tint, lineWidth: 1.5)
                        .padding(-2)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private enum PanelDDCControl {
    case brightness, volume

    var title: String { self == .brightness ? "亮度" : "音量" }
    var symbol: String { self == .brightness ? "sun.max" : "speaker.wave.2" }
    var code: UInt8 { self == .brightness ? 0x10 : 0x62 }

    func value(for device: UIDevice) -> Double? {
        guard device.connected, !device.scanning else { return nil }
        let (value, enabled) = self == .brightness
            ? (device.brightness, device.brightnessEnabled) : (device.volume, device.volumeEnabled)
        guard enabled, let value, value.isFinite else { return nil }
        return min(max(value, 0), 100)
    }

    func reason(for device: UIDevice) -> String {
        if let hint = self == .brightness ? device.brightnessHint : device.volumeHint { return hint }
        if !device.connected { return "显示器未连接" }
        if device.scanning { return "正在读取 DDC/CI" }
        return "未取得有效的 DDC/CI 读数"
    }
}

/// An available VCP feature is a real Slider; an unavailable one is an explanation,
/// not a disabled Slider set to a fictitious 0%.
private struct PanelMiniSlider: View {
    let symbol: String
    let name: String
    let value: Double?
    let unavailableReason: String
    let tint: Color
    var onSet: (Double) -> Void

    // Keep arrow repeats and dragging responsive while the engine coalesces writes and
    // verifies the hardware readback. The shared state follows the mouse immediately and
    // only falls back to the measured value when the write is confirmed or times out.
    @StateObject private var sliderState = DDCSliderState()
    private let trackWidth: CGFloat = 42
    private let trackHeight: CGFloat = 14

    var body: some View {
        Group {
            if let value {
                let measured = "\(Int(value.rounded()))%"
                let pending = sliderState.isPending
                column(pending ? "确认中…" : measured, available: true) {
                    HarborDDCSlider(value: Binding(
                        get: { sliderState.displayed(measured: value) ?? value },
                        set: { adjusted in
                            sliderState.userChanged(to: adjusted)
                            onSet(adjusted)
                        }),
                        label: name, tint: tint, mini: true,
                        onEditingChanged: { editing in
                            if editing { sliderState.beginEditing() } else { sliderState.endEditing() }
                        })
                    .accessibilityLabel(name)
                    .accessibilityValue(pending ? "目标待确认，上次实测 \(measured)" : measured)
                }
                .help(name)
            } else {
                column("—", available: false) {
                    Capsule()
                        .fill(HarborPanelInk.title.opacity(0.13))
                        .frame(height: 3)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(name)
                .accessibilityValue("不可用：\(unavailableReason)")
                .help(unavailableReason)
            }
        }
        .onChange(of: value) { _, newValue in
            sliderState.synchronize(with: newValue)
        }
    }

    private func column<Track: View>(_ text: String, available: Bool,
                                     @ViewBuilder track: () -> Track) -> some View {
        VStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(available ? HarborPanelInk.text : HarborPanelInk.muted)
                .accessibilityHidden(true)
            track()
                .frame(width: trackWidth, height: trackHeight)
            Text(text)
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(HarborPanelInk.text)
                .accessibilityHidden(true)
        }
        .frame(width: 48)
    }
}

/// Snapshot-only wrapper with a representative backdrop that works with bitmap rendering.
struct StatusPanelSnapshot: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var appearance: AppearanceStore
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0xBBD4FF), Color(hex: 0xDDF0EA), Color(hex: 0xFFE3D4)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(hex: 0x7FA8FF).opacity(0.5)).frame(width: 420, height: 420)
                .blur(radius: 90).offset(x: -180, y: -220)
            Circle().fill(Color(hex: 0x6ED7C6).opacity(0.42)).frame(width: 360, height: 360)
                .blur(radius: 100).offset(x: 230, y: 80)
            Circle().fill(Color(hex: 0xB79CFF).opacity(0.36)).frame(width: 380, height: 380)
                .blur(radius: 110).offset(x: -120, y: 300)
            StatusPanel(store: store, appearance: appearance,
                        openWindow: {}, openSettings: {}, quit: {}, previewGlass: true)
                .padding(40)
                .shadow(color: .black.opacity(0.24), radius: 34, y: 18)
        }
        .frame(width: 448, height: 640)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}
