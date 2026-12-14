import XCTest
@testable import BatteryHarborCore

final class ProtocolTests: XCTestCase {
    private func expect(_ condition: Bool, _ name: String) {
        XCTAssertTrue(condition, name)
    }

    func testAulaF75() {
        let query = AulaF75.query()
        expect(query.count == 19 && query[0] == 0x4a && query[18] == 0x5d, "F75 read-only battery request")

        // Captured F75 reply from the sanshoku spec: 97 percent on battery.
        var reply: [UInt8] = [0x13, 0x4a, 1, 0, 2, 0x61, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xc2]
        expect(AulaF75.decode(Data(reply), reportID: 0x13)?.percent == 97, "F75 captured battery reply")
        expect(AulaF75.decode(Data(reply.dropFirst()), reportID: 0x13)?.percent == 97, "F75 report ID excluded")

        reply[1] = 0xca; reply[19] = 0x42
        expect(AulaF75.decode(Data(reply), reportID: 0x13) != nil, "F75 high-bit command echo")

        reply[1] = 0x4a; reply[5] = 100; reply[6] = 0x10; reply[19] = 0xd4
        let cable = AulaF75.decode(Data(reply), reportID: 0x13)
        expect(cable?.percent == nil && cable?.charging == true, "F75 cable placeholder 100 is never a percentage")

        reply[19] += 1
        expect(AulaF75.decode(Data(reply), reportID: 0x13) == nil, "F75 corrupt checksum rejected")
        expect(AulaF75.decode(Data(reply.prefix(6)), reportID: 0x13) == nil, "F75 short report rejected")
        expect(AulaF75.decode(Data(reply), reportID: 0x10) == nil, "F75 wrong report ID rejected")

        reply[5] = 0; reply[6] = 1; reply[19] = 0x61
        expect(AulaF75.decode(Data(reply), reportID: 0x13) == nil, "F75 unavailable zero rejected")
        reply[5] = 97; reply[6] = 2; reply[19] = 0xc3
        expect(AulaF75.decode(Data(reply), reportID: 0x13) == nil, "F75 unknown power state rejected")
    }

    func testAulaSC580() {
        let query = AulaSC580.query(sequence: 42)
        expect(query.count == 33 && query[0] == 0x0f && query[1] == 1 && query[2] == 0x30
               && query[4] == 42 && query[5] == 1 && query[6] == 0, "SC580 official read-only getter framing")

        var reply = [UInt8](query)
        reply.replaceSubrange(7..<11, with: Array("M137".utf8))
        reply[18] = 83
        expect(AulaSC580.decode(Data(reply), sequence: 42)?.percent == 83, "SC580 percentage offset")
        reply[19] = 1
        expect(AulaSC580.decode(Data(reply), sequence: 42)?.charging == true, "SC580 charging offset")
        expect(AulaSC580.decode(Data(reply), sequence: 41) == nil, "SC580 stale sequence rejected")
        reply[3] = 1
        expect(AulaSC580.decode(Data(reply), sequence: 42) == nil, "SC580 busy response rejected")
        reply[3] = 0
        reply[7] = UInt8(ascii: "X")
        expect(AulaSC580.decode(Data(reply), sequence: 42) == nil, "SC580 wrong model rejected")
        reply[7] = UInt8(ascii: "M")
        reply[18] = 255
        expect(AulaSC580.decode(Data(reply), sequence: 42) == nil, "SC580 invalid level rejected")
        reply[18] = 83; reply[19] = 2
        expect(AulaSC580.decode(Data(reply), sequence: 42) == nil, "SC580 unknown charge state rejected")
        expect(AulaSC580.decode(Data(reply.prefix(20)), sequence: 42) == nil, "SC580 short report rejected")
    }

    func testPMO80Battery() {
        let start = PMO.query(0x10)
        expect(start.count == 32 && start[0] == 0xaa && start[1] == 0x10 && start[4] == 24,
               "PMO start frame")
        let query = PMO.query(0x30)
        expect(query.count == 32 && query[0] == 0xaa && query[1] == 0x30 && query[4] == 24,
               "PMO battery frame")

        var reply: [UInt8] = [0xaa, 0x30, 0, 0, 24, 0, 0, 0x55, 90, 0]
        reply += [UInt8](repeating: 0, count: 32 - reply.count)
        let decoded = PMO.decode(Data(reply))
        expect(decoded?.percent == 90 && decoded?.charging == false, "PMO valid battery reply")
        expect(PMO.decode(Data([0x3f] + reply))?.percent == 90, "PMO report ID prefix accepted")

        reply[8] = 101
        expect(PMO.decode(Data(reply)) == nil, "PMO invalid level rejected")
        reply[8] = 90; reply[9] = 2
        expect(PMO.decode(Data(reply)) == nil, "PMO invalid charge state rejected")
        reply[9] = 0; reply[7] = 0x0f
        expect(PMO.decode(Data(reply)) == nil, "PMO failure status rejected")
        expect(PMO.decode(Data(reply.prefix(8))) == nil, "PMO short report rejected")
        reply[7] = 0x55
        expect(PMO.decode(Data([0xaa, 0x31] + reply.dropFirst(2))) == nil, "PMO wrong command rejected")
    }

    func testHIDDescriptorMatcher() {
        let descriptor = Data([0x85, 0x13, 0x75, 8, 0x95, 19, 0x81, 2, 0x91, 2])
        expect(HIDReportMatcher.matches(descriptor, reportID: 0x13, mainTag: 9, payloadLength: 19)
               && HIDReportMatcher.matches(descriptor, reportID: 0x13, mainTag: 8, payloadLength: 19),
               "HID declared input and output sizes")
        expect(!HIDReportMatcher.matches(descriptor, reportID: 0x0f, mainTag: 11, payloadLength: 32), "HID wrong report excluded")
        expect(!HIDReportMatcher.matches(Data(descriptor.prefix(9)), reportID: 0x13, mainTag: 9, payloadLength: 19),
               "HID truncated descriptor excluded")
    }

    func testQHW() {
        let query = QHW.query(sequence: 201)
        expect(query.count == 8 && query[7] == 199, "QHW request framing and checksum")

        var response: [UInt8] = [0x4d, 1, 3, 2, 4, 9, 0, 201, 0, 92, 0]
        for index in 2..<10 { response[10] ^= response[index] }
        let report = Data(response)
        let decoded = QHW.decode(report, reportID: 0x4d, sequence: 201)
        expect(decoded?.percent == 92 && decoded?.charging == false, "valid QHW battery")
        expect(QHW.decode(report, reportID: 0x4d, sequence: 200) == nil, "reject unrelated sequence")
        response[10] ^= 1
        expect(QHW.decode(Data(response), reportID: 0x4d, sequence: 201) == nil, "reject bad checksum")
        expect(QHW.decode(Data(response.prefix(4)), reportID: 0x4d, sequence: 201) == nil, "reject short report")

        response[9] = 101
        response[10] = 0
        for index in 2..<10 { response[10] ^= response[index] }
        expect(QHW.decode(Data(response), reportID: 0x4d, sequence: 201) == nil, "QHW invalid battery rejected")
        expect(QHW.decode(report, reportID: 0x4e, sequence: 201) == nil, "wrong QHW report ID ignored")
    }

    func testLogitechBattery() {
        expect(Logitech.decodeBattery(Data([94, 8, 0]), feature: 0x1004)?.percent == 94, "unified percent")
        expect(Logitech.decodeBattery(Data([94, 8, 1]), feature: 0x1004)?.charging == true, "charging")
        expect(Logitech.decodeBattery(Data([255, 8, 0]), feature: 0x1004) == nil, "reject invalid percent")
        expect(Logitech.decodeBattery(Data([0, 8, 0]), feature: 0x1000) == nil, "legacy unknown is not zero")
        expect(Logitech.decodeBattery(Data([0, 8, 0]), feature: 0x1004) == nil, "discrete-only level is not precise zero")
        expect(Logitech.decodeBattery(Data([40, 8, 4]), feature: 0x1004)?.charging == true, "status 4 is slow charging, not invalid")

        let frame: [UInt8] = [0x11, 1, 6, 0x1d, 94, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let envelope = Logitech.envelope(Data(frame), reportID: 0x11)
        expect(envelope?.slot == 1 && envelope?.feature == 6 && envelope?.function == 0x1d, "HID++ native framing")
        expect(Logitech.envelope(Data(frame.prefix(4)), reportID: 0x11) == nil, "reject incomplete HID++")
    }

    /// Captured from a Lightspeed receiver with an empty slot 1: it answers in about 10 ms with
    /// an error frame. Treating that as a definitive "no device here" is what keeps a due pass
    /// from waiting out three timeouts per slot.
    func testLogitechErrorFrameIsRecognised() {
        let error = Data([0x10, 0x01, 0x8f, 0x00, 0x0d, 0x08, 0x00])
        expect(Logitech.isError(error, slot: 1, subID: Logitech.subID(0)), "captured error frame")
        expect(!Logitech.isError(error, slot: 2, subID: Logitech.subID(0)), "another slot's error is not ours")
        expect(!Logitech.isError(error, slot: 1, subID: Logitech.subID(1)), "another request's error is not ours")

        let answer = Data([0x10, 0x01, 0x00, 0x0d, 0x01, 0x00, 0x00])
        expect(!Logitech.isError(answer, slot: 1, subID: Logitech.subID(0)), "a normal answer is not an error")
        expect(!Logitech.isError(Data([0x10, 0x01]), slot: 1, subID: Logitech.subID(0)), "a short frame is not an error")
    }

    /// Device type 0x0005: unknown types must still produce a row, not a dropped reading.
    func testLogitechDeviceTypeCategories() {
        expect(Logitech.category(forType: 0) == "Keyboard", "keyboard")
        expect(Logitech.category(forType: 2) == "Keyboard", "numpad")
        expect(Logitech.category(forType: 3) == "Mouse", "mouse")
        expect(Logitech.category(forType: 4) == "Trackpad", "trackpad")
        expect(Logitech.category(forType: 5) == "Mouse", "trackball")
        expect(Logitech.category(forType: 1) == "Accessory", "a remote is still worth showing")
        expect(Logitech.category(forType: 0xff) == "Accessory", "future types fall back instead of vanishing")
    }

    /// A HID++ error frame must never be decoded as battery data, whatever its payload looks like.
    func testLogitechErrorFrameIsNotBatteryData() {
        let errorPayload = Data([0x00, 0x0d, 0x08])  // 3 bytes, valid length for the old decoder
        expect(Logitech.decodeBattery(errorPayload, feature: 0x1004) == nil,
               "an error frame is not a reading even when its length fits")
    }

    func testYJX() {
        let frame: [UInt8] = [0xab, 0x30, 0, 0, 0, 0, 0, 0, 46, 0]
        let decoded = YJX.decode(Data(frame), reportID: 0xab)
        expect(decoded?.percent == 46 && decoded?.charging == false, "YJX native report framing")

        var charging = frame
        charging[9] = 1
        expect(YJX.decode(Data(charging.dropFirst()), reportID: 0xf0)?.charging == true, "YJX WebHID payload charging")
        charging[8] = 101
        expect(YJX.decode(Data(charging), reportID: 0xab) == nil, "YJX rejects out-of-range percent")
        charging[8] = 0; charging[9] = 0
        expect(YJX.decode(Data(charging), reportID: 0xab)?.percent == 0, "YJX accepts explicit zero in valid status frame")
        charging[9] = 255
        expect(YJX.decode(Data(charging), reportID: 0xab) == nil, "YJX rejects unknown charging flag")
        charging[9] = 0
        expect(YJX.decode(Data(charging.prefix(8)), reportID: 0xab) == nil, "YJX rejects truncated status")
        expect(YJX.decode(Data(charging), reportID: 5) == nil, "mouse input reports never become battery readings")

        var online = frame
        online[1] = 0xed
        expect(YJX.decode(Data(online), reportID: 0xab) == nil, "online status is not battery")

        let other: [UInt8] = [0xaa, 0x30, 0xa5, 0x0b, 0x0a, 1, 1, 1, 46, 0]
        expect(YJX.decode(Data(other), reportID: 0xab) == nil, "other YJX firmware framing is not assumed compatible")

        let onlineQuery = YJX.onlineQuery()
        expect(onlineQuery.count == 63 && onlineQuery[0] == 0xed && onlineQuery[1] == 1 && onlineQuery[62] == 0,
               "official read-only online request")

        let descriptor = Data(base64Encoded: "BQEJAqEBCQGhAIUFBQkZASkQFQAlAZUQdQGBAgUBCTAJMRYBgCb/f5UCdRCBBgk4FYElf5UBdQiBBgUMCjgClQGBBsDABQEJBqEBhQKVcHUBFQAlAQUHGQAq/wCBAsAFDAkBoQGFAxkBKv8DFQEm/wOVAXUQgQDABQEJgKEBhQQZgSmDFQAlAZUDdQGBApUFgQHABqv/CQChAYWrFQAm/wAZACr/AJU9dQiBAhkAKv8AlT11CJECwAYB/wkQoQGF8BUAJv8AGQEpCJU/dQiBAhkBKQiRAsA=")
        expect(YJX.descriptorMatches(descriptor), "confirmed receiver descriptor matches")
        expect(!YJX.descriptorMatches(nil) && !YJX.descriptorMatches(Data()), "shared USB identifier without exact transport is refused")

        let batteryQuery = YJX.batteryQuery()
        let expected: [UInt8] = [0x30, 0xa5, 0x0b, 0x2e, 1, 1, 1, 0, 0]
        expect(batteryQuery.count == 63 && Array(batteryQuery.prefix(9)) == expected,
               "F0 battery query matches documented read-only command")
        expect(batteryQuery.dropFirst(9).allSatisfy { $0 == 0 }, "battery request contains no trailing configuration data")
    }

    func testRazer() {
        guard let query = Razer.query(transaction: 0x1f, command: 0x80) else { return XCTFail("Razer query refused") }
        expect(query.count == 90 && query[0] == 0 && query[1] == 0x1f && query[5] == 2 && query[6] == 7
               && query[7] == 0x80 && query[88] == 0x85, "Razer read-only query and XOR")
        expect(Razer.query(transaction: 0x1f, command: 0x01) == nil, "Razer configuration commands refused")

        var reply = [UInt8](query)
        reply[0] = 2; reply[9] = 0xab; reply[88] ^= 0xab
        expect(Razer.decode(Data(reply), transaction: 0x1f, command: 0x80) == 67, "DeathAdder V4 documented raw AB equals 67 percent")
        expect(Razer.decode(Data(reply), transaction: 0x9f, command: 0x80) == nil, "Razer unrelated transaction rejected")
        expect(Razer.decode(Data(reply), transaction: 0x1f, command: 0x84) == nil, "Razer unrelated command rejected")
        reply[0] = 4
        expect(Razer.decode(Data(reply), transaction: 0x1f, command: 0x80) == nil, "Razer sleeping status is not a battery sample")
        reply[0] = 2
        reply[88] ^= 1
        expect(Razer.decode(Data(reply), transaction: 0x1f, command: 0x80) == nil, "Razer checksum corruption rejected")
        reply[88] ^= 1
        reply[9] = 0; reply[88] = 0x85
        expect(Razer.decode(Data(reply), transaction: 0x1f, command: 0x80) == 0, "Razer valid empty battery accepted")
        expect(Razer.decode(Data(reply.prefix(89)), transaction: 0x1f, command: 0x80) == nil, "Razer truncated packet rejected")

        guard var charge = Razer.query(transaction: 0x9f, command: 0x84).map({ [UInt8]($0) }) else { return XCTFail("Razer charge query refused") }
        charge[0] = 2; charge[9] = 1; charge[88] ^= 1
        expect(Razer.decode(Data(charge), transaction: 0x9f, command: 0x84) == 1, "Razer keyboard charging reply")
        charge[9] = 2; charge[88] ^= 3
        expect(Razer.decode(Data(charge), transaction: 0x9f, command: 0x84) == nil, "Razer unknown charging state rejected")

        var busy = [UInt8](query)
        busy[0] = 1
        expect(Razer.status(Data(busy)) == 0x01, "Razer 90-byte status byte extracted")
        expect(Razer.status(Data([0] + reply)) == 0x02, "Razer 91-byte status byte with leading report ID extracted")
        busy[0] = 3
        expect(Razer.status(Data(busy)) == 0x03, "Razer failure status byte extracted")
    }

    func testKeychron() {
        let query = Keychron.query()
        expect(query.count == 63 && query[0] == 6, "Keychron output query excludes B3 report ID")
        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 0xb4; frame[1] = 6; frame[20] = 0x80 | 83
        let decoded = Keychron.decode(Data(frame), reportID: 0xb4)
        expect(decoded?.percent == 83 && decoded?.charging == true, "Keychron charge bit and battery offset")
        expect(Keychron.decode(Data(frame.dropFirst()), reportID: 0xb4)?.percent == 83, "Keychron payload without report ID")
        frame[20] = 0
        expect(Keychron.decode(Data(frame), reportID: 0xb4)?.percent == 0, "Keychron explicit zero battery")
        frame[20] = 0xff
        expect(Keychron.decode(Data(frame), reportID: 0xb4) == nil, "Keychron invalid level rejected")
        frame[20] = 83; frame[1] = 3
        expect(Keychron.decode(Data(frame), reportID: 0xb4) == nil, "Keychron receiver info is not battery")
        frame[1] = 6
        expect(Keychron.decode(Data(frame.prefix(21)), reportID: 0xb4) == nil, "Keychron short report refused")
        expect(Keychron.decode(Data(frame), reportID: 0xb3) == nil, "Keychron wrong report refused")
    }

    func testKeychronLink() {
        let query = KeychronLink.query()
        expect(query.count == 32 && query[0] == 0xa7 && query[1] == 0x31, "Keychron Link getter frame")
        var frame = [UInt8](repeating: 0, count: 32)
        frame[0] = 0xa7; frame[1] = 0x31; frame[2] = 71; frame[3] = 0
        expect(KeychronLink.decode(Data(frame))?.percent == 71, "Link percentage")
        frame[1] = 0x30
        expect(KeychronLink.decode(Data(frame))?.percent == 71, "Link pushed frame")
        frame[2] = 0
        expect(KeychronLink.decode(Data(frame)) == nil, "Link zero level rejected")
        frame[1] = 0x31; frame[2] = 60
        expect(KeychronLink.decode(Data([0xa7] + frame))?.percent == 60, "Link numbered transport")
    }

    func testGlorious() {
        let query = Glorious.query()
        expect(query.count == 64 && query[2] == 2 && query[3] == 2 && query[5] == 0x83, "Glorious wireless battery feature query")
        var reply = [UInt8](query)
        reply[0] = 0xa1; reply[7] = 77
        expect(Glorious.decode(Data(reply))?.percent == 77, "Glorious awake percentage")
        reply[0] = 0xa2
        expect(Glorious.decode(Data(reply)) == nil, "Glorious waking reply refused")
        reply[0] = 0xa4
        expect(Glorious.decode(Data(reply)) == nil, "Glorious sleeping reply refused")
        reply[0] = 0xa1; reply[7] = 101
        expect(Glorious.decode(Data(reply)) == nil, "Glorious invalid percentage refused")
        reply[7] = 77; reply[2] = 0
        expect(Glorious.decode(Data(reply)) == nil, "Glorious wired target reply refused")
        reply[2] = 2
        expect(Glorious.decode(Data(reply.prefix(8))) == nil, "Glorious truncated reply refused")
    }

    func testSteelSeries() {
        let query = SteelSeries.query()
        expect(query.count == 64 && query[0] == 0xd2, "Aerox receiver query uses D2 rather than wired 92")
        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 0xd2; frame[1] = 4
        let decoded = SteelSeries.decode(Data(frame))
        XCTAssertEqual(decoded?.percentStep, 5)
        expect(decoded?.percent == 15 && decoded?.approximate == true, "Aerox documented D2 04 is 15 percent")
        frame[1] = 0x80 | 21
        let charging = SteelSeries.decode(Data(frame))
        expect(charging?.percent == 100 && charging?.charging == true, "Aerox charging bit and maximum step")
        frame[1] = 0
        expect(SteelSeries.decode(Data(frame)) == nil, "Aerox asleep zero is not an empty battery")
        frame[1] = 22
        expect(SteelSeries.decode(Data(frame)) == nil, "Aerox undocumented direct scale refused")
        frame[1] = 1
        expect(SteelSeries.decode(Data(frame))?.percent == 0, "Aerox first valid step is empty")
        // rivalcfg spec 003: 0x92 is the older Aerox/Prime query and answers the same way.
        frame[0] = 0x92; frame[1] = 4
        expect(SteelSeries.decode(Data(frame))?.percent == 15, "Aerox 0x92 family shares the D2 decoder")
        frame[1] = 0x80 | 21
        expect(SteelSeries.decode(Data(frame))?.charging == true, "0x92 charging bit")
        frame[0] = 0x91
        expect(SteelSeries.decode(Data(frame)) == nil, "an unknown command is not a reading")

        expect(Razer.decode(nil, transaction: 0x1f, command: 0x80) == nil
               && Keychron.decode(nil, reportID: 0xb4) == nil
               && Glorious.decode(nil) == nil
               && SteelSeries.decode(nil) == nil, "all decoders reject missing replies")
    }

    func testCompx() {
        guard let query = Compx.query(command: 4) else { return XCTFail("Compx query refused") }
        expect(query.count == 16 && query[0] == 4 && query[15] == 0x49, "Compx documented 08 04 read-only frame checksum")
        expect(Compx.query(command: 2) == nil, "Compx write commands cannot be built")

        var status: [UInt8] = [8, 3, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        status[16] = 0x55
        for index in 0..<16 { status[16] = status[16] &- status[index] }
        expect(Compx.decode(Data(status), reportID: 8, command: 3)?.online == true, "Compx live status reply")
        status[6] = 0; status[16] = status[16] &+ 1
        expect(Compx.decode(Data(status), reportID: 8, command: 3)?.online == false, "Compx asleep status is explicit offline")

        status[1] = 4; status[5] = 2; status[6] = 53; status[7] = 1
        status[16] = 0x55
        for index in 0..<16 { status[16] = status[16] &- status[index] }
        let power = Compx.decode(Data(status), reportID: 8, command: 4)
        expect(power?.percent == 53 && power?.charging == true, "Compx percent and cable charge fields")
        expect(Compx.decode(Data(status.dropFirst()), reportID: 8, command: 4)?.percent == 53, "Compx payload-only callback")
        expect(Compx.decode(Data(status), reportID: 8, command: 3) == nil, "Compx power reply cannot satisfy link request")
        status[16] ^= 1
        expect(Compx.decode(Data(status), reportID: 8, command: 4) == nil, "Compx corrupt frame rejected")
        status[16] ^= 1
        status[2] = 1
        expect(Compx.decode(Data(status), reportID: 8, command: 4) == nil, "Compx error status rejected")
        status[2] = 0; status[6] = 101
        status[16] = 0x55
        for index in 0..<16 { status[16] = status[16] &- status[index] }
        expect(Compx.decode(Data(status), reportID: 8, command: 4) == nil, "Compx out of range refused after valid checksum")
        expect(Compx.decode(Data(status.prefix(16)), reportID: 8, command: 4) == nil, "Compx truncated frame rejected")
    }

    func testMCHOSE() {
        guard let query = MCHOSE.query(payloadLength: 20) else { return XCTFail("MCHOSE query refused") }
        expect(query.count == 20 && query[0] == 0xf9 && query[19] == 0xff && MCHOSE.query(payloadLength: 63) == nil,
               "MCHOSE feature getter inverts command and padding")

        var frame = [UInt8](repeating: 0xff, count: 21)
        frame[0] = 0x11
        let body: [UInt8] = [6, 0x53, 0x52, 0x31, 0, 2, 5, 7, 0, 9, 100, 0]
        for index in 0..<12 { frame[index + 1] = body[index] ^ 0xff }
        expect(MCHOSE.decode(Data(frame), reportID: 0x11)?.percent == 100, "MCHOSE published status body battery offset")
        frame[12] = 0xfe
        expect(MCHOSE.decode(Data(frame), reportID: 0x11)?.charging == true, "MCHOSE charging flag inverted once")
        frame[10] = 0xff
        expect(MCHOSE.decode(Data(frame), reportID: 0x11) == nil, "MCHOSE receiver offline data is not battery")
        frame[10] = 9 ^ 0xff
        frame[1] = 0xfc
        expect(MCHOSE.decode(Data(frame), reportID: 0x11) == nil, "MCHOSE unrelated command rejected")
        frame[1] = 0xf9; frame[2] = 0; frame[3] = 0
        expect(MCHOSE.decode(Data(frame), reportID: 0x11) == nil, "MCHOSE unsupported protocol vendor rejected")
    }

    func testATKKeyboard() {
        let query = ATKKeyboard.query(sequence: 0x7b01)
        expect(query.count == 31 && query[0] == 1 && query[1] == 0x7b && query[2] == 0x1a, "ATK V75X getter request id little endian")
        var frame = [UInt8](repeating: 0, count: 32)
        frame[0] = 4; frame[1] = 1; frame[2] = 0x7b; frame[3] = 0x1a; frame[8] = 60; frame[9] = 1
        let decoded = ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x7b01)
        expect(decoded?.percent == 60 && decoded?.charging == true, "ATK published charging capture")
        expect(ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x7b02) == nil, "ATK stale request id ignored")
        frame[4] = 1
        expect(ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x7b01) == nil, "ATK nonzero response offset rejected")
        frame[4] = 0; frame[8] = 101
        expect(ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x7b01) == nil, "ATK impossible battery rejected")
        frame[8] = 60; frame[9] = 3
        expect(ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x7b01) == nil, "ATK unknown power state rejected")
    }

    func testASUS() {
        let query = ASUS.query(keyboard: false)
        expect(query.count == 63 && query[0] == 0x12 && query[1] == 7, "ASUS mouse read-only command")
        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 3; frame[1] = 0x12; frame[2] = 7; frame[5] = 53; frame[6] = 2
        expect(ASUS.decode(Data(frame), reportID: 3, keyboard: false)?.percent == 53, "Harpe II published 53-percent capture")
        frame[5] = 0
        expect(ASUS.decode(Data(frame), reportID: 3, keyboard: false) == nil, "ASUS standby zero refused")
        frame[5] = 53; frame[2] = 1
        expect(ASUS.decode(Data(frame), reportID: 3, keyboard: false) == nil, "ASUS keyboard and mouse layouts never mixed")

        var keyboard = [UInt8](repeating: 0, count: 64)
        keyboard[0] = 2; keyboard[1] = 0x12; keyboard[2] = 1; keyboard[6] = 82; keyboard[9] = 1
        let decoded = ASUS.decode(Data(keyboard), reportID: 2, keyboard: true)
        expect(decoded?.percent == 82 && decoded?.charging == true, "ASUS OMNI keyboard byte 6 level byte 9 charging")
        keyboard[6] = 255
        expect(ASUS.decode(Data(keyboard), reportID: 2, keyboard: true) == nil, "ASUS keyboard invalid level refused")

        var pair = [UInt8](repeating: 0, count: 64)
        pair[0] = 1; pair[1] = 0xa0; pair[5] = 0xea; pair[6] = 0x1c
        expect(ASUS.pairedKeyboard(Data(pair), reportID: 1)?.name == "ROG Strix Morph 96 Wireless",
               "ASUS Morph 96 identified from pair list")
        pair[5] = 0x10; pair[6] = 0x1c
        expect(ASUS.pairedKeyboard(Data(pair), reportID: 1)?.name == "ROG Azoth 96 HE / Lite", "ASUS Azoth 96 family paired model")
        pair[9] = 0x24; pair[10] = 0x1c
        expect(ASUS.pairedKeyboard(Data(pair), reportID: 1) == nil, "ASUS ambiguous paired keyboard list rejected")
        pair[9] = 0; pair[10] = 0; pair[5] = 0xff; pair[6] = 0xff
        expect(ASUS.pairedKeyboard(Data(pair), reportID: 1) == nil, "ASUS unknown paired model not guessed")

        expect(Compx.decode(nil, reportID: 8, command: 4) == nil && MCHOSE.decode(nil, reportID: 0x11) == nil
               && ATKKeyboard.decode(nil, reportID: 4, sequence: 1) == nil && ASUS.decode(nil, reportID: 2, keyboard: true) == nil
               && ASUS.pairedKeyboard(nil, reportID: 1) == nil, "protocol decoders reject missing data")
    }

    /// macOS parses the report descriptor into an element tree, so the standard-HID path reads
    /// elements instead of re-implementing item parsing. These pin the selection rules.
    func testStandardBatteryFieldSelection() {
        let field = StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0006, usage: 0x0020, reportID: 0x0B,
                           logicalMinimum: 0, logicalMaximum: 100)
        ])
        expect(field?.usagePage == 0x0006 && field?.usage == 0x0020, "Battery Strength usage found")
        expect(field?.reportID == 0x0B, "report id carried through")
        expect(field?.logicalMax == 100 && field?.isFeature == true, "logical max and Feature flag")
        expect(field?.label == "Battery Strength", "human label resolved")

        expect(StandardBattery.field(from: []) == nil, "no elements has no field")
        expect(StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0001, usage: 0x0002)
        ]) == nil, "a non-battery usage is not a battery field")
        // Two different battery usages in one device: which byte is the level is ambiguous.
        expect(StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0006, usage: 0x0020),
            HIDElementInfo(usagePage: 0x0085, usage: 0x0064)
        ]) == nil, "ambiguous battery fields are declined rather than guessed")
        // An Input report element is not readable through the Feature transport.
        expect(StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0006, usage: 0x0020, isFeature: false)
        ]) == nil, "only Feature fields are read")
        // A field that shares its report with other elements cannot be read byte-wise.
        expect(StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0006, usage: 0x0020, reportCount: 2)
        ]) == nil, "a multi-element field is not a single byte")
    }

    /// Two coverage holes the hand-written descriptor parser had: a field wider than 8 bits,
    /// and a logical range that does not start at zero. Both occur on real receivers.
    func testStandardBatteryAcceptsWideAndOffsetRanges() {
        let wide = StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0006, usage: 0x0020, reportSize: 16,
                           logicalMinimum: 0, logicalMaximum: 1000)
        ])
        expect(wide?.reportSize == 16 && wide?.byteCount == 2, "16-bit field accepted")
        expect(StandardBattery.percent(raw: 500, logicalMax: 1000) == 50, "0…1000 scales")

        let offset = StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0006, usage: 0x0020,
                           logicalMinimum: 20, logicalMaximum: 80)
        ])
        expect(offset?.logicalMin == 20, "non-zero logical minimum kept")
        expect(StandardBattery.percent(raw: 20, logicalMin: 20, logicalMax: 80) == 0, "range floor is 0%")
        expect(StandardBattery.percent(raw: 80, logicalMin: 20, logicalMax: 80) == 100, "range ceiling is 100%")
        expect(StandardBattery.percent(raw: 50, logicalMin: 20, logicalMax: 80) == 50, "midpoint maps to 50%")
        expect(StandardBattery.percent(raw: 19, logicalMin: 20, logicalMax: 80) == nil, "below the range refused")

        expect(StandardBattery.field(from: [
            HIDElementInfo(usagePage: 0x0006, usage: 0x0020, reportSize: 24)
        ]) == nil, "a 24-bit field is not readable through this transport")
    }

    func testStandardBatteryPercentScaling() {
        expect(StandardBattery.percent(raw: 100, logicalMax: 100) == 100, "0-100 passthrough")
        expect(StandardBattery.percent(raw: 0, logicalMax: 100) == 0, "zero is empty")
        expect(StandardBattery.percent(raw: 128, logicalMax: 255) == 50, "0-255 scaled")
        expect(StandardBattery.percent(raw: 255, logicalMax: 255) == 100, "full 0-255")
        expect(StandardBattery.percent(raw: 101, logicalMax: 100) == nil, "above logical max refused")
        expect(StandardBattery.percent(raw: 5, logicalMax: 8) == 63, "8-step device scales")
        expect(StandardBattery.percent(raw: 0, logicalMax: 0) == nil, "empty range refused")
    }

    func testStandardBatteryInputOrFeatureFieldAndDecodeReport() throws {
        let keychronElement = HIDElementInfo(usagePage: 0x0006, usage: 0x0020, reportID: 3,
                                             reportSize: 8, reportCount: 1,
                                             logicalMinimum: 0, logicalMaximum: 100, isFeature: false)
        XCTAssertNil(StandardBattery.field(from: [keychronElement]))
        let field = try XCTUnwrap(StandardBattery.inputOrFeatureField(from: [keychronElement]))
        XCTAssertEqual(field.reportID, 3)
        XCTAssertFalse(field.isFeature)

        XCTAssertEqual(StandardBattery.decodeReport(Data([0x03, 75]), field: field)?.percent, 75)
        XCTAssertEqual(StandardBattery.decodeReport(Data([75]), field: field)?.percent, 75)
        XCTAssertNil(StandardBattery.decodeReport(Data([0x04, 75]), field: field))
        XCTAssertNil(StandardBattery.decodeReport(Data([0x03, 101]), field: field))
        XCTAssertNil(StandardBattery.decodeReport(Data(), field: field))
    }

    /// Logitech 0x1004/0x1000 status: 1/2/4 are charging, 3 is full, 5..7 are error states
    /// that must never be published as a level.
    func testLogitechChargingStatusCoverage() {
        expect(Logitech.decodeBattery(Data([50, 8, 1]), feature: 0x1004)?.charging == true, "status 1 charging")
        expect(Logitech.decodeBattery(Data([50, 8, 2]), feature: 0x1004)?.charging == true, "status 2 charging")
        expect(Logitech.decodeBattery(Data([100, 8, 3]), feature: 0x1004)?.full == true, "status 3 full")
        expect(Logitech.decodeBattery(Data([50, 8, 4]), feature: 0x1004)?.charging == true, "status 4 slow charge")
        expect(Logitech.decodeBattery(Data([50, 8, 0]), feature: 0x1004)?.charging == false, "status 0 discharging")
        expect(Logitech.decodeBattery(Data([50, 8, 6]), feature: 0x1004) == nil, "status 6 temperature fault is not a level")
        expect(Logitech.decodeBattery(Data([50, 8, 7]), feature: 0x1004) == nil, "status 7 charge fault is not a level")
    }

    /// Parameters taken from the 2.4G-battery-viewer project's built-in protocol table.
    func testEndgameGearDecoding() {
        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 0xb4; frame[1] = 0x01; frame[16] = 87
        expect(EndgameGear.decode(Data(frame))?.percent == 87, "level at byte 16 when status is valid")
        frame[17] = 0x10; frame[18] = 0x0e
        expect(EndgameGear.voltage(Data(frame)) == 3600, "millivolt at bytes 17/18")
        frame[1] = 0x08
        expect(EndgameGear.decode(Data(frame)) == nil, "asleep status 0x08 is not a reading")
        frame[1] = 0x03
        expect(EndgameGear.decode(Data(frame)) == nil, "busy status 0x03 is not a reading")
        frame[1] = 0x01; frame[16] = 101
        expect(EndgameGear.decode(Data(frame)) == nil, "level above 100 rejected")
        expect(EndgameGear.decode(Data(frame.prefix(10))) == nil, "short reply rejected")
    }

    func testVAXEEDecoding() {
        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 0xa5; frame[5] = 16
        XCTAssertEqual(VAXEE.decode(Data(frame))?.percentStep, 5)
        expect(VAXEE.decode(Data(frame))?.percent == 80 && VAXEE.decode(Data(frame))?.approximate == true,
               "5 percent step: 16 -> 80")
        frame[5] = 20
        expect(VAXEE.decode(Data(frame))?.percent == 100, "top step is 100")
        frame[5] = 21
        expect(VAXEE.decode(Data(frame)) == nil, "step above 20 rejected")
        frame[0] = 0xa4
        expect(VAXEE.decode(Data(frame)) == nil, "wrong echo rejected")
    }

    func testNordicDongleDecoding() {
        var frame = [UInt8](repeating: 0, count: 32)
        frame[0] = 0x15; frame[9] = 64
        expect(NordicDongle.decode(Data(frame))?.percent == 64, "level at byte 9")
        frame[9] = 101
        expect(NordicDongle.decode(Data(frame)) == nil, "level above 100 rejected")
        frame[0] = 0x14
        expect(NordicDongle.decode(Data(frame)) == nil, "wrong echo rejected")
        expect(NordicDongle.decode(Data(frame.prefix(8))) == nil, "short reply rejected")
    }

    /// Captured from a real G304 behind a 046d:c53f nano receiver: the device has no 0x1004,
    /// so this 0x1000 reply (level 0x5a = 90, next 0x32, status 0 discharging) is the only
    /// source. A slot whose 0x1004 lookup fails must still try 0x1000 or this reading is lost.
    func testG304BatteryStatusReply() {
        let payload = Data([0x5a, 0x32, 0x00])
        let decoded = Logitech.decodeBattery(payload, feature: 0x1000)
        expect(decoded?.percent == 90, "G304 captured 0x1000 reply is 90 percent")
        expect(decoded?.charging == false && decoded?.full == false, "discharging, not full")
    }

    /// VGN S99 speaks the ATK keyboard frame but in a 63-byte report. Captured reply:
    /// `04 01 00 1a 00 00 00 00 64 00 …` — seq echo, command 0x1a, level 0x64 = 100 %.
    func testVGNKeyboardUsesTheATKFrameInA63ByteReport() {
        let query31 = ATKKeyboard.query(sequence: 0x0102)
        let query63 = ATKKeyboard.query(sequence: 0x0102, length: 63)
        expect(query31.count == 31 && query63.count == 63, "both report sizes can be built")
        expect(query63[0] == 0x02 && query63[1] == 0x01 && query63[2] == 0x1a, "same header in both")

        var frame = [UInt8](repeating: 0, count: 64)
        frame[0] = 4; frame[1] = 0x02; frame[2] = 0x01; frame[3] = 0x1a; frame[8] = 0x64
        let decoded = ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x0102, length: 63)
        expect(decoded?.percent == 100, "VGN captured reply decodes to 100 percent")
        expect(decoded?.charging == false, "status byte 0 is discharging")

        frame[9] = 1
        expect(ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x0102, length: 63)?.charging == true,
               "status byte 1 is charging")
        frame[9] = 3
        expect(ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x0102, length: 63) == nil,
               "unknown power state rejected")
        expect(ATKKeyboard.decode(Data(frame), reportID: 4, sequence: 0x0103, length: 63) == nil,
               "stale sequence rejected")
    }
}

final class PolicyTests: XCTestCase {
    func testIntervals() {
        XCTAssertEqual(ReportPolicy.interval(nil), 3600, "one hour default")
        XCTAssertEqual(ReportPolicy.interval(5400), 3600, "only offered intervals accepted")
        XCTAssertEqual(ReportPolicy.interval(1800), 1800)
        XCTAssertEqual(ReportPolicy.interval(7200), 7200)
        XCTAssertEqual(ReportPolicy.interval(10800), 10800)
    }

    func testFreshness() {
        XCTAssertTrue(ReportPolicy.isFresh(sample: 1000, now: 8000, interval: 7200), "two hour sample remains visible")
        XCTAssertFalse(ReportPolicy.isFresh(sample: 1000, now: 11981, interval: 10800), "stale sample disappears after grace")
        XCTAssertFalse(ReportPolicy.isFresh(sample: 1000, now: 999, interval: 3600), "clock rollback cannot make old reading fresh")
    }

    func testQuerySchedule() {
        XCTAssertFalse(ReportPolicy.queryDue(previous: 1000, now: 2799, interval: 1800, forced: false, newReceiver: false))
        XCTAssertTrue(ReportPolicy.queryDue(previous: 1000, now: 2800, interval: 1800, forced: false, newReceiver: false))
        XCTAssertTrue(ReportPolicy.queryDue(previous: 1000, now: 1001, interval: 10800, forced: true, newReceiver: false))
        XCTAssertTrue(ReportPolicy.queryDue(previous: 1000, now: 1001, interval: 10800, forced: false, newReceiver: true))
        XCTAssertTrue(ReportPolicy.queryDue(previous: 1000, now: 999, interval: 3600, forced: false, newReceiver: false))
        XCTAssertTrue(ReportPolicy.queryDue(previous: 1000, now: 3000, interval: 1800, forced: false, newReceiver: false))
        XCTAssertFalse(ReportPolicy.queryDue(previous: 1000, now: 3000, interval: 3600, forced: false, newReceiver: false))
    }

}

final class ChargeStateTests: XCTestCase {
    func testChargingWins() {
        XCTAssertEqual(ChargeState(charging: true, full: false), .charging)
        XCTAssertEqual(ChargeState(charging: true, full: nil), .charging)
        XCTAssertEqual(ChargeState(charging: true, full: true), .charging)
    }

    func testFullOnlyWhenExplicit() {
        XCTAssertEqual(ChargeState(charging: false, full: true), .full)
        XCTAssertEqual(ChargeState(charging: nil, full: true), .full)
    }

    func testDischargingRequiresAnExplicitFalse() {
        XCTAssertEqual(ChargeState(charging: false, full: false), .discharging)
        XCTAssertEqual(ChargeState(charging: false, full: nil), .discharging)
        XCTAssertEqual(ChargeState(charging: nil, full: false), .discharging)
    }

    /// The crux: a protocol that reports neither flag must read as unknown, never as "未充电".
    func testUnknownWhenNeitherFlagIsReported() {
        XCTAssertEqual(ChargeState(charging: nil, full: nil), .unknown)
        XCTAssertNil(ChargeState(charging: nil, full: nil).label)
    }

    func testLabels() {
        XCTAssertEqual(ChargeState.charging.label, "充电中")
        XCTAssertEqual(ChargeState.full.label, "已充满")
        XCTAssertEqual(ChargeState.discharging.label, "未充电")
        XCTAssertNil(ChargeState.unknown.label)
    }

    /// Razer and BLE report only a level: the reading must not claim a charge state.
    func testVendorReadingWithoutChargeInfoStaysUnknown() {
        let reading = BatteryReading(percent: 55)
        XCTAssertNil(reading.charging)
        XCTAssertNil(reading.full)
        XCTAssertEqual(ChargeState(charging: reading.charging, full: reading.full), .unknown)
    }

    /// Convenience builder no longer fabricates "full" from a 100% level.
    func testPercentBuilderDoesNotGuessFull() {
        let reading = BatteryReading.percent(100, charging: false)
        XCTAssertEqual(reading?.percent, 100)
        XCTAssertNil(reading?.full)
        XCTAssertEqual(ChargeState(charging: reading?.charging, full: reading?.full), .discharging)
    }
}
