import Foundation
import Combine
import IOKit.hid

public struct DeviceSample: Equatable, Sendable {
    public var percent: Int?
    public var charging: Bool?
    public var full: Bool?
    public var approximate: Bool = false
    public var percentStep: Int
    public var updated: Date

    public init(reading: BatteryReading, at date: Date = Date()) {
        percent = reading.percent
        charging = reading.charging
        full = reading.full
        approximate = reading.approximate
        percentStep = reading.percentStep
        updated = date
    }

    public var charge: ChargeState { ChargeState(charging: charging, full: full) }
}

public struct WirelessRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var physical: String
    public var slot: Int
    public var name: String
    public var category: String
    public var status: String
    public var sample: DeviceSample?
    /// Legacy property: this is USB receiver presence, not peripheral connectivity.
    public var connected: Bool
    public var receiverPresent: Bool { connected }
    public var peripheralLink: WirelessPeripheralLink
    public var readingAvailability: WirelessReadingAvailability
    public var readIssue: WirelessReadIssue?
    public var mapped: Bool
    public var published: Bool
    public var selectable: Bool
    public var fresh: Bool
    public var sampledSince: Date?
    public var isBluetooth: Bool { false }
}

/// 2.4 GHz receiver engine: enumerate, schedule, query, cache, publish.
///
/// Concurrency contract (this type is `@unchecked Sendable`, so the rules are explicit):
/// - Lifecycle state (`phase`, `generation`, `scanThread`, `engineRunLoop`) lives behind
///   `gate`, an `NSCondition`. It is separate from `lock` because `stop()` must hand off to
///   `start()` while the scan thread is still unwinding, and the thread broadcasts its own
///   retirement.
/// - Published/observed state (`rows`, `known`, `samples`, `observations`, `published`,
///   `listeners`, …) lives behind `lock`. Critical sections never call out: driver calls,
///   `publisher` calls and `channel.close()` all happen after the lock is released.
/// - Everything else (`jobs`, `features`, `names`, `enumerated`, `linkAttempts`,
///   `lastEnumerate`, `scans`, `access`) is confined to the scan thread, or to the owning
///   thread when no scan thread has been started (`pollOnce()` replays in tests).
///
/// One thread owns every HID channel so the listener protocols keep their run loop alive.
/// Receivers have independent due times. Slow sweeps yield to other due jobs rather than
/// completing their entire scan before the next receiver can run.
public final class BatteryEngine: @unchecked Sendable {
    /// One receiver and when it is next due.
    private struct Job {
        var device: ReceiverEndpoint
        var kind: ReceiverKind
        /// Input reports the device table says this receiver answers on. Empty means "accept
        /// any", which is what the table leaves out for protocols that never filter.
        var inputReports: Set<UInt32> = []
        var name: String
        var dueAt: TimeInterval
        var failures: Int
        var requestedFullSweep = false
        var activeTargets: Set<String> = []
        var logitechSweep: LogitechSweep?
    }

    private struct LogitechSweep {
        var remainingSlots: ArraySlice<UInt8>
        let knownSlots: Set<UInt8>
        var current = LogitechSlotQuery()
        var foundReading = false
    }

    private struct LogitechSlotQuery {
        var feature: UInt16 = 0x1004
        var index: UInt8?
        var retriedIndex = false
        var sawRejection = false
    }

    private enum QueryOutcome {
        case complete(produced: Bool)
        case deferred
    }

    private let lock = NSLock()
    private let source: ReceiverSource
    private let preferences: ReceiverPreferences
    private let publisher: any ReceiverPowerSourceSink
    private let clock: ReceiverClock
    private let waitForInputMonitoring: Bool
    /// Set only in an isolated, one-pass support session; never inherits live preferences.
    private let supportSlot: UInt8?
    private var known: [String: (physical: String, name: String, category: String)] = [:]
    private var samples: [String: DeviceSample] = [:]
    private var observations: [String: WirelessObservation] = [:]
    /// Interface failures apply to a whole receiver; read outcomes belong to individual slots.
    private var receiverProblems: [String: WirelessReadProblem] = [:]
    private struct PublishedReading: Equatable {
        let reading: BatteryReading
        let name: String
        let category: String
    }
    private var published: [String: PublishedReading] = [:]
    private var listeners: [String: any ReceiverChannel] = [:]
    /// Resolved HID++ feature indices and device names, so a due pass does not rediscover them.
    private var features: [String: [UInt16: UInt8]] = [:]
    private var names: [String: (name: String, category: String)] = [:]
    private var jobs: [String: Job] = [:]
    /// Last enumeration, kept for the ASUS OMNI paired-keyboard lookup.
    private var enumerated: [ReceiverEndpoint] = []
    /// Receivers that look wireless but have no protocol; surfaced once so users can report them.
    private var unsupported: Set<String> = []
    private var refreshTargets: [String: Set<String>] = [:]
    private var deletionTargets: Set<String> = []
    private var linkAttempts: [String: TimeInterval] = [:]
    private var sampleVersions: [String: UInt64] = [:]
    private var rows: [WirelessRow] = []
    private var forcePoll = true
    private var needsPublish = false
    private var lastEnumerate: TimeInterval?
    private var lastAccess: IOHIDAccessType
    /// Lifecycle bookkeeping lives behind `gate`, never behind `lock`: `stop()` must be
    /// able to hand off to `start()` while the scan thread is unwinding, and the thread
    /// itself needs a condition to broadcast on when it is gone.
    private let gate = NSCondition()
    private var phase: Phase = .stopped
    private var generation: UInt64 = 0
    private var scanThread: Thread?
    private var engineRunLoop: CFRunLoop?
    private var scans = 0
    private var access: IOHIDAccessType

    /// The scan loop's own lifecycle. A `stop()` only requests the transition; the
    /// thread confirms it by moving back to `.stopped` and broadcasting.
    private enum Phase {
        case stopped, running, stopping
    }

    /// Errors surface only after this grace period without a fresh sample.
    public static let errorGrace: TimeInterval = 1800
    /// How often the HID device list is rebuilt. Plug/unplug shows up within this window.
    public static let enumerateInterval: TimeInterval = 10
    /// Loop wake-up. Kept short so a forced refresh is served in about a second.
    public static let tickInterval: TimeInterval = 1
    /// App-level query budget per pass. IOKit calls already in the driver may overrun it.
    public static let passBudget: TimeInterval = 2
    /// Completed passes over the HID device list, exposed so the scan cadence can be checked.
    public var scanCount: Int { lock.lock(); defer { lock.unlock() }; return scans }
    /// The current Input Monitoring access, independent of any specific read failure.
    public var hidAccess: IOHIDAccessType { lock.withLock { access } }

    /// May be true before a multi-slot receiver has yielded any individual device row.
    public var needsInputMonitoring: Bool {
        lock.withLock {
            if waitForInputMonitoring, access != kIOHIDAccessTypeGranted, !jobs.isEmpty { return true }
            return receiverProblems.values.contains { $0.issue == .inputMonitoringDenied }
        }
    }

    private let changes = PassthroughSubject<[WirelessRow], Never>()
    public var rowChanges: AnyPublisher<[WirelessRow], Never> { changes.eraseToAnyPublisher() }

    public var snapshot: [WirelessRow] { lock.lock(); defer { lock.unlock() }; return rows }

    /// Interactive use waits for an explicit grant; diagnostic probes opt into existing
    /// read attempts when invoked from the command line.
    public convenience init(waitForInputMonitoring: Bool = false) {
        self.init(source: .system, preferences: .system, publisher: PowerSourcePublisher(),
                  waitForInputMonitoring: waitForInputMonitoring)
    }

    init(source: ReceiverSource, preferences: ReceiverPreferences, publisher: any ReceiverPowerSourceSink,
         clock: ReceiverClock = .system, supportSlot: UInt8? = nil, waitForInputMonitoring: Bool = false) {
        self.source = source
        self.preferences = preferences
        self.publisher = publisher
        self.clock = clock
        self.supportSlot = supportSlot
        self.waitForInputMonitoring = waitForInputMonitoring
        let initialAccess = source.inputAccess()
        lastAccess = initialAccess
        access = initialAccess
        preferences.migrateHiddenDevicesIfNeeded()
        loadPersisted()
    }

    /// How long `start()` waits for a stopping scan thread to retire. Comfortably longer
    /// than one pass plus the tick interval, so this only trips when IOKit blocks.
    private static let retireTimeout: TimeInterval = 5

    private var stopping: Bool { gate.withLock { phase == .stopping } }

    // MARK: lifecycle
    /// Starts the scan thread. A second call while running is a no-op; a call while a
    /// previous thread is still retiring waits (bounded) for it and then starts again —
    /// the old code dropped the restart on the floor and left the engine permanently idle.
    public func start() {
        gate.lock()
        if phase == .stopping {
            let deadline = Date().addingTimeInterval(Self.retireTimeout)
            while phase == .stopping, gate.wait(until: deadline) {}
        }
        guard phase == .stopped else { gate.unlock(); return }
        generation &+= 1
        let gen = generation
        phase = .running
        gate.unlock()

        lock.lock()
        forcePoll = true                                // a fresh start enumerates on its first tick
        lock.unlock()

        let thread = Thread { [weak self] in self?.run(generation: gen) }
        thread.name = "BatteryHarbor HID"
        gate.lock()
        scanThread = thread
        engineRunLoop = nil                             // published by the new thread once it boots
        gate.unlock()
        thread.start()
    }

    /// Asynchronous: the loop leaves after the pass in flight. `isRunning` reports when it is gone.
    public func stop() {
        gate.lock()
        guard phase == .running else { gate.unlock(); return }
        phase = .stopping
        let runLoop = engineRunLoop
        gate.unlock()
        // Do not wait out the 1 s tick when the caller wants the thread gone.
        if let runLoop { CFRunLoopWakeUp(runLoop) }
    }

    /// Whether the scan thread is still alive; `start()` after `stop()` needs this to go false.
    public var isRunning: Bool { gate.withLock { phase != .stopped } }
    public func kick() {
        lock.lock(); forcePoll = true; lock.unlock()
    }
    public func refresh(identity: String) {
        guard let physical = Self.physicalID(of: identity) else { return }
        lock.withLock { _ = refreshTargets[physical, default: []].insert(identity) }
    }
    public func forget(identity: String) {
        lock.lock(); deletionTargets.insert(identity); lock.unlock()
    }
    /// A mapping change needs reconciliation, not another hardware query.
    public func settingsChanged() {
        lock.withLock { needsPublish = true }
    }

    private func run(generation gen: UInt64) {
        // Publish this thread's run loop so `stop()` can wake it instead of waiting a
        // full tick, and so the exit path can unschedule from the loop that scheduled.
        let runLoop = CFRunLoopGetCurrent()
        gate.lock()
        if generation == gen { engineRunLoop = runLoop }
        gate.unlock()

        // This run loop is also how the listener channels (Keychron Link, YJX) receive their
        // reports, but a mode with no sources or timers makes `CFRunLoopRunInMode` return at
        // once — so the wait below never waited and the scan ran back to back, thousands of
        // times a second. The parking timer keeps the mode alive so the wait actually waits.
        if let parking = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1e10, 0, 0, 0, { _ in }) {
            CFRunLoopAddTimer(runLoop, parking, .defaultMode)
        }
        while true {
            if stopping { break }
            // A background Thread starts without an autorelease pool, so the Foundation
            // temporaries a pass creates would otherwise live until the process exits.
            autoreleasepool { pollOnce() }
            if stopping { break }
            CFRunLoopRunInMode(.defaultMode, Self.tickInterval, false)
        }
        // Listener channels stay open across passes; close them on the scan thread (the thread
        // that scheduled them) before dropping the references.
        closeListeners()
        // Withdraw under the lock: the loop-owned state is guarded, and `stop()` promises
        // the withdrawal has happened by the time `isRunning` goes false.
        let withdrawn = lock.withLock { () -> [String] in
            let keys = Array(published.keys)
            published.removeAll()
            return keys
        }
        for key in withdrawn { publisher.withdraw(identity: key) }
        lock.withLock {
            observations.removeAll()
            receiverProblems.removeAll()
        }
        // Only retire the phase this thread owns: a `start()` that timed out waiting may
        // already have spawned a successor, whose state must survive this exit path.
        gate.lock()
        if generation == gen {
            engineRunLoop = nil
            scanThread = nil
            phase = .stopped
            gate.broadcast()
        }
        gate.unlock()
    }

    private func closeListeners() {
        let all = lock.withLock { () -> [any ReceiverChannel] in
            let channels = Array(listeners.values)
            listeners.removeAll()
            return channels
        }
        for channel in all { channel.close() }
    }

    /// Listener channels are shared between the scan thread (which opens them) and the
    /// support-session/teardown paths, so they live behind the lock; `close()` itself runs
    /// outside it because a driver call must never happen inside a critical section.
    private func listener(for physical: String) -> (any ReceiverChannel)? {
        lock.withLock { listeners[physical] }
    }

    private func setListener(_ channel: (any ReceiverChannel)?, for physical: String) {
        let replaced = lock.withLock { () -> (any ReceiverChannel)? in
            let previous = listeners[physical]
            listeners[physical] = channel
            return previous === channel ? nil : previous
        }
        replaced?.close()
    }

    /// Run a single step and keep the result solely as a shareable typed summary.
    /// The caller owns this engine and supplies only endpoints for the selected receiver.
    func captureSupportReading(physical: String, slot: UInt8) -> ReceiverSupportReport.Reading {
        precondition(supportSlot == slot)
        defer { closeListeners() }
        pollOnce()
        let id = logicalID(physical, Int(slot))
        return lock.withLock {
            let row = rows.first { $0.id == id }
            let observed = observations[id]
            let completed = jobs[physical]?.requestedFullSweep == false
            return ReceiverSupportReport.Reading(
                slot: slot, outcome: completed ? .completed : .budgetLimited,
                peripheralLink: row?.peripheralLink ?? observed?.link ?? .unconfirmed,
                availability: row?.readingAvailability ?? .unavailable,
                issue: row?.readIssue ?? receiverProblems[physical]?.issue ?? observed?.problem?.issue,
                percent: row?.sample?.percent, charging: row?.sample?.charging,
                full: row?.sample?.full, approximate: row?.sample?.approximate)
        }
    }

    // MARK: scheduling
    /// One scheduler step. Only call on the engine thread, or drive steps directly in a
    /// replay that has not started the thread.
    func pollOnce() {
        let now = clock.uptime()
        let forced = lock.withLock { () -> Bool in
            let value = forcePoll
            forcePoll = false
            return value
        }
        let accessChanged = waitForInputMonitoring && source.inputAccess() != hidAccess
        if forced || accessChanged || (lastEnumerate.map { now - $0 >= Self.enumerateInterval } ?? true) {
            enumerate(now: now, forced: forced)
        }
        if !waitForInputMonitoring || hidAccess == kIOHIDAccessTypeGranted {
            let queryStart = clock.uptime()
            makeRefreshTargetsDue(at: queryStart)
            drain(now: queryStart)
        }
        if lock.withLock({ needsPublish }) { publishCurrentRows() }
    }

    private func makeRefreshTargetsDue(at now: TimeInterval) {
        lock.withLock {
            for physical in refreshTargets.keys {
                if let job = jobs[physical], job.dueAt > now { jobs[physical]?.dueAt = now }
            }
        }
    }

    private func takeJob(dueBy now: TimeInterval, visited: Set<String>) -> (String, Job)? {
        lock.withLock {
            let due = jobs.lazy.filter { !visited.contains($0.key) && $0.value.dueAt <= now }
            guard let (physical, candidate) = due.min(by: { lhs, rhs in
                lhs.value.dueAt == rhs.value.dueAt ? lhs.key < rhs.key : lhs.value.dueAt < rhs.value.dueAt
            }) else { return nil }
            var job = candidate
            // Claim only the requests that are already present. A refresh arriving inside a
            // query is left in this queue for the next pass instead of being cleared at finish.
            if job.logitechSweep == nil, let requested = refreshTargets.removeValue(forKey: physical),
               !job.requestedFullSweep {
                job.activeTargets.formUnion(requested)
            }
            return (physical, job)
        }
    }

    private func drain(now: TimeInterval) {
        let deadline = now + Self.passBudget
        var visited = Set<String>()
        while !isStopping, clock.uptime() < deadline,
              let (physical, candidate) = takeJob(dueBy: now, visited: visited) {
            let firstAttempt = visited.isEmpty
            visited.insert(physical)
            var job = candidate
            let budget = ReceiverQueryBudget(deadline: deadline, uptime: clock.uptime)
            switch run(&job, physical: physical, budget: budget) {
            case .deferred:
                // A job that could not even start a query keeps its place ahead of a job
                // that already used this pass. Rotate the first attempt even if opening its
                // channel consumed the entire window.
                if budget.overranOperationWindow {
                    // Keep partial progress, but a repeatedly stalled driver must not cause
                    // another blocking hardware call on every wake of the scan loop.
                    job.dueAt = clock.uptime() + ReportPolicy.retryDelay
                } else if firstAttempt || budget.startedQuery {
                    job.dueAt = clock.uptime()
                }
            case .complete(let produced):
                job.requestedFullSweep = false
                job.activeTargets.removeAll()
                job.logitechSweep = nil
                job.failures = produced ? 0 : job.failures + 1
                job.dueAt = ReportPolicy.nextDue(now: clock.uptime(), produced: produced,
                                                failures: job.failures, interval: preferences.interval,
                                                jitter: produced ? Double.random(in: 0...60) : 0)
            }
            lock.withLock { jobs[physical] = job }
        }
        if !visited.isEmpty { publishCurrentRows() }
    }

    private func publishCurrentRows(present enumeratedPresent: Set<String>? = nil) {
        lock.withLock { needsPublish = false }
        let present = enumeratedPresent ?? presentSet()
        let interval = preferences.interval
        reconcile(present: present, interval: interval)
        buildRows(present: present, interval: interval)
    }

    private func presentSet() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return Set(jobs.keys).union(unsupported)
    }

    /// `app.batteryharbor.<vid>:<pid>:<location>.<slot>` → `<vid>:<pid>:<location>`.
    static func physicalID(of identity: String) -> String? {
        guard identity.hasPrefix(Preferences.identityPrefix) else { return nil }
        let rest = identity.dropFirst(Preferences.identityPrefix.count)
        guard let dot = rest.lastIndex(of: ".") else { return nil }
        let physical = String(rest[rest.startIndex..<dot])
        return physical.isEmpty ? nil : physical
    }

    private func sampleVersion(physical: String) -> UInt64 {
        lock.withLock { sampleVersions[physical, default: 0] }
    }

    // MARK: enumeration
    private func enumerate(now: TimeInterval, forced: Bool) {
        lock.lock(); scans += 1; lock.unlock()
        lastEnumerate = now
        let devices = source.enumerate()
        enumerated = devices
        let classified = devices.map { (device: $0, profile: ReceiverTable.profile(for: $0.info)) }
        // One USB receiver can expose several interfaces. Prefer its known vendor protocol
        // over the standard-HID fallback even if IOKit enumerated the fallback first.
        let ordered = classified.filter { $0.profile != nil && $0.profile?.kind != .standardHID }
            + classified.filter { $0.profile?.kind == .standardHID }
            + classified.filter { $0.profile == nil }

        var present = Set(classified.compactMap { $0.profile == nil ? nil : $0.device.info.physicalID })
        applyDeletions(present: present)
        adoptMovedReceivers(present: present)

        let granted = source.inputAccess()
        lock.lock(); access = granted; lock.unlock()
        let becameGranted = granted == kIOHIDAccessTypeGranted && lastAccess != granted
        let lostGrant = waitForInputMonitoring && granted != kIOHIDAccessTypeGranted && lastAccess == kIOHIDAccessTypeGranted
        lastAccess = granted
        let forceAll = forced || becameGranted

        var seen = Set<String>()
        var unrecognized = Set<String>()
        var replacedInterfaces = Set<String>()
        for (device, profile) in ordered {
            let info = device.info
            guard info.isUSB else { continue }
            let kind = profile?.kind ?? .none
            // The table says which input reports this receiver answers on; empty means "any",
            // which is what protocols that never filter their replies leave out.
            let reports = Set(DeviceRegistry.decide(for: info).record?.inputReports ?? [])
            if kind == .none {
                // Only flag a dongle that has no matched interface at all: a receiver's second
                // vendor collection must not shadow the interface that carries the protocol.
                if ReceiverTable.looksLikeReceiver(info), !present.contains(info.physicalID),
                   unrecognized.insert(info.physicalID).inserted {
                    // It must count as present, or the placeholder row says "receiver not
                    // connected" while the dongle is sitting in a port.
                    present.insert(info.physicalID)
                    remember(identity: logicalID(info.physicalID, 0), physical: info.physicalID,
                             name: info.product ?? "USB Receiver", category: "Accessory")
                }
                continue
            }
            let physical = info.physicalID
            guard seen.insert(physical).inserted else { continue }
            // The device table owns display names now; this is only the fallback.
            let name = profile?.name ?? info.product ?? "USB Receiver"

            // Logitech devices live in numbered slots: remember them only after a slot
            // answers, otherwise a placeholder slot-0 row duplicates the real device.
            if let profile, kind != .logitech {
                remember(identity: logicalID(physical, 0), physical: physical, name: name, category: profile.category)
            }

            lock.lock()
            if var job = jobs[physical] {
                let previousGeneration = job.device.generation
                job.device = device
                if job.kind != kind || previousGeneration != device.generation {
                    replacedInterfaces.insert(physical)
                    job.kind = kind
                    job.inputReports = reports
                    job.failures = 0
                    job.dueAt = now
                    job.requestedFullSweep = true
                    job.activeTargets.removeAll()
                    job.logitechSweep = nil
                    linkAttempts.removeValue(forKey: physical)
                }
                job.name = name
                if forceAll {
                    job.dueAt = now
                    job.requestedFullSweep = true
                    job.activeTargets.removeAll()
                    job.logitechSweep = nil
                }
                jobs[physical] = job
            } else {
                // A receiver seen for the first time is queried on the next tick.
                jobs[physical] = Job(device: device, kind: kind, inputReports: reports,
                                     name: name, dueAt: now, failures: 0, requestedFullSweep: true)
            }
            lock.unlock()
        }

        lock.lock()
        let gone = jobs.keys.filter { !seen.contains($0) }
        for physical in gone {
            jobs.removeValue(forKey: physical)
            linkAttempts.removeValue(forKey: physical)
            sampleVersions.removeValue(forKey: physical)
        }
        refreshTargets = refreshTargets.filter { seen.contains($0.key) }
        unsupported = unrecognized
        lock.unlock()

        // An interface can disappear and reappear between enumerations at the same USB
        // address. Both a new service generation and a witnessed unplug end the old session.
        let lostSessions = lostGrant ? seen : []
        for physical in replacedInterfaces.union(gone).union(lostSessions) { resetReceiverSession(physical) }

        publishCurrentRows(present: present)

        if supportSlot == nil, ProcessInfo.processInfo.environment["BB_DEBUG"] != nil {
            FileHandle.standardError.write("scan: \(devices.count) devices, present=\(present)\n".data(using: .utf8)!)
        }
    }

    /// A dongle moved to another USB port changes its locationID, which is part of every stored
    /// identity. When exactly one absent port-scoped group and one present receiver share a
    /// vid:pid (and slot), move the old entries over instead of making the user re-map.
    private func adoptMovedReceivers(present: Set<String>) {
        let identities = lock.withLock { Array(known.keys) }
        for pair in Self.adoptableIdentities(known: identities, present: present) {
            guard let physical = Self.physicalID(of: pair.new),
                  lock.withLock({ known[pair.new] == nil }) else { continue }
            migrate(identity: pair.old, to: pair.new, physical: physical)
        }
    }

    /// Pure form of the adoption rule, so the ambiguity guard can be tested without hardware.
    /// Returns nothing when two receivers of the same model make the match ambiguous.
    static func adoptableIdentities(known identities: [String], present: Set<String>) -> [(old: String, new: String)] {
        func model(of physical: String) -> String? {
            let parts = physical.split(separator: ":")
            guard parts.count == 3 else { return nil }
            return "\(parts[0]):\(parts[1])"
        }
        var groups: [String: [String: [String]]] = [:]  // model → physical receiver → its slots
        for identity in identities {
            guard let physical = physicalID(of: identity), let model = model(of: physical) else { continue }
            groups[model, default: [:]][physical, default: []].append(identity)
        }
        var result: [(old: String, new: String)] = []
        for (receiverModel, oldReceivers) in groups {
            guard oldReceivers.count == 1, let (oldPhysical, oldSlots) = oldReceivers.first,
                  !present.contains(oldPhysical) else { continue }
            let candidates = present.filter { model(of: $0) == receiverModel }
            guard candidates.count == 1, let newPhysical = candidates.first else { continue }
            for old in oldSlots {
                guard let slot = old.split(separator: ".").last else { continue }
                result.append((old, "\(Preferences.identityPrefix)\(newPhysical).\(slot)"))
            }
        }
        return result.sorted { $0.old < $1.old }
    }

    private func migrate(identity old: String, to new: String, physical: String) {
        lock.lock()
        guard let info = known.removeValue(forKey: old) else { lock.unlock(); return }
        known[new] = (physical, info.name, info.category)
        if let sample = samples.removeValue(forKey: old) { samples[new] = sample }
        // Keep the number and preferences across port moves, never the old link evidence.
        observations.removeValue(forKey: old)
        features.removeValue(forKey: old)
        names.removeValue(forKey: old)
        let wasPublished = published.removeValue(forKey: old) != nil
        lock.unlock()
        if wasPublished { publisher.withdraw(identity: old) }

        if preferences.mapped(old) {
            preferences.setMapped(old, false)
            preferences.setMapped(new, true)
        }
        var names = preferences.deviceNames
        if let custom = names.removeValue(forKey: old) {
            names[new] = custom
            preferences.deviceNames = names
        }
        preferences.moveDeletion(from: old, to: new)
    }

    private func resetReceiverSession(_ physical: String) {
        setListener(nil, for: physical)
        let withdrawn = lock.withLock { () -> [String] in
            let prefix = "\(Preferences.identityPrefix)\(physical)."
            features = features.filter { !$0.key.hasPrefix(prefix) }
            names = names.filter { !$0.key.hasPrefix(prefix) }
            receiverProblems.removeValue(forKey: physical)
            observations = observations.filter { !$0.key.hasPrefix(prefix) }
            let affected = published.keys.filter { $0.hasPrefix(prefix) }
            for identity in affected { published.removeValue(forKey: identity) }
            return affected
        }
        for identity in withdrawn { publisher.withdraw(identity: identity) }
    }

    // MARK: one receiver
    /// Run one bounded attempt; Logitech can resume its sweep after yielding.
    private func run(_ job: inout Job, physical: String, budget: ReceiverQueryBudget) -> QueryOutcome {
        let kind = job.kind
        // Leave room to close a PMO session after start and battery query.
        guard budget.allow(minimum: kind == .pmo ? 1.3 : 0) else { return .deferred }
        let before = sampleVersion(physical: physical)
        switch kind {
        case .keychronLink:
            handleKeychronLink(job.device, physical: physical, name: job.name,
                               targets: job.activeTargets, budget: budget)
        case .yjx:
            handleYJX(job.device, physical: physical, name: job.name,
                      targets: job.activeTargets, budget: budget)
        case .none:
            // Enumerate() never creates a job without a protocol; keep the case explicit so a
            // new kind has to be routed here deliberately.
            return .complete(produced: false)
        case .logitech, .qhw, .aulaF75, .aulaSC580, .razer, .keychron, .glorious, .steelSeries,
             .compx, .mchose, .atkKeyboard, .asusMouse, .asusOmni, .endgameGear, .vaxee,
             .nordicDongle, .pmo, .standardHID:
            let channel = BudgetedReceiverChannel(makeChannel(job.device, reports: job.inputReports), budget: budget)
            guard channel.open() else {
                guard !budget.deferred else { return .deferred }
                recordOpenFailure(channel.lastError, physical: physical)
                return .complete(produced: false)
            }
            setReceiverProblem(nil, physical: physical)
            defer { channel.close() }
            switch kind {
            case .logitech:
                return queryLogitech(channel, job: &job, physical: physical, budget: budget)
            case .qhw:
                var reading: BatteryReading?
                let sequence = UInt8.random(in: 0...255)
                _ = channel.exchange(reportID: 0x4d, payload: QHW.query(sequence: sequence)) { _, data in
                    reading = QHW.decode(data, reportID: 0x4d, sequence: sequence); return reading != nil
                }
                if let reading {
                    store(reading, physical: physical, slot: 0, name: job.name, category: "Keyboard")
                } else if !budget.deferred {
                    recordObservation(physical: physical, problem: .init(.noResponse, "未收到有效电量；可能休眠或官方驱动正在使用设备"))
                }
            case .aulaF75, .aulaSC580:
                queryAula(channel, kind: kind, physical: physical, name: job.name, budget: budget)
            case .none, .logitech, .keychronLink, .yjx:
                // Routed above; unreachable, listed so the switch stays exhaustive.
                break
            case .razer, .keychron, .glorious, .steelSeries, .compx, .mchose, .atkKeyboard,
                 .asusMouse, .asusOmni, .endgameGear, .vaxee, .nordicDongle, .pmo, .standardHID:
                guard let profile = ReceiverTable.profile(for: job.device.info) else {
                    setReceiverProblem(.init(.unsupportedProtocol, "未识别该接收器的电量协议"), physical: physical)
                    return .complete(produced: false)
                }
                query(profile: profile, channel: channel, physical: physical, name: job.name, budget: budget)
            }
        }
        let produced = sampleVersion(physical: physical) != before
        return budget.deferred && !produced ? .deferred : .complete(produced: produced)
    }

    private func makeChannel(_ device: ReceiverEndpoint, reports: Set<UInt32>) -> any ReceiverChannel {
        let channel = device.makeChannel()
        channel.allowedInputReports = reports
        channel.isCancelled = { [weak self] in self?.isStopping ?? true }
        return channel
    }

    private func setReceiverProblem(_ problem: WirelessReadProblem?, physical: String) {
        lock.withLock {
            receiverProblems[physical] = problem
            if problem != nil {
                for (id, device) in known where device.physical == physical { observations[id]?.sampledSince = nil }
            }
        }
    }

    private func monitorProblem(_ state: InputMonitoringState) -> WirelessReadProblem? {
        switch state {
        case .granted: return nil
        case .notDetermined: return .init(.inputMonitoringRequired, "需要输入监控才能读取 2.4G 电量")
        case .denied: return .init(.inputMonitoringDenied, "设备访问被拒绝；请检查输入监控权限")
        }
    }

    private func recordOpenFailure(_ error: IOReturn, physical: String) {
        let code = String(format: "0x%08x", error)
        let permissionError = error == kIOReturnNotPermitted || error == kIOReturnNotPrivileged
        if permissionError, hidAccess != kIOHIDAccessTypeGranted {
            setReceiverProblem(.init(.inputMonitoringDenied, "设备访问被拒绝 \(code)；请检查输入监控权限"), physical: physical)
        } else {
            setReceiverProblem(.init(.interfaceUnavailable, "接收器接口暂不可用 \(code)；可关闭其他驱动后重试"), physical: physical)
        }
    }

    private func recordObservation(physical: String, slot: Int = 0, link: WirelessPeripheralLink? = nil,
                                   problem: WirelessReadProblem? = nil) {
        let identity = logicalID(physical, slot)
        lock.withLock { observations[identity, default: WirelessObservation()].update(link: link, problem: problem) }
    }

    // MARK: per-protocol queries
    private func query(profile: ReceiverProfile, channel: BudgetedReceiverChannel, physical: String, name: String,
                       budget: ReceiverQueryBudget) {
        var reading: BatteryReading?
        var displayName = name
        var observedLink: WirelessPeripheralLink?
        var problem: WirelessReadProblem?
        switch profile.kind {
        case .pmo:
            // Reserve all three windows before sending start so a budget yield does not
            // deliberately leave the device in a protocol session.
            guard budget.allow(minimum: 1.3), !isStopping else { return }
            defer {
                if budget.startedQuery { channel.finishSession(reportID: 0, payload: PMO.query(0x11), maxReplyWait: 0.2) }
            }
            _ = channel.exchange(reportID: 0, payload: PMO.query(0x10), timeout: 0.3) { _, _ in true }
            _ = channel.exchange(reportID: 0, payload: PMO.query(0x30), timeout: 0.8) { _, data in
                reading = PMO.decode(data)
                return reading != nil
            }
        case .standardHID:
            if let field = profile.standard { reading = StandardBattery.read(field, from: channel) }
            problem = .init(.noResponse, "标准 HID 电量字段暂无可读值；请唤醒设备后重试")
        case .razer:
            guard let transaction = profile.transaction else { return }
            let reply = razerFeatureQuery(channel, transaction: transaction, command: 0x80)
            if let level = Razer.decode(reply, transaction: transaction, command: 0x80) {
                let chargeReply = razerFeatureQuery(channel, transaction: transaction, command: 0x84)
                if let charge = chargeReply.flatMap({ Razer.decode($0, transaction: transaction, command: 0x84) }) {
                    reading = BatteryReading(percent: level, charging: charge != 0,
                                             full: level == 100 && charge == 0)
                } else {
                    // Keep the battery level even when the optional charging status query does not answer.
                    reading = BatteryReading(percent: level)
                }
            } else if reply != nil {
                problem = .init(.noResponse, "接收器已应答但设备休眠或未就绪，稍后自动重试")
            }
        case .compx:
            let result = compxBattery(channel)
            reading = result.reading
            observedLink = result.link
            problem = result.problem
        case .mchose:
            guard let reportID = profile.reportID,
                  let query = MCHOSE.query(payloadLength: reportID == 0x11 ? 20 : 64) else { break }
            reading = MCHOSE.decode(channel.featureQuery(query, reportID: reportID, delay: 0.03), reportID: reportID)
        case .atkKeyboard:
            let sequence = UInt16.random(in: 1...65535)
            let length = profile.payloadLength ?? 31
            _ = channel.exchange(reportID: 4, payload: ATKKeyboard.query(sequence: sequence, length: length)) { _, data in
                reading = ATKKeyboard.decode(data, reportID: 4, sequence: sequence, length: length)
                return reading != nil
            }
        case .asusMouse:
            _ = channel.exchange(reportID: 3, payload: ASUS.query(keyboard: false)) { _, data in
                reading = ASUS.decode(data, reportID: 3, keyboard: false); return reading != nil
            }
        case .asusOmni:
            var paired: (name: String, pid: UInt16)?
            _ = channel.exchange(reportID: 1, payload: ASUS.pairQuery()) { _, data in
                paired = ASUS.pairedKeyboard(data, reportID: 1); return paired != nil
            }
            if let paired, let keyboard = enumerated.first(where: {
                $0.info.physicalID == physical && ReceiverTable.isASUSOmniBatteryInterface($0.info)
            }) {
                let keyboardChannel = BudgetedReceiverChannel(makeChannel(keyboard, reports: [2]), budget: budget)
                if keyboardChannel.open() {
                    _ = keyboardChannel.exchange(reportID: 2, payload: ASUS.query(keyboard: true)) { _, data in
                        reading = ASUS.decode(data, reportID: 2, keyboard: true); return reading != nil
                    }
                    keyboardChannel.close()
                } else if !budget.deferred {
                    recordOpenFailure(keyboardChannel.lastError, physical: physical)
                    return
                }
                if reading != nil { displayName = "ASUS " + paired.name }
            }
        case .glorious:
            if let reply = channel.featureQuery(Glorious.query(), delay: 0.1) { reading = Glorious.decode(reply) }
        case .endgameGear:
            // The first read only wakes the receiver; a second one carries the level.
            var reply = channel.featureQuery(EndgameGear.query(), reportID: 0xa1, delay: 0.35)
            if reply.flatMap(EndgameGear.decode) == nil {
                reply = channel.featureQuery(EndgameGear.query(), reportID: 0xa1, delay: 0.35)
            }
            reading = EndgameGear.decode(reply)
            if reading == nil, reply != nil { problem = .init(.noResponse, "接收器已应答但设备休眠或未就绪，稍后自动重试") }
        case .vaxee:
            reading = VAXEE.decode(channel.featureQuery(VAXEE.query(), reportID: 0x0e, delay: 0.12))
        case .nordicDongle:
            reading = NordicDongle.decode(channel.featureQuery(NordicDongle.query(), reportID: 0x05, delay: 0.09))
        case .keychron:
            _ = channel.exchange(reportID: 0xb3, payload: Keychron.query()) { _, data in
                reading = Keychron.decode(data, reportID: 0xb4); return reading != nil
            }
        case .steelSeries:
            // The 0x92 family answers the older command; 0xD2 the modern one. Some models
            // reply to only one of them, so try both before giving up.
            for command in SteelSeries.commands {
                _ = channel.exchange(reportID: 0, payload: SteelSeries.query(command: command)) { reportID, data in
                    guard reportID == 0 else { return false }
                    reading = SteelSeries.decode(data); return reading != nil
                }
                if reading != nil { break }
            }
        case .none:
            // No protocol was recognised, so there is nothing to ask. Kept explicit so that a
            // new ReceiverKind case fails to compile here instead of silently doing nothing.
            break
        case .logitech, .qhw, .aulaF75, .aulaSC580, .keychronLink, .yjx:
            // Handled by their own paths in run(); reaching them here means the dispatch above
            // is wrong, and querying with the generic frame would be a guess.
            return
        }
        if let reading {
            store(reading, physical: physical, slot: 0, name: displayName, category: profile.category)
        } else if observedLink == .offline {
            recordObservation(physical: physical, link: .offline)
        } else if budget.deferred {
            // A validated link reply is evidence even if the battery query had to yield.
            if let observedLink {
                let identity = logicalID(physical, 0)
                lock.withLock { observations[identity, default: WirelessObservation()].updateLink(observedLink) }
            }
        } else {
            let detail = "未收到有效电量（\(String(format: "0x%08x", channel.lastError))）；请唤醒设备或关闭占用接收器的网页驱动"
            recordObservation(physical: physical, link: observedLink, problem: problem ?? .init(.noResponse, detail))
        }
    }

    private func razerFeatureQuery(_ channel: BudgetedReceiverChannel, transaction: UInt8, command: UInt8) -> Data? {
        guard let query = Razer.query(transaction: transaction, command: command) else { return nil }
        var reply = channel.featureQuery(query, reportID: 0, delay: 0.08)
        // Status 0x01 means the dongle is still waiting on the wireless peripheral; retry once.
        if Razer.status(reply) == 0x01 {
            reply = channel.featureQuery(query, reportID: 0, delay: 0.12)
        }
        return reply
    }

    /// Only a validated negative link reply establishes that the peripheral is offline.
    /// Silence says nothing about the link, and an affirmative reply need not include a percentage.
    private func compxBattery(_ channel: any ReceiverChannel) -> (reading: BatteryReading?, link: WirelessPeripheralLink?, problem: WirelessReadProblem?) {
        guard let onlineQuery = Compx.query(command: 3) else { return (nil, nil, nil) }
        var online: Bool?
        _ = channel.exchange(reportID: 8, payload: onlineQuery) { _, data in
            online = Compx.decode(data, reportID: 8, command: 3)?.online
            return online != nil
        }
        guard let online else {
            let message = "接收器无回复（\(String(format: "0x%08x", channel.lastError))）；请关闭占用接收器的网页驱动后重试"
            return (nil, nil, .init(.noResponse, message))
        }
        guard online else { return (nil, .offline, nil) }
        guard let batteryQuery = Compx.query(command: 4) else { return (nil, .online, nil) }
        var reading: BatteryReading?
        _ = channel.exchange(reportID: 8, payload: batteryQuery) { _, data in
            reading = Compx.decode(data, reportID: 8, command: 4)
            return reading != nil
        }
        return (reading, .online, reading == nil ? .init(.noBatteryLevel, "设备在线，但这次没有回报电量；稍后会自动重试") : nil)
    }

    private func queryAula(_ channel: any ReceiverChannel, kind: ReceiverKind, physical: String, name: String,
                           budget: ReceiverQueryBudget) {
        var reading: BatteryReading?
        if kind == .aulaF75 {
            _ = channel.exchange(reportID: 0x13, payload: AulaF75.query()) { _, data in
                reading = AulaF75.decode(data, reportID: 0x13); return reading != nil
            }
        } else {
            let sequence = UInt8.random(in: 0...255)
            let query = AulaSC580.query(sequence: sequence)
            if channel.exchange(reportID: 0x0f, payload: query, timeout: 0.02, match: { _, _ in false }) == nil {
                for _ in 0..<3 {
                    if let reply = channel.featureQuery(Data([0x0f, 1, 0x30, 0, sequence, 1, 0]), reportID: 0x0f, delay: 0.1),
                       let decoded = AulaSC580.decode(reply, sequence: sequence) {
                        reading = decoded
                        break
                    }
                }
            }
        }
        if let reading, reading.percent != nil {
            store(reading, physical: physical, slot: 0, name: name, category: kind == .aulaF75 ? "Keyboard" : "Mouse")
        } else if reading != nil {
            recordObservation(physical: physical, link: .online,
                              problem: .init(.noBatteryLevel, "设备已连接充电线，接收器不提供真实百分比；切回 2.4G 后刷新"))
        } else if !budget.deferred {
            let detail = "未收到有效电量（\(String(format: "0x%08x", channel.lastError))）；请切到 2.4G、唤醒设备并关闭其他驱动"
            recordObservation(physical: physical, problem: .init(.noResponse, detail))
        }
    }

    // MARK: Logitech HID++
    private enum HIDPP {
        static func short(slot: UInt8, feature: UInt8, function: UInt8, params: [UInt8] = []) -> Data {
            var message = [UInt8](repeating: 0, count: 6)
            message[0] = slot
            message[1] = feature
            message[2] = Logitech.subID(function)
            for (index, value) in params.prefix(3).enumerated() { message[3 + index] = value }
            return Data(message)
        }
        static func featureIndex(_ channel: any ReceiverChannel, slot: UInt8, feature: UInt16, timeout: TimeInterval = 0.3) -> UInt8 {
            let sub = Logitech.subID(0)
            let query = short(slot: slot, feature: 0, function: 0,
                              params: [UInt8(feature >> 8), UInt8(feature & 0xff), 0])
            guard let reply = channel.verifiedExchange(reportID: 0x10, payload: query, timeout: timeout, match: { _, data in
                guard let envelope = Logitech.envelope(data, reportID: 0x11) ?? Logitech.envelope(data, reportID: 0x10) else { return false }
                return envelope.slot == Int(slot) && envelope.feature == 0 && envelope.function == Int(sub)
            }, reject: { _, data in Logitech.isError(data, slot: slot, subID: sub) }),
               let envelope = Logitech.envelope(reply.data, reportID: UInt8(truncatingIfNeeded: reply.reportID)),
               !envelope.payload.isEmpty else { return 0 }
            return [UInt8](envelope.payload)[0]
        }
        static func call(_ channel: any ReceiverChannel, slot: UInt8, feature: UInt8, function: UInt8,
                         params: [UInt8] = [], timeout: TimeInterval = 0.3) -> Data? {
            let sub = Logitech.subID(function)
            let query = short(slot: slot, feature: feature, function: function, params: params)
            guard let reply = channel.verifiedExchange(reportID: 0x10, payload: query, timeout: timeout, match: { _, data in
                guard let envelope = Logitech.envelope(data, reportID: 0x11) ?? Logitech.envelope(data, reportID: 0x10) else { return false }
                return envelope.slot == Int(slot) && envelope.feature == Int(feature) && envelope.function == Int(sub)
            }, reject: { _, data in Logitech.isError(data, slot: slot, subID: sub) }),
               let envelope = Logitech.envelope(reply.data, reportID: UInt8(truncatingIfNeeded: reply.reportID)) else { return nil }
            return envelope.payload
        }
    }

    private func cachedFeature(_ identity: String, _ feature: UInt16) -> UInt8? {
        lock.withLock { features[identity]?[feature] }
    }

    private func dropFeature(_ identity: String, _ feature: UInt16) {
        lock.lock(); features[identity]?.removeValue(forKey: feature); lock.unlock()
    }

    /// Outcome of asking a receiver for one feature index.
    private enum FeatureProbe {
        case index(UInt8)
        /// The receiver answered but the feature is not present on this device.
        case absent
        /// The receiver answered with an error frame for this *slot* (no device there).
        case rejected
    }

    /// Asks for a feature index without letting the channel-wide `rejected` flag leak into the
    /// caller's control flow. A device that lacks 0x1004 but has 0x1000 (the G304 is one) must
    /// still be read, so "feature absent" and "slot empty" are separate outcomes.
    private func probeFeature(_ channel: any ReceiverChannel, slot: UInt8, feature: UInt16,
                              identity: String, timeout: TimeInterval) -> FeatureProbe {
        if let cached = cachedFeature(identity, feature), cached != 0 { return .index(cached) }
        let sub = Logitech.subID(0)
        let query = HIDPP.short(slot: slot, feature: 0, function: 0,
                                params: [UInt8(feature >> 8), UInt8(feature & 0xff)])
        let reply = channel.verifiedExchange(reportID: 0x10, payload: query, timeout: timeout, match: { _, data in
            guard let envelope = Logitech.envelope(data, reportID: 0x11) ?? Logitech.envelope(data, reportID: 0x10) else { return false }
            return envelope.slot == Int(slot) && envelope.feature == 0 && envelope.function == Int(sub)
        }, reject: { _, data in Logitech.isError(data, slot: slot, subID: sub) })
        if channel.rejected { return .rejected }
        guard let reply,
              let envelope = Logitech.envelope(reply.data, reportID: UInt8(truncatingIfNeeded: reply.reportID)),
              let first = envelope.payload.first else { return .absent }
        guard first != 0 else { return .absent }
        lock.lock(); features[identity, default: [:]][feature] = first; lock.unlock()
        return .index(first)
    }

    private enum BatteryProbe {
        case reading(BatteryReading)
        case absent
        case rejected
        case deferred
    }

    /// Leave enough time to finish a verified exchange, including its drain send.
    private func hidppWindow(timeout: TimeInterval) -> TimeInterval { min(0.08, timeout) + 2 * timeout }

    /// Resume at the next pending feature lookup or battery read, not at the first slot.
    /// A device such as the G304 still falls back from 0x1004 to 0x1000 after a negative reply.
    private func readLogitechBattery(_ channel: any ReceiverChannel, slot: UInt8, identity: String,
                                     timeout: TimeInterval, query: inout LogitechSlotQuery,
                                     budget: ReceiverQueryBudget) -> BatteryProbe {
        let window = hidppWindow(timeout: timeout)
        while !isStopping {
            let feature = query.feature
            if query.index == nil {
                guard cachedFeature(identity, feature) != nil || budget.allow(minimum: window) else { return .deferred }
                let probe = probeFeature(channel, slot: slot, feature: feature, identity: identity, timeout: timeout)
                guard !budget.deferred else { return .deferred }
                switch probe {
                case .index(let index): query.index = index
                case .absent: break
                case .rejected: query.sawRejection = true
                }
            }
            if let index = query.index {
                guard budget.allow(minimum: window) else { return .deferred }
                let function: UInt8 = feature == 0x1004 ? 1 : 0
                let reply = HIDPP.call(channel, slot: slot, feature: index, function: function, timeout: timeout)
                if let decoded = Logitech.decodeBattery(reply, feature: feature) { return .reading(decoded) }
                guard !budget.deferred else { return .deferred }
                // A cached index can go stale after re-pairing. Resolve it once more, even
                // if the new lookup has to wait for the next pass.
                if !query.retriedIndex {
                    dropFeature(identity, feature)
                    query.index = nil
                    query.retriedIndex = true
                    continue
                }
            }
            if feature == 0x1000 { return query.sawRejection ? .rejected : .absent }
            query.feature = 0x1000
            query.index = nil
            query.retriedIndex = false
        }
        return .deferred
    }

    private func logitechSweep(physical: String, targets: Set<String>) -> LogitechSweep {
        if let supportSlot {
            return LogitechSweep(remainingSlots: [supportSlot][...], knownSlots: [supportSlot])
        }
        // Start with previously identified devices, then visit the remaining physical slots.
        let knownSlots = lock.withLock {
            known.keys.filter { Self.physicalID(of: $0) == physical }
                .compactMap { UInt8($0.split(separator: ".").last ?? "") }
                .filter { (1...6).contains($0) }
                .sorted()
        }
        let order = knownSlots + (UInt8(1)...UInt8(6)).filter { !knownSlots.contains($0) }
        let slots = targets.isEmpty ? order : order.filter { targets.contains(logicalID(physical, Int($0))) }
        return LogitechSweep(remainingSlots: slots[...], knownSlots: Set(knownSlots))
    }

    private func queryLogitech(_ channel: any ReceiverChannel, job: inout Job, physical: String,
                               budget: ReceiverQueryBudget) -> QueryOutcome {
        var sweep = job.logitechSweep ?? logitechSweep(physical: physical, targets: job.activeTargets)
        defer { job.logitechSweep = sweep }
        while let slot = sweep.remainingSlots.first {
            guard !isStopping else { return .deferred }
            let identity = logicalID(physical, Int(slot))
            // Unseen slots get a shorter timeout. Keep known slots on their existing window.
            let timeout: TimeInterval = sweep.knownSlots.contains(slot) ? 0.3 : 0.15
            switch readLogitechBattery(channel, slot: slot, identity: identity, timeout: timeout,
                                       query: &sweep.current, budget: budget) {
            case .reading(let reading):
                // Battery is useful even if the optional name/type lookup cannot finish in
                // this pass. Preserve the previous name if it is already known.
                let previous = lock.withLock { known[identity] }
                let device = supportSlot == nil && budget.remaining >= hidppWindow(timeout: timeout)
                    ? logitechDevice(channel, slot: slot, identity: identity, timeout: timeout) : nil
                store(reading, physical: physical, slot: Int(slot),
                      name: device?.name ?? previous?.name ?? "Logitech 设备 \(slot)",
                      category: device?.category ?? previous?.category ?? "Accessory")
                sweep.foundReading = true
            case .rejected, .absent:
                // A feature error is not necessarily proof that a paired device disconnected.
                // Do not let one silent slot downgrade the other slots on this receiver.
                if sweep.knownSlots.contains(slot) {
                    recordObservation(physical: physical, slot: Int(slot),
                                      problem: .init(.noResponse, "未找到支持的电量回复；可能休眠或协议尚未适配"))
                }
            case .deferred:
                return .deferred
            }
            sweep.remainingSlots.removeFirst()
            sweep.current = LogitechSlotQuery()
            if budget.deferred, !sweep.remainingSlots.isEmpty { return .deferred }
        }
        return .complete(produced: sweep.foundReading)
    }

    private func logitechDevice(_ channel: any ReceiverChannel, slot: UInt8, identity: String,
                                timeout: TimeInterval) -> (name: String, category: String)? {
        if let cached = lock.withLock({ names[identity] }) { return cached }
        guard case .index(let index) = probeFeature(channel, slot: slot, feature: 0x0005,
                                                    identity: identity, timeout: timeout),
              let countPayload = HIDPP.call(channel, slot: slot, feature: index, function: 0, timeout: timeout),
              let count = countPayload.first, count >= 1, count <= 96 else { return nil }
        var name = [UInt8]()
        while name.count < Int(count) {
            guard let part = HIDPP.call(channel, slot: slot, feature: index, function: 1,
                                        params: [UInt8(name.count)], timeout: timeout), !part.isEmpty else { return nil }
            name.append(contentsOf: part.prefix(Int(count) - name.count))
        }
        guard let text = String(bytes: name, encoding: .utf8), !text.isEmpty else { return nil }
        let type = HIDPP.call(channel, slot: slot, feature: index, function: 2, timeout: timeout)?.first
        let device = (name: text, category: Logitech.category(forType: type ?? 0xff))
        // A budget yield or a temporary timeout must not permanently cache a guessed category.
        if type != nil { lock.withLock { names[identity] = device } }
        return device
    }

    // MARK: Keychron Link
    private func handleKeychronLink(_ device: ReceiverEndpoint, physical: String, name: String,
                                    targets: Set<String>, budget: ReceiverQueryBudget) {
        remember(identity: logicalID(physical, 0), physical: physical, name: name, category: "Keyboard")
        var listener = self.listener(for: physical)
        if listener == nil {
            let channel = makeChannel(device, reports: [0])
            guard BudgetedReceiverChannel(channel, budget: budget).open() else {
                if !budget.deferred { recordOpenFailure(channel.lastError, physical: physical) }
                return
            }
            setReceiverProblem(nil, physical: physical)
            channel.setInputHandler { [weak self] _, data in
                guard let self, let reading = KeychronLink.decode(data) else { return }
                self.store(reading, physical: physical, slot: 0, name: name, category: "Keyboard")
            }
            setListener(channel, for: physical)
            listener = channel
        }
        // A Link dongle answers only while the keyboard is awake, so poll at a bounded rate.
        let now = clock.uptime()
        let identity = logicalID(physical, 0)
        let usable = lock.withLock {
            observations[identity]?.hasUsableSample(samples[identity], receiverReady: true,
                                                     now: clock.date().timeIntervalSince1970, interval: preferences.interval) == true
        }
        let targeted = targets.contains(identity)
        if targeted || (!usable && (targets.isEmpty || now - (linkAttempts[physical] ?? now) >= 120)),
           let listener {
            linkAttempts[physical] = now
            let channel = BudgetedReceiverChannel(listener, budget: budget)
            let before = sampleVersion(physical: physical)
            _ = channel.exchange(reportID: 0, payload: KeychronLink.query()) { _, data in
                KeychronLink.decode(data) != nil
            }
            if !budget.deferred, sampleVersion(physical: physical) == before {
                recordObservation(physical: physical, problem: .init(.waitingForPush, "等待键盘主动推送电量（当前固件实测无应答）"))
            }
        }
    }

    // MARK: YJX
    private func handleYJX(_ device: ReceiverEndpoint, physical: String, name: String,
                           targets: Set<String>, budget: ReceiverQueryBudget) {
        remember(identity: logicalID(physical, 0), physical: physical, name: name, category: "Mouse")
        var listener = self.listener(for: physical)
        if listener == nil {
            let channel = makeChannel(device, reports: [0xab, 0xf0])
            guard BudgetedReceiverChannel(channel, budget: budget).open() else {
                if !budget.deferred { recordOpenFailure(channel.lastError, physical: physical) }
                return
            }
            setReceiverProblem(nil, physical: physical)
            channel.setInputHandler { [weak self] reportID, data in
                guard let self, let reading = YJX.decode(data, reportID: UInt8(truncatingIfNeeded: reportID)) else { return }
                self.store(reading, physical: physical, slot: 0, name: name, category: "Mouse")
            }
            setListener(channel, for: physical)
            listener = channel
        }
        let identity = logicalID(physical, 0)
        guard targets.isEmpty || targets.contains(identity), let listener else { return }
        let channel = BudgetedReceiverChannel(listener, budget: budget)
        let before = sampleVersion(physical: physical)
        _ = channel.exchange(reportID: 0xf0, payload: YJX.onlineQuery()) { reportID, data in
            let command = data.first == UInt8(truncatingIfNeeded: reportID) ? data.dropFirst().first : data.first
            return command == 0xed
        }
        for _ in 0..<2 where sampleVersion(physical: physical) == before {
            _ = channel.exchange(reportID: 0xf0, payload: YJX.batteryQuery()) { reportID, data in
                YJX.decode(data, reportID: UInt8(truncatingIfNeeded: reportID)) != nil
            }
        }
        if !budget.deferred, sampleVersion(physical: physical) == before {
            recordObservation(physical: physical, problem: .init(.noResponse,
                              "接口已打开，未收到有效 0x30 电量回复；请唤醒设备或关闭占用接收器的网页驱动"))
        }
    }

    // MARK: storage
    private func logicalID(_ physical: String, _ slot: Int) -> String { "\(Preferences.identityPrefix)\(physical).\(slot)" }

    private var isStopping: Bool { lock.withLock { stopping } }

    private func remember(identity: String, physical: String, name: String, category: String) {
        guard category != "Unknown" else { return }
        lock.lock(); known[identity] = (physical, name, category); lock.unlock()
    }

    private func store(_ reading: BatteryReading, physical: String, slot: Int, name: String, category: String) {
        guard category != "Unknown" else { return }
        let identity = logicalID(physical, slot)
        guard let percent = reading.percent, (0...100).contains(percent) else {
            // Some devices affirm the link or charging state but do not supply a value.
            // Do not erase an earlier percentage or refresh its timestamp in that case.
            recordObservation(physical: physical, slot: slot, link: .online,
                              problem: .init(.noBatteryLevel, "设备已响应，但没有可用的电量读数"))
            return
        }
        let sample = DeviceSample(reading: reading, at: clock.date())
        lock.withLock {
            // A temporary generic classification must not erase a more precise category.
            let previous = known[identity]?.category ?? "Accessory"
            let effective = category == "Accessory" ? previous : category
            known[identity] = (physical, name, effective)
            samples[identity] = sample
            // An unplug/reopen can yield a new reading within the same engine pass.
            // Preserve the discontinuity even when no intermediate row was published.
            let since = reading.charging == true || reading.full == true ? nil : observations[identity]?.sampledSince
            observations[identity] = WirelessObservation(link: .online, hasConfirmedSample: true,
                                                          sampledSince: since ?? sample.updated)
            sampleVersions[physical, default: 0] &+= 1
            needsPublish = true
        }
    }

    private func applyDeletions(present: Set<String>) {
        lock.lock()
        let targets = deletionTargets
        deletionTargets.removeAll()
        lock.unlock()
        for identity in targets {
            guard let info = lock.withLock({ known[identity] }), !present.contains(info.physical) else { continue }
            lock.lock()
            known.removeValue(forKey: identity)
            samples.removeValue(forKey: identity)
            observations.removeValue(forKey: identity)
            published.removeValue(forKey: identity)
            lock.unlock()
            publisher.withdraw(identity: identity)
            preferences.setMapped(identity, false)
        }
    }

    private func reconcile(present: Set<String>, interval: TimeInterval) {
        let now = clock.date().timeIntervalSince1970
        lock.lock()
        let knownCopy = known
        let sampleCopy = samples
        let observed = observations
        let unavailable = Set(receiverProblems.keys).union(unsupported)
        lock.unlock()
        for (identity, info) in knownCopy {
            let sample = sampleCopy[identity]
            let observation = observed[identity] ?? WirelessObservation()
            let receiverReady = present.contains(info.physical) && !unavailable.contains(info.physical)
            let alreadyPublished = lock.withLock { published[identity] != nil }
            // A short silence can hold an existing display in the system menu, but it
            // cannot create or restore one. New publication requires a current value.
            guard preferences.mapped(identity),
                  observation.hasUsableSample(sample, receiverReady: receiverReady, now: now, interval: interval),
                  alreadyPublished || observation.readingIsCurrent(sample, receiverReady: receiverReady, now: now, interval: interval),
                  let sample else {
                // `published` is read by buildRows under the lock, so every write takes it too.
                let wasPublished = lock.withLock { published.removeValue(forKey: identity) != nil }
                if wasPublished { publisher.withdraw(identity: identity) }
                continue
            }
            let reading = BatteryReading(percent: sample.percent, charging: sample.charging,
                                         full: sample.full, approximate: sample.approximate, percentStep: sample.percentStep)
            let candidate = PublishedReading(reading: reading, name: info.name, category: info.category)
            if observation.readingIsCurrent(sample, receiverReady: receiverReady, now: now, interval: interval),
               lock.withLock({ published[identity] != candidate }),
               publisher.publish(identity: identity, name: info.name, category: info.category, reading: reading) {
                lock.withLock { published[identity] = candidate }
            }
        }
    }

    private func buildRows(present: Set<String>, interval: TimeInterval) {
        let now = clock.date().timeIntervalSince1970
        var result: [WirelessRow] = []
        lock.lock()
        let knownCopy = known
        let sampleCopy = samples
        let observed = observations
        let receiverProblemsCopy = receiverProblems
        let permission = InputMonitoringState(access: access)
        let supported = Set(jobs.keys)
        let publishedCopy = published
        let unsupportedCopy = unsupported
        lock.unlock()

        for identity in knownCopy.keys.sorted() {
            guard let info = knownCopy[identity] else { continue }
            let sample = sampleCopy[identity]
            let connected = present.contains(info.physical)
            let receiverProblem = waitForInputMonitoring && supported.contains(info.physical)
                ? monitorProblem(permission) ?? receiverProblemsCopy[info.physical]
                : receiverProblemsCopy[info.physical]
            let unrecognized = unsupportedCopy.contains(info.physical) || receiverProblem?.issue == .unsupportedProtocol
            let observation = observed[identity] ?? WirelessObservation()
            let receiverReady = connected && receiverProblem == nil && !unrecognized
            let fresh = observation.hasUsableSample(sample, receiverReady: receiverReady, now: now, interval: interval)
            let isPublished = publishedCopy[identity] != nil
            let mapped = preferences.mapped(identity)
            // Only explicit link evidence proves offline. A healthy reading ages out, while
            // an affirmative link without a new level can still be reported independently.
            let link: WirelessPeripheralLink
            if !connected { link = .unconfirmed }
            else if observation.link == .offline { link = .offline }
            else if !receiverReady || (observation.hasConfirmedSample && !fresh && observation.problem == nil) { link = .unconfirmed }
            else { link = observation.link }
            let problem = receiverProblem ?? observation.problem
            let issue: WirelessReadIssue? = !connected ? nil : unrecognized ? .unsupportedProtocol : problem?.issue
            let current = observation.readingIsCurrent(sample, receiverReady: receiverReady, now: now, interval: interval)
            let availability: WirelessReadingAvailability = sample?.percent == nil ? .unavailable : (current ? .current : .cached)
            var status: String
            if !connected {
                status = "接收器未连接"
            } else if unrecognized {
                status = "未识别该接收器的电量协议，可导出诊断反馈"
            } else if link == .offline {
                status = "设备未开机或未切到 2.4G"
            } else if isPublished {
                status = "已映射到系统电量"
            } else if fresh {
                status = mapped ? "等待系统接收" : "已读取，未选择映射"
            } else if let sample {
                let age = now - sample.updated.timeIntervalSince1970
                let clock = DateFormatter.localizedString(from: sample.updated, dateStyle: .none, timeStyle: .short)
                let relative = age >= 3600 ? "\(Int(age / 3600)) 小时前" : "\(max(1, Int(age / 60))) 分钟前"
                status = "上次读取 \(clock)（\(relative)）"
            } else {
                status = "等待有效电量"
            }
            if connected, !unrecognized, let problem,
               (receiverProblem != nil || sample == nil || now - (sample?.updated.timeIntervalSince1970 ?? 0) > Self.errorGrace) {
                status += "；" + problem.message
            }
            let slot = Int(identity.split(separator: ".").last ?? "") ?? 0
            result.append(WirelessRow(id: identity, physical: info.physical, slot: slot, name: info.name,
                                      category: info.category, status: status, sample: sample, connected: connected,
                                      peripheralLink: link, readingAvailability: availability, readIssue: issue,
                                      mapped: mapped, published: isPublished, selectable: !unrecognized, fresh: fresh,
                                      sampledSince: observation.sampledSince))
        }
        if supportSlot == nil, ProcessInfo.processInfo.environment["BB_DEBUG"] != nil {
            FileHandle.standardError.write("rows: known=\(knownCopy.count) result=\(result.count)\n".data(using: .utf8)!)
        }
        // Save the normal cache only on changed rows. Never write a support report here.
        if publishRows(result) { persist() }
    }

    /// Publishes the rows and reports whether they differ from the previously published set.
    @discardableResult
    private func publishRows(_ result: [WirelessRow]) -> Bool {
        lock.lock()
        let changed = result != rows
        rows = result
        lock.unlock()
        if changed { changes.send(result) }
        return changed
    }

    // MARK: persistence
    private func loadPersisted() {
        // Drop the placeholder slot-0 rows the first Swift build saved for Logitech
        // receivers: those devices only ever live in numbered slots.
        if var legacy = preferences.defaults.object(forKey: Preferences.knownKey) as? [String: [String: String]] {
            let logitechPhysicals = Set(legacy.values.compactMap { info -> String? in
                guard let physical = info["physical"], physical.hasPrefix("046d:") else { return nil }
                return physical
            })
            for physical in logitechPhysicals {
                let placeholder = "\(Preferences.identityPrefix)\(physical).0"
                let hasRealSlot = legacy.keys.contains { $0.hasPrefix("\(Preferences.identityPrefix)\(physical).") && !$0.hasSuffix(".0") }
                if hasRealSlot { legacy.removeValue(forKey: placeholder) }
            }
            preferences.defaults.set(legacy, forKey: Preferences.knownKey)
        }
        if let stored = preferences.defaults.object(forKey: Preferences.knownKey) as? [String: [String: String]] {
            for (identity, info) in stored {
                guard let physical = info["physical"], let name = info["name"], let category = info["category"] else { continue }
                known[identity] = (physical, name, category)
            }
        }
        if let stored = preferences.defaults.object(forKey: Preferences.samplesKey) as? [String: [String: Any]] {
            for (identity, raw) in stored {
                // Earlier builds stored {reading: {...}, updated: n}; accept both shapes so a
                // cached percentage survives the rewrite.
                let reading = raw["reading"] as? [String: Any] ?? raw
                let percent = (reading["percent"] as? NSNumber)?.intValue
                let stamp = (raw["updated"] as? NSNumber)?.doubleValue ?? 0
                guard stamp > 0 else { continue }
                samples[identity] = DeviceSample(
                    reading: BatteryReading(percent: percent,
                                            charging: (reading["charging"] as? NSNumber)?.boolValue,
                                            full: (reading["full"] as? NSNumber)?.boolValue,
                                            approximate: (reading["approximate"] as? NSNumber)?.boolValue ?? false,
                                            percentStep: (reading["percentStep"] as? NSNumber)?.intValue ?? 1),
                    at: Date(timeIntervalSince1970: stamp))
            }
        }
    }

    private func persist() {
        var knownOut: [String: [String: String]] = [:]
        var samplesOut: [String: [String: Any]] = [:]
        lock.lock()
        for (identity, info) in known {
            knownOut[identity] = ["identity": identity, "physical": info.physical, "name": info.name, "category": info.category]
        }
        for (identity, sample) in samples {
            var entry: [String: Any] = ["percent": sample.percent as Any, "approximate": sample.approximate,
                                        "updated": sample.updated.timeIntervalSince1970]
            if sample.percentStep != 1 { entry["percentStep"] = sample.percentStep }
            if let charging = sample.charging { entry["charging"] = charging }
            if let full = sample.full { entry["full"] = full }
            samplesOut[identity] = entry
        }
        lock.unlock()
        preferences.defaults.set(knownOut, forKey: Preferences.knownKey)
        preferences.defaults.set(samplesOut, forKey: Preferences.samplesKey)
    }

}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock(); defer { unlock() }
        return try body()
    }
}
