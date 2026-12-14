import Foundation
import BatteryHarborCore

struct EarbudLevels: Equatable {
    let left: Int?
    let right: Int?
    /// AirPods advertisements also carry the case level and a charging bit per component.
    /// Optional so a `system_profiler` row that only has left/right still fits.
    var caseLevel: Int? = nil
    var leftCharging: Bool? = nil
    var rightCharging: Bool? = nil
    var caseCharging: Bool? = nil
}

/// Sensor publications update the model. Rendering a row only looks up its last result.
@MainActor
final class BatteryRuntimeStore {
    enum Source: String, Codable { case receiver, ble, apple, classicHID }
    private enum Part: String, Codable { case device, left, right }
    private struct Key: Hashable, Codable {
        let source: Source
        let id: String
        let part: Part
    }
    private struct Record<Summary: Codable>: Codable {
        let product: String?
        let updated: Date
        let summary: Summary
    }
    private struct Archive<Summary: Codable>: Codable {
        let algorithmVersion: Int
        let records: [Key: Record<Summary>]
    }
    private struct LegacySummary: Codable {
        struct Interval: Codable { let drop: Int; let seconds: Double; let falls: Int }
        let recent: [Interval]
        let pending: Interval
    }
    private final class Entry {
        let product: String?
        var updated: Date
        var model: DischargeEstimator
        init(_ record: Record<DischargeEstimator.Summary>) {
            product = record.product
            updated = record.updated
            model = DischargeEstimator(summary: record.summary)
        }
    }
    private struct Result {
        let stamp: Date
        let local: DeviceRuntime?
        let hardware: BatteryTimeStatus?
    }

    static let storageKey = "PeripheralRuntimeSummary.v2"
    static let legacyKey = "PeripheralRuntimeSummary.v1"
    static let maximumBatteries = 64
    private static let retention = Double(DischargeEstimator.Policy.bucketCount) * DischargeEstimator.Policy.bucketSeconds
    private let defaults: UserDefaults
    private var entries: [Key: Entry] = [:]
    private var results: [Source: [String: Result]] = [:]
    private var dirty = false
    private var lastCheckpoint: Date
    private var acceptAfter = Date.distantPast

    init(defaults: UserDefaults, now: Date = Date()) {
        self.defaults = defaults
        lastCheckpoint = now
        let decoder = PropertyListDecoder()
        if let data = defaults.data(forKey: Self.storageKey),
           let archive = try? decoder.decode(Archive<DischargeEstimator.Summary>.self, from: data),
           archive.algorithmVersion == DischargeEstimator.Policy.version {
            entries = archive.records.mapValues(Entry.init)
            prune(at: now)
            flush()
        } else if let data = defaults.data(forKey: Self.legacyKey),
                  let old = try? decoder.decode(Archive<LegacySummary>.self, from: data), old.algorithmVersion == 1 {
            for (key, record) in old.records {
                let s = record.summary, all = s.recent + [s.pending]
                let seconds = all.reduce(0) { $0 + $1.seconds }
                let summary = DischargeEstimator.Summary(legacyDrop: all.reduce(0) { $0 + $1.drop },
                    seconds: seconds, falls: all.reduce(0) { $0 + $1.falls },
                    closedSeconds: seconds - (s.pending.falls == 0 ? s.pending.seconds : 0), updated: record.updated)
                if summary.hasObservations {
                    entries[key] = Entry(.init(product: record.product, updated: record.updated, summary: summary))
                }
            }
            dirty = true
            prune(at: now)
            flush()
            if !dirty { defaults.removeObject(forKey: Self.legacyKey) }
        }
    }

    func update(_ devices: [UIDevice], source: Source, maxGap: TimeInterval,
                deleted: [String: Bool], now: Date = Date()) {
        if now < lastCheckpoint {
            prune(at: now)
            lastCheckpoint = now
        }
        var seen = Set<Key>()
        var output: [String: Result] = [:]
        for device in devices {
            guard deleted[device.id] == nil, device.connected, device.isLive,
                  let percent = device.currentBatteryPercent, let stamp = device.updated,
                  stamp > acceptAfter, stamp <= now else { continue }
            let hardware = device.reportedTime.flatMap { $0.updated > acceptAfter && $0.isFresh(at: now) ? $0 : nil }
            if !device.runtimeEligible {
                // A personal device can report its own time even when its name-based
                // identity or transport changes make local discharge training ambiguous.
                if source == .apple, hardware?.minutes != nil, hardware?.charging == false, device.chargeIndicator == nil {
                    output[device.id] = Result(stamp: stamp, local: nil, hardware: hardware)
                }
                continue
            }
            let product = source == .receiver ? device.name : nil

            func sample(_ level: Int?, part: Part, charging: Bool?, full: Bool?) -> DeviceRuntime? {
                guard let level, (0...100).contains(level), charging != true, full != true else { return nil }
                let key = Key(source: source, id: device.id, part: part)
                seen.insert(key)
                let entry: Entry
                if let saved = entries[key], saved.product == product, stamp.timeIntervalSince(saved.updated) < Self.retention {
                    guard stamp >= saved.updated else { return nil }
                    entry = saved
                } else {
                    if entries[key]?.model.summary.hasObservations == true { dirty = true }
                    entry = Entry(.init(product: product, updated: stamp, summary: .init()))
                    entries[key] = entry
                }
                entry.updated = stamp
                let estimate = entry.model.observe(percent: level, at: stamp, charging: charging, full: full,
                    quantum: device.percentStep, maxGap: maxGap, connectedSince: device.sampledSince)
                dirty = dirty || entry.model.didAccumulate
                var result: DeviceRuntime
                switch estimate {
                case let .hours(h): result = .estimate(hours: h)
                case let .range(low, high, variable):
                    if let rate = entry.model.observation.pointsPerHour {
                        result = .estimate(hours: Double(level) / rate, source: variable ? .changing : .lastStep)
                    } else {
                        result = .range(hours: low...high, basis: variable ? .changing : .early)
                    }
                case .learning: result = .reference(for: device, percent: level)
                case .unavailable: return nil
                }
                result.observation = entry.model.observation
                return result
            }

            let local: DeviceRuntime?
            if let ears = device.earbudComponents?.levels {
                let unassignedCharge = ears.leftCharging == nil && ears.rightCharging == nil && ears.caseCharging == nil
                let fallback = unassignedCharge ? device.charging : nil
                local = DeviceRuntime.earbuds(
                    left: sample(ears.left, part: .left, charging: ears.leftCharging ?? fallback, full: unassignedCharge ? device.full : nil),
                    right: sample(ears.right, part: .right, charging: ears.rightCharging ?? fallback, full: unassignedCharge ? device.full : nil))
            } else {
                guard device.chargeIndicator == nil, hardware?.charging != true else { continue }
                local = sample(percent, part: .device, charging: device.charging, full: device.full)
            }
            output[device.id] = Result(stamp: stamp, local: local, hardware: device.earbudComponents == nil ? hardware : nil)
        }
        for (key, entry) in entries where key.source == source && entry.model.isObserving && !seen.contains(key) {
            entry.model.interrupt()
        }
        results[source] = output
        if entries.count > Self.maximumBatteries { prune(at: now) }
        if now.timeIntervalSince(lastCheckpoint) >= DischargeEstimator.Policy.bucketSeconds {
            prune(at: now)
            flush()
            lastCheckpoint = now
        }
    }

    func result(for device: UIDevice, source: Source, now: Date = Date()) -> DeviceRuntime? {
        guard device.connected, device.isLive, device.currentBatteryPercent != nil,
              device.earbudComponents != nil || device.chargeIndicator == nil,
              let value = results[source]?[device.id], value.stamp == device.updated else { return nil }
        if let time = value.hardware, time.isFresh(at: now), let minutes = time.minutes {
            return .estimate(hours: Double(minutes) / 60, source: .hardware)
        }
        return value.local
    }

    private func prune(at now: Date) {
        let count = entries.count
        entries = entries.filter { (0..<Self.retention).contains(now.timeIntervalSince($0.value.updated)) }
        for entry in entries.values where entry.model.expireHistory(at: now) { dirty = true }
        if entries.count > Self.maximumBatteries {
            let oldest = entries.sorted { $0.value.updated < $1.value.updated }.prefix(entries.count - Self.maximumBatteries)
            for (key, _) in oldest { entries.removeValue(forKey: key) }
        }
        dirty = dirty || count != entries.count
    }

    func interrupt(acceptNewerThan stamp: Date) {
        for entry in entries.values { entry.model.interrupt() }
        results.removeAll()
        acceptAfter = stamp
        flush()
    }

    func forget(_ id: String) {
        for source in results.keys { results[source]?.removeValue(forKey: id) }
        let count = entries.count
        entries = entries.filter { $0.key.id != id }
        dirty = dirty || entries.count != count
        flush()
    }

    func flush() {
        guard dirty else { return }
        let records = entries.compactMapValues { entry -> Record<DischargeEstimator.Summary>? in
            guard entry.model.summary.hasObservations else { return nil }
            return Record(product: entry.product, updated: entry.updated, summary: entry.model.summary)
        }
        if records.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            let archive = Archive(algorithmVersion: DischargeEstimator.Policy.version, records: records)
            guard let data = try? PropertyListEncoder().encode(archive) else { return }
            defaults.set(data, forKey: Self.storageKey)
        }
        dirty = false
    }
}
