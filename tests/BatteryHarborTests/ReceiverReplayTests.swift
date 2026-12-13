import Foundation
import IOKit.hid
import XCTest
@testable import BatteryHarborCore

final class ReceiverReplayTests: XCTestCase {
    private func standardDescriptor(reportID: UInt8 = 0x0b, logicalMax: UInt8 = 100,
                                    featureFlags: UInt8 = 0x02, extraFeature: Bool = false,
                                    page: UInt8 = 0x06, usage: UInt8 = 0x20) -> Data {
        // Vendor application collection (0xff00/1), then a standard battery field within it.
        var descriptor: [UInt8] = [0x06, 0x00, 0xff, 0x09, 0x01, 0xa1, 0x01, 0x06, page, 0x00]
        if reportID != 0 { descriptor += [0x85, reportID] }
        descriptor += [0x75, 8, 0x95, 1, 0x15, 0, 0x26, logicalMax, 0, 0x09, usage, 0xb1, featureFlags]
        if extraFeature { descriptor += [0xb1, 0x01] }  // a second constant byte in the same report
        return Data(descriptor + [0xc0])
    }

    /// The element tree macOS would report for `standardDescriptor`. The reader uses elements
    /// rather than parsing the descriptor, so fixtures must carry both.
    private func standardElements(reportID: UInt8 = 0x0b, logicalMin: Int = 0, logicalMax: Int = 100,
                                  page: UInt16 = 0x06, usage: UInt16 = 0x20) -> [HIDElementInfo] {
        [HIDElementInfo(usagePage: page, usage: usage, reportID: reportID,
                        logicalMinimum: logicalMin, logicalMaximum: logicalMax)]
    }

    private func endpoint(descriptor: Data, channel: ReplayReceiverChannel,
                          elements: [HIDElementInfo]? = nil) -> ReceiverEndpoint {
        ReceiverEndpoint(info: HIDDeviceInfo(vendorID: 0x1234, productID: 0x5678, product: "Fixture dongle",
                                            usagePage: 0xff00, usage: 1, locationID: 10,
                                            reportDescriptor: descriptor,
                                            batteryElements: elements ?? standardElements()),
                         makeChannel: { channel })
    }

    private func engine(for receiver: ReceiverEndpoint, clock: ReplayReceiverClock) -> BatteryEngine {
        makeReplayEngine(source: ReceiverSource(enumerate: { [receiver] }, inputAccess: { kIOHIDAccessTypeGranted }),
                         clock: clock.receiverClock)
    }

    func testStandardHIDMatchesAndReadsWithoutWritingAReport() throws {
        let clock = ReplayReceiverClock()
        let channel = ReplayReceiverChannel()
        channel.featureReadResponse = { _, _ in Data([0x0b, 73]) }
        let receiver = endpoint(descriptor: standardDescriptor(), channel: channel)
        XCTAssertEqual(ReceiverTable.kind(for: receiver.info), .standardHID)
        let engine = engine(for: receiver, clock: clock)

        engine.pollOnce()

        let sample = try XCTUnwrap(engine.snapshot.first?.sample)
        XCTAssertEqual(sample.percent, 73)
        XCTAssertEqual(sample.updated, clock.date)
        XCTAssertEqual(channel.operations, [.getFeature(0x0b, 2)])
    }

    func testInvalidStandardRepliesKeepTheLastGoodSample() throws {
        let clock = ReplayReceiverClock()
        let channel = ReplayReceiverChannel()
        var report: Data? = Data([0x0b, 73])
        channel.featureReadResponse = { _, _ in report }
        let engine = engine(for: endpoint(descriptor: standardDescriptor(), channel: channel), clock: clock)
        engine.pollOnce()
        let row = try XCTUnwrap(engine.snapshot.first)
        let cached = try XCTUnwrap(row.sample)

        let badReports: [Data?] = [nil, Data([0x0b]), Data([0x0a, 60]), Data([0x0b, 101]), Data([0x0b, 60, 0])]
        for badReport in badReports {
            report = badReport
            clock.advance(1)
            engine.refresh(identity: row.id)
            engine.pollOnce()
            XCTAssertEqual(engine.snapshot.first?.sample, cached)
        }
        XCTAssertEqual(channel.operations, Array(repeating: .getFeature(0x0b, 2), count: 1 + badReports.count))
    }

    func testReplayRestoresCachedReadingFromAnIsolatedStore() throws {
        let clock = ReplayReceiverClock()
        let defaults = MemoryPreferenceValues()
        let channel = ReplayReceiverChannel()
        channel.featureReadResponse = { _, _ in Data([0x0b, 73]) }
        let receiver = endpoint(descriptor: standardDescriptor(), channel: channel)
        let source = ReceiverSource(enumerate: { [receiver] }, inputAccess: { kIOHIDAccessTypeGranted })
        let first = makeReplayEngine(source: source, defaults: defaults, clock: clock.receiverClock)
        first.pollOnce()
        let cached = try XCTUnwrap(first.snapshot.first?.sample)

        clock.advance(60)
        channel.featureReadResponse = { _, _ in nil }
        let restarted = makeReplayEngine(source: source, defaults: defaults, clock: clock.receiverClock)
        restarted.pollOnce()

        XCTAssertEqual(restarted.snapshot.first?.id, first.snapshot.first?.id)
        XCTAssertEqual(restarted.snapshot.first?.sample, cached)
    }

    func testFirstTimeoutDoesNotInventAReading() {
        let channel = ReplayReceiverChannel()
        channel.featureReadResponse = { _, _ in nil }
        let engine = engine(for: endpoint(descriptor: standardDescriptor(), channel: channel), clock: ReplayReceiverClock())

        engine.pollOnce()

        XCTAssertNil(engine.snapshot.first?.sample)
        XCTAssertTrue(engine.snapshot.first?.status.contains("标准 HID 电量字段暂无可读值") == true)
        XCTAssertEqual(channel.operations, [.getFeature(0x0b, 2)])
    }

    func testUnnumberedReportScalesAgainstTheDeclaredMaximum() {
        let channel = ReplayReceiverChannel()
        channel.featureReadResponse = { _, _ in Data([100]) }
        let receiver = endpoint(descriptor: standardDescriptor(reportID: 0, logicalMax: 200),
                                channel: channel,
                                elements: standardElements(reportID: 0, logicalMax: 200))
        let engine = engine(for: receiver, clock: ReplayReceiverClock())

        engine.pollOnce()

        XCTAssertEqual(engine.snapshot.first?.sample?.percent, 50)
        XCTAssertEqual(channel.operations, [.getFeature(0, 1)])
    }

    func testRelativeStateOfChargeIsARecognizedPercentUsage() {
        let field = StandardBattery.field(from: standardElements(page: 0x85, usage: 0x64))
        XCTAssertEqual(field?.label, "Relative State of Charge")
    }

    func testVendorProtocolWinsOnTheSamePhysicalReceiverInEitherOrder() {
        for fallbackFirst in [true, false] {
            let vendor = ReplayReceiverChannel()
            vendor.outputResponse = { _, _, _ in nil }
            let standard = ReplayReceiverChannel()
            let vendorInfo = HIDDeviceInfo(vendorID: 0x36b0, productID: 0x3002, product: "Fixture dongle",
                                           usagePage: 0xff60, usage: 0x61, locationID: 10, interfaceNumber: 2)
            var standardInfo = vendorInfo
            standardInfo.usagePage = 0xff00
            standardInfo.usage = 1
            standardInfo.interfaceNumber = 1
            standardInfo.reportDescriptor = standardDescriptor()
            standardInfo.batteryElements = standardElements()
            XCTAssertEqual(ReceiverTable.kind(for: vendorInfo), .pmo)
            XCTAssertEqual(ReceiverTable.kind(for: standardInfo), .standardHID)
            let first = ReceiverEndpoint(info: vendorInfo, makeChannel: { vendor })
            let second = ReceiverEndpoint(info: standardInfo, makeChannel: { standard })
            let receivers = fallbackFirst ? [second, first] : [first, second]
            let source = ReceiverSource(enumerate: { receivers }, inputAccess: { kIOHIDAccessTypeGranted })
            let engine = makeReplayEngine(source: source, clock: ReplayReceiverClock().receiverClock)

            engine.pollOnce()

            XCTAssertEqual(vendor.openCount, 1)
            XCTAssertEqual(vendor.operations.count, 3, "PMO sends start, battery and stop")
            XCTAssertEqual(standard.openCount, 0)
            XCTAssertEqual(engine.snapshot.count, 1)
        }
    }

    func testUnrecognizedReceiverRemainsPresentAfterAnotherReceiverReads() throws {
        let supportedChannel = ReplayReceiverChannel()
        supportedChannel.featureReadResponse = { _, _ in Data([0x0b, 73]) }
        let supported = endpoint(descriptor: standardDescriptor(), channel: supportedChannel)
        var unknownInfo = supported.info
        unknownInfo.locationID += 1
        unknownInfo.reportDescriptor = standardDescriptor(extraFeature: true)
        // A second constant byte shares the report, so no single element holds the level.
        unknownInfo.batteryElements = []
        let unknownChannel = ReplayReceiverChannel()
        let unknown = ReceiverEndpoint(info: unknownInfo, makeChannel: { unknownChannel })
        let source = ReceiverSource(enumerate: { [supported, unknown] }, inputAccess: { kIOHIDAccessTypeGranted })
        let engine = makeReplayEngine(source: source, clock: ReplayReceiverClock().receiverClock)

        engine.pollOnce()

        let row = try XCTUnwrap(engine.snapshot.first { $0.physical == unknownInfo.physicalID })
        XCTAssertTrue(row.connected)
        XCTAssertFalse(row.selectable)
        XCTAssertNil(row.sample)
        XCTAssertEqual(unknownChannel.openCount, 0)
    }

    func testUnsupportedLayoutsNeverOpenAChannel() {
        var mixedReportIDs = standardDescriptor(reportID: 0)
        mixedReportIDs.removeLast()
        mixedReportIDs.append(contentsOf: [0x85, 0x02, 0x91, 0x01, 0xc0])  // numbered Output after an unnumbered Feature
        let descriptors = [
            standardDescriptor(extraFeature: true),
            standardDescriptor(featureFlags: 0x03),
            Data(standardDescriptor().dropLast()),     // missing End Collection
            mixedReportIDs,
            standardDescriptor(page: 0x85, usage: 0x66),  // Remaining Capacity, not a percentage
            standardDescriptor(page: 0x85, usage: 0x01),  // SMB Battery Mode, not a reading
        ]
        for descriptor in descriptors {
            let channel = ReplayReceiverChannel()
            let receiver = endpoint(descriptor: descriptor, channel: channel, elements: [])
            XCTAssertEqual(ReceiverTable.kind(for: receiver.info), .none)

            let engine = engine(for: receiver, clock: ReplayReceiverClock())
            engine.pollOnce()

            XCTAssertEqual(engine.snapshot.first?.selectable, false)
            XCTAssertNil(engine.snapshot.first?.sample)
            XCTAssertEqual(channel.openCount, 0)
            XCTAssertTrue(channel.operations.isEmpty)
        }
    }

    private func razerEndpoint(channel: ReplayReceiverChannel) -> ReceiverEndpoint {
        let info = HIDDeviceInfo(vendorID: 0x1532, productID: 0x00a6, product: "Razer Viper V2 Pro",
                               usagePage: 0x0001, usage: 2, locationID: 51445760, interfaceNumber: 0)
        return ReceiverEndpoint(info: info, makeChannel: { channel })
    }

    private func razerReply(transaction: UInt8 = 0x1f, command: UInt8, status: UInt8 = 0x02, value: UInt8 = 0) -> Data {
        var bytes = [UInt8](Razer.query(transaction: transaction, command: command)!)
        bytes[0] = status
        bytes[9] = value
        bytes[88] = 0
        for index in 2..<88 { bytes[88] ^= bytes[index] }
        return Data(bytes)
    }

    func testRazerUsesFeatureReportsForBatteryAndCharging() throws {
        let channel = ReplayReceiverChannel()
        channel.featureQueryResponse = { _, query in
            switch query[7] {
            case 0x80: return self.razerReply(command: 0x80, value: 0xab)
            case 0x84: return self.razerReply(command: 0x84, value: 1)
            default: return nil
            }
        }
        let engine = engine(for: razerEndpoint(channel: channel), clock: ReplayReceiverClock())

        engine.pollOnce()

        let sample = try XCTUnwrap(engine.snapshot.first?.sample)
        XCTAssertEqual(sample.percent, 67)
        XCTAssertEqual(sample.charging, true)
        XCTAssertEqual(channel.operations.count, 2)
    }

    func testRazerRetriesBusyFeatureReplyAndKeepsLevelWhenChargeQueryFails() throws {
        let channel = ReplayReceiverChannel()
        var levelCalls = 0
        channel.featureQueryResponse = { _, query in
            switch query[7] {
            case 0x80:
                levelCalls += 1
                if levelCalls == 1 { return self.razerReply(command: 0x80, status: 0x01, value: 0) }
                return self.razerReply(command: 0x80, status: 0x02, value: 255)
            case 0x84:
                return nil
            default:
                return nil
            }
        }
        let engine = engine(for: razerEndpoint(channel: channel), clock: ReplayReceiverClock())

        engine.pollOnce()

        let sample = try XCTUnwrap(engine.snapshot.first?.sample)
        XCTAssertEqual(levelCalls, 2)
        XCTAssertEqual(sample.percent, 100)
        XCTAssertNil(sample.charging)
    }
}
