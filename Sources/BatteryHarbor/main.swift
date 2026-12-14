import AppKit
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import BatteryHarborCore

private let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.9.5"

// MARK: - Headless commands (used by scripts and for verification)

private func dumpJSON(_ engine: BatteryEngine, displays: DisplayController, bluetooth: BluetoothBattery) {
    func entry(_ row: WirelessRow) -> [String: Any] {
        var item: [String: Any] = ["name": row.name, "identity": row.id, "physical": row.physical,
                                   "category": row.category, "status": row.status,
                                   "connected": row.connected, "fresh": row.fresh,
                                   "mapped": row.mapped, "published": row.published]
        if let sample = row.sample {
            item["percent"] = sample.percent as Any
            if let charging = sample.charging { item["charging"] = charging }
            if let full = sample.full { item["full"] = full }
            item["charge"] = sample.charge.label as Any
            item["updated"] = sample.updated.timeIntervalSince1970
        }
        return item
    }
    let payload: [String: Any] = [
        "version": appVersion,
        "hidAccess": Int(engine.hidAccess.rawValue),
        "wireless": engine.snapshot.map(entry),
        "displays": displays.snapshot.map { ["name": $0.name, "connected": $0.connected, "status": $0.status,
                                             "brightness": $0.brightness?.percent as Any,
                                             "volume": $0.volume?.percent as Any] },
        "bluetooth": bluetooth.snapshot.map { ["name": $0.name, "percent": $0.sample?.percent as Any,
                                               "status": $0.status, "connected": $0.connected] },
    ]
    let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .withoutEscapingSlashes])
    print(data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
}

private func runHeadless(seconds: Double) {
    let engine = BatteryEngine()
    let displays = DisplayController()
    let bluetooth = BluetoothBattery()
    engine.start()
    displays.start()
    bluetooth.start()
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    dumpJSON(engine, displays: displays, bluetooth: bluetooth)
    engine.stop()
    displays.stop()
    bluetooth.stop()
}

// MARK: - Screenshot helper (a real key window; ImageRenderer drops AppKit controls)

private final class SnapshotWindow: NSWindow {
    // A borderless window refuses key status by default, which renders every control inactive.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
private final class SnapshotDelegate: NSObject, NSApplicationDelegate {
    private let view: AnyView
    private let size: CGSize
    private let path: String
    private let appearance: NSAppearance.Name
    private var window: NSWindow?

    init(view: AnyView, size: CGSize, path: String, appearance: NSAppearance.Name) {
        self.view = view
        self.size = size
        self.path = path
        self.appearance = appearance
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let hosting = NSHostingView(rootView: view)
        let window = SnapshotWindow(contentRect: NSRect(origin: .zero, size: size),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.backgroundColor = .windowBackgroundColor
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        window.setFrameOrigin(NSPoint(x: 80, y: 80))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window

        // Give SwiftUI one run-loop pass so controls draw in their active state.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.capture()
        }
    }

    private func capture() {
        guard let window, let hosting = window.contentView else {
            print("render failed: no window")
            exit(1)
        }
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            print("render failed: no bitmap")
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            print("render failed: no PNG")
            exit(1)
        }
        do {
            try png.write(to: URL(fileURLWithPath: path))
        } catch {
            print("write failed: \(error.localizedDescription)")
            exit(1)
        }
        window.orderOut(nil)
        print("rendered \(path)")
        exit(0)
    }
}

@MainActor
private func runSnapshot(view: AnyView, size: CGSize, path: String, appearance: NSAppearance.Name) -> Never {
    let app = NSApplication.shared
    let delegate = SnapshotDelegate(view: view, size: size, path: path, appearance: appearance)
    app.setActivationPolicy(.regular)
    app.delegate = delegate  // NSApplication's delegate property is weak.
    withExtendedLifetime(delegate) { app.run() }
    exit(1)
}

/// Use the same SwiftUI views without creating a window on a CI or non-Aqua worker.
/// AppKit-backed controls are best verified with the default windowed mode. Erase the
/// view before handing it to ImageRenderer: specializing on the complete app view caused
/// an invalid SwiftUI value copy in optimized builds on the macOS 26 toolchain.
@MainActor
private func runDemoSnapshot(view: AnyView, size: CGSize, path: String, dark: Bool) -> Never {
    guard ProcessInfo.processInfo.arguments.contains("--offscreen") else {
        runSnapshot(view: view, size: size, path: path, appearance: dark ? .darkAqua : .aqua)
    }
    let renderer = ImageRenderer(content: view
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.harborOffscreen, true)
        .frame(width: size.width, height: size.height))
    renderer.scale = 2
    renderer.proposedSize = ProposedViewSize(size)
    guard let image = renderer.cgImage,
          let png = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                   UTType.png.identifier as CFString, 1, nil) else {
        print("render failed: cannot create bitmap or PNG destination")
        exit(1)
    }
    CGImageDestinationAddImage(png, image, nil)
    guard CGImageDestinationFinalize(png) else { print("render failed: cannot save PNG"); exit(1) }
    print("rendered \(path)")
    exit(0)
}

// A borderless snapshot window has no traffic lights; draw them only for documentation renders.
private struct SnapshotChrome<Content: View>: View {
    let content: Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            content
            HStack(spacing: 6) {
                Circle().fill(Color(hex: 0xFF5F57)).frame(width: 10, height: 10)
                Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 10, height: 10)
                Circle().fill(Color(hex: 0x28C840)).frame(width: 10, height: 10)
            }
            .padding(.leading, 16).padding(.top, 15)
            .allowsHitTesting(false)
        }
    }
}

private func argument(after flag: String, fallback: String) -> String {
    let index = CommandLine.arguments.firstIndex(of: flag).map { $0 + 1 }
    guard let index, index < CommandLine.arguments.count else { return fallback }
    return CommandLine.arguments[index]
}

/// `--size 1000x1400` overrides the offscreen snapshot canvas, which is how tall pages
/// get captured in one image for documentation boards.
private func snapshotSize(_ fallback: CGSize = CGSize(width: 1000, height: 800)) -> CGSize {
    let raw = argument(after: "--size", fallback: "")
    let parts = raw.split(separator: "x").compactMap { Double($0) }
    guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return fallback }
    return CGSize(width: parts[0], height: parts[1])
}

// MARK: - App delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Continuous-curvature radius for the main window's four corners.
    private static let mainWindowCornerRadius: CGFloat = 20
    private let engine = BatteryEngine(waitForInputMonitoring: true)
    private let displays = DisplayController()
    private let bluetooth = BluetoothBattery()
    private let macBattery = MacBatteryMonitor()
    private let appearance = AppearanceStore(readingDefaults: true)
    private let router = AppRouter()
    private let updates = UpdateStore.shared
    private var updateCancellable: AnyCancellable?
    private var statusIconCancellable: AnyCancellable?
    private var updateDot: NSView?
    /// Only the main window drives this gate. The menu panel tracks its own visibility.
    private let windowActivity = HarborWindowActivity()
    private lazy var runtimes = BatteryRuntimeStore(defaults: .standard)
    private lazy var store = DeviceStore(engine: engine, displayController: displays, bluetoothBattery: bluetooth,
                                         runtimeStore: runtimes)
    /// Lives only in the real app bundle; demo and headless paths never construct it.
    private lazy var chargeReminder = ChargeReminderService()
    private var statusItem: NSStatusItem!
    private var statusTooltip: StatusItemTooltip?
    private var statusMenuIsOpen = false
    private var window: NSWindow?
    private var panelController: StatusPanelController!
    private var stallWatchdog: DispatchSourceTimer?
    private var cycleStart = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        AppMenus.install(target: self)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(suspendEstimates),
                              name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(resumeEstimates),
                              name: NSWorkspace.didWakeNotification, object: nil)
        engine.start()
        displays.start()
        macBattery.start()
        LoginItem.applyStoredPreference()
        AppearanceModeApplier.apply(appearance.mode)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.setAccessibilityHelp("查看设备状态与显示器控制")
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            statusIconCancellable = Publishers.CombineLatest4(
                store.$menuBarIconStyle,
                store.$wireless,
                store.$bluetooth,
                macBattery.$state
            )
            .map { style, wireless, bluetooth, macState in
                MenuBarIcon(style: style, status: PanelBatteryStatus(devices: wireless + bluetooth), macBattery: macState)
            }
            .removeDuplicates()
            .sink { [weak self, weak button] icon in
                self?.statusItem.length = icon.usesVariableLength ? NSStatusItem.variableLength : NSStatusItem.squareLength
                button?.image = icon.image
                button?.setAccessibilityLabel(icon.accessibilityLabel)
            }
        }
        updates.start()
        updateCancellable = updates.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.refreshUpdateIndicators() }
        }
        refreshUpdateIndicators()

        panelController = StatusPanelController(
            windowActivity: HarborWindowActivity(),
            store: store,
            appearance: appearance,
            router: router,
            openWindow: { [weak self] in
                self?.panelController.hide()
                self?.showWindow(section: .overview)
            },
            openSettings: { [weak self] in
                self?.panelController.hide()
                self?.showWindow(section: .general)
            },
            quit: { NSApp.terminate(nil) }
        )
        statusTooltip = StatusItemTooltip(statusItem: statusItem, canShow: { [weak self] in
            guard let self else { return false }
            return !self.panelController.isShown && !self.statusMenuIsOpen
        }, text: { [weak self] in self?.statusTooltipText ?? "BatteryHarbor" })

        chargeReminder.configure()
        chargeReminder.onOpen = { [weak self] in
            self?.panelController.hide()
            self?.showWindow(section: .overview)
        }
        store.attachNotificationService(chargeReminder)

        if CommandLine.arguments.contains("--show-panel") {
            // Verification hook: opens the status panel and reports whether it is on screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, let button = self.statusItem.button else { return }
                self.panelController.toggle(relativeTo: button)
                FileHandle.standardError.write("panel shown=\(self.panelController.isShown)\n".data(using: .utf8)!)
            }
        }
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            showWindow(section: .overview)
        }
        if CommandLine.arguments.contains("--show-window") {
            let section = MainSection(rawValue: argument(after: "--section", fallback: "overview")) ?? .overview
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.showWindow(section: section)
                FileHandle.standardError.write("window shown=\(self?.window?.isVisible ?? false) section=\(section.rawValue)\n".data(using: .utf8)!)
            }
        }
        if CommandLine.arguments.contains("--page-cycle") {
            runPageCycle(interval: Double(argument(after: "--page-cycle", fallback: "")) ?? 1.6)
        }
    }

    /// Motion harness: walks the sidebar through real selection changes so a screen
    /// recording can be compared frame by frame. The walk starts when the gate file
    /// appears, so the recording and the interaction share a clock. Dev-only, like the
    /// snapshot flags.
    private func runPageCycle(interval: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.showWindow(section: .overview)
            self?.waitForCycleGate(interval: interval, tries: 0)
        }
    }

    private func waitForCycleGate(interval: TimeInterval, tries: Int) {
        let gate = ProcessInfo.processInfo.environment["HARBOR_CYCLE_GATE"]
            ?? "/tmp/batteryharbor-page-cycle"
        guard tries < 600 else { return }
        guard FileManager.default.fileExists(atPath: gate) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.waitForCycleGate(interval: interval, tries: tries + 1)
            }
            return
        }
        // One beat after the gate so the first recorded frame is the resting page.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.runCycleSteps(interval: interval)
        }
    }

    private func runCycleSteps(interval: TimeInterval) {
        cycleStart = Date()
        startMainThreadWatchdog()
        let groups = store.groups(for: appearance.grouping)
        var steps: [(MainSection, DeviceGroupKey?)] = [(.displays, nil)]
        for group in groups.prefix(2) {
            let section: MainSection = group.isDisplay ? .displays : .devices
            steps.append((section, group.isDisplay ? nil : group.key))
        }
        steps.append(contentsOf: [(.appearance, nil), (.general, nil), (.overview, nil)])
        let start = Date()
        for (index, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * interval) {
                let elapsed = Date().timeIntervalSince(start)
                self.router.select(step.0, group: step.1)
                let stamp = String(format: "page-cycle %d %@ t=%.3f\n", index,
                                   step.0.rawValue, elapsed)
                FileHandle.standardError.write(stamp.data(using: .utf8)!)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(steps.count) * interval + 1.2) {
            NSApp.terminate(nil)
        }
    }

    /// Reports main-thread stalls: a background tick posts to the main queue every 8 ms and
    /// measures how late it lands. A page switch that blocks layout shows up here as one wide
    /// stall, which is what starves the transition of frames.
    private func startMainThreadWatchdog() {
        let origin = cycleStart
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "harbor.stall"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(8))
        timer.setEventHandler {
            let intended = Date()
            DispatchQueue.main.async {
                let late = Date().timeIntervalSince(intended)
                if late > 0.030 {
                    let stamp = String(format: "stall %4.0f ms t=%.2f\n", late * 1000,
                                       Date().timeIntervalSince(origin))
                    FileHandle.standardError.write(stamp.data(using: .utf8)!)
                }
            }
        }
        timer.resume()
        stallWatchdog = timer
    }

    @objc private func suspendEstimates(_ note: Notification) { runtimes.interrupt(acceptNewerThan: .distantFuture) }
    @objc private func resumeEstimates(_ note: Notification) { runtimes.interrupt(acceptNewerThan: Date()) }

    func applicationWillTerminate(_ notification: Notification) {
        statusTooltip?.dismiss()
        runtimes.flush()
        engine.stop()
        displays.stop()
        bluetooth.stop()
        macBattery.stop()
        store.stopAuxiliaryMonitors()
    }

    private func refreshUpdateIndicators() {
        guard let button = statusItem?.button else { return }
        let visible = updates.hasUpdateBadge
        if visible, updateDot == nil {
            let dot = NSView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NSColor(hex: 0x009040).cgColor
            dot.layer?.cornerRadius = 3
            dot.layer?.borderWidth = 1
            dot.layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
            button.addSubview(dot)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 6),
                dot.heightAnchor.constraint(equalToConstant: 6),
                dot.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
                dot.topAnchor.constraint(equalTo: button.topAnchor, constant: 2),
            ])
            updateDot = dot
        } else if !visible, let dot = updateDot {
            dot.removeFromSuperview()
            updateDot = nil
        }
    }

    @objc func checkForUpdates() {
        showWindow(section: .general)
        Task { await updates.checkForUpdates(manual: true) }
    }

    private var statusTooltipText: String {
        if updates.hasUpdateBadge, let version = updates.manifest?.version {
            return "BatteryHarbor \(version) 可用 · 点击查看菜单栏面板"
        }
        let interval = ReportPolicy.label(Preferences.interval)
        return "BatteryHarbor \(appVersion) · 设备状态与显示器控制 · 每\(interval)上报"
    }

    // MARK: window
    @objc func showWindow() { showWindow(section: .overview) }
    @objc func showSettings() { showWindow(section: .general) }

    func showWindow(section: MainSection) {
        let group = section == .devices
            ? router.route.group ?? store.groups(for: appearance.grouping).first?.key : nil
        router.select(section, group: group)
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable,
                                              .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "BatteryHarbor"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = false
            window.contentMinSize = NSSize(width: 920, height: 640)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.center()
            window.setContentSize(NSSize(width: 1000, height: 800))
            window.setFrameAutosaveName("BatteryHarborMainWindow")
            let root = HarborAnimationGate(activity: windowActivity) {
                RootView(store: store, appearance: appearance, router: router)
                    .environmentObject(appearance)
            }
            let hosting = NSHostingView(rootView: root)
            hosting.wantsLayer = true
            hosting.layer?.cornerRadius = Self.mainWindowCornerRadius
            hosting.layer?.cornerCurve = .continuous
            hosting.layer?.masksToBounds = true
            window.contentView = hosting
            if let frameView = hosting.superview {
                frameView.wantsLayer = true
                frameView.layer?.cornerRadius = Self.mainWindowCornerRadius
                frameView.layer?.cornerCurve = .continuous
                frameView.layer?.masksToBounds = true
            }
            window.invalidateShadow()
            window.delegate = self
            self.window = window
            windowActivity.track(window)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Ordering in can settle occlusion state one run-loop later.
        DispatchQueue.main.async { [weak self] in self?.windowActivity.update() }
    }

    @objc func quit() { NSApp.terminate(nil) }
    @objc func refreshAll() { store.refreshAll() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(section: .overview)
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidBecomeActive(_ notification: Notification) {
        displays.refreshMediaKeyAuthorization()
        store.reload()
        store.refreshNotificationPermission()
    }

    // MARK: status panel

    @objc private func togglePanel() {
        guard let button = statusItem.button else { return }
        statusTooltip?.dismiss()
        let event = NSApp.currentEvent
        // Platform habit: left click opens the panel, right (or ctrl-click) shows a
        // small context menu. NSStatusItem.menu is not usable here because setting it
        // swallows left clicks too.
        if event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true) {
            statusMenuIsOpen = true
            defer { statusMenuIsOpen = false }
            statusItemMenu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        panelController.toggle(relativeTo: button)
    }

    /// Context menu for the status item. Every entry mirrors a control in the panel or
    /// main window, so nothing here is reachable only by right click.
    private func statusItemMenu() -> NSMenu {
        let menu = NSMenu()
        let open = NSMenuItem(title: "打开 BatteryHarbor", action: #selector(showWindow as () -> Void), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let settings = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let refresh = NSMenuItem(title: "刷新全部设备", action: #selector(refreshAll), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 BatteryHarbor", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        return menu
    }
}

extension AppDelegate: NSWindowDelegate {
    /// Closing the window returns the app to menu-bar-only mode.
    func windowWillClose(_ notification: Notification) {
        panelController?.hide()
        NSApp.setActivationPolicy(.accessory)
        DispatchQueue.main.async { [weak self] in self?.windowActivity.update() }
    }
}

// MARK: - Entry point


let arguments = CommandLine.arguments
if arguments.contains("--receiver-support") {
    // Do not fall through to a legacy diagnostic or the app on invalid support arguments.
    let operands = arguments.dropFirst()
    exit(ReceiverSupportCommand.run(operands.first == "--receiver-support" ? Array(operands.dropFirst()) : [],
                                    appVersion: appVersion))
}
if arguments.contains("--idevice") {
    // One USB / Wi-Fi / Watch poll through libimobiledevice. Read-only.
    exit(AppleIDeviceProbeCommand.run())
}
if arguments.contains("--apple") {
    // Apple-device diagnostics: parses system_profiler only; never opens Bluetooth.
    exit(AppleProbeCommand.run())
}
if arguments.contains("--probe") {
    // Device-table diagnostics. Read-only: enumerates HID, opens nothing, sends no frames.
    let index = arguments.firstIndex(of: "--probe").map { $0 + 1 }
    let rest = index.map { Array(arguments[$0...]) } ?? []
    exit(DeviceProbeCommand.run(rest, appVersion: appVersion))
}
if arguments.contains("--version") {
    print(appVersion)
    exit(0)
}
if arguments.contains("--contrast-audit") {
    // Diagnostic: white text on every theme fill must meet the WCAG target in both
    // appearances and both contrast modes, including the primary button's lightest
    // gradient pixel (0.92 tint over the page). Exits non-zero on failure.
    var failed = false
    print("theme scheme target fill flat top")
    for preset in ThemePreset.allCases {
        for target in [4.55, 7.0] {
            let lightFill = ThemePalette.legibleFill(preset.lightHex, target: target)
            let lightTop = ThemePalette.mix(lightFill, with: 0xFFFFFF, amount: 0.08)
            let darkFill = ThemePalette.legibleFill(preset.deepHex, backdrop: 0x202024, target: target)
            let darkTop = ThemePalette.mix(darkFill, with: 0x202024, amount: 0.08)
            for (scheme, fill, top) in [("light", lightFill, lightTop),
                                        ("dark", darkFill, darkTop)] {
                let flat = ThemePalette.contrast(0xFFFFFF, fill)
                let topRatio = ThemePalette.contrast(0xFFFFFF, top)
                let ok = flat >= target && topRatio >= target
                failed = failed || !ok
                print(String(format: "%@ %@ %.2f #%06X flat=%.2f top=%.2f %@",
                             preset.rawValue, scheme, target, fill,
                             flat, topRatio, ok ? "PASS" : "FAIL"))
            }
        }
    }
    exit(failed ? 1 : 0)
}
if arguments.contains("--image-tone") {
    // Diagnostic: which ink would a given wallpaper get?
    let path = argument(after: "--image-tone", fallback: "")
    guard FileManager.default.fileExists(atPath: path) else {
        print("cannot read \(path)")
        exit(1)
    }
    guard let prepared = WallpaperPipeline.prepareImmediately(url: URL(fileURLWithPath: path)) else {
        print("cannot prepare \(path)")
        exit(1)
    }
    let luminance = prepared.luminance
    let dim = min(max(Double(argument(after: "--dim", fallback: "0.30")) ?? 0.30, 0), 0.7)
    let effective = luminance * (1 - dim)
    let tone = BackdropTone.resolve(luminance: luminance, dim: dim)
    print("luminance=\(String(format: "%.3f", luminance)) dim=\(dim) effective=\(String(format: "%.3f", effective)) tone=\(tone.rawValue)")
    exit(0)
}
if arguments.contains("--login-status") {    // Diagnostics for the login item: the system's answer plus the stored intent.
    let status: String
    switch LoginItem.status {
    case .enabled: status = "enabled"
    case .requiresApproval: status = "requiresApproval"
    case .notFound: status = "notFound"
    case .notRegistered: status = "notRegistered"
    @unknown default: status = "unknown"
    }
    print("intent=\(Preferences.autoStart) status=\(status)")
    exit(0)
}
if arguments.contains("--dump") {
    let index = arguments.firstIndex(of: "--dump").map { $0 + 1 }
    let seconds = index.flatMap { $0 < arguments.count ? Double(arguments[$0]) : nil } ?? 8
    runHeadless(seconds: seconds)
    exit(0)
}
if arguments.contains("--snapshot-demo") {
    let path = argument(after: "--snapshot-demo", fallback: "/tmp/batteryharbor-demo.png")
    let theme = ThemePreset(rawValue: argument(after: "--theme", fallback: ThemePreset.harbor.rawValue)) ?? .harbor
    let layout = DeviceLayout(rawValue: argument(after: "--layout", fallback: DeviceLayout.list.rawValue)) ?? .list
    let section = MainSection(rawValue: argument(after: "--section", fallback: "overview")) ?? .overview
    let dark = arguments.contains("--dark")
    let size = snapshotSize()
    let scene = DemoData.Scene(rawValue: argument(after: "--scene", fallback: "full")) ?? .full
    let store = DeviceStore(demo: scene)
    if arguments.contains("--notifications") {
        store.applyNotificationPreviewState(enabled: true, permission: .authorized)
    } else if arguments.contains("--notifications-denied") {
        store.applyNotificationPreviewState(enabled: true, permission: .denied)
    }
    if let inputAccess = Int(argument(after: "--input-access", fallback: "")) {
        store.inputAccess = inputAccess
        store.needsReadAuthorization = store.inputMonitoringState != .granted
    }
    if arguments.contains("--media-keys") {
        store.mediaKeysAuthorized = argument(after: "--media-keys", fallback: "1") == "1"
        store.needsShortcutAuthorization = store.mediaKeysConfigured && !store.mediaKeysAuthorized
    }
    let pageStyle = AppearancePageStyle(rawValue: argument(after: "--appearance-style", fallback: "preview")) ?? .preview
    let wash = BackgroundWash(rawValue: argument(after: "--wash", fallback: ""))
    let appearance = AppearanceStore(preset: theme, layout: layout, persist: false,
                                     mode: AppearanceMode(rawValue: argument(after: "--mode", fallback: "system")) ?? .system,
                                     wash: wash, pageStyle: pageStyle)
    appearance.setBackgroundBlur(Double(argument(after: "--blur", fallback: "0")) ?? 0)
    appearance.setBackgroundDim(Double(argument(after: "--dim",
                                                fallback: String(Preferences.backgroundDimDefault))) ?? Preferences.backgroundDimDefault)
    let router = AppRouter(section: section)
    let view = SnapshotChrome(content: RootView(store: store, appearance: appearance, router: router)
        .environmentObject(appearance)
        .environment(\.harborMaterialOnly, true)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped())
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    runDemoSnapshot(view: AnyView(view), size: size, path: path, dark: dark)
}
if arguments.contains("--snapshot-wallpaper-demo") {
    let path = argument(after: "--snapshot-wallpaper-demo", fallback: "/tmp/batteryharbor-wallpaper-demo.png")
    let wallpaperPath = argument(after: "--wallpaper",
                                 fallback: NSHomeDirectory() + "/Library/Application Support/BatteryHarbor/Background.jpg")
    let theme = ThemePreset(rawValue: argument(after: "--theme", fallback: ThemePreset.harbor.rawValue)) ?? .harbor
    let layout = DeviceLayout(rawValue: argument(after: "--layout", fallback: DeviceLayout.list.rawValue)) ?? .list
    let section = MainSection(rawValue: argument(after: "--section", fallback: "overview")) ?? .overview
    let dark = arguments.contains("--dark")
    let size = snapshotSize()
    let store = DeviceStore(demo: .full)
    let appearance = AppearanceStore(preset: theme, layout: layout, persist: false,
                                     previewBackground: WallpaperPipeline.prepareImmediately(
                                         url: URL(fileURLWithPath: wallpaperPath)),
                                     mode: AppearanceMode(rawValue: argument(after: "--mode", fallback: "system")) ?? .system)
    appearance.setBackgroundBlur(Double(argument(after: "--blur", fallback: "0")) ?? 0)
    appearance.setBackgroundDim(Double(argument(after: "--dim", fallback: "0.30")) ?? 0.30)
    print("wallpaper tone=\(appearance.backdropTone?.rawValue ?? "none") luminance=\(String(format: "%.3f", appearance.backgroundLuminance))")
    let router = AppRouter(section: section)
    let view = SnapshotChrome(content: RootView(store: store, appearance: appearance, router: router)
        .environmentObject(appearance)
        .environment(\.harborMaterialOnly, true)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped())
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    runDemoSnapshot(view: AnyView(view), size: size, path: path, dark: dark)
}
if arguments.contains("--snapshot-panel-demo") {
    let path = argument(after: "--snapshot-panel-demo", fallback: "/tmp/batteryharbor-panel-demo.png")
    let theme = ThemePreset(rawValue: argument(after: "--theme", fallback: ThemePreset.harbor.rawValue)) ?? .harbor
    let dark = arguments.contains("--dark")
    let scene = DemoData.Scene(rawValue: argument(after: "--scene", fallback: "full")) ?? .full
    let store = DeviceStore(demo: scene)
    if arguments.contains("--show-offline-records") { store.setPanelOfflineRecordsVisible(true) }
    let appearance = AppearanceStore(preset: theme, layout: .list, persist: false)
    let view = StatusPanelSnapshot(store: store, appearance: appearance)
        .environmentObject(appearance)
        .environment(\.harborMaterialOnly, true)
    runDemoSnapshot(view: AnyView(view), size: CGSize(width: 448, height: 640), path: path, dark: dark)
}
if arguments.contains("--snapshot-bolt") {
    // Render one breathing frame of the charge bolt at an exact 0…1 phase, for assembling an
    // animated preview. Transparent background so frames composite over any surface.
    let path = argument(after: "--snapshot-bolt", fallback: "/tmp/batteryharbor-bolt.png")
    let progress = Double(argument(after: "--progress", fallback: "1")) ?? 1
    let side = Double(argument(after: "--side", fallback: "160")) ?? 160
    let view = BoltShape(progress: progress, size: 90)
        .frame(width: side, height: side)
        .background(Color.white)
    runSnapshot(view: AnyView(view), size: CGSize(width: side, height: side), path: path, appearance: .aqua)
}
if arguments.contains("--render-panel") {
    let index = arguments.firstIndex(of: "--render-panel").map { $0 + 1 }
    let path = index.flatMap { $0 < arguments.count ? arguments[$0] : nil } ?? "/tmp/batteryharbor-panel.png"
    let engine = BatteryEngine()
    let displays = DisplayController()
    let bluetooth = BluetoothBattery()
    engine.start(); displays.start(); bluetooth.start()
    let store = DeviceStore(engine: engine, displayController: displays, bluetoothBattery: bluetooth)
    RunLoop.main.run(until: Date().addingTimeInterval(3))
    store.reload()
    let appearance = AppearanceStore(readingDefaults: true)
    let view = StatusPanelSnapshot(store: store, appearance: appearance)
        .environmentObject(appearance)
        .environment(\.harborMaterialOnly, true)
    runSnapshot(view: AnyView(view), size: CGSize(width: 448, height: 640), path: path, appearance: .aqua)
}
if arguments.contains("--render") {
    // Offscreen render of the real window content, used for visual checks.
    let index = arguments.firstIndex(of: "--render").map { $0 + 1 }
    let path = index.flatMap { $0 < arguments.count ? arguments[$0] : nil } ?? "/tmp/batteryharbor.png"
    let engine = BatteryEngine()
    let displays = DisplayController()
    let bluetooth = BluetoothBattery()
    engine.start(); displays.start(); bluetooth.start()
    let store = DeviceStore(engine: engine, displayController: displays, bluetoothBattery: bluetooth)
    RunLoop.main.run(until: Date().addingTimeInterval(3))
    store.reload()
    let appearance = AppearanceStore(readingDefaults: true)
    let router = AppRouter(section: .overview)
    let view = SnapshotChrome(content: RootView(store: store, appearance: appearance, router: router)
        .environmentObject(appearance)
        .environment(\.harborMaterialOnly, true)
        .frame(width: 1000, height: 800, alignment: .topLeading)
        .clipped())
        .frame(width: 1000, height: 800, alignment: .topLeading)
        .clipped()
    runSnapshot(view: AnyView(view), size: CGSize(width: 1000, height: 800), path: path, appearance: .aqua)
}
if arguments.contains("--ddc") {
    let controller = DisplayController()
    print(controller.debugDescription())
    exit(0)
}
if arguments.contains("--probe") {
    // Protocol diagnostic for Logitech receivers: walk every slot, print the battery-related
    // feature indices and their raw replies. Read-only; local debugging only.
    let devices = HIDEnumerator.all()
    guard let device = devices.first(where: { ReceiverTable.kind(for: $0.info) == .logitech }) else {
        print("no logitech receiver"); exit(1)
    }
    func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
    let channel = HIDChannel(device: device.handle)
    channel.allowedInputReports = [0x10, 0x11]
    print("receiver=\(device.info.physicalID) product=\(device.info.product ?? "-") open=\(channel.open())")
    guard channel.lastError == kIOReturnSuccess else {
        print("open failed err=\(String(format: "0x%08x", channel.lastError))"); exit(1)
    }
    func short(slot: UInt8, feature: UInt8, function: UInt8, params: [UInt8] = []) -> Data {
        var message = [UInt8](repeating: 0, count: 6)
        message[0] = slot; message[1] = feature; message[2] = (function << 4) | 0x0d
        for (i, v) in params.prefix(3).enumerated() { message[3 + i] = v }
        return Data(message)
    }
    func featureIndex(slot: UInt8, feature: UInt16) -> UInt8 {
        let query = short(slot: slot, feature: 0, function: 0, params: [UInt8(feature >> 8), UInt8(feature & 0xff)])
        let reply = channel.exchange(reportID: 0x10, payload: query, timeout: 0.4) { _, _ in true }
        guard let reply else { return 0 }
        var payload = [UInt8](reply.data)
        if let first = payload.first, first == UInt8(truncatingIfNeeded: reply.reportID) { payload.removeFirst() }
        guard payload.count >= 6, payload[1] == 0x00 else { return 0 }
        if payload[2] != 0x0d { return 0 }
        return payload[3]
    }
    for slot in UInt8(1)...UInt8(6) {
        var found: [String] = []
        for feature: UInt16 in [0x0005, 0x1000, 0x1001, 0x1004, 0x1810] {
            let index = featureIndex(slot: slot, feature: feature)
            if index != 0 { found.append(String(format: "0x%04x→%u", feature, index)) }
        }
        if found.isEmpty { continue }
        print("slot \(slot): \(found.joined(separator: " "))")
        for feature: UInt16 in [0x1000, 0x1001, 0x1004] {
            let index = featureIndex(slot: slot, feature: feature)
            guard index != 0 else { continue }
            let function: UInt8 = feature == 0x1004 ? 1 : 0
            let reply = channel.exchange(reportID: 0x10,
                                         payload: short(slot: slot, feature: index, function: function),
                                         timeout: 0.5) { _, _ in true }
            print("  read 0x\(String(format: "%04x", feature)) fn\(function) → \(reply.map { hex($0.data) } ?? "timeout")")
        }
        // HID++ 1.0 registers 0x07 (status, four levels) and 0x0D (voltage), read-only get.
        for register: UInt8 in [0x07, 0x0d] {
            var message = [UInt8](repeating: 0, count: 6)
            message[0] = slot; message[1] = 0x81; message[2] = register
            let reply = channel.exchange(reportID: 0x10, payload: Data(message), timeout: 0.4) { _, _ in true }
            print("  hidpp1 reg 0x\(String(format: "%02x", register)) → \(reply.map { hex($0.data) } ?? "timeout")")
        }
    }
    channel.close()
    exit(0)
}
if arguments.contains("--pmo") {
    // Read-only PMO receiver probe: PMO HUB uses the 0xFF60/0x61 raw-HID collection
    // (32-byte report, report ID 0) with 0xAA/0x10 start, 0xAA/0x30 battery, 0xAA/0x11 stop.
    func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
    guard let device = HIDEnumerator.all().first(where: {
        $0.info.vendorID == 0x36b0 && $0.info.productID == 0x3002 && $0.info.interfaceNumber == 1
    }) else { print("no PMO receiver interface 1"); exit(1) }
    let channel = HIDChannel(device: device.handle)
    channel.allowedInputReports = [0]
    guard channel.open() else { print("PMO open failed 0x\(String(format: "%08x", channel.lastError))"); exit(1) }
    defer { channel.close() }
    func frame(command: UInt8) -> Data {
        var payload = [UInt8](repeating: 0, count: 32)
        payload[0] = 0xaa; payload[1] = command; payload[4] = 24
        return Data(payload)
    }
    for command: UInt8 in [0x10, 0x30, 0x11] {
        let reply = channel.exchange(reportID: 0, payload: frame(command: command), timeout: 1.0) { _, data in
            data.count > 1 && data[0] == 0xaa && data[1] == command
        }
        print(String(format: "PMO 0x%02X → %@", command, reply.map { hex($0.data) } ?? "timeout"))
    }
    exit(0)
}
if arguments.contains("--keychron") {
    // Read-only probe for a Keychron Link receiver: ask the 0xFF60/0x61 endpoint for QMK
    // raw-HID feature bits, then use the receiver protocol 0xB1/0xB2/0xB3 on the same report.
    func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
    let anyRawHID = arguments.contains("--any")
    let devices = HIDEnumerator.all().filter {
        if anyRawHID {
            return $0.info.isUSB && $0.info.usagePage == 0xff60 && $0.info.usage == 0x61
        }
        return $0.info.vendorID == 0x3434 && ($0.info.productID == 0xd030 || $0.info.productID == 0xd031)
    }
    print(anyRawHID ? "raw HID interfaces: \(devices.count)" : "keychron interfaces: \(devices.count)")
    for device in devices {
        let info = device.info
        print(String(format: "iface=%@ page=0x%04x usage=%u product=%@", info.interfaceNumber.map(String.init) ?? "-", info.usagePage, info.usage, info.product ?? "-"))
    }
    func probeRawHID(_ device: HIDDevice) {
        let channel = HIDChannel(device: device.handle)
        channel.allowedInputReports = [0]
        guard channel.open() else { print("raw open failed 0x\(String(format: "%08x", channel.lastError))"); return }
        defer { channel.close() }
        let commands: [(String, [UInt8])] = [
            ("0x01 via protocol", [0x01]),
            ("0x02 via value", [0x02, 0x01]),
            ("0xA0 protocol", [0xa0]),
            ("0xA1 firmware", [0xa1]),
            ("0xA2 features", [0xa2]),
            ("0xA3 layer", [0xa3]),
            ("0xA4 battery", [0xa4]),
            ("0xC0.01 status", [0xc0, 0x01]),
            ("0xA7.01 misc", [0xa7, 0x01]),
            ("0xA7.31 battery", [0xa7, 0x31]),
            ("0xAB.05 transport", [0xab, 0x05]),
            ("0xAB.08 build", [0xab, 0x08]),
        ]
        for (name, bytes) in commands {
            var frame = [UInt8](repeating: 0, count: 32)
            for (i, byte) in bytes.enumerated() { frame[i] = byte }
            let reply = channel.exchange(reportID: 0, payload: Data(frame), timeout: 0.6) { _, data in
                !data.isEmpty && data[0] == bytes[0]
            }
            print("raw \(name) → \(reply.map { hex($0.data) } ?? "timeout")")
        }
    }
    func probeReceiver(_ device: HIDDevice) {
        let channel = HIDChannel(device: device.handle)
        channel.allowedInputReports = [0]
        guard channel.open() else { print("receiver open failed 0x\(String(format: "%08x", channel.lastError))"); return }
        defer { channel.close() }
        for command: UInt8 in [0xb1, 0xb2, 0xb3] {
            var frame = [UInt8](repeating: 0, count: 32)
            frame[0] = command
            let reply = channel.exchange(reportID: 0, payload: Data(frame), timeout: 0.8) { _, data in
                !data.isEmpty && data[0] == command
            }
            print(String(format: "receiver 0x%02X → %@", command, reply.map { hex($0.data) } ?? "timeout"))
        }
    }
    let receiverOnly = arguments.contains("--receiver-only")
    if let raw = devices.first(where: { $0.info.usagePage == 0xff60 && $0.info.usage == 0x61 }) {
        if !receiverOnly {
            probeRawHID(raw)
        }
        probeReceiver(raw)
    }
    exit(0)
}
if arguments.contains("--ble") {
    // Read-only GATT inventory for connected BLE peripherals: services, characteristics,
    // properties and readable values. No writes, no notifications toggled.
    let index = arguments.firstIndex(of: "--ble").map { $0 + 1 }
    let seconds = index.flatMap { $0 < arguments.count ? Double(arguments[$0]) : nil } ?? 8
    let bluetooth = BluetoothBattery()
    bluetooth.debugGATT = true
    bluetooth.start()
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    bluetooth.stop()
    exit(0)
}
if arguments.contains("--hid") {
    let full = arguments.contains("--descriptors")
    for device in HIDEnumerator.all() {
        let kind = ReceiverTable.kind(for: device.info)
        print(String(format: "%04x:%04x iface=%@ page=0x%04x usage=%u transport=%@ product=%@ kind=%@",
                     device.info.vendorID, device.info.productID,
                     device.info.interfaceNumber.map(String.init) ?? "-",
                     device.info.usagePage, device.info.usage, device.info.transport,
                     device.info.product ?? "-", String(describing: kind)))
        if full, !device.info.reportDescriptor.isEmpty {
            print("    descriptor: " + device.info.reportDescriptor.map { String(format: "%02x", $0) }.joined(separator: " "))
        }
    }
    exit(0)
}
if arguments.contains("--request-permissions") {
    // Retire the old batch action without accidentally launching the regular app.
    print("请在「通用设置 → 权限」按功能分别授权。此命令不再请求权限。")
    exit(64)
}
if arguments.contains("--reset-input-monitoring") {
    // The same repair the UI offers, from a terminal: macOS keeps the grant against the code
    // signature that asked for it, so a build signed differently stays denied while the switch
    // in System Settings is still on. Re-request after this to record the running build.
    let identifier = argument(after: "--identifier", fallback: InputMonitoringAccess.bundleID)
    let reset = InputMonitoringAccess.reset(identifier: identifier)
    print("输入监控记录重置\(reset ? "完成" : "失败")：\(identifier)")
    print("当前进程的授权状态：\(InputMonitoringState(access: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)))")
    exit(reset ? 0 : 1)
}
if arguments.contains("--diagnose-permissions") {
    let access = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
    let report: [String: Any] = [
        "version": appVersion,
        "accessibilityTrusted": AXIsProcessTrusted(),
        "inputMonitoringAccess": Int(access.rawValue),
        "inputMonitoringState": String(describing: InputMonitoringState(access: access)),
        "deviceControlAccess": Int(IOHIDCheckAccess(kIOHIDRequestTypePostEvent).rawValue),
        // A grant is stored against the signature that asked for it. An ad-hoc build gets a
        // new signature whenever the binary changes, so its grant stops applying after a
        // rebuild and the app has to ask again — the diagnostics say which case this is.
        "adHocSigned": InputMonitoringAccess.isAdHocSigned,
        "bundleID": InputMonitoringAccess.bundleID,
    ]
    let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted])
    print(data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
