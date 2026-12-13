import AppKit
import Combine
import Foundation
import IOKit.ps

struct MacBatteryState: Equatable, Sendable {
    let percent: Int
    let isCharging: Bool
    let isPluggedIn: Bool
    let isCharged: Bool
    let isLowPowerMode: Bool

    /// Matches macOS 27's status bar pill: shows the bolt whenever external power is attached
    /// (both actively charging and held at e.g. 80% on AC power).
    var showsBolt: Bool { isCharging || isPluggedIn }
}

@MainActor
final class MacBatteryMonitor: ObservableObject {
    @Published private(set) var state: MacBatteryState?

    nonisolated(unsafe) private var runLoopSource: CFRunLoopSource?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    deinit {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    func start() {
        refresh()
        if runLoopSource == nil {
            let context = Unmanaged.passUnretained(self).toOpaque()
            if let source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                let monitor = Unmanaged<MacBatteryMonitor>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { monitor.refresh() }
            }, context)?.takeRetainedValue() {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                runLoopSource = source
            }
        }
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
    }

    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    func refresh() {
        let next = Self.readCurrent()
        if next != state { state = next }
    }

    static func readCurrent() -> MacBatteryState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  desc[kIOPSTypeKey as String] as? String == kIOPSInternalBatteryType,
                  (desc[kIOPSIsPresentKey as String] as? Bool) != false else {
                continue
            }
            guard let current = (desc[kIOPSCurrentCapacityKey as String] as? NSNumber)?.intValue,
                  let maximum = (desc[kIOPSMaxCapacityKey as String] as? NSNumber)?.intValue,
                  maximum > 0 else {
                continue
            }
            let percent = max(0, min(100, current * 100 / maximum))
            let isCharging = (desc[kIOPSIsChargingKey as String] as? Bool) == true
            let isCharged = (desc[kIOPSIsChargedKey as String] as? Bool) == true
            let isPluggedIn = (desc[kIOPSPowerSourceStateKey as String] as? String) == kIOPSACPowerValue
            let isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            return MacBatteryState(
                percent: percent,
                isCharging: isCharging,
                isPluggedIn: isPluggedIn,
                isCharged: isCharged,
                isLowPowerMode: isLowPowerMode
            )
        }
        return nil
    }
}
