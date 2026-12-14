import Foundation
import IOKit.pwr_mgt
import IOKit.ps

public struct PowerStatus: Codable, Equatable {
    public let isOnACPower: Bool
    public let hasBattery: Bool
    public let batteryPercent: Int?
    public let isLowPowerMode: Bool
    public let caffeinateAvailable: Bool

    public init(
        isOnACPower: Bool,
        hasBattery: Bool,
        batteryPercent: Int?,
        isLowPowerMode: Bool,
        caffeinateAvailable: Bool
    ) {
        self.isOnACPower = isOnACPower
        self.hasBattery = hasBattery
        self.batteryPercent = batteryPercent
        self.isLowPowerMode = isLowPowerMode
        self.caffeinateAvailable = caffeinateAvailable
    }

    public var summaryText: String {
        if !hasBattery {
            return L10n.t("power.desktop")
        }
        let pctStr = batteryPercent.map { "\($0)%" } ?? L10n.t("power.unknown_pct")
        if isOnACPower {
            return L10n.t("power.ac_battery", pctStr)
        }
        return L10n.t("power.battery", pctStr)
    }
}

/// Manages native macOS IOKit power assertions to prevent system/disk idle sleep during long clone operations.
/// Compatible with macOS 11.0+ through macOS 26+ and requires no TCC privacy prompt.
public final class PowerAssertionService {
    private let lock = NSLock()
    private var assertionID: IOPMAssertionID = 0
    private var hasActiveAssertion = false

    public init() {}

    deinit {
        endPreventSleep()
    }

    /// Acquires a `PreventUserIdleSystemSleep` IOKit assertion so the Mac and its disks will not sleep while cloning.
    @discardableResult
    public func beginPreventSleep(reason: String = "AsrCloner 正在执行磁盘克隆任务，防止系统与磁盘休眠") -> Bool {
        lock.lock()
        defer { lock.unlock() }

        if hasActiveAssertion {
            return true
        }

        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )

        if result == kIOReturnSuccess {
            assertionID = id
            hasActiveAssertion = true
            return true
        }
        return false
    }

    /// Releases the active IOKit power assertion.
    public func endPreventSleep() {
        lock.lock()
        defer { lock.unlock() }

        guard hasActiveAssertion else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        hasActiveAssertion = false
    }

    public var isPreventingSleep: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasActiveAssertion
    }

    /// Inspects current AC power, battery level, Low Power Mode, and `/usr/bin/caffeinate` availability.
    public static func inspectPowerStatus() -> PowerStatus {
        let caffeinateAvailable = FileManager.default.isExecutableFile(atPath: "/usr/bin/caffeinate")

        var lowPowerMode = false
        if #available(macOS 12.0, *) {
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }

        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              !sources.isEmpty else {
            // Desktop Mac (iMac / Mac Studio / Mac mini / Mac Pro) without internal battery
            return PowerStatus(
                isOnACPower: true,
                hasBattery: false,
                batteryPercent: nil,
                isLowPowerMode: lowPowerMode,
                caffeinateAvailable: caffeinateAvailable
            )
        }

        var foundBattery = false
        var onAC = true
        var batteryPct: Int?

        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let type = desc[kIOPSTypeKey as String] as? String
            if type == kIOPSInternalBatteryType as String {
                foundBattery = true
                if let state = desc[kIOPSPowerSourceStateKey as String] as? String {
                    onAC = (state == kIOPSACPowerValue as String)
                }
                if let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
                   let maxCap = desc[kIOPSMaxCapacityKey as String] as? Int,
                   maxCap > 0 {
                    batteryPct = Int((Double(cur) / Double(maxCap) * 100.0).rounded())
                }
            }
        }

        return PowerStatus(
            isOnACPower: onAC,
            hasBattery: foundBattery,
            batteryPercent: batteryPct,
            isLowPowerMode: lowPowerMode,
            caffeinateAvailable: caffeinateAvailable
        )
    }
}
