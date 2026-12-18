import Foundation
import IOKit
import IOKit.ps
import CoreGraphics
import LidAwakeCore

/// 只读地读取系统电源与显示状态。全部使用公开 API，不做任何设置。
public final class SystemPowerReader {
    public init() {}

    public func read() -> PowerSnapshot {
        let source = readPowerSource()
        let battery = readBattery()
        return PowerSnapshot(source: source,
                             batteryPercent: battery.percent,
                             isCharging: battery.isCharging,
                             lidClosed: readClamshellState() ?? false,
                             systemSleepDisabled: readSleepDisabled() ?? false,
                             externalDisplayCount: readExternalDisplayCount())
    }

    /// 供电来源：直接问系统"当前由谁供电"。
    /// 读取失败才算 unknown；没有电池的台式机仍然是交流电。
    public func readPowerSource() -> PowerSource {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return .unknown }
        guard let type = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? else {
            return .unknown
        }
        switch type {
        case "AC Power": return .ac
        case "Battery Power": return .battery
        default: return .unknown
        }
    }

    public struct BatteryInfo: Equatable {
        public var percent: Int?
        public var isCharging: Bool?
    }

    /// 电池电量与充电状态。没有内置电池时返回 nil（不是 0）。
    public func readBattery() -> BatteryInfo {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() as? [[String: Any]] else {
            return BatteryInfo(percent: nil, isCharging: nil)
        }
        for source in blob {
            let type = source["Type"] as? String ?? ""
            guard type == "InternalBattery" || type == "Battery" else { continue }
            if let present = boolean(source["Is Present"]), !present { continue }
            var percent: Int?
            if let current = number(source["Current Capacity"]),
               let maximum = number(source["Max Capacity"]), maximum > 0 {
                percent = Int((current / maximum * 100).rounded())
            }
            let charging = boolean(source["Is Charging"])
            return BatteryInfo(percent: percent, isCharging: charging)
        }
        return BatteryInfo(percent: nil, isCharging: nil)
    }

    /// 上盖状态。读不到时按"打开"处理，避免误关内屏。
    public func readClamshellState() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service,
                                                          "AppleClamshellState" as CFString,
                                                          kCFAllocatorDefault,
                                                          0)?.takeRetainedValue() else {
            return nil
        }
        return boolean(value)
    }

    /// 系统整体是否已被停用睡眠（pmset disablesleep）。
    public func readSleepDisabled() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                  IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service,
                                                          "SleepDisabled" as CFString,
                                                          kCFAllocatorDefault,
                                                          0)?.takeRetainedValue() else {
            return nil
        }
        return boolean(value)
    }

    /// 在线的外接显示器数量（不含内建屏）。
    public func readExternalDisplayCount() -> Int {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return 0 }
        guard count > 0 else { return 0 }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        var actual: UInt32 = 0
        guard CGGetOnlineDisplayList(count, &displays, &actual) == .success else { return 0 }
        return displays.prefix(Int(actual)).filter { CGDisplayIsBuiltin($0) == 0 }.count
    }

    private func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber { return value.doubleValue }
        return nil
    }

    private func boolean(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        if let value = value as? Int { return value != 0 }
        return nil
    }
}
