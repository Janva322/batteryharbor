import XCTest
@testable import BatteryHarborCore

/// The device table replaced a hand-written if chain. These tests pin the decisions it makes:
/// one row per device family, including the near misses that must *not* match. A regression in
/// matching, naming or report parameters shows up as a diff against the golden table.
final class RegistryDecisionTests: XCTestCase {
    private func device(vendor: UInt16, product: UInt16, name: String?, transport: String = "USB",
                        page: UInt16, usage: UInt16, location: UInt32 = 0x00110000,
                        interface: Int? = 1, descriptor: Data = Data(),
                        elements: [HIDElementInfo] = []) -> HIDDeviceInfo {
        HIDDeviceInfo(vendorID: vendor, productID: product, product: name, transport: transport,
                      usagePage: page, usage: usage, locationID: location,
                      interfaceNumber: interface, reportDescriptor: descriptor,
                      batteryElements: elements)
    }

    /// Descriptors with the shapes the table asks for. Built by hand so the test does not
    /// depend on a real device's blob.
    private func descriptor(_ shapes: [(id: UInt8, tag: UInt8, length: Int)]) -> Data {
        // A real enough descriptor for HIDReportMatcher: it sums `size * count` for the
        // requested main tag and report ID, so each shape needs its own Report ID, Report
        // Size/Count pair and Main item.
        var bytes: [UInt8] = [0x06, 0x00, 0xff, 0x09, 0x01, 0xa1, 0x01]
        for shape in shapes {
            let main: UInt8 = (shape.tag << 4) | 0x01   // Main item, one data byte (0x02 below)
            bytes += [0x85, shape.id,                   // Report ID
                      0x75, 0x08,                       // Report Size (8 bits)
                      0x95, UInt8(shape.length),        // Report Count
                      main, 0x02]
        }
        bytes += [0xc0]
        return Data(bytes)
    }


    /// A device matrix that covers every rule in `Devices/*.devices` plus the near misses that
    /// the old chain rejected on purpose (wired mice, Bluetooth transports, wrong interface).
    private var matrix: [(String, HIDDeviceInfo)] {
        var cases: [(String, HIDDeviceInfo)] = []
        let hidpp = descriptor([(0x10, 9, 6)])
        let compx = descriptor([(8, 9, 16), (8, 8, 16)])

        // Logitech: named, known-ID and Superstrike branches.
        cases.append(("logitech named", device(vendor: 0x046d, product: 0xc547, name: "USB Receiver",
                                               page: 0xff00, usage: 1, descriptor: hidpp)))
        cases.append(("logitech known id", device(vendor: 0x046d, product: 0xc548, name: "",
                                                  page: 0xff00, usage: 1, descriptor: hidpp)))
        cases.append(("logitech superstrike", device(vendor: 0x046d, product: 0xc54d, name: "Lightspeed",
                                                     page: 0xff00, usage: 1, descriptor: hidpp)))
        cases.append(("wired logitech mouse", device(vendor: 0x046d, product: 0xc094,
                                                     name: "PRO X Superlight", page: 1, usage: 2,
                                                     interface: 0)))
        cases.append(("logitech over BLE", device(vendor: 0x046d, product: 0xc548, name: "USB Receiver",
                                                  transport: "Bluetooth Low Energy", page: 0xff00,
                                                  usage: 1, descriptor: hidpp)))

        // Keychron pair.
        cases.append(("keychron link", device(vendor: 0x3434, product: 0xd030, name: "",
                                              page: 0xff60, usage: 0x61)))
        cases.append(("keychron ultralink", device(vendor: 0x3434, product: 0xd028, name: "",
                                                   page: 0xff00, usage: 1, interface: 4,
                                                   descriptor: descriptor([(0xb3, 9, 63), (0xb4, 8, 63)]))))

        // MCHOSE: exact product string and both feature-report widths.
        cases.append(("mchose k87", device(vendor: 0x3837, product: 0x1015, name: "MCHOSE K87 V3 2.4G",
                                           page: 0xff80, usage: 1)))
        cases.append(("mchose k87 wrong name", device(vendor: 0x3837, product: 0x1015,
                                                      name: "MCHOSE K87 V3", page: 0xff80, usage: 1)))
        cases.append(("mchose l7 r11", device(vendor: 0x5253, product: 0x1020, name: "",
                                              page: 0xff01, usage: 1,
                                              descriptor: descriptor([(0x11, 11, 20)]))))
        cases.append(("mchose l7 r12", device(vendor: 0x5253, product: 0x1020, name: "",
                                              page: 0xff01, usage: 1,
                                              descriptor: descriptor([(0x12, 11, 64)]))))
        cases.append(("mchose a7 r11", device(vendor: 0x3837, product: 0x100b, name: "",
                                              page: 0xff01, usage: 1,
                                              descriptor: descriptor([(0x11, 11, 20)]))))

        // Compx family, including the composite interface that reports 0xff05.
        cases.append(("compx pulsar", device(vendor: 0x3554, product: 0xf508, name: "",
                                             page: 0xff02, usage: 2, descriptor: compx)))
        cases.append(("compx atk a9", device(vendor: 0x373b, product: 0x11d9, name: "",
                                             page: 0xff05, usage: 2, descriptor: compx)))
        cases.append(("compx corsair", device(vendor: 0x1b1c, product: 0x2b2a, name: "",
                                              page: 0xff02, usage: 2, descriptor: compx)))

        // Evision 31 vs 63 byte frames on the same ID.
        cases.append(("atk v75x", device(vendor: 0x320f, product: 0x5088, name: "",
                                         page: 0xff02, usage: 2,
                                         descriptor: descriptor([(4, 9, 31), (4, 8, 31)]))))
        let evision63 = descriptor([(4, 9, 63), (4, 8, 63)])   // starts with a vendor usage page
        cases.append(("vgn s99", device(vendor: 0x320f, product: 0x5088, name: "VGN S99 Keyboard",
                                        page: 1, usage: 6, descriptor: evision63)))
        cases.append(("evision unnamed", device(vendor: 0x320f, product: 0x5088, name: "",
                                                page: 1, usage: 6, descriptor: evision63)))

        // Glorious family incl. LAMZU / WLmouse / MCHOSE A5.
        cases.append(("glorious model o", device(vendor: 0x258a, product: 0x2022, name: "",
                                                 page: 0xffa0, usage: 1,
                                                 descriptor: descriptor([(0, 11, 64)]))))
        cases.append(("lamzu maya x", device(vendor: 0x373e, product: 0x001e, name: "",
                                             page: 0xffff, usage: 0, interface: 2,
                                             descriptor: descriptor([(0, 11, 64)]))))
        cases.append(("mchose a5", device(vendor: 0x2023, product: 0xf013, name: "",
                                          page: 0xffff, usage: 0,
                                          descriptor: descriptor([(0, 11, 64)]))))

        // ASUS: mouse, OMNI receiver, and the OMNI peer interface.
        cases.append(("asus harpe", device(vendor: 0x0b05, product: 0x1ad0, name: "",
                                           page: 0xff01, usage: 3, interface: 2,
                                           descriptor: descriptor([(3, 9, 63), (3, 8, 63)]))))
        cases.append(("asus omni", device(vendor: 0x0b05, product: 0x1ace, name: "",
                                          page: 0xff02, usage: 1, interface: 2,
                                          descriptor: descriptor([(1, 9, 63), (1, 8, 63)]))))
        cases.append(("asus omni no location", device(vendor: 0x0b05, product: 0x1ace, name: "",
                                                      page: 0xff02, usage: 1, location: 0,
                                                      interface: 2,
                                                      descriptor: descriptor([(1, 9, 63), (1, 8, 63)]))))
        cases.append(("asus omni peer", device(vendor: 0x0b05, product: 0x1ace, name: "",
                                               page: 0xff00, usage: 2, interface: 2,
                                               descriptor: descriptor([(2, 9, 63)]))))

        // Remaining singles.
        cases.append(("aula f75", device(vendor: 0x3554, product: 0xfa09, name: "",
                                         page: 0xff02, usage: 0,
                                         descriptor: descriptor([(0x13, 9, 19), (0x13, 8, 19)]))))
        cases.append(("aula sc580", device(vendor: 0x089d, product: 0x062f, name: "",
                                           page: 0xff00, usage: 1,
                                           descriptor: descriptor([(0x0f, 11, 32)]))))
        cases.append(("yjx", HIDDeviceInfo(vendorID: 0xa8a5, productID: 0x2255, product: nil,
                                           usagePage: 1, usage: 2, locationID: 0x00110000,
                                           interfaceNumber: 1,
                                           reportDescriptor: Data([0x06, 0xab, 0xff, 0x09, 0x00,
                                                                   0xa1, 0x01, 0x85, 0xab,
                                                                   0x06, 0x01, 0xff, 0x09, 0x10,
                                                                   0xa1, 0x01, 0x85, 0xf0]))))
        cases.append(("endgame", device(vendor: 0x3367, product: 0x1234, name: "",
                                        page: 0xff01, usage: 1,
                                        descriptor: descriptor([(0xa1, 11, 64)]))))
        cases.append(("vaxee", device(vendor: 0x3057, product: 0x1234, name: "",
                                      page: 0xff05, usage: 0,
                                      descriptor: descriptor([(0x0e, 11, 64)]))))
        cases.append(("nordic", device(vendor: 0x1915, product: 0x1234, name: "",
                                       page: 0xffa0, usage: 0,
                                       descriptor: descriptor([(0x05, 11, 32)]))))
        cases.append(("pmo", device(vendor: 0x36b0, product: 0x3002, name: "",
                                    page: 0xff60, usage: 0x61)))
        cases.append(("steelseries aerox 3", device(vendor: 0x1038, product: 0x1838, name: "",
                                                    page: 0xffc0, usage: 0,
                                                    descriptor: descriptor([(0, 9, 64)]))))
        cases.append(("steelseries unknown pid", device(vendor: 0x1038, product: 0x9999, name: "",
                                                        page: 0xffc0, usage: 0,
                                                        descriptor: descriptor([(0, 9, 64)]))))

        // Razer: keyboards on interface 2, mice on interface 0, and the wrong interface.
        cases.append(("razer blackwidow", device(vendor: 0x1532, product: 0x025c, name: "",
                                                 page: 0xff00, usage: 1, interface: 2)))
        cases.append(("razer viper v3 pro", device(vendor: 0x1532, product: 0x00c1, name: "",
                                                   page: 0xff00, usage: 1, interface: 0)))
        cases.append(("razer cobra hyperspeed", device(vendor: 0x1532, product: 0x00db, name: "",
                                                       page: 0x0001, usage: 2, interface: 0)))
        cases.append(("razer mini layout", device(vendor: 0x1532, product: 0x0271, name: "",
                                                  page: 0xff00, usage: 1, interface: 3)))
        cases.append(("razer wrong interface", device(vendor: 0x1532, product: 0x025c, name: "",
                                                      page: 0xff00, usage: 1, interface: 1)))
        cases.append(("razer unknown pid", device(vendor: 0x1532, product: 0x9999, name: "",
                                                  page: 0xff00, usage: 1, interface: 2)))

        // Standard HID fallback: declared battery usage under a vendor page.
        let standard = Data([0x06, 0x00, 0xff, 0x09, 0x01, 0xa1, 0x01,
                             0x06, 0x06, 0x00, 0x09, 0x20, 0x15, 0x00, 0x25, 0x64,
                             0x75, 0x08, 0x95, 0x01, 0xb1, 0x02, 0xc0])
        cases.append(("standard hid", device(vendor: 0x1234, product: 0x5678, name: "Generic Receiver",
                                             page: 0xff00, usage: 1, descriptor: standard,
                                             elements: [HIDElementInfo(usagePage: 0x0006, usage: 0x0020)])))
        cases.append(("unknown vendor", device(vendor: 0x9999, product: 0x0001, name: "Mystery",
                                               page: 0xff00, usage: 1)))
        return cases
    }

    /// The expected decision for every device in the matrix: kind, display name, category,
    /// transaction byte, battery report ID and payload length. The registry used to be a hand
    /// written if chain; this table is the behaviour contract that replaced it, so a change in
    /// matching, naming or parameters shows up as a diff here.
    private static let golden: [(label: String, kind: String, name: String?, category: String?,
                                 transaction: Int?, reportID: Int?, payloadLength: Int?)] = [
        ("logitech named", "logitech", "USB Receiver", "Mouse", nil, nil, nil),
        ("logitech known id", "logitech", "Logitech Receiver", "Mouse", nil, nil, nil),
        ("logitech superstrike", "logitech", "Lightspeed", "Mouse", nil, nil, nil),
        ("wired logitech mouse", "nil", nil, nil, nil, nil, nil),
        ("logitech over BLE", "nil", nil, nil, nil, nil, nil),
        ("keychron link", "keychronLink", "Keychron Link 键盘", "Keyboard", nil, nil, nil),
        ("keychron ultralink", "keychron", "Keychron Ultra-Link 8K (M5 / M6 8K)", "Mouse", nil, nil, nil),
        ("mchose k87", "qhw", "MCHOSE K87 V3", "Keyboard", nil, nil, nil),
        ("mchose k87 wrong name", "nil", nil, nil, nil, nil, nil),
        ("mchose l7 r11", "mchose", "MCHOSE L7 / M7 Receiver", "Mouse", nil, 17, nil),
        ("mchose l7 r12", "mchose", "MCHOSE L7 / M7 Receiver", "Mouse", nil, 18, nil),
        ("mchose a7 r11", "mchose", "MCHOSE A7 V2 Ultra Receiver", "Mouse", nil, 17, nil),
        ("compx pulsar", "compx", "Pulsar X2 V2 / X2H / X2A / Xlite V3 Receiver", "Mouse", nil, nil, nil),
        ("compx atk a9", "compx", "ATK A9 Pro / 8K dongle", "Mouse", nil, nil, nil),
        ("compx corsair", "compx", "Corsair SABRE v2 PRO ULTRALIGHT", "Mouse", nil, nil, nil),
        ("atk v75x", "atkKeyboard", "ATK V75X", "Keyboard", nil, 4, 31),
        ("vgn s99", "atkKeyboard", "VGN S99", "Keyboard", nil, 4, 63),
        ("evision unnamed", "atkKeyboard", "VGN / ATK 2.4G Keyboard", "Keyboard", nil, 4, 63),
        ("glorious model o", "glorious", "Glorious Model O Wireless", "Mouse", nil, nil, nil),
        ("lamzu maya x", "glorious", "LAMZU Maya X 8K", "Mouse", nil, nil, nil),
        ("mchose a5", "glorious", "MCHOSE A5 Pro Max", "Mouse", nil, nil, nil),
        ("asus harpe", "asusMouse", "ASUS ROG Harpe II Ace / Extreme Receiver", "Mouse", nil, nil, nil),
        ("asus omni", "asusOmni", "ASUS ROG OMNI Keyboard", "Keyboard", nil, nil, nil),
        ("asus omni no location", "nil", nil, nil, nil, nil, nil),
        ("asus omni peer", "nil", nil, nil, nil, nil, nil),
        ("aula f75", "aulaF75", "AULA F75", "Keyboard", nil, nil, nil),
        ("aula sc580", "aulaSC580", "AULA SC580", "Mouse", nil, nil, nil),
        ("yjx", "yjx", "USB Receiver (YJX)", "Mouse", nil, nil, nil),
        ("endgame", "endgameGear", "Endgame Gear XM2w / OP1W Receiver", "Mouse", nil, nil, nil),
        ("vaxee", "vaxee", "VAXEE / ZYGEN Wireless Receiver", "Mouse", nil, nil, nil),
        ("nordic", "nordicDongle", "Nordic 2.4G Receiver", "Mouse", nil, nil, nil),
        ("pmo", "pmo", "PMO80 键盘", "Keyboard", nil, nil, nil),
        ("steelseries aerox 3", "steelSeries", "SteelSeries Aerox 3 Wireless", "Mouse", nil, nil, nil),
        ("steelseries unknown pid", "nil", nil, nil, nil, nil, nil),
        ("razer blackwidow", "razer", "Razer BlackWidow V3 Pro", "Keyboard", 159, nil, nil),
        ("razer viper v3 pro", "razer", "Razer Viper V3 Pro", "Mouse", 31, nil, nil),
        ("razer cobra hyperspeed", "razer", "Razer Cobra HyperSpeed", "Mouse", 31, nil, nil),
        ("razer mini layout", "razer", "Razer BlackWidow V3 Mini HyperSpeed", "Keyboard", 159, nil, nil),
        ("razer wrong interface", "nil", nil, nil, nil, nil, nil),
        ("razer unknown pid", "nil", nil, nil, nil, nil, nil),
        ("standard hid", "standardHID", "Generic Receiver", "Accessory", nil, nil, nil),
        ("unknown vendor", "nil", nil, nil, nil, nil, nil)
    ]

    func testEveryDeviceDecidesToItsRecordedProfile() {
        var seen = Set<String>()
        for (label, device) in matrix {
            let entry = Self.golden.first { $0.label == label }
            XCTAssertNotNil(entry, "no golden expectation for \(label)")
            guard let entry else { continue }
            seen.insert(label)
            let profile = ReceiverTable.profile(for: device)
            XCTAssertEqual(profile?.kind.rawValue ?? "nil", entry.kind, "\(label): kind")
            XCTAssertEqual(profile?.name, entry.name, "\(label): name")
            XCTAssertEqual(profile?.category, entry.category, "\(label): category")
            XCTAssertEqual(profile?.transaction.map(Int.init), entry.transaction, "\(label): transaction")
            XCTAssertEqual(profile?.reportID.map(Int.init), entry.reportID, "\(label): reportID")
            XCTAssertEqual(profile?.payloadLength, entry.payloadLength, "\(label): payloadLength")
        }
        // A golden row with no matching device is a leftover from a renamed case.
        XCTAssertEqual(seen, Set(Self.golden.map(\.label)), "golden rows and devices disagree")
    }

    /// The table's own invariants: ids unique, peers resolve, and every battery record names a
    /// protocol that the engine can query.
    func testRegistryIsInternallyConsistent() {
        let records = DeviceRegistry.records
        XCTAssertFalse(records.isEmpty)
        XCTAssertEqual(Set(records.map(\.id)).count, records.count, "record ids must be unique")
        for record in records {
            if let peer = record.peer {
                let target = DeviceRegistry.peerRecord(for: record)
                XCTAssertNotNil(target, "\(record.id) points at a missing peer \(peer)")
                XCTAssertEqual(target?.protocolID, record.protocolID,
                               "\(record.id) and its peer must share a protocol")
            }
            XCTAssertFalse(record.verified.isEmpty, "\(record.id) has no Verified evidence")
            if record.role == .battery {
                XCTAssertFalse(record.match.vids.isEmpty || (record.match.pids.isEmpty && !record.match.anyPID),
                               "\(record.id) would match every device")
            }
        }
    }

    /// Product-name matching decides whether a rule fires, so its edge cases are pinned here:
    /// a pattern without `*` must equal the whole string, and a pattern with `*` must anchor
    /// where it says it does.
    func testProductGlobSemantics() {
        let cases: [(pattern: String, text: String, matches: Bool)] = [
            ("*receiver*", "USB Receiver", true),
            ("*receiver*", "2.4G RECEIVER", true),
            ("*receiver*", "Logitech Wireless", false),
            ("*S99*", "VGN S99 2.4G Dongle", true),
            ("*S99*", "VGN K99", false),
            ("MCHOSE K87 V3 2.4G", "mchose k87 v3 2.4g", true),
            ("MCHOSE K87 V3 2.4G", "MCHOSE K87 V3 2.4G Extra", false),
            ("MCHOSE K87 V3 2.4G", "MCHOSE K87 V3", false),
            ("receiver", "my receiver", false),
            ("*receiver", "USB receiver", true),
            ("*receiver", "receiver X", false),
            ("receiver*", "receiver X", true),
            ("receiver*", "USB receiver", false),
            ("*", "anything", true),
            ("a*b*c", "axxbyyc", true),
            ("a*b*c", "axxcyy", false),
        ]
        for item in cases {
            XCTAssertEqual(MatchSpec.glob(item.pattern, matches: item.text), item.matches,
                           "glob(\(item.pattern), \(item.text))")
        }
    }

    /// `decide` explains itself: a rejected rule reports the first unmet requirement, which is
    /// what `--probe decide` prints.
    func testDecisionExplainsWhyADeviceWasRejected() {
        let unknown = device(vendor: 0x9999, product: 0x0001, name: "Mystery",
                             page: 0xff00, usage: 1)
        let decision = DeviceRegistry.decide(for: unknown)
        XCTAssertNil(decision.profile)
        XCTAssertFalse(decision.evaluated.isEmpty)
        XCTAssertTrue(decision.evaluated.allSatisfy { $0.unmet != nil })
        let logitech = decision.evaluated.first { $0.id == "logitech.known" }
        XCTAssertNotNil(logitech)
        XCTAssertTrue(logitech?.unmet?.contains("vendor 9999") == true, "got \(logitech?.unmet ?? "nil")")
    }
}