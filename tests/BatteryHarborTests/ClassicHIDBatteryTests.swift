import XCTest
@testable import BatteryHarbor
@testable import BatteryHarborCore

@MainActor
final class ClassicHIDBatteryTests: XCTestCase {
    private func row(_ id: String, connected: Bool = true, fresh: Bool = true, percent: Int? = 75) -> UIDevice {
        UIDevice(id: id, kind: .bluetooth, name: "Keychron K2", category: "Keyboard", status: "",
                 percent: percent, charging: nil, full: nil, fresh: fresh, connected: connected, mapped: false,
                 selectable: false, updated: Date(), brightness: nil, volume: nil, brightnessEnabled: false,
                 volumeEnabled: false, scanning: false, classicHIDAccess: id.hasPrefix("bthid:") ? true : nil)
    }

    func testDisconnectedHIDCacheCannotHideLiveBLEWaitingForAReading() {
        let ble = row("bt:paired", fresh: false, percent: nil)
        let old = row("bthid:previous", connected: false, fresh: false)
        let merged = DeviceStore.mergeBluetoothDevices(ble: [ble], system: [], classicHID: [old])
        XCTAssertEqual(merged.filter(\.isLive).map(\.id), [ble.id])
    }

    func testHIDFallbackKeepsExistingBLENameAndDeletionKey() {
        let ble = row("bt:paired", fresh: false)
        let hid = row("bthid:keyboard")
        let merged = DeviceStore.mergeBluetoothDevices(ble: [ble], system: [], classicHID: [hid])
        XCTAssertEqual(merged.map(\.id), [ble.id])
        XCTAssertEqual(merged.first?.currentBatteryPercent, 75)
        XCTAssertEqual(merged.first?.classicHIDAccess, true)
    }

    func testDifferentLiveHIDIdentitiesWithSameNameAreBothVisible() {
        let first = row("bthid:first")
        let second = row("bthid:second", percent: 12)
        for input in [[first, second], [second, first]] {
            let merged = DeviceStore.mergeBluetoothDevices(ble: [], system: [], classicHID: input)
            XCTAssertEqual(Set(merged.map(\.id)), [first.id, second.id])
        }
    }

    func testCurrentPrimaryReadingsWinAndAmbiguousNamesStaySeparate() {
        let ble = row("bt:paired")
        let hid = row("bthid:keyboard", percent: 12)
        XCTAssertEqual(DeviceStore.mergeBluetoothDevices(ble: [ble], system: [], classicHID: [hid]), [ble])
        let system = row("apple:keyboard")
        XCTAssertEqual(DeviceStore.mergeBluetoothDevices(ble: [], system: [system], classicHID: [hid]), [system])

        let another = row("bt:another", fresh: false)
        XCTAssertEqual(DeviceStore.mergeBluetoothDevices(ble: [ble, another], system: [], classicHID: [hid]),
                       [ble, another, hid])
        var personal = hid
        personal.name = "iPhone"
        XCTAssertTrue(DeviceStore.mergeBluetoothDevices(ble: [], system: [], classicHID: [personal]).isEmpty)
    }

    func testRepeatedOldInputAndReconnectCannotRenewCachedSample() {
        var clock = ClassicHIDSampleClock(openedAt: 100)
        XCTAssertFalse(clock.accept(0))
        XCTAssertFalse(clock.accept(99))
        XCTAssertTrue(clock.accept(105))
        XCTAssertFalse(clock.accept(105))
        XCTAssertFalse(clock.accept(104))
        XCTAssertTrue(clock.accept(106))
        var afterReconnect = ClassicHIDSampleClock(openedAt: 120)
        XCTAssertFalse(afterReconnect.accept(106))
        XCTAssertTrue(afterReconnect.accept(121))
    }

    func testFreshnessRequiresCurrentGrantConnectionAndRecentSample() {
        let now = Date(timeIntervalSince1970: 5_000)
        func fresh(granted: Bool = true, sampled: Bool = true, age: TimeInterval = 1) -> Bool {
            ClassicHIDSampleClock.isFresh(granted: granted, sampled: sampled,
                                           updated: now.addingTimeInterval(-age), now: now)
        }
        XCTAssertTrue(fresh())
        XCTAssertFalse(fresh(granted: false))
        XCTAssertFalse(fresh(sampled: false))
        XCTAssertFalse(fresh(age: -1))
        XCTAssertFalse(fresh(age: BluetoothBattery.staleAfter + 1))
    }

    func testInputMonitoringHintOnlyForConnectedHIDWithoutAccess() {
        let store = DeviceStore(demo: .noDevices)
        var hid = row("bthid:keyboard", fresh: false, percent: 8)
        hid.classicHIDAccess = false
        store.bluetooth = [hid]
        XCTAssertTrue(PanelMetrics(store: store).needsReadAuthorization)
        XCTAssertEqual(DeviceOrder.offlineState(hid)?.status, "需要输入监控")
        XCTAssertNil(store.batteryCoverage.average)
        hid.connected = false
        store.bluetooth = [hid]
        XCTAssertFalse(PanelMetrics(store: store).needsReadAuthorization)
        store.bluetooth = [row("bt:keyboard")]
        XCTAssertFalse(PanelMetrics(store: store).needsReadAuthorization)
    }
}
