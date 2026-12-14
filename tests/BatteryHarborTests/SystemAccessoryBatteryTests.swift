import XCTest
@testable import BatteryHarbor
@testable import BatteryHarborCore

@MainActor
final class SystemAccessoryBatteryTests: XCTestCase {
    private let mc2 = "Baseus Bowie MC2"
    private let headset = ["device_minorType": "Headset", "device_address": "02:00:00:00:00:01"]

    func testIssue5ReadsConnectedHeadsetAndDropsFallbackOnDisconnect() throws {
        let reading = try XCTUnwrap(SystemAccessoryBattery(powerRecord(name: " BASEUS  Bowie MC2 ")))
        let connected = try profiler(connected: [[mc2: headset]])
        let disconnected = try profiler(disconnected: [[mc2: headset]])

        let first = try XCTUnwrap(AppleBatteryScanner.parseSnapshot(connected) { [reading] }.devices.first)
        XCTAssertEqual(first.name, mc2)
        XCTAssertEqual(first.category, "Headset")
        XCTAssertEqual(first.currentBatteryPercent, 90)
        XCTAssertNil(first.charging)
        XCTAssertNil(first.earbuds)
        XCTAssertTrue(first.viaAccessoryPower)
        XCTAssertFalse(first.runtimeEligible)

        let offline = AppleBatteryScanner.parseSnapshot(disconnected) {
            XCTFail("A disconnected headset must not consult accessory power")
            return [reading]
        }
        XCTAssertTrue(offline.devices.isEmpty)
        let reconnected = AppleBatteryScanner.parseSnapshot(connected) { [reading] }
        XCTAssertEqual(reconnected.devices.map(\.id), [first.id])
        XCTAssertEqual(reconnected.devices.first?.currentBatteryPercent, 90)
    }

    func testProfilerLevelsWinWithoutReadingAccessoryPower() throws {
        let data = try profiler(connected: [
            [mc2: headset.merging(["device_batteryLevelMain": "73%"], uniquingKeysWith: { _, new in new })],
            ["AirPods Pro": ["device_minorType": "Headphones", "device_batteryLevelLeft": "81%"]],
        ])
        let snapshot = AppleBatteryScanner.parseSnapshot(data) {
            XCTFail("The profiler already supplied a level")
            return []
        }
        XCTAssertEqual(snapshot.devices.first { $0.name == mc2 }?.currentBatteryPercent, 73)
        XCTAssertEqual(snapshot.devices.first { $0.name == "AirPods Pro" }?.earbuds?.left, 81)
    }

    func testFallbackRejectsAmbiguousNamesAndConflictingMACAddresses() throws {
        let matching = try XCTUnwrap(SystemAccessoryBattery(powerRecord(extra: ["Accessory Identifier": "02-00-00-00-00-01"])))
        let other = try XCTUnwrap(SystemAccessoryBattery(powerRecord(extra: ["Accessory Identifier": "02-00-00-00-00-02"])))
        let invalid = try XCTUnwrap(SystemAccessoryBattery(powerRecord(extra: ["Current Capacity": -1])))
        let connected = try profiler(connected: [[mc2: headset]])
        let duplicate = try profiler(connected: [[mc2: headset], [mc2: ["device_minorType": "Headset"]]])

        XCTAssertEqual(AppleBatteryScanner.parseSnapshot(connected) { [matching] }.devices.first?.currentBatteryPercent, 90)
        XCTAssertTrue(AppleBatteryScanner.parseSnapshot(connected) { [other] }.devices.isEmpty)
        XCTAssertTrue(AppleBatteryScanner.parseSnapshot(connected) { [matching, invalid] }.devices.isEmpty)
        XCTAssertTrue(AppleBatteryScanner.parseSnapshot(duplicate) { [matching] }.devices.isEmpty)
    }

    func testPowerRecordsValidateCapacityAndExcludeAbsentOrUSBAccessories() {
        XCTAssertEqual(SystemAccessoryBattery(powerRecord(extra: ["Current Capacity": 179, "Max Capacity": 200]))?.percent, 89)
        XCTAssertEqual(SystemAccessoryBattery(powerRecord(extra: ["Current Capacity": 0]))?.percent, 0)
        XCTAssertNil(SystemAccessoryBattery(powerRecord(extra: ["Current Capacity": 101]))?.percent)
        XCTAssertNil(SystemAccessoryBattery(powerRecord(extra: ["Current Capacity": true]))?.percent)
        XCTAssertNil(SystemAccessoryBattery(powerRecord(extra: ["Max Capacity": 0]))?.percent)
        XCTAssertNil(SystemAccessoryBattery(powerRecord(extra: ["Transport Type": "USB"])))
        XCTAssertNil(SystemAccessoryBattery(powerRecord(extra: ["Is Present": false])))
        XCTAssertNil(SystemAccessoryBattery(powerRecord(extra: ["Type": "InternalBattery"])))
    }

    func testFallbackPreservesTheBLEIdentityAndNeverOverwritesALiveBLERow() throws {
        let reading = try XCTUnwrap(SystemAccessoryBattery(powerRecord()))
        let connected = try profiler(connected: [[mc2: headset]])
        let fallback = AppleBatteryScanner.parseSnapshot(connected) { [reading] }.devices
        var ble = try XCTUnwrap(fallback.first)
        ble.id = "bt:existing-headset"
        ble.viaAccessoryPower = false
        ble.percent = 72
        XCTAssertEqual(DeviceStore.mergeBluetoothDevices(ble: [ble], system: fallback), [ble])

        ble.fresh = false
        let combined = DeviceStore.mergeBluetoothDevices(ble: [ble], system: fallback)
        XCTAssertEqual(combined.map(\.id), [ble.id])
        XCTAssertEqual(combined.first?.currentBatteryPercent, 90)
        XCTAssertTrue(combined.first?.viaAccessoryPower == true)

        var another = ble
        another.id = "bt:other-headset"
        XCTAssertEqual(DeviceStore.mergeBluetoothDevices(ble: [ble, another], system: fallback), [ble, another])

        let keychron = UIDevice(
            id: "bthid:keychron k2",
            kind: .bluetooth,
            name: "Keychron K2",
            category: "Keyboard",
            status: "已连接 · 经典蓝牙 HID",
            percent: 75,
            charging: nil,
            full: nil,
            fresh: true,
            connected: true,
            mapped: false,
            selectable: false,
            updated: Date(),
            brightness: nil,
            volume: nil,
            brightnessEnabled: false,
            volumeEnabled: false,
            scanning: false
        )
        let merged = DeviceStore.mergeBluetoothDevices(ble: [ble], system: [], classicHID: [keychron])
        XCTAssertEqual(merged.map(\.id), [ble.id, keychron.id])
    }

    func testOnlyAnAdvertisementWithCurrentLevelsReplacesAccessoryPower() throws {
        let name = "AirPods Pro"
        let reading = try XCTUnwrap(SystemAccessoryBattery(powerRecord(name: name)))
        let data = try profiler(connected: [[name: headset]])
        let now = Date()
        let snapshot = AppleBatteryScanner.parseSnapshot(data, at: now) { [reading] }
        let state = AirPodsAdvertisementState(left: .init(percentage: 68, charging: false), right: .absent,
                                              caseLevel: .absent, lidOpen: true)
        let empty = AirPodsAdvertisementState(left: .absent, right: .absent, caseLevel: .absent, lidOpen: true)
        let key = "airpods pro"
        let old = AirPodsAdvertisementReading(displayName: name, state: state, lastSeen: now.addingTimeInterval(-901))
        let noLevel = AirPodsAdvertisementReading(displayName: name, state: empty, lastSeen: now)
        for advertisement in [old, noLevel] {
            let row = AppleBatteryScanner.merge(snapshot, advertisements: [key: advertisement], at: now).first
            XCTAssertEqual(row?.currentBatteryPercent, 90)
            XCTAssertTrue(row?.viaAccessoryPower == true)
        }

        let current = AirPodsAdvertisementReading(displayName: name, state: state, lastSeen: now)
        let row = AppleBatteryScanner.merge(snapshot, advertisements: [key: current], at: now).first
        XCTAssertEqual(row?.currentBatteryPercent, 68)
        XCTAssertFalse(row?.viaAccessoryPower == true)
    }

    private func profiler(connected: [[String: [String: String]]] = [],
                          disconnected: [[String: [String: String]]] = []) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "SPBluetoothDataType": [["device_connected": connected, "device_not_connected": disconnected]],
        ])
    }

    private func powerRecord(name: String? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        ["Name": name ?? mc2, "Type": "Accessory Source", "Current Capacity": 90, "Max Capacity": 100]
            .merging(extra, uniquingKeysWith: { _, new in new })
    }
}
