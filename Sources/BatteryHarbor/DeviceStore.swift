import Foundation
import AppKit
import Combine
import BatteryHarborCore

/// One row the SwiftUI layer renders, regardless of which engine produced it.
struct UIDevice: Identifiable, Equatable {
    enum Kind { case display, wireless, bluetooth }

    var id: String
    let kind: Kind
    var name: String
    var category: String
    var status: String
    var percent: Int?
    var charging: Bool?
    var full: Bool?
    var fresh: Bool
    var connected: Bool
    var mapped: Bool
    var selectable: Bool
    var updated: Date?
    var brightness: Double?
    var volume: Double?
    var brightnessEnabled: Bool
    var volumeEnabled: Bool
    var scanning: Bool
    /// Left/right/case detail for Apple audio devices (AirPods), where one percentage
    /// cannot tell the whole story.
    var batteryDetail: String? = nil
    var peripheralLink: WirelessPeripheralLink? = nil
    var wirelessReadingAvailability: WirelessReadingAvailability? = nil
    var wirelessReadIssue: WirelessReadIssue? = nil
    var bluetoothUnavailable: BluetoothScanState? = nil
    var approximate = false
    var systemPublished = false
    var runtime: DeviceRuntime?
    var earbuds: EarbudLevels?
    var airPodsFamily: AirPodsFamily?

    var earbudComponents: (family: AirPodsFamily?, levels: EarbudLevels)? {
        guard airPodsFamily != .max, let earbuds else { return nil }
        return (airPodsFamily, earbuds)
    }

    /// A battery value already has a styled readout. Keep independent details such as the Watch's source.
    var captionDetail: String? {
        guard earbuds == nil, airPodsFamily == nil, let batteryDetail else { return nil }
        if let percent, batteryDetail == "\(percent)%" || batteryDetail == "\(percent)%⚡" { return nil }
        return batteryDetail
    }
    var reportedTime: BatteryTimeStatus?
    var runtimeEligible = true
    var sampledSince: Date?
    var percentStep = 1
    /// True when an AirPods/Beats row was refreshed from a BLE proximity advertisement.
    /// Such a row is current even though macOS is not connected to the audio device.
    var viaAdvertisement = false
    var viaAccessoryPower = false
    /// Non-nil only for a Classic HID row. The user-facing ID may belong to BLE.
    var classicHIDAccess: Bool?

    var linkUnconfirmed: Bool {
        if kind == .display { return scanning && !connected }
        if kind == .bluetooth { return bluetoothUnavailable.map { $0 != .poweredOff } ?? false }
        return connected && peripheralLink == .unconfirmed
    }

    func batteryText(_ value: Int) -> String { "\(approximate ? "≈" : "")\(value)%" }
    var ddcState: DisplayControlAvailability.State? = nil
    var brightnessHint: String? = nil
    var volumeHint: String? = nil

    var currentBatteryPercent: Int? {
        guard kind != .display, let percent, (0...100).contains(percent) else { return nil }
        if kind == .bluetooth {
            // A fresh proximity advertisement proves the AirPods are nearby even while the
            // Mac is not connected; it is a current reading, not a cached one.
            if viaAdvertisement { return fresh ? percent : nil }
            return connected && fresh ? percent : nil
        }
        guard connected else { return nil }
        if let wirelessReadingAvailability { return wirelessReadingAvailability == .current ? percent : nil }
        return fresh ? percent : nil
    }

    var ddcStatus: String {
        switch ddcState {
        case .scanning: return "正在检查 DDC…"
        case .disconnected: return "显示器未连接"
        case .noRoute, .unavailable: return "已连接 · DDC 不可用"
        case .brightnessOnly: return "已连接 · 仅亮度可用"
        case .volumeOnly: return "已连接 · 仅音量可用"
        case .both: return "已连接 · DDC 硬件控制"
        case nil: return status
        }
    }

    var isBluetooth: Bool { kind == .bluetooth }

    /// Whether the device itself is connected right now, as opposed to being a cached row.
    /// A 2.4G receiver can be present while its paired device is asleep; that is not "connected"
    /// for the delete / rescan rules. Bluetooth link state is reported directly by CoreBluetooth.
    /// A display row is only trusted after the current scan finishes (scanning == false).
    var isLive: Bool {
        switch kind {
        case .display: return connected && !scanning
        case .bluetooth: return connected || (viaAdvertisement && fresh)
        case .wireless: return connected && (peripheralLink.map { $0 == .online } ?? fresh)
        }
    }

    var symbol: String {
        switch category {
        case "Display": return "display"
        case "Keyboard": return "keyboard"
        case "Mouse": return "computermouse"
        case "System": return "computermouse"
        case "Gamepad": return "gamecontroller"
        case "Joystick": return "arcade.stick.console"
        case "Remote": return "appletvremote.gen1"
        case "Headset": return "headphones"
        case "Trackpad": return "rectangle.and.hand.point.up.left"
        case "Phone": return "iphone"
        case "Tablet": return "ipad"
        case "Watch": return "applewatch"
        default: return "cable.connector"
        }
    }

    var caption: String {
        guard let updated else { return "尚未读取" }
        let clock = DateFormatter.localizedString(from: updated, dateStyle: .none, timeStyle: .short)
        return currentBatteryPercent != nil || kind == .display ? "更新于 \(clock)" : "上次读取 \(clock)"
    }

    var charge: ChargeState { ChargeState(charging: charging, full: full) }

    /// The charge state worth drawing a bolt for. "未充电" is the normal resting state and
    /// "unknown" means the protocol told us nothing — neither deserves a marker, so they collapse
    /// to nil and the UI simply draws nothing. Only on-power states (charging / full) show a bolt.
    var chargeIndicator: ChargeState? {
        guard currentBatteryPercent != nil else { return nil }
        switch charge {
        case .charging, .full: return charge
        case .discharging, .unknown: return nil
        }
    }
}

/// Shared ordering for every device list: live/online devices first, offline last, and
/// otherwise keep the order the engine published so rows only move when they go offline.
enum DeviceOrder {
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    static func isOnline(_ device: UIDevice) -> Bool {
        switch device.kind {
        case .display: return device.connected
        case .bluetooth: return device.isLive
        case .wireless: return device.isLive
        }
    }

    /// The one status line a device row carries. The read time folds into it rather than
    /// taking a third line: "上次电量" already sits next to the number on the right, so a
    /// separate detail line repeated the same fact twice in a 56pt row.
    static func rowStatus(_ device: UIDevice) -> String? {
        // A row that is reading normally says nothing. The number beside it is the whole
        // message, and "已连接"/"已映射" were either self-evident from the section or
        // already drawn by the mapping badge. Only a row that cannot read earns a line.
        guard let offline = offlineState(device) else { return nil }
        guard let updated = device.updated else { return offline.status }
        return "\(offline.status) · \(clock.string(from: updated)) 读取"
    }

    /// How old the number beside it is, in as few characters as possible. A healthy row
    /// carries this instead of a sentence: it is the one thing the percentage cannot say
    /// by itself, and it stays short enough to sit on a 10pt line.
    static func freshness(_ device: UIDevice, now: Date = Date()) -> String? {
        guard let updated = device.updated else { return nil }
        let seconds = max(0, now.timeIntervalSince(updated))
        if seconds < 90 { return "刚刚" }
        if seconds < 3600 { return "\(Int(seconds / 60)) 分钟前" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) 小时前" }
        // Past a week a bare clock time would be a lie (it names no day), so the age
        // keeps counting instead of switching to a time-only format.
        return "\(Int(seconds / 86_400)) 天前"
    }

    /// What used to be the row's third line, moved to the pointer.
    static func rowHelp(_ device: UIDevice) -> String {
        if let offline = offlineState(device) {
            return "当前没有实时读数，显示的是上一次电量。\(offline.detail)。设备重新上线后会自动更新。"
        }
        if let runtime = device.runtime {
            return [device.batteryDetail ?? device.caption, runtime.detail].joined(separator: "\n")
        }
        return device.batteryDetail ?? "\(device.caption)。点刷新按钮可重新读取。"
    }

    static func offlineState(_ device: UIDevice) -> (status: String, detail: String, compact: String)? {
        guard device.kind != .display, device.currentBatteryPercent == nil else { return nil }
        if device.viaAdvertisement {
            let detail = device.batteryDetail ?? device.percent.map { "\($0)%" } ?? "上次读数"
            return ("蓝牙广播 · 上次读数", detail, "上次读数 · \(detail)")
        }
        // Personal devices can be read over BLE, USB or Wi-Fi, so the generic "蓝牙未连接"
        // wording would be wrong for a phone that was last seen on a cable. Name the state
        // by what is actually known: a last reading and, for a Watch, its parent iPhone.
        if device.id.hasPrefix("apple:personal:") {
            let detail = [device.percent.map { "\($0)%" }, device.batteryDetail]
                .compactMap { $0 }.joined(separator: " · ")
            let text = detail.isEmpty ? "上次读数" : detail
            if device.connected { return ("暂无新读数", text, "暂无新读数 · \(text)") }
            return ("上次读数", text, "上次读数 · \(text)")
        }
        if let batteryDetail = device.batteryDetail {
            return ("系统蓝牙 · 上次电量", batteryDetail, "系统蓝牙 · \(batteryDetail)")
        }
        let last = device.updated.map { "上次读取 \(clock.string(from: $0))" } ?? "尚未读取"
        let lastLevel = device.percent == nil ? last : "上次电量 · \(last)"
        switch device.kind {
        case .wireless:
            if !device.connected { return ("接收器未连接", lastLevel, "接收器未连接 · \(last)") }
            if device.peripheralLink == .offline {
                return ("接收器在位 · 外设离线", lastLevel, "外设离线 · \(last)")
            }
            if device.wirelessReadIssue == .inputMonitoringDenied || device.wirelessReadIssue == .inputMonitoringRequired {
                return ("需要输入监控", lastLevel, "需输入监控 · \(last)")
            }
            if isOnline(device) { return ("已连接 · 暂无新读数", lastLevel, "暂无新读数 · \(last)") }
            if device.wirelessReadIssue == .interfaceUnavailable {
                return ("接收器接口暂不可用", lastLevel, "接口暂不可用 · \(last)")
            }
            return ("接收器在位 · 外设状态未确认", lastLevel, "状态未确认 · \(last)")
        case .bluetooth:
            if device.connected, device.classicHIDAccess == false {
                return ("需要输入监控", lastLevel, "需输入监控 · \(last)")
            }
            if device.connected { return ("蓝牙已连接 · 暂无新读数", lastLevel, "暂无新读数 · \(last)") }
            if device.bluetoothUnavailable == .poweredOff { return ("蓝牙已关闭", lastLevel, "蓝牙已关闭 · \(last)") }
            if device.linkUnconfirmed { return ("蓝牙连接状态未确认", lastLevel, "状态未确认 · \(last)") }
            return ("蓝牙未连接", lastLevel, "蓝牙未连接 · \(last)")
        case .display:
            return nil
        }
    }

    static func sorted(_ devices: [UIDevice]) -> [UIDevice] {
        devices.enumerated().sorted { lhs, rhs in
            let lhsOnline = isOnline(lhs.element)
            let rhsOnline = isOnline(rhs.element)
            if lhsOnline != rhsOnline { return lhsOnline }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

@MainActor
final class DeviceStore: ObservableObject {
    @Published var displays: [UIDevice] = []
    @Published var wireless: [UIDevice] = []
    @Published var bluetooth: [UIDevice] = []
    @Published var needsReadAuthorization = false
    var needsClassicHIDAuthorization: Bool { bluetooth.contains { $0.connected && $0.classicHIDAccess == false } }
    @Published var needsShortcutAuthorization = false
    @Published var inputAccess = 0
    /// The user granted Input Monitoring and this build is still denied, so the stored record
    /// belongs to another signature. Recomputed on every reload; see `InputMonitoringRepair`.
    @Published var readAuthorizationNeedsReset = false
    @Published var bluetoothScanState: BluetoothScanState = .notDetermined
    @Published var mediaKeysAuthorized = false
    @Published var mediaKeysConfigured = false
    var inputMonitoringState: InputMonitoringState { .init(access: IOHIDAccessType(rawValue: UInt32(clamping: inputAccess))) }

    @Published var reportInterval: Double = 3600
    @Published var autoStart = false
    @Published var autoStartNeedsApproval = false
    /// The bundle itself cannot be registered as a login item (typically: not in /Applications).
    @Published var autoStartUnavailable = false
    @Published var chargeReminderThreshold = 20
    /// User intent for macOS notifications; permission is tracked separately because the
    /// system can deny or revoke it without changing this preference.
    @Published private(set) var notificationsEnabled = false
    @Published private(set) var notificationPermission: SystemNotificationPermission = .notDetermined
    @Published private(set) var menuBarIconStyle: MenuBarIconStyle = .monochrome
    @Published var panelScope: PanelDeviceScope = .all
    @Published private(set) var panelShowsOfflineRecords = false
    var effectivePanelScope: PanelDeviceScope { panelShowsOfflineRecords ? .all : panelScope }

    private let engine: BatteryEngine?
    private let displayController: DisplayController?
    private let bluetoothBattery: BluetoothBattery?
    private let classicBluetoothHID: ClassicBluetoothHIDBattery?
    private let appleBattery = AppleBatteryScanner()
    private let isDemo: Bool
    /// Attached by `AppDelegate` only in the real app bundle; nil in demo/headless modes.
    private var chargeReminderService: ChargeReminderService?
    private var timer: Timer?
    private let runtimeStore: BatteryRuntimeStore?
    private var subscriptions = Set<AnyCancellable>()
    /// When the app last sent the user to the Input Monitoring pane.
    private var readSettingsVisitedAt: Date?
    /// Rapid refresh clicks are coalesced: the first runs immediately, and a burst gets
    /// one trailing full refresh instead of spawning overlapping profiler / GATT /
    /// companion-proxy reads.
    static let manualRefreshInterval: TimeInterval = 2
    private var lastManualRefresh: Date?
    private var pendingManualRefresh: Task<Void, Never>?

    init(engine: BatteryEngine, displayController: DisplayController, bluetoothBattery: BluetoothBattery,
         runtimeStore: BatteryRuntimeStore? = nil) {
        self.runtimeStore = runtimeStore
        self.engine = engine
        self.displayController = displayController
        self.bluetoothBattery = bluetoothBattery
        let classicHID = ClassicBluetoothHIDBattery()
        self.classicBluetoothHID = classicHID
        self.isDemo = false
        menuBarIconStyle = Preferences.menuBarIconStyle.flatMap(MenuBarIconStyle.init(rawValue:)) ?? .monochrome
        Preferences.migrateHiddenDevicesIfNeeded()
        if let runtimeStore {
            func wireless(_ rows: [WirelessRow]) {
                runtimeStore.update(Self.wirelessDevices(rows), source: .receiver,
                                    maxGap: Preferences.interval + ReportPolicy.freshnessGrace,
                                    deleted: Preferences.deletedDevices)
            }
            func bluetooth(_ rows: [BluetoothRow]) {
                runtimeStore.update(Self.bleDevices(rows, state: bluetoothBattery.scanState), source: .ble,
                                    maxGap: 3 * BluetoothBattery.readInterval, deleted: Preferences.deletedDevices)
            }
            engine.rowChanges.receive(on: DispatchQueue.main).sink(receiveValue: wireless).store(in: &subscriptions)
            bluetoothBattery.rowChanges.sink(receiveValue: bluetooth).store(in: &subscriptions)
            wireless(engine.snapshot)
            bluetooth(bluetoothBattery.snapshot)
        }
        appleBattery.$devices.receive(on: RunLoop.main).sink { [weak self] devices in
            guard let self else { return }
            self.runtimeStore?.update(devices, source: .apple, maxGap: 3 * AppleBatteryScanner.interval,
                                      deleted: Preferences.deletedDevices)
            self.reload()
        }.store(in: &subscriptions)
        classicHID.$devices.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            // Use the same identity here as for lookup, renames, reminders and deletion.
            let devices = self.bluetoothDevices().filter { $0.classicHIDAccess != nil }
            self.runtimeStore?.update(devices, source: .classicHID,
                                      maxGap: 3 * ClassicBluetoothHIDBattery.pollInterval,
                                      deleted: Preferences.deletedDevices)
            self.reload()
        }.store(in: &subscriptions)
        inputAccess = Int(engine.hidAccess.rawValue)
        classicHID.start()
        reload()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    init(demo scene: DemoData.Scene) {
        engine = nil
        displayController = nil
        bluetoothBattery = nil
        classicBluetoothHID = nil
        isDemo = true
        runtimeStore = nil
        DemoData.apply(to: self, scene: scene)
    }

    func reload() {
        guard let engine, let displayController, let bluetoothBattery else { return }
        // Start silently only for an already-authorized feature. A generic refresh never
        // instantiates CoreBluetooth for the first time before the user's explicit action.
        bluetoothBattery.refreshAuthorization()
        let bluetoothState = bluetoothBattery.scanState
        // `system_profiler` and the USB/Wi-Fi path do not need Bluetooth. Start the Apple
        // scanner unconditionally and gate only its two BLE listeners on the radio state.
        appleBattery.start()
        appleBattery.setBluetoothReady(bluetoothState == .ready)
        // `retrieveConnectedPeripherals` is system-wide; the paired-device list from
        // `system_profiler` is the ownership/allowlist gate. `nil` means the profiler has
        // not answered yet, so the BLE scanner keeps its permissive bootstrap policy.
        bluetoothBattery.updateKnownNames(appleBattery.knownBluetoothNames)
        assign(\.bluetoothScanState, bluetoothState)
        let rawDisplays = displayDevices()
        let rawWireless = wirelessDevices()
        let rawBluetooth = bluetoothDevices()
        // A deleted-while-offline device comes back on its own once it truly connects. This is
        // what makes a never-connected placeholder appear on its first successful connection.
        restoreReconnectedDeletions(in: rawDisplays + rawWireless + rawBluetooth)
        let displays = customize(rawDisplays)
        let wireless = customize(rawWireless)
        let bluetooth = customize(rawBluetooth)
        // A 1 Hz reload that republishes identical arrays redraws the whole window every
        // second; compare first so an idle app costs nothing.
        assign(\.displays, displays)
        assign(\.wireless, wireless)
        assign(\.bluetooth, bluetooth)
        assign(\.needsReadAuthorization, engine.needsInputMonitoring)
        let accessValue = Int(engine.hidAccess.rawValue)
        if inputAccess != accessValue { classicBluetoothHID?.refresh() }
        assign(\.inputAccess, accessValue)
        // Reads the value just assigned, so the hint below follows the engine's latest sample.
        let access = inputMonitoringState
        if access == .granted { readSettingsVisitedAt = nil }
        assign(\.readAuthorizationNeedsReset,
               InputMonitoringRepair.needsReset(state: access, visitedAt: readSettingsVisitedAt, now: Date()))
        let accessibility = displayController.mediaKeysAuthorized
        assign(\.mediaKeysAuthorized, accessibility)
        assign(\.mediaKeysConfigured, displays.contains { $0.mapped })
        assign(\.needsShortcutAuthorization, !accessibility && displays.contains {
            $0.mapped && ($0.brightnessEnabled || $0.volumeEnabled)
        })
        assign(\.reportInterval, Preferences.interval)
        assign(\.autoStart, Preferences.autoStart)
        assign(\.autoStartNeedsApproval, LoginItem.needsApproval)
        assign(\.autoStartUnavailable, LoginItem.isUnavailable)
        assign(\.chargeReminderThreshold, Preferences.chargeReminderThreshold)
        assign(\.notificationsEnabled, Preferences.systemNotificationsEnabled)
        let savedScope = PanelDeviceScope(rawValue: Preferences.panelScope) ?? .all
        if panelScope != savedScope { setPanelOfflineRecordsVisible(false) }
        assign(\.panelScope, savedScope)
        // A cheap policy check; the service returns immediately when notifications are off
        // or unauthorized. Hardware polling remains owned by BatteryEngine/BluetoothBattery.
        chargeReminderService?.evaluate(devices: all, threshold: chargeReminderThreshold)
    }

    // MARK: raw device snapshots

    private func displayDevices() -> [UIDevice] {
        (displayController?.snapshot ?? []).map { row in
            let controls = row.controls
            // Why the transport cannot work at all (Intel Mac, moved private symbols) is a
            // different message from "this display has no unique route", and the user can
            // only act on the second one.
            let transport = displayController?.ddcAvailability ?? .available
            let commonHint: String?
            switch controls.state {
            case .disconnected: commonHint = "连接显示器后刷新"
            case .scanning: commonHint = "正在检查 DDC 能力"
            case .noRoute: commonHint = transport.explanation ?? "未找到唯一 DDC 通道 · 可尝试直连后刷新"
            case .unavailable:
                commonHint = transport == .noRoute ? nil : transport.explanation
            default: commonHint = transport.explanation
            }
            return UIDevice(id: row.id, kind: .display, name: row.name, category: "Display", status: row.status,
                            percent: nil, charging: nil, full: nil, fresh: row.connected && !row.scanning,
                            connected: row.connected, mapped: row.mappingEnabled, selectable: true, updated: row.updated,
                            brightness: controls.brightnessEnabled ? row.brightness?.percent : nil,
                            volume: controls.volumeEnabled ? row.volume?.percent : nil,
                            brightnessEnabled: controls.brightnessEnabled, volumeEnabled: controls.volumeEnabled,
                            scanning: row.scanning, ddcState: controls.state,
                            brightnessHint: controls.brightnessEnabled ? nil : commonHint ?? row.brightnessError,
                            volumeHint: controls.volumeEnabled ? nil : commonHint ?? row.volumeError)
        }
    }

    private func wirelessDevices() -> [UIDevice] {
        Self.wirelessDevices(engine?.snapshot ?? [])
    }

    private static func wirelessDevices(_ rows: [WirelessRow]) -> [UIDevice] {
        rows.map { row in
            UIDevice(id: row.id, kind: .wireless, name: row.name, category: row.category, status: row.status,
                     percent: row.sample?.percent, charging: row.sample?.charging,
                     full: row.sample?.full, fresh: row.readingAvailability == .current, connected: row.receiverPresent,
                     mapped: row.mapped, selectable: row.selectable, updated: row.sample?.updated,
                     brightness: nil, volume: nil, brightnessEnabled: false, volumeEnabled: false, scanning: false,
                     peripheralLink: row.peripheralLink, wirelessReadingAvailability: row.readingAvailability,
                     wirelessReadIssue: row.readIssue, approximate: row.sample?.approximate == true,
                     systemPublished: row.published, sampledSince: row.sampledSince, percentStep: row.sample?.percentStep ?? 1)
        }
    }

    private static func bleDevices(_ rows: [BluetoothRow], state: BluetoothScanState) -> [UIDevice] {
        let ready = state == .ready
        return rows.map { row in
            UIDevice(id: row.id, kind: .bluetooth, name: row.name, category: row.category, status: row.status,
                     percent: row.sample?.percent, charging: row.sample?.charging, full: row.sample?.full,
                     fresh: ready && row.fresh, connected: ready && row.connected, mapped: false, selectable: false,
                     updated: row.sample?.updated, brightness: nil, volume: nil,
                     brightnessEnabled: false, volumeEnabled: false, scanning: false,
                     bluetoothUnavailable: ready ? nil : state,
                     reportedTime: row.reportedTime, runtimeEligible: row.singleBattery)
        }
    }

    func stopAuxiliaryMonitors() {
        classicBluetoothHID?.stop()
    }

    private func bluetoothDevices() -> [UIDevice] {
        var classic = classicBluetoothHID?.devices ?? []
        // Revocation must take effect before the background reader finishes its next scan.
        if let engine, engine.hidAccess != kIOHIDAccessTypeGranted {
            for index in classic.indices {
                classic[index].fresh = false
                classic[index].classicHIDAccess = false
            }
        }
        return Self.mergeBluetoothDevices(ble: Self.bleDevices(bluetoothBattery?.snapshot ?? [], state: bluetoothScanState),
                                          system: appleBattery.devices, classicHID: classic)
    }

    static func mergeBluetoothDevices(ble: [UIDevice], system: [UIDevice], classicHID: [UIDevice] = []) -> [UIDevice] {
        // Personal devices are never BLE accessories. `BluetoothBattery` already filters
        // them, but this second gate keeps an old cached row from surfacing if the scanner
        // is in its permissive bootstrap state.
        var rows = ble.filter { !AppleDeviceClassifier.isPersonalDeviceName($0.name) }
        let primary = system.filter { !$0.viaAccessoryPower }
        let primaryNames = Set(primary.map { AppleDeviceClassifier.normalizedName($0.name) })
        rows.removeAll { primaryNames.contains(AppleDeviceClassifier.normalizedName($0.name)) }
        rows.append(contentsOf: primary)

        for fallback in system where fallback.viaAccessoryPower {
            let name = AppleDeviceClassifier.normalizedName(fallback.name)
            guard !primaryNames.contains(name) else { continue }
            let matches = rows.indices.filter { AppleDeviceClassifier.normalizedName(rows[$0].name) == name }
            if let index = matches.first {
                guard matches.count == 1, rows[index].currentBatteryPercent == nil else { continue }
                // The existing BLE identity keeps user names and deletions across sources.
                var replacement = fallback
                replacement.id = rows[index].id
                rows[index] = replacement
            } else {
                rows.append(fallback)
            }
        }

        // Match against the original sources only. Two HID devices can share a
        // product name, and a cached HID row is never evidence of a live link.
        guard !classicHID.isEmpty else { return rows }
        let byName = Dictionary(grouping: rows.indices) { AppleDeviceClassifier.normalizedName(rows[$0].name) }
        let candidates = classicHID.filter { !AppleDeviceClassifier.isPersonalDeviceName($0.name) }
        let hidByName = Dictionary(grouping: candidates) { AppleDeviceClassifier.normalizedName($0.name) }
        for device in candidates {
            let name = AppleDeviceClassifier.normalizedName(device.name)
            guard !primaryNames.contains(name) else { continue }
            guard let matches = byName[name] else {
                rows.append(device)
                continue
            }
            guard matches.count == 1, hidByName[name]?.count == 1, let index = matches.first else {
                if device.isLive { rows.append(device) }
                continue
            }
            let existing = rows[index]
            guard existing.currentBatteryPercent == nil, device.isLive,
                  device.currentBatteryPercent != nil || !existing.isLive else { continue }
            var replacement = device
            replacement.id = existing.id
            rows[index] = replacement
        }
        return rows
    }

    private func rawDevices() -> [UIDevice] {
        displayDevices() + wirelessDevices() + bluetoothDevices()
    }

    private func assign<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<DeviceStore, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// Applies user renames and removes devices the user deleted. Kept in reload so every
    /// source snapshot goes through the same filter.
    private func customize(_ devices: [UIDevice]) -> [UIDevice] {
        let deleted = Preferences.deletedDevices
        let names = Preferences.deviceNames
        return devices.compactMap { device in
            guard deleted[device.id] == nil else { return nil }
            var copy = device
            if let runtimeStore, device.kind != .display, !device.viaAccessoryPower {
                let source: BatteryRuntimeStore.Source = if device.kind == .wireless { .receiver }
                    else if device.id.hasPrefix("apple:") { .apple }
                    else if device.classicHIDAccess != nil { .classicHID }
                    else { .ble }
                copy.runtime = runtimeStore.result(for: device, source: source)
            }
            if let name = names[device.id], !name.isEmpty { copy.name = name }
            return copy
        }
    }

    /// Automatic reloads only clear `untilReconnect` records. `untilRescan` records survive
    /// ordinary scans so a device deleted while connected does not pop back on the next tick.
    private func restoreReconnectedDeletions(in devices: [UIDevice]) {
        let online = Set(devices.filter(\.isLive).map(\.id))
        var deleted = Preferences.deletedDevices
        let reconnected = deleted.compactMap { identity, wasOnline in
            !wasOnline && online.contains(identity) ? identity : nil
        }
        guard !reconnected.isEmpty else { return }
        for identity in reconnected { deleted.removeValue(forKey: identity) }
        Preferences.deletedDevices = deleted
    }

    /// An explicit rescan is the only thing that may restore a device deleted while online.
    /// If that device is offline by now, hold it until it reconnects instead of bringing back
    /// a stale row.
    private func applyRescanToDeletions() {
        let online = Set(rawDevices().filter(\.isLive).map(\.id))
        var deleted = Preferences.deletedDevices
        var restorable: [String] = []
        var waiting: [String] = []
        for (identity, wasOnline) in deleted {
            let state: DeviceDeletionState = wasOnline ? .untilRescan : .untilReconnect
            switch DeviceDeletionPolicy.rescanOutcome(state, isOnlineNow: online.contains(identity)) {
            case .restore: restorable.append(identity)
            case .waitForReconnect: waiting.append(identity)
            case .keep: break
            }
        }
        guard !restorable.isEmpty || !waiting.isEmpty else { return }
        for identity in restorable { deleted.removeValue(forKey: identity) }
        for identity in waiting { deleted[identity] = false }
        Preferences.deletedDevices = deleted
    }

    func renameDevice(_ device: UIDevice, to name: String) {
        guard !isDemo else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var names = Preferences.deviceNames
        if trimmed.isEmpty { names.removeValue(forKey: device.id) }
        else { names[device.id] = trimmed }
        Preferences.deviceNames = names
        reload()
    }

    func deleteDevice(_ device: UIDevice) {
        guard !isDemo else { return }
        chargeReminderService?.forget(deviceID: device.id)
        runtimeStore?.forget(device.id)
        let state = DeviceDeletionPolicy.state(isOnline: device.isLive)
        var deleted = Preferences.deletedDevices
        deleted[device.id] = state == .untilRescan
        Preferences.deletedDevices = deleted
        disableSystemMapping(for: device)
        reload()
    }

    /// A deleted device must also leave the macOS battery list; otherwise it stays visible in
    /// the system UI even though the app has removed it.
    private func disableSystemMapping(for device: UIDevice) {
        switch device.kind {
        case .display:
            displayController?.setMapping(false, identity: device.id)
        case .wireless:
            Preferences.setMapped(device.id, false)
            engine?.settingsChanged()
        case .bluetooth:
            break
        }
    }

    /// Explicitly re-discovers every source. Deletions made while a device was online may be
    /// restored here, but only if the device is really online after the refresh. Deletions
    /// made while offline are never touched. Renames and mapping choices are kept.
    func rescan() {
        guard !isDemo else { return }
        // Rescan is a distinct action with its own 1.5-second follow-up, so it bypasses the
        // click throttle: the deletion reconciliation below must observe a refresh that has
        // actually started, not one deferred to the trailing edge.
        performRefreshAll()
        // The engines answer asynchronously (HID enumeration, DDC, CoreBluetooth). Give them
        // one beat, then decide which online deletions are really back.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self else { return }
            self.applyRescanToDeletions()
            self.reload()
        }
    }

    var all: [UIDevice] { displays + wireless + bluetooth }
    var batteryCoverage: BatteryCoverage {
        BatteryCoverage(readings: (wireless + bluetooth).map(\.currentBatteryPercent), threshold: chargeReminderThreshold)
    }
    var mappedCount: Int { wireless.filter(\.systemPublished).count }

    // MARK: actions
    func setMapping(_ enabled: Bool, for device: UIDevice) {
        guard !isDemo else { return }
        switch device.kind {
        case .display:
            guard !enabled || device.brightnessEnabled || device.volumeEnabled else { return }
            displayController?.setMapping(enabled, identity: device.id)
        case .wireless:
            Preferences.setMapped(device.id, enabled)
            engine?.settingsChanged()
        case .bluetooth: break
        }
        reload()
    }
    /// Rapid manual refresh clicks are coalesced. The first click runs immediately; clicks
    /// during the interval collapse into one trailing full refresh, which covers whichever
    /// section the burst was aimed at without overlapping profiler / GATT / companion-proxy
    /// reads.
    private func performManualRefresh(_ action: @escaping @MainActor () -> Void) {
        let now = Date()
        if let last = lastManualRefresh,
           now.timeIntervalSince(last) < Self.manualRefreshInterval {
            pendingManualRefresh?.cancel()
            let delay = Self.manualRefreshInterval - now.timeIntervalSince(last)
            pendingManualRefresh = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                self.pendingManualRefresh = nil
                self.lastManualRefresh = Date()
                self.performRefreshAll()
            }
            return
        }
        lastManualRefresh = now
        action()
    }

    private func performRefreshAll() {
        guard !isDemo else { return }
        engine?.kick()
        displayController?.refreshControls()
        refreshBluetoothIfAllowed(force: true)
        classicBluetoothHID?.refresh()
        appleBattery.refreshNow()
        reload()
    }

    func refreshAll() {
        performManualRefresh { [weak self] in
            guard let self else { return }
            self.performRefreshAll()
        }
    }

    func refreshWireless() {
        performManualRefresh { [weak self] in
            self?.engine?.kick()
            self?.reload()
        }
    }

    /// `force` is for a user-initiated refresh; the automatic paths use the normal
    /// one-minute cadence so a click cannot turn into a continuous read loop.
    private func refreshBluetoothIfAllowed(force: Bool = false) {
        guard let bluetoothBattery, bluetoothBattery.canStartWithoutPrompt else { return }
        bluetoothBattery.start()
        bluetoothBattery.refresh(force: force)
    }

    private func performBluetoothRefresh() {
        guard !isDemo else { return }
        refreshBluetoothIfAllowed(force: true)
        classicBluetoothHID?.refresh()
        appleBattery.refreshNow()
        reload()
    }

    func refreshBluetooth() {
        performManualRefresh { [weak self] in
            guard let self else { return }
            self.performBluetoothRefresh()
        }
    }

    private func performDisplayRefresh() {
        displayController?.refreshControls()
        reload()
    }

    func refreshDisplays() {
        performManualRefresh { [weak self] in
            guard let self else { return }
            self.performDisplayRefresh()
        }
    }

    func refresh(_ device: UIDevice) {
        performManualRefresh { [weak self] in
            guard let self else { return }
            switch device.kind {
            case .wireless: self.engine?.refresh(identity: device.id)
            case .display: self.performDisplayRefresh()
            case .bluetooth: self.performBluetoothRefresh()
            }
        }
    }
    func setInterval(_ interval: Double) {
        guard !isDemo else { reportInterval = interval; return }
        Preferences.interval = interval
        engine?.kick()
        reload()
    }
    func setAutoStart(_ enabled: Bool) {
        // Persist the intent first: the switch must not bounce during login item approval.
        autoStart = enabled
        guard !isDemo else { return }
        Preferences.autoStart = enabled
        LoginItem.setEnabled(enabled)
        reload()
    }
    func setChargeReminderThreshold(_ value: Int) {
        if !isDemo { Preferences.chargeReminderThreshold = value }
        chargeReminderThreshold = value
    }

    // MARK: system notifications

    /// Called once by AppDelegate after the app bundle has finished launching.
    func attachNotificationService(_ service: ChargeReminderService) {
        chargeReminderService = service
        service.onPermissionChange = { [weak self] permission in
            self?.notificationPermission = permission
        }
        notificationPermission = service.permission
        refreshNotificationPermission()
    }

    func setSystemNotificationsEnabled(_ enabled: Bool) {
        notificationsEnabled = enabled
        guard !isDemo else { return }
        Preferences.systemNotificationsEnabled = enabled
        guard enabled, let service = chargeReminderService else { return }
        Task { @MainActor [weak self] in
            let permission = await service.requestAuthorizationIfNeeded()
            self?.notificationPermission = permission
        }
    }

    func requestNotificationPermission() {
        guard let service = chargeReminderService else { return }
        Task { @MainActor [weak self] in
            self?.notificationPermission = await service.requestAuthorizationIfNeeded()
        }
    }

    func refreshNotificationPermission() {
        guard let service = chargeReminderService else { return }
        Task { @MainActor [weak self] in
            self?.notificationPermission = await service.refreshPermission()
        }
    }

    func sendTestNotification() {
        guard let service = chargeReminderService else { return }
        Task { @MainActor in await service.sendTestNotification() }
    }

    func openNotificationSettings() {
        // Ventura+ addresses the System Settings extension; the legacy pane URL remains a
        // fallback for macOS versions that still route it.
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]
        for candidate in candidates {
            guard let url = URL(string: candidate) else { continue }
            if NSWorkspace.shared.open(url) { return }
        }
    }

    /// Snapshot-only hook: demo stores have no `ChargeReminderService`, so the settings
    /// screenshots can still show the enabled/authorized state without touching a real
    /// notification permission.
    func applyNotificationPreviewState(enabled: Bool, permission: SystemNotificationPermission) {
        notificationsEnabled = enabled
        notificationPermission = permission
    }

    func setMenuBarIconStyle(_ style: MenuBarIconStyle) {
        guard menuBarIconStyle != style else { return }
        if !isDemo { Preferences.menuBarIconStyle = style.rawValue }
        menuBarIconStyle = style
    }

    func setPanelScope(_ scope: PanelDeviceScope) {
        if !isDemo { Preferences.panelScope = scope.rawValue }
        panelScope = scope
        setPanelOfflineRecordsVisible(false)
    }
    func setPanelOfflineRecordsVisible(_ visible: Bool) {
        assign(\.panelShowsOfflineRecords, visible && panelScope == .online)
    }
    func authorizeRead() {
        guard let engine else { return }
        switch InputMonitoringState(access: IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)) {
        case .granted:
            readSettingsVisitedAt = nil
            engine.kick()
        case .notDetermined:
            // A refused request can no longer prompt, so opening the pane is the only move
            // left; without it the button would look like it did nothing at all.
            if IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
                readSettingsVisitedAt = nil
                engine.kick()
            } else {
                openReadSettings()
            }
        case .denied:
            // A switch is there and it is not applying to this build, so after the user has
            // had time to try it the UI stops pointing at the pane and offers the reset.
            readSettingsVisitedAt = Date()
            openReadSettings()
        }
        reload()
    }

    /// Deletes the record and asks again. This is the only way out of a grant that belongs to
    /// a previous signature: the switch in System Settings stays on, but it describes a build
    /// that is not this one, so toggling it can never take effect.
    func resetReadAuthorization() {
        guard let engine else { return }
        readSettingsVisitedAt = nil          // the next record will describe this build
        let reset = InputMonitoringAccess.reset()
        if IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) {
            engine.kick()
        } else if reset {
            // The record is fresh now, so the switch works and only needs to be turned on.
            // Opening the pane here is a normal request, not a suspicion of a stale record.
            openReadSettings()
        }
        reload()
    }

    private func openReadSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    func activateBluetooth() {
        guard let bluetoothBattery else { return }
        if bluetoothBattery.scanState == .notDetermined { bluetoothBattery.start() }
        else { refreshBluetoothIfAllowed(force: true) }
        reload()
    }
    func authorizeShortcut() {
        displayController?.authorizeMediaKeys()
        reload()
    }
    func openLoginItems() { if !isDemo { LoginItem.openSettings() } }
    func setDisplay(_ device: UIDevice, code: UInt8, percent: Double) {
        displayController?.setPercent(percent, code: code, identity: device.id)
    }
}
