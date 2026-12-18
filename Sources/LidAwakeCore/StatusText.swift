import Foundation

/// 特权助手的可用性。
public enum HelperAvailability: Sendable, Equatable {
    case notInstalled
    case connecting
    case ready
    case failed(String)

    public var displayName: String {
        switch self {
        case .notInstalled: return "未安装特权助手"
        case .connecting: return "正在连接特权助手"
        case .ready: return "特权助手已连接"
        case .failed(let message): return "特权助手异常：\(message)"
        }
    }
}

/// 菜单动作。App 层据此分派。
public enum MenuAction: Sendable, Equatable {
    case enableAuto
    case enableManual
    case disable
    case startTimer(minutes: Int)
    case cancelTimer
    case setThreshold(Int)
    case installHelper
    case uninstallHelper
    case toggleLoginItem
    case retryRestore
    /// 立刻重新接管（常醒未生效时的手动重试）。
    case retryKeepAwake
    case cleanupLegacy
    case quit
}

/// 菜单项模型（纯数据，不依赖 AppKit，可在测试中断言）。
public struct MenuItemModel: Sendable, Equatable {
    public enum Style: String, Sendable, Equatable {
        case info
        case action
        case check
        case separator
        case warning
    }

    public var title: String
    public var style: Style
    public var action: MenuAction?
    public var isEnabled: Bool
    public var isChecked: Bool
    public var children: [MenuItemModel]?

    public init(title: String,
                style: Style = .action,
                action: MenuAction? = nil,
                isEnabled: Bool = true,
                isChecked: Bool = false,
                children: [MenuItemModel]? = nil) {
        self.title = title
        self.style = style
        self.action = action
        self.isEnabled = isEnabled
        self.isChecked = isChecked
        self.children = children
    }

    public static func info(_ title: String) -> MenuItemModel {
        MenuItemModel(title: title, style: .info, isEnabled: false)
    }

    public static let separator = MenuItemModel(title: "", style: .separator, isEnabled: false)
}

/// 构建菜单所需的全部输入。
public struct MenuContext: Sendable, Equatable {
    public var helper: HelperAvailability
    /// 助手返回的状态；助手不可用时为 nil。
    public var status: HelperStatus?
    /// 本地读到的电源与显示状态。
    public var snapshot: PowerSnapshot
    public var loginItem: LoginItemState
    /// 是否存在 1.0 版本的遗留恢复记录。
    public var legacyPending: Bool
    /// 本地记住的低电量阈值（助手不可用时用于展示）。
    public var rememberedThreshold: Int
    public var now: Date
    /// 真实状态：助手声称的状态与系统实际值合成后的结果。
    public var truth: KeepAwakeTruth?
    /// 本次常醒真正的开始时刻（纠偏不会把它清零）。
    public var sessionStartedAt: Date?

    public init(helper: HelperAvailability,
                status: HelperStatus?,
                snapshot: PowerSnapshot,
                loginItem: LoginItemState,
                legacyPending: Bool,
                rememberedThreshold: Int,
                now: Date,
                truth: KeepAwakeTruth? = nil,
                sessionStartedAt: Date? = nil) {
        self.helper = helper
        self.status = status
        self.snapshot = snapshot
        self.loginItem = loginItem
        self.legacyPending = legacyPending
        self.rememberedThreshold = rememberedThreshold
        self.now = now
        self.truth = truth
        self.sessionStartedAt = sessionStartedAt
    }
}

/// 菜单文本与结构的唯一来源，便于单元测试。
public enum MenuModelBuilder {
    public static let timerChoices = [15, 30, 60, 120]
    public static let thresholdChoices = [10, 15, 20, 25, 30, 40, 50]

    public static func build(_ context: MenuContext) -> [MenuItemModel] {
        var items: [MenuItemModel] = []

        items.append(MenuItemModel.info(statusLine(context)))
        items.append(MenuItemModel.info(reasonLine(context)))
        items.append(MenuItemModel.info(durationLine(context)))
        items.append(MenuItemModel.info(powerLine(context)))
        items.append(MenuItemModel.info(lidLine(context)))
        items.append(MenuItemModel.info("拔电即释放（所有模式）；接电但未在充电且电量 ≤ \(thresholdValue(context))% 时也强制释放"))
        items.append(.separator)

        let status = context.status
        let ready = context.helper == .ready && status != nil

        items.append(MenuItemModel(title: "自动常醒（接电保持，拔电释放，再接电自动恢复）",
                                   style: .check,
                                   action: .enableAuto,
                                   isEnabled: ready,
                                   isChecked: status?.mode == .auto))
        items.append(MenuItemModel(title: "手动常醒（拔电即结束）",
                                   style: .check,
                                   action: .enableManual,
                                   isEnabled: ready,
                                   isChecked: status?.mode == .manual))

        let timerChildren = timerChoices.map { minutes in
            MenuItemModel(title: "\(minutes) 分钟（拔电即结束）",
                          style: .check,
                          action: .startTimer(minutes: minutes),
                          isEnabled: ready,
                          isChecked: status?.mode == .timed && status?.timerMinutes == minutes)
        }
        items.append(MenuItemModel(title: "定时常醒",
                                   style: .action,
                                   action: nil,
                                   isEnabled: ready,
                                   children: timerChildren))

        if status?.mode == .timed {
            items.append(MenuItemModel(title: "取消定时常醒", action: .cancelTimer, isEnabled: ready))
        }

        let thresholdChildren = thresholdChoices.map { value in
            MenuItemModel(title: "\(value)%",
                          style: .check,
                          action: .setThreshold(value),
                          isEnabled: ready,
                          isChecked: thresholdValue(context) == value)
        }
        items.append(MenuItemModel(title: "低电量保护阈值：\(thresholdValue(context))%（接电未充电时生效）",
                                   style: .action,
                                   action: nil,
                                   isEnabled: ready,
                                   children: thresholdChildren))

        items.append(MenuItemModel(title: "登录时启动（\(context.loginItem.displayName)）",
                                   style: .check,
                                   action: .toggleLoginItem,
                                   isEnabled: true,
                                   isChecked: context.loginItem == .enabled))
        items.append(.separator)

        if let error = status?.lastError, status?.pendingRestore == true {
            items.append(MenuItemModel(title: "⚠️ 恢复系统睡眠失败：\(error)",
                                       style: .warning,
                                       action: .retryRestore,
                                       isEnabled: ready))
        }

        if let truth = context.truth, truth.health == .mismatchFailed {
            items.append(MenuItemModel(title: "⚠️ 常醒未生效：\(truth.message ?? "系统睡眠被外部复位")",
                                       style: .warning,
                                       action: .retryKeepAwake,
                                       isEnabled: ready))
        }

        if context.legacyPending {
            items.append(MenuItemModel(title: "清理 1.0 遗留记录（并把系统睡眠恢复为默认）",
                                       action: .cleanupLegacy,
                                       isEnabled: true))
        }

        switch context.helper {
        case .notInstalled:
            items.append(MenuItemModel(title: "安装特权助手（一次性管理员授权）", action: .installHelper, isEnabled: true))
        case .failed:
            items.append(MenuItemModel(title: "重新安装特权助手", action: .installHelper, isEnabled: true))
        case .connecting, .ready:
            items.append(MenuItemModel(title: "卸载特权助手并恢复系统睡眠", action: .uninstallHelper, isEnabled: true))
        }

        items.append(MenuItemModel(title: "恢复系统睡眠", action: .disable, isEnabled: ready))
        items.append(.separator)
        items.append(MenuItemModel(title: "退出合盖常醒", action: .quit, isEnabled: true))

        return items
    }

    public static func thresholdValue(_ context: MenuContext) -> Int {
        context.status?.threshold ?? PolicyConfig.clampThreshold(context.rememberedThreshold)
    }

    private static func statusLine(_ context: MenuContext) -> String {
        guard let status = context.status else {
            switch context.helper {
            case .notInstalled: return "状态：未开启（需要先安装特权助手）"
            case .connecting: return "状态：正在连接特权助手…"
            case .failed(let message): return "状态：不可用（\(message)）"
            case .ready: return "状态：未知"
            }
        }
        if let truth = context.truth {
            switch truth.health {
            case .effective:
                return "状态：常醒中（\(status.mode.displayName)）"
            case .mismatch:
                return "状态：常醒未生效（正在自动恢复）"
            case .mismatchFailed:
                return "状态：常醒未生效（自动恢复失败）"
            case .unverifiable:
                return "状态：无法确认常醒是否生效（读取系统睡眠状态失败）"
            case .inactive:
                break
            }
        }
        if status.pendingRestore {
            return "状态：需要恢复系统睡眠"
        }
        if status.keepAwake {
            return "状态：常醒中（\(status.mode.displayName)）"
        }
        if status.systemSleepDisabled {
            return "状态：未常醒（系统睡眠已被其他工具停用）"
        }
        return "状态：未常醒"
    }

    private static func reasonLine(_ context: MenuContext) -> String {
        guard let status = context.status else { return "原因：\(context.helper.displayName)" }
        if status.pendingRestore, let error = status.lastError {
            return "原因：恢复系统睡眠失败（\(error)），请点下面的重试"
        }
        if let truth = context.truth, truth.health != .inactive, let message = truth.message {
            return "原因：\(message)"
        }
        var reason = status.reason.displayName
        if status.mode == .timed, let deadline = status.timerDeadline {
            let remaining = max(0, deadline.timeIntervalSince(context.now))
            reason = "定时常醒，剩余 \(DurationText.format(remaining))"
        }
        return "原因：\(reason)"
    }

    private static func durationLine(_ context: MenuContext) -> String {
        guard let status = context.status else { return "已持续：—" }
        // 纠偏不改变这一次常醒的开始时刻。
        let started = context.sessionStartedAt ?? status.startedAt
        guard status.keepAwake, let startedAt = started else { return "已持续：—" }
        return "已持续：\(DurationText.format(context.now.timeIntervalSince(startedAt)))"
    }

    private static func powerLine(_ context: MenuContext) -> String {
        let snapshot = context.snapshot
        var parts = ["供电：\(snapshot.source.displayName)"]
        if let percent = snapshot.batteryPercent {
            parts.append("电池 \(percent)%")
        }
        if let charging = snapshot.isCharging {
            parts.append(charging ? "正在充电" : "未在充电")
        }
        return parts.joined(separator: " · ")
    }

    private static func lidLine(_ context: MenuContext) -> String {
        let snapshot = context.snapshot
        let lid = snapshot.lidClosed ? "上盖已关闭" : "上盖已打开"
        let displays = snapshot.externalDisplayCount == 0
            ? "无外接显示器"
            : "外接显示器 \(snapshot.externalDisplayCount) 个"
        return "\(lid) · \(displays)"
    }
}

/// --check 的只读报告。
public enum CheckReportBuilder {
    public static func build(status: HelperStatus?,
                             snapshot: PowerSnapshot,
                             helper: HelperAvailability,
                             loginItem: LoginItemState,
                             threshold: Int,
                             now: Date,
                             truth: KeepAwakeTruth? = nil) -> [String] {
        var lines: [String] = []
        lines.append("上盖：\(snapshot.lidClosed ? "已关闭" : "已打开")")
        lines.append("外接显示器：\(snapshot.externalDisplayCount) 个")
        var power = "供电：\(snapshot.source.displayName)"
        if let percent = snapshot.batteryPercent { power += "（电池 \(percent)%）" }
        lines.append(power)
        lines.append("系统睡眠：\(sleepLine(truth: truth, snapshot: snapshot))")
        lines.append("特权助手：\(helper.displayName)")
        lines.append("登录启动：\(loginItem.displayName)")
        lines.append("低电量保护阈值：\(threshold)%")
        if let status {
            lines.append(programLine(status: status, truth: truth))
            lines.append("原因：\(status.reason.displayName)")
            if status.keepAwake, let startedAt = status.startedAt {
                lines.append("已持续：\(DurationText.format(now.timeIntervalSince(startedAt)))")
            }
            if let deadline = status.timerDeadline {
                lines.append("定时剩余：\(DurationText.format(max(0, deadline.timeIntervalSince(now))))")
            }
            if let error = status.lastError {
                lines.append("错误：\(error)")
            }
        } else {
            lines.append("本程序：未常醒")
        }
        return lines
    }

    /// 本程序的状态行：只反映真实生效的状态。
    private static func programLine(status: HelperStatus, truth: KeepAwakeTruth?) -> String {
        guard let truth else {
            return status.keepAwake ? "本程序：常醒中（\(status.mode.displayName)）" : "本程序：未常醒"
        }
        switch truth.health {
        case .effective:
            return "本程序：常醒中（\(status.mode.displayName)）"
        case .mismatch:
            return "本程序：常醒未生效（系统睡眠实际未被停用，正在自动恢复）"
        case .mismatchFailed:
            return "本程序：常醒未生效（自动恢复失败：\(truth.message ?? "未知原因")）"
        case .unverifiable:
            return "本程序：无法确认常醒是否生效（读取系统睡眠状态失败）"
        case .inactive:
            return "本程序：未常醒"
        }
    }

    /// 系统睡眠的真实状态；读不到时如实说明。
    private static func sleepLine(truth: KeepAwakeTruth?, snapshot: PowerSnapshot) -> String {
        guard let truth else {
            return snapshot.systemSleepDisabled ? "已停用" : "可用"
        }
        switch truth.actualSleepDisabled {
        case .some(true): return "已停用"
        case .some(false): return "可用"
        case .none: return "未知（读取失败）"
        }
    }
}
