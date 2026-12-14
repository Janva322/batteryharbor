import SwiftUI
import BatteryHarborCore

let harborAppVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.9.5"

// MARK: - Root

struct RootView: View {
    let store: DeviceStore
    @ObservedObject var appearance: AppearanceStore
    let router: AppRouter
    @ObservedObject private var updates = UpdateStore.shared
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.harborMaterialOnly) private var materialOnly
    @Environment(\.harborOffscreen) private var offscreen

    var body: some View {
        let material = HarborSurfaceMaterial(preference: appearance.interfaceMaterial,
                                             reduceTransparency: reduceTransparency,
                                             supportsLiquidGlass: HarborSurfaceMaterial.supportsLiquidGlass
                                                 && !materialOnly && !offscreen)
        MainWindowView(store: store, appearance: appearance, router: router)
            .frame(minWidth: 920, minHeight: 640)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                ZStack {
                    if updates.promptVisible {
                        Color.black.opacity(0.26)
                            .ignoresSafeArea()
                        UpdateDialogView(updates: updates, palette: appearance.palette)
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }
                }
                .animation(.easeOut(duration: 0.18), value: updates.promptVisible)
            }
            .environmentObject(appearance)
            .environment(\.colorScheme, appearance.mainWindowColorScheme ?? systemScheme)
            .environment(\.harborOnBackdrop, appearance.hasBackground)
            .environment(\.harborSurfaceMaterial, material)
    }
}

struct MainWindowView: View {
    let store: DeviceStore
    @ObservedObject var appearance: AppearanceStore
    let router: AppRouter

    var body: some View {
        ZStack {
            HarborWindowBackdrop(appearance: appearance)
            HStack(spacing: 0) {
                HarborSidebar(store: store, appearance: appearance, router: router)
                ZStack {
                    if !appearance.hasBackground {
                        HarborAurora(palette: appearance.palette)
                    }
                    HarborMainPage(store: store, appearance: appearance, router: router)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(HarborColor.canvas)
        .harborWallpaperTextSource(appearance.hasBackground
            ? HarborWallpaperTextSource(sample: appearance.wallpaperSample,
                                        fallbackBrightness: appearance.wash?.nominalLuminance ?? 0.5,
                                        blur: appearance.backgroundBlur, dim: appearance.backgroundDim)
            : nil)
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: appearance.grouping) { _, _ in
            // Only device pages depend on the grouping; changing it from Settings keeps
            // the user where they are.
            if router.route.section == .devices || router.route.section == .displays {
                router.select(.overview)
            }
        }
    }
}

private struct HarborMainPage: View {
    let store: DeviceStore
    let appearance: AppearanceStore
    @ObservedObject var router: AppRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum ScrollAnchor { case top }
    private let horizontalInset: CGFloat = 26

    var body: some View {
        let route = router.route
        GeometryReader { viewport in
            ScrollViewReader { scroll in
                // Keep the native viewport mounted and reset its position between sections.
                HarborScrollSurface(compactScroller: true) {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(ScrollAnchor.top)
                            .accessibilityHidden(true)
                        page(for: route, width: viewport.size.width - horizontalInset * 2)
                            .transaction(value: route) {
                                // A group switch replaces the device list's contents in place.
                                $0.animation = nil
                                $0.disablesAnimations = true
                            }
                            .padding(.horizontal, horizontalInset)
                            .padding(.top, 18)
                            .padding(.bottom, 28)
                            .id(route.section)
                            .transition(.asymmetric(insertion: .offset(y: 5), removal: .identity))
                    }
                    .animation(reduceMotion ? nil : HarborMotion.navigation, value: route.section)
                }
                .onChange(of: route.section) { _, _ in
                    withAnimation(nil) { scroll.scrollTo(ScrollAnchor.top, anchor: .top) }
                }
            }
        }
    }

    @ViewBuilder
    private func page(for route: MainRoute, width: CGFloat) -> some View {
        switch route.section {
        case .overview:
            HarborOverviewPage(store: store, appearance: appearance)
        case .devices:
            HarborDeviceGroupPage(store: store, appearance: appearance, group: route.group) {
                router.select(.overview)
            }
        case .displays:
            HarborDisplaysPage(store: store, appearance: appearance)
        case .appearance:
            HarborAppearancePage(store: store, appearance: appearance, width: width)
        case .general:
            HarborGeneralPage(store: store, appearance: appearance)
        }
    }
}

/// The photo or built-in wash behind the window. Kept separate from `MainWindowView` so
/// navigation only invalidates the page; the backdrop's body depends on `appearance` alone.
private struct HarborWindowBackdrop: View {
    @ObservedObject var appearance: AppearanceStore

    var body: some View {
        if appearance.hasBackground {
            HarborWallpaperBackdrop(image: appearance.backgroundImage, wash: appearance.wash,
                                    sample: appearance.wallpaperSample,
                                    blur: appearance.backgroundBlur, dim: appearance.backgroundDim)
                .ignoresSafeArea()
        }
    }
}

// MARK: - Sidebar

struct HarborSidebar: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var appearance: AppearanceStore
    @ObservedObject var router: AppRouter
    @ObservedObject private var updates = UpdateStore.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?
    @Environment(\.harborOffscreen) private var offscreen
    @Environment(\.harborOnBackdrop) private var onBackdrop
    @Environment(\.harborSurfaceMaterial) private var surfaceMaterial
    @Environment(\.colorSchemeContrast) private var contrast

    private var groups: [DeviceGroup] { store.groups(for: appearance.grouping) }
    private var preferences: [MainSection] { [.appearance, .general] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 38)
            brand
                .padding(.horizontal, 10)
                .padding(.bottom, 26)

            navigation

            Spacer(minLength: 22)
            statusCard
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 14)
        .frame(width: 218)
        .frame(maxHeight: .infinity)
        .background {
            if surfaceMaterial == .solid {
                HarborColor.surface
            } else if #available(macOS 26.0, *), surfaceMaterial == .liquidGlass {
                Rectangle()
                    .fill(.clear)
                    .glassEffect(.regular, in: Rectangle())
                    .overlay {
                        if onBackdrop {
                            Rectangle().fill(HarborWallpaperSurface())
                        } else {
                            HarborColor.surface.opacity(scheme == .dark ? 0.20 : 0.22)
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if onBackdrop {
                Rectangle().fill(HarborWallpaperSurface())
            } else if offscreen {
                ZStack {
                    HarborColor.surface
                    LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.03 : 0.30),
                                            .white.opacity(scheme == .dark ? 0.01 : 0.10)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            } else {
                ZStack {
                    HarborVisualEffect(material: .sidebar, blending: .withinWindow)
                    LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.03 : 0.42),
                                            .white.opacity(scheme == .dark ? 0.01 : 0.16)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(HarborColor.hairlineStrong)
                .frame(width: contrast == .increased ? 1.5 : 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var navigation: some View {
        let route = router.route
        let groups = groups
        return VStack(alignment: .leading, spacing: 0) {
            groupLabel("工作台")
            VStack(spacing: 3) {
                navItem(id: "overview", title: "概览", symbol: "square.grid.2x2",
                        count: nil, selected: route.section == .overview) {
                    router.select(.overview)
                }
                ForEach(groups) { group in
                    let selected = group.isDisplay ? route.section == .displays
                        : route.section == .devices && (route.group ?? groups.first?.key) == group.key
                    navItem(id: group.id, title: group.title, symbol: group.symbol,
                            count: group.count, selected: selected) {
                        if group.isDisplay {
                            router.select(.displays)
                        } else {
                            router.select(.devices, group: group.key)
                        }
                    }
                }
            }

            groupLabel("偏好")
                .padding(.top, 22)
            VStack(spacing: 3) {
                ForEach(preferences) { section in
                    navItem(id: section.rawValue, title: section.title, symbol: section.symbol,
                            count: nil, selected: route.section == section,
                            badge: section == .general && updates.hasUpdateBadge) {
                        router.select(section)
                    }
                }
            }
        }
    }

    private var brand: some View {
        HStack(spacing: 10) {
            HarborAppMark(size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("BatteryHarbor")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(HarborColor.ink)
                Text("ONE HARBOR")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.1)
                    .foregroundStyle(HarborColor.tertiary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { router.select(.overview) }
        .accessibilityAddTraits(.isButton)
    }

    private func groupLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(HarborColor.tertiary)
            .padding(.leading, 10)
            .padding(.bottom, 7)
    }

    private func navItem(id: String, title: String, symbol: String, count: Int?,
                         selected: Bool, badge: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                navIcon(symbol, selected: selected)
                Text(title)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if badge {
                    Circle()
                        .fill(Color.harborGreen)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().strokeBorder(selected ? Color.white.opacity(0.9) : .clear,
                                                       lineWidth: 1))
                        .accessibilityLabel("有可用更新")
                }
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        // Solid white: the 90% tint missed 4.5:1 on some fills; the
                        // badge keeps hierarchy through its 10pt size instead of opacity.
                        .foregroundStyle(selected ? Color.white : HarborColor.tertiary)
                }
            }
            .foregroundStyle(selected ? Color.white : HarborColor.secondary)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                if !selected && hovered == id {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(HarborColor.ink.opacity(0.055))
                }
            }
            .background {
                ZStack {
                    if selected {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(appearance.palette.selectionFill(for: scheme))
                            .transition(.asymmetric(insertion: .scale(scale: 0.94), removal: .identity))
                    }
                }
                .animation(reduceMotion ? nil : HarborMotion.navigation, value: selected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hovered = id } else if hovered == id { hovered = nil }
        }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    @ViewBuilder
    private func navIcon(_ symbol: String, selected: Bool) -> some View {
        if symbol == "bluetooth" {
            BluetoothRune()
                .stroke(selected ? Color.white : HarborColor.secondary,
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: 9.2, height: 13.6)
                .frame(width: 16)
        } else {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 16)
        }
    }

    /// The small "harbor watch" card at the bottom-left. It replaces the old version
    /// line with three live readings: interval, device count and last sync.
    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Text("HARBOR WATCH")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(HarborColor.tertiary)
                Spacer()
                HarborWatchBars()
            }
            HStack(alignment: .firstTextBaseline) {
                Text("守护中")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(HarborColor.ink)
                Spacer()
                Text("v\(harborAppVersion)")
                    .font(.system(size: 9).monospacedDigit())
                    .foregroundStyle(HarborColor.tertiary)
            }
            Divider().overlay(HarborColor.hairline)
            HStack(spacing: 0) {
                watchStat("间隔", ReportPolicy.label(store.reportInterval))
                Rectangle().fill(HarborColor.hairline).frame(width: 1, height: 17)
                watchStat("设备", "\(store.all.count)")
                Rectangle().fill(HarborColor.hairline).frame(width: 1, height: 17)
                watchStat("上次", lastSyncText)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harborCard(radius: 12)
    }

    private var lastSyncText: String {
        let dates = store.all.compactMap(\.updated)
        guard let latest = dates.max() else { return "尚未读取" }
        let seconds = max(0, Date().timeIntervalSince(latest))
        if seconds < 90 { return "刚刚" }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = Int(seconds / 3600)
        if hours < 48 { return "\(hours) 小时前" }
        return "\(Int(seconds / 86400)) 天前"
    }

    private func watchStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(HarborColor.tertiary)
            Text(value)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(HarborColor.ink)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 6)
    }
}

/// Four tiny live bars in the watch card; they stand still when Reduce Motion is on or when
/// the window is not visible (an occluded window keeps its views alive, so `onDisappear` is
/// not enough to stop the work). The animation itself lives in `AmbientAnimationViews.swift`
/// as a `CALayer` animation: a SwiftUI `repeatForever` here rebuilt the whole window's display
/// list on every frame and cost ~30% CPU on an M4.
private struct HarborWatchBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.harborAnimationsEnabled) private var animationsEnabled
    @Environment(\.harborOffscreen) private var offscreen
    private let heights: [CGFloat] = [5, 9, 6, 11]

    private var animating: Bool { !reduceMotion && animationsEnabled }

    var body: some View {
        if offscreen {
            // ImageRenderer cannot capture NSViewRepresentable; the README/CI snapshot path
            // gets a static SwiftUI drawing of the same four bars.
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule()
                        .fill(Color.harborGreen.opacity(0.55 + Double(index) * 0.10))
                        .frame(width: 2, height: heights[index])
                }
            }
            .frame(width: 14, height: 11, alignment: .bottom)
            .accessibilityHidden(true)
        } else {
            HarborWatchBarsLayer(animating: animating)
                .frame(width: 14, height: 11)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Page shell

struct HarborPageHeader<Trailing: View>: View {
    let title: String
    let subtitle: String
    @Environment(\.harborSurfaceMaterial) private var surfaceMaterial
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: String, _ subtitle: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            HarborWallpaperHeading { primary, secondary in
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(HarborType.pageTitle)
                        .foregroundStyle(primary)
                    Text(subtitle)
                        .font(HarborType.pageSubtitle)
                        .foregroundStyle(secondary)
                }
            }
            Spacer(minLength: 12)
            if #available(macOS 26.0, *), surfaceMaterial == .liquidGlass {
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 8) { trailing() }
                }
            } else {
                HStack(spacing: 8) { trailing() }
            }
        }
    }
}

extension HarborPageHeader where Trailing == EmptyView {
    init(_ title: String, _ subtitle: String) {
        self.init(title, subtitle) { EmptyView() }
    }
}

struct HarborRefreshButton: View {
    @ObservedObject var store: DeviceStore
    @State private var angle = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 0.45)) { angle += 360 }
            }
            store.refreshAll()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(angle))
                Text("刷新全部").font(.system(size: 11, weight: .medium))
            }
        }
        .buttonStyle(HarborGlassButtonStyle(inChrome: true))
        .help("重新读取全部设备电量与显示器状态")
    }
}

struct HarborRescanButton: View {
    @ObservedObject var store: DeviceStore
    @State private var angle = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 0.45)) { angle += 360 }
            }
            store.rescan()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(angle))
                Text("重新扫描").font(.system(size: 11, weight: .medium))
            }
        }
        .buttonStyle(HarborGlassButtonStyle(inChrome: true))
        .help("重新发现设备；只恢复当前在线、已删除的设备")
    }
}

// MARK: - Scoped feature notices and actions

struct HarborNextStepButton: View {
    let title: String
    let palette: ThemePalette
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .fixedSize()
        }
        .buttonStyle(HarborNextStepButtonStyle(tint: palette.textColor(for: scheme), focused: focused))
        .focused($focused)
        .accessibilityLabel(title)
    }
}

private struct HarborNextStepButtonStyle: ButtonStyle {
    let tint: Color
    let focused: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(HarborType.chipSemibold)
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(shape.fill(tint.opacity(configuration.isPressed ? 0.18 : 0.075)))
            .overlay(shape.strokeBorder(tint.opacity(focused ? 1 : 0.27), lineWidth: focused ? 2 : 1))
            .contentShape(shape)
    }
}

struct HarborFeatureGlyph: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 13

    var body: some View {
        Group {
            if symbol == "bluetooth" {
                BluetoothRune()
                    .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: size * 0.68, height: size)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct HarborFeatureNotice<Trailing: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 11) {
            HarborFeatureGlyph(symbol: symbol, tint: tint, size: 16)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.11)))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(HarborType.rowTitleSemibold).foregroundStyle(HarborColor.ink)
                Text(detail).font(HarborType.rowDetail).foregroundStyle(HarborColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(minHeight: 72)
        .harborCard(radius: 14)
    }
}

struct HarborBluetoothFeature {
    enum Action { case activate, privacySettings, bluetoothSettings }
    struct Notice { let title: String; let detail: String }

    let badge: String
    var tint = HarborColor.secondary
    var notice: Notice? = nil
    var action: Action? = nil

    static func presentation(for state: BluetoothScanState) -> Self {
        switch state {
        case .notDetermined:
            return Self(badge: "尚未授权",
                        notice: Notice(title: "蓝牙尚未授权", detail: "用于读取低功耗蓝牙设备的电量。"),
                        action: .activate)
        case .denied:
            return Self(badge: "已拒绝", tint: .harborAmberText,
                        notice: Notice(title: "蓝牙授权被拒绝",
                                       detail: "在系统设置的「隐私与安全性 → 蓝牙」中允许本应用。"),
                        action: .privacySettings)
        case .restricted:
            return Self(badge: "受系统限制", tint: .harborAmberText,
                        notice: Notice(title: "蓝牙访问受系统限制", detail: "系统当前不允许读取低功耗蓝牙设备电量。"))
        case .poweredOff:
            return Self(badge: "蓝牙已关闭",
                        notice: Notice(title: "蓝牙已关闭", detail: "打开蓝牙后即可重新读取电量。"),
                        action: .bluetoothSettings)
        case .unsupported:
            return Self(badge: "不可用",
                        notice: Notice(title: "此 Mac 不支持低功耗蓝牙", detail: "无法通过低功耗蓝牙读取设备电量。"))
        case .initializing:
            return Self(badge: "准备中",
                        notice: Notice(title: "正在准备蓝牙", detail: "正在等待系统就绪。"))
        case .ready:
            return Self(badge: "已授权", tint: .harborGreen)
        }
    }
}

struct HarborBluetoothActionButton: View {
    let action: HarborBluetoothFeature.Action
    let palette: ThemePalette
    let activate: () -> Void
    @Environment(\.openURL) private var openURL

    private static let privacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!
    private static let bluetoothURL = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!

    var body: some View {
        switch action {
        case .activate:
            Button("允许蓝牙…", action: activate)
                .buttonStyle(HarborGlassButtonStyle(height: 26))
        case .privacySettings:
            HarborNextStepButton(title: "打开蓝牙权限设置", palette: palette) { openURL(Self.privacyURL) }
        case .bluetoothSettings:
            HarborNextStepButton(title: "打开蓝牙设置", palette: palette) { openURL(Self.bluetoothURL) }
        }
    }
}

private struct HarborBluetoothNotice: View {
    let store: DeviceStore
    let palette: ThemePalette
    let feature: HarborBluetoothFeature

    var body: some View {
        if let notice = feature.notice {
            HarborFeatureNotice(symbol: "bluetooth", tint: feature.tint, title: notice.title, detail: notice.detail) {
                if let action = feature.action {
                    HarborBluetoothActionButton(action: action, palette: palette) { store.activateBluetooth() }
                }
            }
        }
    }
}

private struct HarborInputMonitoringNotice: View {
    @ObservedObject var store: DeviceStore
    let palette: ThemePalette

    var classicHID = false

    var body: some View {
        if classicHID ? store.needsClassicHIDAuthorization : store.needsReadAuthorization {
            let denied = store.inputMonitoringState == .denied
            let needsReset = store.readAuthorizationNeedsReset
            HarborFeatureNotice(symbol: "exclamationmark.shield", tint: .harborAmberText,
                                title: denied ? "输入监控授权被拒绝" : "读取设备电量需要输入监控权限",
                                detail: needsReset
                                    ? "系统设置里已打开开关仍未生效？重置后重新请求一次授权。"
                                    : "用于读取 2.4G 接收器和经典蓝牙设备的 HID 电量。") {
                if needsReset {
                    HarborNextStepButton(title: "重置并重新授权", palette: palette) { store.resetReadAuthorization() }
                } else if denied {
                    HarborNextStepButton(title: "打开输入监控设置", palette: palette) { store.authorizeRead() }
                } else {
                    Button("授权读取…") { store.authorizeRead() }
                        .buttonStyle(HarborGlassButtonStyle(height: 27))
                }
            }
        }
    }
}

private struct HarborMediaKeysNotice: View {
    @ObservedObject var store: DeviceStore
    let palette: ThemePalette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if store.needsShortcutAuthorization {
            HarborFeatureNotice(symbol: "keyboard", tint: .harborAmberText,
                                title: "媒体键需要辅助功能权限",
                                detail: "把亮度键与音量键转发给外接显示器。") {
                Button("授权快捷键…") { store.authorizeShortcut() }
                    .buttonStyle(HarborPrimaryButtonStyle(tint: palette.selectionFill(for: scheme), height: 27))
            }
        }
    }
}

// MARK: - Overview

struct HarborOverviewPage: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var appearance: AppearanceStore

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 17) {
            HarborPageHeader("概览", "所有设备，一个港湾") {
                HarborRescanButton(store: store)
                HarborRefreshButton(store: store)
            }
            HarborHeroCard(store: store, palette: appearance.palette)

            HarborSectionHeader("显示器", count: store.displays.count) {
                HarborSectionActionButton(symbol: "arrow.clockwise",
                                          help: "重新读取显示器亮度与音量",
                                          rotates: true) { store.refreshDisplays() }
            }
            HarborMediaKeysNotice(store: store, palette: appearance.palette)
            if store.displays.isEmpty {
                HarborEmptyState(symbol: "display", title: "暂无显示器",
                                 detail: "连接支持 DDC/CI 的外接显示器后会自动出现")
            } else {
                ForEach(DeviceOrder.sorted(store.displays)) { device in
                    HarborDisplayCard(store: store, device: device, palette: appearance.palette)
                }
            }

            HarborSectionHeader("2.4G 设备", count: store.wireless.count) {
                HarborSectionActionButton(symbol: "arrow.clockwise",
                                          help: "重新读取 2.4G 设备电量",
                                          rotates: true) { store.refreshWireless() }
                HarborLayoutSwitcher(appearance: appearance, palette: appearance.palette)
            }
            HarborInputMonitoringNotice(store: store, palette: appearance.palette)
            HarborDeviceCollection(store: store, devices: store.wireless,
                                   palette: appearance.palette, layout: appearance.layout)

            bluetoothSection
        }
    }

    @ViewBuilder
    private var bluetoothSection: some View {
        let feature = HarborBluetoothFeature.presentation(for: store.bluetoothScanState)
        let canRefresh = store.bluetoothScanState == .ready || store.bluetooth.contains { $0.classicHIDAccess == true }
        if !store.bluetooth.isEmpty || feature.notice != nil {
            HarborSectionHeader("蓝牙设备", count: store.bluetooth.isEmpty ? nil : store.bluetooth.count) {
                HarborSectionActionButton(symbol: "arrow.clockwise",
                                          help: "重新读取蓝牙设备电量",
                                          rotates: true) { store.refreshBluetooth() }
                    .disabled(!canRefresh)
                    .opacity(canRefresh ? 1 : 0.42)
            }
            if !store.needsReadAuthorization {
                HarborInputMonitoringNotice(store: store, palette: appearance.palette, classicHID: true)
            }
            HarborBluetoothNotice(store: store, palette: appearance.palette, feature: feature)
            if !store.bluetooth.isEmpty {
                HarborDeviceCollection(store: store, devices: store.bluetooth,
                                       palette: appearance.palette, layout: appearance.layout,
                                       showMapping: false)
            }
        }
    }
}

// MARK: - All devices

struct HarborDeviceGroupPage: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var appearance: AppearanceStore
    let group: DeviceGroupKey?
    let returnToOverview: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var groups: [DeviceGroup] { store.groups(for: appearance.grouping) }

    /// The selected group, or the first one when the CLI opened `--section devices`.
    private var current: DeviceGroup? {
        if let group {
            return groups.first { $0.key == group }
        }
        return groups.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if let current {
                HarborPageHeader(current.title, subtitle(current)) {
                    if !current.isDisplay {
                        HarborLayoutSwitcher(appearance: appearance, palette: appearance.palette)
                    }
                    HarborRescanButton(store: store)
                    HarborRefreshButton(store: store)
                }
                let devices = store.devices(in: current.key)
                permissionNotices(for: current.key, devices: devices)

                if current.isDisplay {
                    displays
                } else {
                    HarborDeviceCollection(store: store,
                                           devices: devices,
                                           palette: appearance.palette,
                                           layout: appearance.layout,
                                           showMapping: !isBluetooth(current.key))
                }
            } else {
                HarborPageHeader("设备", "当前分组已经没有设备") {
                    HarborRescanButton(store: store)
                    HarborRefreshButton(store: store)
                }
                HarborEmptyState(symbol: "rectangle.stack.badge.minus",
                                 title: "分组已为空",
                                 detail: "设备断开或移除后，这个分组会自动隐藏；回到概览可以查看其他分组。")
                Button("返回概览", action: returnToOverview)
                    .buttonStyle(HarborPrimaryButtonStyle(tint: appearance.palette.selectionFill(for: scheme), height: 28))
            }
        }
    }

    @ViewBuilder
    private func permissionNotices(for key: DeviceGroupKey, devices: [UIDevice]) -> some View {
        let palette = appearance.palette
        switch key {
        case .wireless:
            HarborInputMonitoringNotice(store: store, palette: palette)
        case .bluetooth:
            HarborInputMonitoringNotice(store: store, palette: palette, classicHID: true)
            HarborBluetoothNotice(store: store, palette: palette,
                                  feature: HarborBluetoothFeature.presentation(for: store.bluetoothScanState))
        case .display:
            HarborMediaKeysNotice(store: store, palette: palette)
        case .category:
            if devices.contains(where: {
                $0.wirelessReadIssue == .inputMonitoringRequired || $0.wirelessReadIssue == .inputMonitoringDenied
            }) {
                HarborInputMonitoringNotice(store: store, palette: palette)
            } else if devices.contains(where: { $0.connected && $0.classicHIDAccess == false }) {
                HarborInputMonitoringNotice(store: store, palette: palette, classicHID: true)
            }
            if devices.contains(where: \.isBluetooth) {
                HarborBluetoothNotice(store: store, palette: palette,
                                      feature: HarborBluetoothFeature.presentation(for: store.bluetoothScanState))
            }
        }
    }

    @ViewBuilder
    private var displays: some View {
        ForEach(DeviceOrder.sorted(store.displays)) { device in
            HarborDisplayCard(store: store, device: device, palette: appearance.palette)
        }
        HarborDDCFootnote(palette: appearance.palette)
    }

    private func subtitle(_ group: DeviceGroup) -> String {
        if group.isDisplay { return "亮度与音量，直接写入显示器" }
        let devices = store.devices(in: group.key)
        let mapped = store.mappedCount(in: devices)
        switch group.key {
        case .wireless:
            return "\(group.count) 台 2.4G 设备 · \(mapped) 台映射到系统电量"
        case .bluetooth:
            return "\(group.count) 台蓝牙设备 · 只读电量"
        case .category:
            return "\(group.count) 台\(group.title) · \(mapped) 台映射到系统电量"
        case .display:
            return "亮度与音量，直接写入显示器"
        }
    }

    private func isBluetooth(_ key: DeviceGroupKey) -> Bool {
        if case .bluetooth = key { return true }
        return false
    }
}

/// One line instead of a paragraph: what to check, with the reasoning one click away.
/// DDC/CI advice only matters when a control is actually unavailable, and by then the
/// card itself says which control and why.
struct HarborDDCFootnote: View {
    let palette: ThemePalette

    var body: some View {
        HStack(spacing: 6) {
            Text("控制不可用？先在显示器 OSD 中开启 DDC/CI")
                .font(HarborType.caption)
                .foregroundStyle(HarborColor.secondary)
            HarborInfoButton(
                title: "关于 DDC/CI",
                message: "显示器需要在自身的 OSD 菜单中开启 DDC/CI 才能接受亮度与音量写入，并优先使用 HDMI、DisplayPort 或 USB-C 直连。\n\n写入失败或回读值与设定值不一致时，对应的滑块会自动停用，避免显示出与实际不符的数值。")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .harborCard(radius: 12)
    }
}

// MARK: - Displays

struct HarborDisplaysPage: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var appearance: AppearanceStore

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HarborPageHeader("显示器", "亮度与音量，直接写入显示器") {
                HarborRescanButton(store: store)
                HarborRefreshButton(store: store)
            }
            HarborMediaKeysNotice(store: store, palette: appearance.palette)
            if store.displays.isEmpty {
                HarborEmptyState(symbol: "display", title: "暂无显示器",
                                 detail: "连接支持 DDC/CI 的外接显示器后会自动出现")
            } else {
                ForEach(DeviceOrder.sorted(store.displays)) { device in
                    HarborDisplayCard(store: store, device: device, palette: appearance.palette)
                }
            }

            HarborDDCFootnote(palette: appearance.palette)
        }
    }
}
