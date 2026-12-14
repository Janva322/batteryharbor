import Foundation

/// One battery sample decoded from a vendor reply.
///
/// `charging` / `full` are optional on purpose: several protocols (and BLE battery level)
/// simply cannot report charge state. `nil` means "this source did not tell us", which the UI
/// must render as *absent* rather than as "not charging" — showing "未充电" for a device that
/// may well be plugged in is a false statement, not a display detail.
public struct BatteryReading: Equatable, Sendable {
    public var percent: Int?
    public var charging: Bool?
    public var full: Bool?
    public var approximate: Bool = false
    public var online: Bool?
    public var percentStep: Int

    public init(percent: Int?, charging: Bool? = nil, full: Bool? = nil, approximate: Bool = false, online: Bool? = nil,
                percentStep: Int = 1) {
        self.percent = percent
        self.charging = charging
        self.full = full
        self.approximate = approximate
        self.online = online
        self.percentStep = percentStep
    }

    /// Convenience for protocols that report a level and a charge flag but no explicit "full"
    /// bit. `full` stays unknown instead of being guessed from `percent == 100`.
    static func percent(_ level: UInt8, charging: Bool) -> BatteryReading? {
        guard level <= 100 else { return nil }
        return BatteryReading(percent: Int(level), charging: charging)
    }
}

/// The charge state carried by one reading, collapsed to what the UI can honestly show.
public enum ChargeState: Equatable, Sendable {
    case charging
    case full
    case discharging
    /// Source cannot report charge state; the UI shows nothing rather than "未充电".
    case unknown

    public init(charging: Bool?, full: Bool?) {
        switch (charging, full) {
        case (true, _): self = .charging
        case (_, true): self = .full
        case (false, false): self = .discharging
        case (false, nil): self = .discharging
        case (nil, false): self = .discharging
        default: self = .unknown
        }
    }

    /// Chinese label, or nil when there is nothing honest to show.
    public var label: String? {
        switch self {
        case .charging: return "充电中"
        case .full: return "已充满"
        case .discharging: return "未充电"
        case .unknown: return nil
        }
    }
}

/// HID report descriptor arithmetic: sum the bit size of every main item with `mainTag`
/// that belongs to `reportID`, and require it to equal `payloadLength` bytes.
public enum HIDReportMatcher {
    public static func matches(_ descriptor: Data?, reportID: UInt8, mainTag: UInt8, payloadLength: Int) -> Bool {
        guard let descriptor, !descriptor.isEmpty else { return false }
        let bytes = [UInt8](descriptor)
        var index = 0
        var bits = 0
        var size = 0, count = 0, id = 0
        var stack: [(size: Int, count: Int, id: Int)] = []

        while index < bytes.count {
            let prefix = bytes[index]; index += 1
            if prefix == 0xfe { return false }
            var length = Int(prefix & 3)
            if length == 3 { length = 4 }
            if length > bytes.count - index { return false }
            var value = 0
            for offset in 0..<length { value |= Int(bytes[index + offset]) << (8 * offset) }
            index += length
            let type = (prefix >> 2) & 3
            let tag = prefix >> 4

            if type == 1 {
                switch tag {
                case 7: size = value
                case 8: id = value
                case 9: count = value
                case 10:
                    if stack.count == 16 { return false }
                    stack.append((size, count, id))
                case 11:
                    guard let restored = stack.popLast() else { return false }
                    size = restored.size; count = restored.count; id = restored.id
                default: break
                }
            }
            if type == 0 && tag == mainTag && id == Int(reportID) {
                if size > 4096 || count > 4096 { return false }
                bits += size * count
                if bits > 4096 * 8 { return false }
            }
        }
        return bits == payloadLength * 8 && bits > 0
    }
}

private func bytes(_ data: Data) -> [UInt8] { [UInt8](data) }

// MARK: - AULA F75

public enum AulaF75 {
    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 19)
        packet[0] = 0x4a
        packet[18] = 0x5d
        return Data(packet)
    }

    public static func decode(_ report: Data?, reportID: UInt8) -> BatteryReading? {
        guard reportID == 0x13, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 20 && payload[0] == reportID { payload.removeFirst() }
        guard payload.count == 19 else { return nil }
        guard payload[0] & 0x7f == 0x4a, payload[1] == 1, payload[2] == 0, payload[3] == 2 else { return nil }
        var sum = Int(reportID)
        for value in payload[0..<18] { sum += Int(value) }
        guard UInt8(truncatingIfNeeded: sum) == payload[18] else { return nil }
        // Cable mode pins the reported level at 100; expose the state without a level.
        if payload[5] == 0x10 { return BatteryReading(percent: nil, charging: true) }
        guard payload[5] == 1, payload[4] >= 1, payload[4] <= 100 else { return nil }
        return BatteryReading(percent: Int(payload[4]))
    }
}

// MARK: - AULA SC580

public enum AulaSC580 {
    public static func query(sequence: UInt8) -> Data {
        var packet = [UInt8](repeating: 0, count: 33)
        packet[0] = 0x0f; packet[1] = 1; packet[2] = 0x30; packet[4] = sequence; packet[5] = 1
        return Data(packet)
    }

    public static func decode(_ report: Data?, sequence: UInt8) -> BatteryReading? {
        guard let payload = report.map(bytes), payload.count == 33 else { return nil }
        guard payload[0] == 0x0f, payload[1] == 1, payload[2] == 0x30, payload[3] == 0, payload[4] == sequence else { return nil }
        // Official MS.ini Identify=M137. The getter returns 26 bytes at offset 7.
        guard payload[7..<11].elementsEqual("M137".utf8), payload[18] <= 100, payload[19] <= 1 else { return nil }
        return BatteryReading(percent: Int(payload[18]), charging: payload[19] == 1, full: payload[18] == 100 && payload[19] == 0)
    }
}

// MARK: - YJX / XUNSHE

public enum YJX {
    static let inputSignature: [UInt8] = [0x06, 0xab, 0xff, 0x09, 0x00, 0xa1, 0x01, 0x85, 0xab]
    static let outputSignature: [UInt8] = [0x06, 0x01, 0xff, 0x09, 0x10, 0xa1, 0x01, 0x85, 0xf0]

    public static func descriptorMatches(_ descriptor: Data?) -> Bool {
        guard let descriptor else { return false }
        return descriptor.range(of: Data(inputSignature)) != nil && descriptor.range(of: Data(outputSignature)) != nil
    }
    public static func onlineQuery() -> Data {
        var packet = [UInt8](repeating: 0, count: 63)
        packet[0] = 0xed; packet[1] = 1
        return Data(packet)
    }
    public static func batteryQuery() -> Data {
        var packet = [UInt8](repeating: 0, count: 63)
        packet[0] = 0x30; packet[1] = 0xa5; packet[2] = 0x0b; packet[3] = 0x2e
        packet[4] = 1; packet[5] = 1; packet[6] = 1
        return Data(packet)
    }
    public static func decode(_ report: Data?, reportID: UInt8) -> BatteryReading? {
        guard reportID == 0xab || reportID == 0xf0, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload[0] == reportID { payload.removeFirst() }
        guard payload.count >= 9, payload[0] == 0x30, payload[7] <= 100, payload[8] <= 1 else { return nil }
        return BatteryReading(percent: Int(payload[7]), charging: payload[8] == 1, full: payload[7] == 100 && payload[8] == 0)
    }
}

// MARK: - QHW (MCHOSE K87 V3 2.4G)

public enum QHW {
    public static func query(sequence: UInt8) -> Data {
        var packet: [UInt8] = [1, 3, 0, 4, 9, 0, sequence, 0]
        for index in 1..<7 { packet[7] ^= packet[index] }
        return Data(packet)
    }
    public static func decode(_ report: Data?, reportID: UInt8, sequence: UInt8) -> BatteryReading? {
        guard reportID == 0x4d, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload[0] == reportID { payload.removeFirst() }
        guard payload.count >= 10, payload[0] == 1, payload[1] == 3, payload[2] == 2, payload[3] == 4,
              payload[4] == 9, payload[5] == 0, payload[6] == sequence else { return nil }
        var checksum: UInt8 = 0
        for index in 1..<9 { checksum ^= payload[index] }
        guard checksum == payload[9], payload[7] <= 2, payload[8] <= 100 else { return nil }
        return BatteryReading(percent: Int(payload[8]), charging: payload[7] == 1, full: payload[7] == 2)
    }
}

// MARK: - Logitech HID++ 2.0

public struct LogitechEnvelope: Equatable, Sendable {
    public var slot: Int
    public var feature: Int
    public var function: Int
    public var payload: Data
}

public enum Logitech {
    /// HID++ 2.0 reports a failed request with this pseudo feature index instead of staying silent.
    public static let errorFeature = 0x8f
    /// Sub-ID echoed in both the request and the error frame.
    public static func subID(_ function: UInt8) -> UInt8 { (function << 4) | 0x0d }

    public static func envelope(_ report: Data?, reportID: UInt8) -> LogitechEnvelope? {
        guard reportID == 0x10 || reportID == 0x11, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload[0] == reportID { payload.removeFirst() }
        guard payload.count >= (reportID == 0x10 ? 6 : 19) else { return nil }
        return LogitechEnvelope(slot: Int(payload[0]), feature: Int(payload[1]), function: Int(payload[2]),
                                payload: Data(payload[3...]))
    }

    /// True when `report` is the error answer to the request identified by `slot` + `subID`.
    /// Matching the sub-ID keeps a stale error for a different request from cancelling a good one.
    public static func isError(_ report: Data, slot: UInt8, subID: UInt8) -> Bool {
        for id: UInt8 in [0x10, 0x11] {
            guard let envelope = envelope(report, reportID: id),
                  envelope.slot == Int(slot),
                  envelope.feature == errorFeature,
                  let code = envelope.payload.first else { continue }
            return code == subID
        }
        return false
    }

    /// Device type from feature 0x0005. Unknown types become "Accessory" rather than being
    /// dropped: a reading that decoded correctly is still worth showing.
    public static func category(forType type: UInt8) -> String {
        switch type {
        case 0, 2: return "Keyboard"   // keyboard, numpad
        case 3, 5: return "Mouse"      // mouse, trackball
        case 4: return "Trackpad"
        case 9: return "Receiver"
        default: return "Accessory"    // remote, touchscreen, presenter, future types
        }
    }

    /// Battery level status flags shared by 0x1000 and 0x1004.
    /// 0 discharging, 1 charging, 2 charging (nearly full), 3 full, 4 charging (slow),
    /// 5..7 error states that carry no usable level.
    public static func isCharging(_ status: UInt8) -> Bool { status == 1 || status == 2 || status == 4 }
    public static func isFull(_ status: UInt8) -> Bool { status == 3 }
    public static func isErrorStatus(_ status: UInt8) -> Bool { status >= 5 }

    public static func decodeBattery(_ payload: Data?, feature: UInt16) -> BatteryReading? {
        guard let payload, payload.count >= 3, feature == 0x1004 || feature == 0x1000 else { return nil }
        let bytes = bytes(payload)
        let status = bytes[2]
        guard bytes[0] <= 100, !isErrorStatus(status) else { return nil }
        if feature == 0x1004 && bytes[0] == 0 && bytes[1] != 0 { return nil }
        // 1000 uses zero for an unavailable level: never publish a fictitious empty battery.
        if feature == 0x1000 && bytes[0] == 0 { return nil }
        return BatteryReading(percent: Int(bytes[0]), charging: isCharging(status), full: isFull(status))
    }
}

// MARK: - Razer

public enum Razer {
    public static func query(transaction: UInt8, command: UInt8) -> Data? {
        guard command == 0x80 || command == 0x84 else { return nil }
        var packet = [UInt8](repeating: 0, count: 90)
        packet[1] = transaction; packet[5] = 2; packet[6] = 7; packet[7] = command
        for index in 2..<88 { packet[88] ^= packet[index] }
        return Data(packet)
    }
    /// Returns the Razer status byte (`0x01` busy, `0x02` success, `0x03` failure, `0x04` timeout, `0x05` unsupported).
    public static func status(_ report: Data?) -> UInt8? {
        guard var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 91 && payload[0] == 0 { payload.removeFirst() }
        guard payload.count == 90 else { return nil }
        return payload[0]
    }
    public static func decode(_ report: Data?, transaction: UInt8, command: UInt8) -> Int? {
        guard command == 0x80 || command == 0x84, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 91 && payload[0] == 0 { payload.removeFirst() }
        guard payload.count == 90, payload[0] == 2, payload[1] == transaction,
              payload[2] == 0, payload[3] == 0, payload[4] == 0, payload[5] == 2,
              payload[6] == 7, payload[7] == command else { return nil }
        var checksum: UInt8 = 0
        for index in 2..<88 { checksum ^= payload[index] }
        guard checksum == payload[88] else { return nil }
        if command == 0x84 { return payload[9] <= 1 ? Int(payload[9]) : nil }
        return Int((UInt16(payload[9]) * 100 + 127) / 255)
    }
}

// MARK: - Keychron (Ultra-Link 8K, 0xd028)

public enum Keychron {
    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 63)
        packet[0] = 6
        return Data(packet)
    }
    public static func decode(_ report: Data?, reportID: UInt8) -> BatteryReading? {
        guard reportID == 0xb4, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 64 && payload[0] == reportID { payload.removeFirst() }
        guard payload.count == 63, payload[0] == 6, payload[19] & 0x7f <= 100 else { return nil }
        let percent = Int(payload[19] & 0x7f)
        return BatteryReading(percent: percent, charging: payload[19] & 0x80 != 0, full: percent == 100 && payload[19] & 0x80 == 0)
    }
}

// MARK: - Keychron 2.4G Link keyboard (QMK raw HID, Launcher frame)

public enum KeychronLink {
    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 32)
        packet[0] = 0xa7; packet[1] = 0x31
        return Data(packet)
    }
    public static func decode(_ report: Data?) -> BatteryReading? {
        guard var payload = report.map(bytes), payload.count >= 2 else { return nil }
        if payload[0] == 0xa7 && payload[1] == 0xa7 { payload.removeFirst() }
        guard payload.count >= 4, payload[0] == 0xa7 else { return nil }
        // 0x30 is the keyboard's own push, 0x31 the answer to our request.
        guard payload[1] == 0x30 || payload[1] == 0x31, payload[2] >= 1, payload[2] <= 100 else { return nil }
        return BatteryReading(percent: Int(payload[2]), charging: payload[3] == 1, full: payload[2] == 100 && payload[3] != 1)
    }
}

// MARK: - PMO80 2.4G (PMO HUB protocol)

public enum PMO {
    /// PMO HUB wraps every exchange in a 32-byte report: 0xAA, command, offset(2), length.
    /// 0x10 starts the session, 0x30 asks for the 24-byte battery record, 0x11 stops it.
    public static func query(_ command: UInt8) -> Data {
        var packet = [UInt8](repeating: 0, count: 32)
        packet[0] = 0xaa
        packet[1] = command
        packet[4] = 24
        return Data(packet)
    }

    public static func decode(_ report: Data?) -> BatteryReading? {
        guard var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload[0] == 0x3f { payload.removeFirst() }
        guard payload.count >= 10, payload[0] == 0xaa, payload[1] == 0x30,
              payload[4] == 24, payload[7] == 0x55,
              payload[8] <= 100, payload[9] <= 1 else { return nil }
        return BatteryReading(percent: Int(payload[8]), charging: payload[9] == 1)
    }
}

// MARK: - Glorious

public enum Glorious {
    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 64)
        packet[2] = 2; packet[3] = 2; packet[5] = 0x83
        return Data(packet)
    }
    public static func decode(_ report: Data?) -> BatteryReading? {
        guard var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 65 && payload[0] == 0 { payload.removeFirst() }
        // A2 is waking; A4 asleep. Neither is a current battery sample.
        guard payload.count == 64, payload[0] == 0xa1, payload[1] == 0, payload[2] == 2,
              payload[3] == 2, payload[4] == 0, payload[5] == 0x83, payload[7] <= 100 else { return nil }
        return BatteryReading(percent: Int(payload[7]), charging: payload[6] != 0, full: payload[7] == 100 && payload[6] == 0)
    }
}

// MARK: - SteelSeries (Aerox / Prime, rivalcfg spec 003)

public enum SteelSeries {
    /// 0x92 is the older Aerox/Prime query, 0xD2 the modern one; both answer the same way.
    public static let commands: [UInt8] = [0x92, 0xd2]

    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = 0xd2
        return Data(packet)
    }
    public static func query(command: UInt8) -> Data {
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = command
        return Data(packet)
    }

    public static func decode(_ report: Data?) -> BatteryReading? {
        guard var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 65 && payload[0] == 0 { payload.removeFirst() }
        guard payload.count >= 2, payload.count <= 64, commands.contains(payload[0]) else { return nil }
        return decodeValue(payload[1])
    }

    /// rivalcfg's arithmetic over `(v & 0x7f)`: the level is reported in steps of five, so a
    /// panel goes 95 % and then 100 % with nothing in between — that is the device's own
    /// resolution, not a dropped reading. Zero decodes to −5 and is how an empty reply
    /// announces itself, so it is rejected rather than shown as an empty battery.
    public static func decodeValue(_ value: UInt8) -> BatteryReading? {
        let level = Int(value & 0x7f)
        guard level >= 1, level <= 21 else { return nil }
        let percent = (level - 1) * 5
        return BatteryReading(percent: percent, charging: value & 0x80 != 0,
                              full: percent == 100 && value & 0x80 == 0, approximate: true, percentStep: 5)
    }
}

// MARK: - Standard HID battery field (usage page 0x0006 / usage 0x0020 and friends)

/// Many receivers expose the battery through a *standard* HID usage instead of a vendor
/// protocol: the report descriptor declares one of these usages and a simple Feature report
/// carries an integer scaled by its logical maximum. Reading that covers
/// keyboards and mice whose vendor frame nobody has reverse-engineered yet, without any
/// per-product table.
public enum StandardBattery {
    /// Usage page, usage, and a human label, in the order worth trying.
    public static let usages: [(page: UInt16, usage: UInt16, label: String)] = [
        (0x0006, 0x0020, "Battery Strength"),
        // Remaining Capacity (0x66) is a quantity, and Absolute State of Charge (0x65)
        // is relative to design capacity. Neither is the normal runtime battery percentage.
        (0x0085, 0x0064, "Relative State of Charge"),
    ]

    public struct Field: Equatable, Sendable {
        public var usagePage: UInt16
        public var usage: UInt16
        public var label: String
        public var reportID: UInt8
        public var logicalMax: Int
        /// Fields are not required to start at zero; a 0…1000 or a 20…80 range both occur.
        public var logicalMin: Int
        /// 8 or 16. The transport reads whole bytes, so this decides the payload size.
        public var reportSize: Int
        public var isFeature: Bool

        public init(usagePage: UInt16, usage: UInt16, label: String, reportID: UInt8,
                    logicalMax: Int, logicalMin: Int = 0, reportSize: Int = 8,
                    isFeature: Bool) {
            self.usagePage = usagePage; self.usage = usage; self.label = label
            self.reportID = reportID; self.logicalMax = logicalMax
            self.logicalMin = logicalMin; self.reportSize = reportSize; self.isFeature = isFeature
        }

        /// Bytes this field occupies inside its Feature report.
        var byteCount: Int { reportSize / 8 }
    }

    public static func label(page: UInt16, usage: UInt16) -> String? {
        usages.first { $0.page == page && $0.usage == usage }?.label
    }

    /// Maps a raw field value through its declared logical range. A range that does not start
    /// at zero is honoured rather than rejected, and there is no 8-bit ceiling: a device that
    /// reports 0…1000 is scaled like any other.
    public static func percent(raw: Int, logicalMin: Int = 0, logicalMax: Int) -> Int? {
        guard logicalMax > logicalMin, raw >= logicalMin, raw <= logicalMax else { return nil }
        let span = Double(logicalMax - logicalMin)
        return Int(((Double(raw - logicalMin) / span) * 100).rounded())
    }

    /// A numbered report includes its ID before the one-byte Feature payload. Do not
    /// treat a truncated response containing only the ID as a battery reading.
    static func read(_ field: Field, from channel: any ReceiverChannel) -> BatteryReading? {
        guard field.isFeature else { return nil }
        // A numbered report includes its ID before the payload; reject a truncated ID-only reply.
        let idBytes = field.reportID == 0 ? 0 : 1
        let byteCount = idBytes + field.byteCount
        guard let report = channel.readFeatureReport(reportID: field.reportID, byteCount: byteCount),
              report.count == byteCount else { return nil }
        return decodeReport(report, field: field)
    }

    public static func decodeReport(_ report: Data, field: Field) -> BatteryReading? {
        // Numbered reports may arrive with or without the leading report ID depending on transport.
        var payload = [UInt8](report)
        if field.reportID != 0, payload.count == field.byteCount + 1 {
            guard payload[0] == field.reportID else { return nil }
            payload.removeFirst()
        }
        guard payload.count == field.byteCount else { return nil }
        var raw = 0
        for (index, byte) in payload.enumerated() { raw |= Int(byte) << (8 * index) }
        guard let percent = percent(raw: raw, logicalMin: field.logicalMin,
                                    logicalMax: field.logicalMax) else { return nil }
        return BatteryReading(percent: percent)
    }

    /// Only accept one unambiguous battery field occupying its entire Feature payload.
    ///
    /// macOS has already parsed the report descriptor, so this reads the element tree instead
    /// of re-implementing item parsing. That also removes two coverage holes the hand-written
    /// parser had: a field wider than 8 bits, and a logical range that does not start at zero.
    public static func field(from elements: [HIDElementInfo]) -> Field? {
        selectField(from: elements, includeInput: false)
    }

    /// Accepts either Input or Feature standard battery fields (used by Classic Bluetooth HID
    /// peripherals that expose `Battery Strength` as an Input report).
    public static func inputOrFeatureField(from elements: [HIDElementInfo]) -> Field? {
        selectField(from: elements, includeInput: true)
    }

    private static func selectField(from elements: [HIDElementInfo], includeInput: Bool) -> Field? {
        // Prefer the documented order: Battery Strength first, then Relative State of Charge.
        // More than one candidate means the device is ambiguous about which byte is the level,
        // and guessing is worse than declining.
        var candidates: [(Field, Int)] = []
        for element in elements where includeInput || element.isFeature {
            guard let label = label(page: element.usagePage, usage: element.usage),
                  element.reportCount == 1,
                  // The payload is one report; a wider field than the report cannot be
                  // read by the transport this fallback uses.
                  element.reportSize == 8 || element.reportSize == 16,
                  element.logicalMaximum > element.logicalMinimum else { continue }
            let field = Field(usagePage: element.usagePage, usage: element.usage, label: label,
                              reportID: element.reportID, logicalMax: element.logicalMaximum,
                              logicalMin: element.logicalMinimum, reportSize: element.reportSize,
                              isFeature: element.isFeature)
            let priority = usages.firstIndex { $0.page == element.usagePage && $0.usage == element.usage } ?? usages.count
            candidates.append((field, priority))
        }
        guard candidates.count == 1 else { return nil }
        return candidates[0].0
    }
}

// MARK: - Endgame Gear (XM2w / OP1W)

/// VID 0x3367, usage page 0xFF01, 64-byte feature report 0xA1. Byte 1 is a status code
/// (0x01 valid, 0x03 busy, 0x07 unsupported, 0x08 asleep); the level is at 16 and a
/// millivolt value at 17. The first read only wakes the receiver, so callers retry.
public enum EndgameGear {
    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = 0xb4
        return Data(packet)
    }
    public enum Status: UInt8 { case valid = 0x01, busy = 0x03, unsupported = 0x07, asleep = 0x08 }

    public static func decode(_ report: Data?) -> BatteryReading? {
        guard var payload = report.map({ [UInt8]($0) }), payload.count >= 18 else { return nil }
        if payload[0] != 0xb4 && payload.count > 1 { payload.removeFirst() }
        guard payload.count >= 18, payload[0] == 0xb4 else { return nil }
        guard payload[1] == Status.valid.rawValue, payload[16] <= 100 else { return nil }
        return BatteryReading(percent: Int(payload[16]))
    }
    /// 2.5–5.0 V only; the receiver reports garbage outside that band.
    public static func voltage(_ report: Data?) -> Int? {
        guard var payload = report.map({ [UInt8]($0) }), payload.count >= 19 else { return nil }
        if payload[0] != 0xb4 && payload.count > 1 { payload.removeFirst() }
        guard payload.count >= 19, payload[0] == 0xb4, payload[1] == Status.valid.rawValue else { return nil }
        let millivolts = Int(payload[17]) | (Int(payload[18]) << 8)
        return (2500...5000).contains(millivolts) ? millivolts : nil
    }
}

// MARK: - VAXEE / ZYGEN

/// VID 0x3057, usage page 0xFF05, feature report 0x0E. Level is reported in 5 % steps.
public enum VAXEE {
    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 64)
        packet[0] = 0xa5; packet[1] = 0x0b; packet[2] = 0x01; packet[3] = 0x01
        return Data(packet)
    }
    public static func decode(_ report: Data?) -> BatteryReading? {
        guard var payload = report.map({ [UInt8]($0) }), payload.count >= 6 else { return nil }
        if payload[0] != 0xa5 && payload.count > 1 { payload.removeFirst() }
        guard payload.count >= 6, payload[0] == 0xa5 else { return nil }
        let step = Int(payload[5])
        guard step >= 0, step <= 20 else { return nil }
        return BatteryReading(percent: step * 5, approximate: true, percentStep: 5)
    }
}

// MARK: - North Edge / Nordic reference receivers (0x1915)

/// VID 0x1915, usage page 0xFFA0, 32-byte feature report 5. Request 0x15 reads the level.
public enum NordicDongle {
    public static func query() -> Data {
        var packet = [UInt8](repeating: 0, count: 32)
        packet[0] = 0x15; packet[3] = 0x01
        return Data(packet)
    }
    public static func decode(_ report: Data?) -> BatteryReading? {
        guard var payload = report.map({ [UInt8]($0) }), payload.count >= 10 else { return nil }
        if payload[0] != 0x15 && payload.count > 1 { payload.removeFirst() }
        guard payload.count >= 10, payload[0] == 0x15, payload[9] <= 100 else { return nil }
        return BatteryReading(percent: Int(payload[9]))
    }
}

// MARK: - Compx (Pulsar / ATK / Corsair / Hitscan)

public enum Compx {
    public static func query(command: UInt8) -> Data? {
        guard command == 3 || command == 4 else { return nil }
        var packet = [UInt8](repeating: 0, count: 16)
        packet[0] = command
        packet[15] = UInt8(truncatingIfNeeded: 0x55 - 8 - Int(command))
        return Data(packet)
    }
    public static func decode(_ report: Data?, reportID: UInt8, command: UInt8) -> BatteryReading? {
        guard reportID == 8, command == 3 || command == 4, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 17 && payload[0] == 8 { payload.removeFirst() }
        guard payload.count == 16, payload[0] == command, payload[1] == 0, payload[2] == 0,
              payload[3] == 0, payload[4] == (command == 3 ? 1 : 2) else { return nil }
        var sum = 8
        for value in payload { sum += Int(value) }
        guard UInt8(truncatingIfNeeded: sum) == 0x55 else { return nil }
        if command == 3 {
            guard payload[5] <= 1 else { return nil }
            return BatteryReading(percent: nil, online: payload[5] == 1)
        }
        guard payload[6] <= 1 else { return nil }
        return BatteryReading.percent(payload[5], charging: payload[6] == 1)
    }
}

// MARK: - MCHOSE

public enum MCHOSE {
    public static func query(payloadLength: Int) -> Data? {
        guard payloadLength == 20 || payloadLength == 64 else { return nil }
        var packet = [UInt8](repeating: 0xff, count: payloadLength)
        packet[0] = 0xf9
        return Data(packet)
    }
    public static func decode(_ report: Data?, reportID: UInt8) -> BatteryReading? {
        guard reportID == 0x11 || reportID == 0x12, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        let expected = reportID == 0x11 ? 20 : 64
        if payload.count == expected + 1 && payload[0] == reportID { payload.removeFirst() }
        guard payload.count == expected else { return nil }
        let decoded = payload.map { $0 ^ 0xff }
        let vendor = UInt16(decoded[1]) | (UInt16(decoded[2]) << 8)
        guard decoded[0] == 6, vendor == 0x5253 || vendor == 0x3837,
              decoded[9] & 8 != 0, decoded[11] <= 1 else { return nil }
        return BatteryReading.percent(decoded[10], charging: decoded[11] == 1)
    }
}

// MARK: - ATK keyboard (V75X)

public enum ATKKeyboard {
    /// ATK V75X speaks this over a 31-byte report; the VGN S99 dongle (same 320f:5088 ID,
    /// same 0xFF1C/0x92 vendor collection) uses the identical frame in a 63-byte report.
    public static func query(sequence: UInt16, length: Int = 31) -> Data {
        var packet = [UInt8](repeating: 0, count: length)
        packet[0] = UInt8(sequence & 0xff); packet[1] = UInt8(sequence >> 8); packet[2] = 0x1a
        return Data(packet)
    }
    public static func decode(_ report: Data?, reportID: UInt8, sequence: UInt16,
                              length: Int = 31) -> BatteryReading? {
        guard reportID == 4, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == length + 1 && payload[0] == reportID { payload.removeFirst() }
        guard payload.count == length, payload[0] == UInt8(sequence & 0xff), payload[1] == UInt8(sequence >> 8),
              payload[2] == 0x1a, payload[3] == 0, payload[4] == 0, payload[5] == 0, payload[6] == 0,
              payload[8] <= 2 else { return nil }
        return BatteryReading.percent(payload[7], charging: payload[8] == 1 || payload[8] == 2)
    }
}

// MARK: - ASUS ROG

public enum ASUS {
    public static func query(keyboard: Bool) -> Data {
        var packet = [UInt8](repeating: 0, count: 63)
        packet[0] = 0x12; packet[1] = keyboard ? 1 : 7
        return Data(packet)
    }
    public static func decode(_ report: Data?, reportID: UInt8, keyboard: Bool) -> BatteryReading? {
        guard reportID == (keyboard ? 2 : 3), var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 64 && payload[0] == reportID { payload.removeFirst() }
        guard payload.count == 63, payload[0] == 0x12, payload[1] == (keyboard ? 1 : 7),
              payload[2] == 0, payload[3] == 0 else { return nil }
        let level = payload[keyboard ? 5 : 4]
        let charge = payload[keyboard ? 8 : 9]
        guard charge <= 1, level != 0 || charge != 0 else { return nil }  // zero on standby is not empty
        return BatteryReading.percent(level, charging: charge == 1)
    }
    public static func pairQuery() -> Data {
        var packet = [UInt8](repeating: 0, count: 63)
        packet[0] = 0xa0
        return Data(packet)
    }
    static let pairedModels: [UInt16: String] = [
        0x1a83: "ROG Azoth", 0x1a85: "ROG Azoth",
        0x1aae: "ROG Strix Scope II 96 Wireless", 0x1aaf: "ROG Strix Scope II 96 Wireless", 0x1ab0: "ROG Strix Scope II 96 Wireless",
        0x1b3f: "ROG Azoth Extreme", 0x1b40: "ROG Azoth Extreme", 0x1b42: "ROG Azoth Extreme",
        0x1c10: "ROG Azoth 96 HE / Lite", 0x1c11: "ROG Azoth 96 HE / Lite", 0x1c12: "ROG Azoth 96 HE / Lite",
        0x1c24: "ROG Azoth X", 0x1c25: "ROG Azoth X", 0x1c26: "ROG Azoth X",
        0x1c2f: "ROG Falcata", 0x1c30: "ROG Falcata", 0x1c31: "ROG Falcata",
        0x1ce8: "ROG Strix Morph 96 Wireless", 0x1ce9: "ROG Strix Morph 96 Wireless", 0x1cea: "ROG Strix Morph 96 Wireless",
        0x1cef: "ROG Azoth Extreme Special Edition", 0x1cf0: "ROG Azoth Extreme Special Edition", 0x1cf1: "ROG Azoth Extreme Special Edition",
    ]
    /// Returns the paired keyboard, or nil when absent or ambiguous.
    public static func pairedKeyboard(_ report: Data?, reportID: UInt8) -> (name: String, pid: UInt16)? {
        guard reportID == 1, var payload = report.map(bytes), !payload.isEmpty else { return nil }
        if payload.count == 64 && payload[0] == 1 { payload.removeFirst() }
        guard payload.count == 63, payload[0] == 0xa0, payload[1] == 0, payload[2] == 0, payload[3] == 0 else { return nil }
        var found: (String, UInt16)?
        var index = 4
        while index + 3 < payload.count {
            let pid = UInt16(payload[index]) | (UInt16(payload[index + 1]) << 8)
            if pid == 0 { break }
            if let name = pairedModels[pid] {
                if found != nil { return nil }  // ambiguous routing must never merge two keyboards
                found = (name, pid)
            }
            index += 4
        }
        return found.map { (name: $0.0, pid: $0.1) }
    }
}