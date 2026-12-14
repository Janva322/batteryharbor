import Combine
import Foundation
import IOKit.hid
import BatteryHarborCore

/// Reads standard HID battery reports (`Battery Strength` / `Relative State of Charge`) from
/// Classic Bluetooth HID peripherals (transport `"Bluetooth"`, such as Keychron K2) that macOS
/// does not surface through `IOBluetooth` / CoreBluetooth BLE Battery Service.
@MainActor
final class ClassicBluetoothHIDBattery: ObservableObject {
    static let pollInterval: TimeInterval = 60
    private static let cacheKey = "ClassicBluetoothHIDBatteryCache"
    private static let staleAfter: TimeInterval = 1800

    @Published private(set) var devices: [UIDevice] = []

    private final class CallbackBox: @unchecked Sendable {
        weak var owner: ClassicBluetoothHIDBattery?
        let identity: String
        let expectedReportID: UInt32

        init(owner: ClassicBluetoothHIDBattery, identity: String, expectedReportID: UInt32) {
            self.owner = owner
            self.identity = identity
            self.expectedReportID = expectedReportID
        }
    }

    private final class Connection {
        let identity: String
        let device: IOHIDDevice
        let field: StandardBattery.Field
        let element: IOHIDElement
        let name: String
        let category: String
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
        var opened = false
        var scheduled = false
        var callbackBox: CallbackBox?

        init(identity: String, device: IOHIDDevice, field: StandardBattery.Field,
             element: IOHIDElement, name: String, category: String) {
            self.identity = identity
            self.device = device
            self.field = field
            self.element = element
            self.name = name
            self.category = category
        }

        deinit {
            close()
            buffer.deallocate()
        }

        func open(owner: ClassicBluetoothHIDBattery) -> Bool {
            guard !opened else { return true }
            let status = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard status == kIOReturnSuccess else { return false }
            opened = true
            let box = CallbackBox(owner: owner, identity: identity, expectedReportID: UInt32(field.reportID))
            callbackBox = box
            IOHIDDeviceRegisterInputReportCallback(device, buffer, 64, { context, result, _, _, reportID, pointer, length in
                guard result == kIOReturnSuccess, length > 0, length <= 64, let context else { return }
                let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
                // Strictly discard every non-battery report (e.g. keyboard typing reports).
                guard reportID == box.expectedReportID else { return }
                let data = Data(bytes: pointer, count: length)
                let identity = box.identity
                MainActor.assumeIsolated {
                    box.owner?.handleInputReport(data, for: identity)
                }
            }, Unmanaged.passUnretained(box).toOpaque())
            IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            scheduled = true
            return true
        }

        func close() {
            guard opened else { return }
            opened = false
            if scheduled {
                IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
                scheduled = false
            }
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            callbackBox = nil
        }
    }

    private struct DiscoveredDevice {
        let identity: String
        let device: IOHIDDevice
        let field: StandardBattery.Field
        let element: IOHIDElement
        let name: String
        let category: String
    }

    private var cache: [String: [String: Any]] = [:]
    nonisolated(unsafe) private var connections: [String: Connection] = [:]
    private var discovered: [String: DiscoveredDevice] = [:]
    private var sampledThisSession: Set<String> = []
    nonisolated(unsafe) private var timer: Timer?
    private var started = false

    init() {
        if let stored = UserDefaults.standard.dictionary(forKey: Self.cacheKey) as? [String: [String: Any]] {
            cache = stored
        }
        publish()
    }

    deinit {
        timer?.invalidate()
        for connection in connections.values {
            connection.close()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        started = false
        timer?.invalidate()
        timer = nil
        for connection in connections.values {
            connection.close()
        }
        connections.removeAll()
        discovered.removeAll()
        sampledThisSession.removeAll()
        publish()
    }

    func refresh() {
        let found = Self.enumerateClassicBluetoothHIDDevices()
        let foundByID = Dictionary(uniqueKeysWithValues: found.map { ($0.identity, $0) })
        discovered = foundByID

        // Close connections for devices that disconnected or changed handles.
        for (identity, connection) in connections {
            guard let live = foundByID[identity],
                  CFEqual(live.device, connection.device),
                  live.field == connection.field else {
                connection.close()
                connections.removeValue(forKey: identity)
                sampledThisSession.remove(identity)
                continue
            }
        }

        let granted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        if granted {
            for item in found {
                let connection: Connection
                if let existing = connections[item.identity] {
                    connection = existing
                } else {
                    let created = Connection(
                        identity: item.identity,
                        device: item.device,
                        field: item.field,
                        element: item.element,
                        name: item.name,
                        category: item.category
                    )
                    guard created.open(owner: self) else { continue }
                    connections[item.identity] = created
                    connection = created
                }
                if let reading = Self.readCurrentBattery(from: connection), let percent = reading.percent {
                    recordReading(percent: percent, name: item.name, category: item.category, for: item.identity)
                }
            }
        } else {
            for connection in connections.values {
                connection.close()
            }
            connections.removeAll()
        }

        publish()
    }

    private func handleInputReport(_ data: Data, for identity: String) {
        guard let connection = connections[identity],
              let reading = StandardBattery.decodeReport(data, field: connection.field),
              let percent = reading.percent else { return }
        recordReading(percent: percent, name: connection.name, category: connection.category, for: identity)
        publish()
    }

    private func recordReading(percent: Int, name: String, category: String, for identity: String) {
        var entry = cache[identity] ?? [:]
        entry["name"] = name
        entry["category"] = category
        entry["percent"] = percent
        entry["updated"] = Date().timeIntervalSince1970
        cache[identity] = entry
        sampledThisSession.insert(identity)
        UserDefaults.standard.set(cache, forKey: Self.cacheKey)
    }

    private func publish() {
        let now = Date().timeIntervalSince1970
        let granted = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        let allIDs = Set(cache.keys).union(discovered.keys)
        var rows: [UIDevice] = []

        for identity in allIDs {
            let live = discovered[identity]
            let entry = cache[identity]
            let connected = live != nil
            let name = live?.name ?? (entry?["name"] as? String)
            guard let name, !name.isEmpty else { continue }
            let category = live?.category ?? (entry?["category"] as? String) ?? "Accessory"

            let cachedPercent = (entry?["percent"] as? NSNumber)?.intValue
            let stamp = (entry?["updated"] as? NSNumber)?.doubleValue
            let validPercent = cachedPercent.flatMap { (0...100).contains($0) ? $0 : nil }
            let updated = stamp.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }

            let sampled = connected && sampledThisSession.contains(identity)
            let isFresh = sampled && updated.map {
                let age = now - $0.timeIntervalSince1970
                return age >= 0 && age <= Self.staleAfter
            } == true

            let status: String
            if connected {
                if !granted {
                    status = "需要输入监控以读取经典蓝牙电量"
                } else if isFresh {
                    status = "已连接 · 经典蓝牙 HID"
                } else if validPercent != nil {
                    status = "已连接 · 等待上报（上次电量）"
                } else {
                    status = "已连接 · 等待键盘上报电量（可按 Fn+B）"
                }
            } else {
                guard validPercent != nil else { continue }
                status = "蓝牙未连接 · 上次电量"
            }

            rows.append(UIDevice(
                id: identity,
                kind: .bluetooth,
                name: name,
                category: category,
                status: status,
                percent: validPercent,
                charging: nil,
                full: nil,
                fresh: isFresh,
                connected: connected,
                mapped: false,
                selectable: false,
                updated: updated,
                brightness: nil,
                volume: nil,
                brightnessEnabled: false,
                volumeEnabled: false,
                scanning: false,
                runtimeEligible: true
            ))
        }

        rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if rows != devices { devices = rows }
    }

    private static func enumerateClassicBluetoothHIDDevices() -> [DiscoveredDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDTransportKey: "Bluetooth"] as CFDictionary)
        guard let rawDevices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [] }

        var byID: [String: DiscoveredDevice] = [:]
        for device in rawDevices {
            guard (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) == "Bluetooth" else {
                continue
            }
            guard let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else {
                continue
            }
            let (elements, elementMap) = batteryElements(of: device)
            guard let field = StandardBattery.inputOrFeatureField(from: elements) else { continue }
            let lookupKey = ElementKey(usagePage: field.usagePage, usage: field.usage,
                                       reportID: field.reportID, isFeature: field.isFeature)
            guard let matchingElement = elementMap[lookupKey] else { continue }

            let serial = (IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let suffix = (serial?.isEmpty == false ? serial! : AppleDeviceClassifier.normalizedName(name))
            let identity = "bthid:" + suffix
            guard byID[identity] == nil else { continue }

            let usagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.uint16Value ?? 0
            let usage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.uint16Value ?? 0
            let category = switch (usagePage, usage) {
            case (1, 6): "Keyboard"
            case (1, 2): "Mouse"
            case (1, 5): "Gamepad"
            default: "Accessory"
            }

            byID[identity] = DiscoveredDevice(
                identity: identity,
                device: device,
                field: field,
                element: matchingElement,
                name: name,
                category: category
            )
        }
        return Array(byID.values)
    }

    private struct ElementKey: Hashable {
        let usagePage: UInt16
        let usage: UInt16
        let reportID: UInt8
        let isFeature: Bool
    }

    private static func batteryElements(of device: IOHIDDevice) -> ([HIDElementInfo], [ElementKey: IOHIDElement]) {
        guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] else {
            return ([], [:])
        }
        let pages = Set(StandardBattery.usages.map(\.page))
        var infos: [HIDElementInfo] = []
        var map: [ElementKey: IOHIDElement] = [:]

        for element in elements {
            let type = IOHIDElementGetType(element)
            let isFeature: Bool
            if type == kIOHIDElementTypeFeature {
                isFeature = true
            } else if type == kIOHIDElementTypeInput_Misc {
                isFeature = false
            } else {
                continue
            }
            let page = UInt16(truncatingIfNeeded: IOHIDElementGetUsagePage(element))
            guard pages.contains(page) else { continue }
            let usage = UInt16(truncatingIfNeeded: IOHIDElementGetUsage(element))
            let reportID = UInt8(truncatingIfNeeded: IOHIDElementGetReportID(element))
            let info = HIDElementInfo(
                usagePage: page,
                usage: usage,
                reportID: reportID,
                reportSize: Int(IOHIDElementGetReportSize(element)),
                reportCount: Int(IOHIDElementGetReportCount(element)),
                logicalMinimum: Int(truncatingIfNeeded: IOHIDElementGetLogicalMin(element)),
                logicalMaximum: Int(truncatingIfNeeded: IOHIDElementGetLogicalMax(element)),
                isFeature: isFeature
            )
            infos.append(info)
            let key = ElementKey(usagePage: page, usage: usage, reportID: reportID, isFeature: isFeature)
            map[key] = element
        }
        return (infos, map)
    }

    private static func readCurrentBattery(from connection: Connection) -> BatteryReading? {
        var buffer = [UInt8](repeating: 0, count: 64)
        var length: CFIndex = buffer.count
        let reportType = connection.field.isFeature ? kIOHIDReportTypeFeature : kIOHIDReportTypeInput
        let status = IOHIDDeviceGetReport(
            connection.device,
            reportType,
            CFIndex(connection.field.reportID),
            &buffer,
            &length
        )
        if status == kIOReturnSuccess, length > 0, length <= buffer.count,
           let reading = StandardBattery.decodeReport(Data(buffer.prefix(length)), field: connection.field) {
            return reading
        }

        // Fallback: read cached element value if macOS already received an input report before open.
        let slot = UnsafeMutablePointer<Unmanaged<IOHIDValue>?>.allocate(capacity: 1)
        slot.initialize(to: nil)
        defer {
            slot.deinitialize(count: 1)
            slot.deallocate()
        }
        let valueStatus = slot.withMemoryRebound(to: Unmanaged<IOHIDValue>.self, capacity: 1) {
            IOHIDDeviceGetValue(connection.device, connection.element, $0)
        }
        guard valueStatus == kIOReturnSuccess,
              let value = slot.pointee?.takeUnretainedValue() else {
            return nil
        }
        let raw = IOHIDValueGetIntegerValue(value)
        // Ignore uninitialized zero value; a true 0% will still arrive via input callback.
        guard raw > connection.field.logicalMin,
              let percent = StandardBattery.percent(raw: raw,
                                                    logicalMin: connection.field.logicalMin,
                                                    logicalMax: connection.field.logicalMax) else {
            return nil
        }
        return BatteryReading(percent: percent)
    }
}
