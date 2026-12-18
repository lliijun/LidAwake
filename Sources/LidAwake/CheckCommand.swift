import Foundation
import LidAwakeCore
import LidAwakeSystem

/// --check：只读地汇报当前状态，不修改任何系统设置。
enum CheckCommand {
    static func run(json: Bool) -> Int32 {
        let reader = SystemPowerReader()
        let snapshot = reader.read()
        let loginItemManager = LaunchAgentManager(inspector: LaunchctlInspector())
        let loginState = loginItemManager.state()

        var status: HelperStatus?
        var availability: HelperAvailability = .notInstalled
        let client = HelperClient()
        if client.connect() {
            if let response = client.requestSync(HelperRequest(id: 1, command: .status), timeout: 2.0),
               let payload = response.status {
                status = payload
                availability = .ready
            }
            client.disconnect()
        }

        // 真实状态：助手声称的 keepAwake 必须和系统实际的睡眠开关一致，否则如实报告不一致。
        let actualSleepDisabled = reader.readSleepDisabled()
        let truth = KeepAwakeTruthBuilder.build(status: status, actualSleepDisabled: actualSleepDisabled)

        // 只读：这里不读取也不写入任何用户偏好，保证 --check 不产生任何副作用。
        let threshold = status?.threshold ?? PolicyConfig.defaultLowBatteryThreshold
        let now = Date()

        if json {
            var object: [String: Any] = [
                "lidClosed": snapshot.lidClosed,
                "powerSource": snapshot.source.rawValue,
                "batteryPercent": snapshot.batteryPercent as Any,
                "isCharging": snapshot.isCharging as Any,
                "systemSleepDisabled": snapshot.systemSleepDisabled,
                "externalDisplayCount": snapshot.externalDisplayCount,
                "helper": availability.displayName,
                "helperConnected": availability == .ready,
                "loginItem": loginState.rawValue,
                "lowBatteryThreshold": threshold,
                "timestamp": ISO8601DateFormatter().string(from: now),
            ]
            object["keepAwakeEffective"] = truth.isEffective
            object["keepAwakeHealth"] = truth.health.rawValue
            if let status {
                object["mode"] = status.mode.rawValue
                // keepAwake 反映真实有效状态；助手声称的值单独放在 claimedKeepAwake。
                object["keepAwake"] = truth.isEffective
                object["claimedKeepAwake"] = status.keepAwake
                object["reason"] = String(describing: status.reason)
                let session = AwakeSessionFile.shared.load()
                let startedAt = (session?.mode == status.mode ? session?.startedAt : nil) ?? status.startedAt
                object["startedAt"] = startedAt.map { ISO8601DateFormatter().string(from: $0) }
                object["pendingRestore"] = status.pendingRestore
                if let error = truth.message ?? status.lastError {
                    object["lastError"] = error
                } else {
                    object["lastError"] = NSNull()
                }
            } else {
                object["keepAwake"] = false
                object["claimedKeepAwake"] = false
                object["lastError"] = truth.message ?? NSNull()
            }
            let data = try? JSONSerialization.data(withJSONObject: object,
                                                  options: [.prettyPrinted, .sortedKeys])
            if let data {
                print(String(decoding: data, as: UTF8.self))
            }
        } else {
            let lines = CheckReportBuilder.build(status: status,
                                                 snapshot: snapshot,
                                                 helper: availability,
                                                 loginItem: loginState,
                                                 threshold: threshold,
                                                 now: now,
                                                 truth: truth)
            print(lines.joined(separator: "\n"))
        }
        return 0
    }
}
