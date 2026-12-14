import Combine
import CryptoKit
import Foundation
import IOKit.hid
import BatteryHarborCore

/// Only a new sample from the current connection may refresh the displayed time.
/// IOHID can return the same cached input value on every poll, even after reopening.
struct ClassicHIDSampleClock {
    private let openedAt: UInt64
    private var last: UInt64 = 0

    init(openedAt: UInt64) { self.openedAt = openedAt }

    mutating func accept(_ timestamp: UInt64) -> Bool {
        guard timestamp >= openedAt, timestamp > last else { return false }
        last = timestamp
        return true
    }

    static func isFresh(granted: Bool, sampled: Bool, updated: Date?, now: Date) -> Bool {
        guard granted, sampled, let updated else { return false }
        return (0...BluetoothBattery.staleAfter).contains(now.timeIntervalSince(updated))
    }
}

/// Reads standard HID battery elements from Classic Bluetooth accessories, e.g. Keychron K2.
@MainActor
final class ClassicBluetoothHIDBattery: ObservableObject {
    static let pollInterval = BluetoothBattery.readInterval
    @Published private(set) var devices: [UIDevice] = []
    private var reader: ClassicHIDReader?
    nonisolated(unsafe) private var timer: Timer?

    deinit {
        timer?.invalidate()
        reader?.stop()
    }

    func start() {
        guard reader == nil else { return }
        reader = ClassicHIDReader { [weak self] source, rows in
            guard let self, self.reader === source, rows != self.devices else { return }
            self.devices = rows
        }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        reader?.stop()
        reader = nil
        devices = []
    }

    func refresh() { reader?.refresh() }
}

/// The serial queue owns discovery, blocking HID calls, value callbacks and the cache.
/// Only immutable row snapshots cross to the main actor.
private final class ClassicHIDReader: @unchecked Sendable {
    private static let cacheKey = "ClassicBluetoothHIDBatteryCache"
    private let queue = DispatchQueue(label: "app.batteryharbor.classic-hid", qos: .utility)
    private let deliver: @MainActor @Sendable (ClassicHIDReader, [UIDevice]) -> Void
    private var cache: [String: [String: Any]] = [:]
    private var connections: [String: Connection] = [:]
    private var discovered: [String: DiscoveredDevice] = [:]

    init(deliver: @escaping @MainActor @Sendable (ClassicHIDReader, [UIDevice]) -> Void) {
        self.deliver = deliver
        if let stored = UserDefaults.standard.dictionary(forKey: Self.cacheKey) as? [String: [String: Any]] {
            cache = stored
        }
    }

    private struct DiscoveredDevice {
        let identity: String
        let device: IOHIDDevice
        let serviceID: UInt64?
        let field: StandardBattery.Field
        let element: IOHIDElement
        let name: String
        let category: String
    }

    private final class Connection {
        private weak var reader: ClassicHIDReader?
        let item: DiscoveredDevice
        private var clock = ClassicHIDSampleClock(openedAt: mach_absolute_time())
        private(set) var sampled = false

        init?(_ item: DiscoveredDevice, reader: ClassicHIDReader) {
            self.item = item
            self.reader = reader
            let device = item.device
            guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { return nil }
            // Input and Feature can share a report ID. Only subscribe to the exact
            // battery element, never to raw keyboard reports or a Feature sibling.
            guard !item.field.isFeature else { return }
            let matching: [String: Any] = [
                kIOHIDElementUsagePageKey: item.field.usagePage,
                kIOHIDElementUsageKey: item.field.usage,
                kIOHIDElementCookieKey: IOHIDElementGetCookie(item.element)
            ]
            IOHIDDeviceSetInputValueMatching(device, matching as CFDictionary)
            IOHIDDeviceRegisterInputValueCallback(device, { context, result, _, value in
                guard result == kIOReturnSuccess, let context else { return }
                let connection = Unmanaged<Connection>.fromOpaque(context).takeUnretainedValue()
                guard let reader = connection.reader, reader.connections[connection.item.identity] === connection,
                      Connection.hasAccess, connection.record(value) else { return }
                reader.publish()
            }, Unmanaged.passUnretained(self).toOpaque())
            IOHIDDeviceSetDispatchQueue(device, reader.queue)
            // Keep the unretained callback context and its device alive until the queue drains.
            IOHIDDeviceSetCancelHandler(device) { [self] in
                IOHIDDeviceClose(self.item.device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
            IOHIDDeviceActivate(device)
        }

        func close() {
            if item.field.isFeature {
                IOHIDDeviceClose(item.device, IOOptionBits(kIOHIDOptionsTypeNone))
            } else {
                IOHIDDeviceCancel(item.device)
            }
        }

        static var hasAccess: Bool {
            IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        }

        func read() {
            // Force an element update for devices that only answer a read. IOKit
            // extracts the field, including the offset in a shared report.
            var value: Unmanaged<IOHIDValue>?
            let status = withUnsafeMutablePointer(to: &value) { slot in
                slot.withMemoryRebound(to: Unmanaged<IOHIDValue>.self, capacity: 1) {
                    IOHIDDeviceGetValueWithOptions(item.device, item.element, $0,
                                                   IOHIDDeviceGetValueOptions.withUpdate.rawValue)
                }
            }
            guard status == kIOReturnSuccess, let value, Self.hasAccess else { return }
            _ = record(value.takeUnretainedValue())
        }

        private func record(_ value: IOHIDValue) -> Bool {
            guard let reader, IOHIDValueGetElement(value) === item.element,
                  let percent = StandardBattery.percent(raw: IOHIDValueGetIntegerValue(value),
                                                         logicalMin: item.field.logicalMin,
                                                         logicalMax: item.field.logicalMax),
                  clock.accept(IOHIDValueGetTimeStamp(value)) else { return false }
            sampled = true
            reader.recordReading(percent: percent, name: item.name, category: item.category, for: item.identity)
            return true
        }
    }

    func stop() {
        queue.async {
            for connection in self.connections.values { connection.close() }
            self.connections.removeAll()
            self.discovered.removeAll()
        }
    }

    func refresh() {
        queue.async { self.scan() }
    }

    private func scan() {
        discovered = Self.enumerateClassicBluetoothHIDDevices()
        let granted = Connection.hasAccess
        for (identity, connection) in connections {
            // A new manager can wrap the same registry service in a different object.
            // A reconnect, in contrast, must start with no current sample.
            guard granted, let live = discovered[identity], live.field == connection.item.field,
                  let serviceID = live.serviceID, serviceID == connection.item.serviceID else {
                connection.close()
                connections.removeValue(forKey: identity)
                continue
            }
        }

        if granted {
            for (identity, item) in discovered {
                guard Connection.hasAccess else { break }
                if connections[identity] == nil {
                    connections[identity] = Connection(item, reader: self)
                }
                connections[identity]?.read()
            }
        }
        publish()
    }

    private func recordReading(percent: Int, name: String, category: String, for identity: String) {
        var entry = cache[identity] ?? [:]
        entry["name"] = name
        entry["category"] = category
        entry["percent"] = percent
        entry["updated"] = Date().timeIntervalSince1970
        cache[identity] = entry
        UserDefaults.standard.set(cache, forKey: Self.cacheKey)
    }

    private func publish() {
        let now = Date()
        let granted = Connection.hasAccess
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

            let isFresh = ClassicHIDSampleClock.isFresh(granted: granted,
                sampled: connected && connections[identity]?.sampled == true, updated: updated, now: now)

            let status: String
            if connected {
                if !granted {
                    status = "需要输入监控以读取经典蓝牙电量"
                } else if isFresh {
                    status = "已连接 · 经典蓝牙 HID"
                } else if validPercent != nil {
                    status = "已连接 · 等待上报（上次电量）"
                } else {
                    status = "已连接 · 等待设备上报电量"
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
                classicHIDAccess: granted
            ))
        }

        rows.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        DispatchQueue.main.async { [rows] in self.deliver(self, rows) }
    }

    private static func enumerateClassicBluetoothHIDDevices() -> [String: DiscoveredDevice] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
        IOHIDManagerSetDeviceMatching(manager, [kIOHIDTransportKey: "Bluetooth"] as CFDictionary)
        guard let rawDevices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return [:] }

        var byID: [String: DiscoveredDevice] = [:]
        for device in rawDevices {
            guard (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) == "Bluetooth" else {
                continue
            }
            guard let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, !AppleDeviceClassifier.isPersonalDeviceName(name) else {
                continue
            }
            guard let (field, matchingElement) = batteryElement(of: device) else { continue }
            let service = IOHIDDeviceGetService(device)
            var registryID: UInt64 = 0
            let serviceID = service != 0 && IORegistryEntryGetRegistryEntryID(service, &registryID) == kIOReturnSuccess
                ? registryID : nil

            // Avoid putting a Bluetooth address or serial into preferences and notification IDs.
            let identifiers = [kIOHIDPhysicalDeviceUniqueIDKey, kIOHIDSerialNumberKey].compactMap { key in
                (IOHIDDeviceGetProperty(device, key as CFString) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            let key = identifiers.first { !$0.isEmpty } ?? AppleDeviceClassifier.normalizedName(name)
            let identity = "bthid:" + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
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
                serviceID: serviceID,
                field: field,
                element: matchingElement,
                name: name,
                category: category
            )
        }
        return byID
    }

    private static func batteryElement(of device: IOHIDDevice) -> (StandardBattery.Field, IOHIDElement)? {
        guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] else { return nil }
        var candidate: (StandardBattery.Field, IOHIDElement)?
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
            guard let page = UInt16(exactly: IOHIDElementGetUsagePage(element)),
                  let usage = UInt16(exactly: IOHIDElementGetUsage(element)),
                  StandardBattery.label(page: page, usage: usage) != nil,
                  let reportID = UInt8(exactly: IOHIDElementGetReportID(element)) else { continue }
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
            guard let field = StandardBattery.inputOrFeatureField(from: [info]) else { continue }
            guard candidate == nil else { return nil }
            candidate = (field, element)
        }
        return candidate
    }
}
