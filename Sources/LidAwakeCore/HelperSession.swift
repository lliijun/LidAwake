import Foundation

/// 一条客户端连接上的会话：把协议请求翻译成状态机动作。
public final class HelperSession {
    private let coordinator: AwakeCoordinator
    private let statusFactory: (CoordinatorState, PowerSnapshot) -> HelperStatus
    /// 本连接是否启用了常醒：只有启用方断开时才会触发崩溃恢复。
    /// 仅有查询（status / ping）的连接永远不会取得归属，
    /// 否则一个查询连接断开就会把别人的常醒清掉。
    public private(set) var enabledByThisSession = false

    public init(coordinator: AwakeCoordinator,
                statusFactory: @escaping (CoordinatorState, PowerSnapshot) -> HelperStatus) {
        self.coordinator = coordinator
        self.statusFactory = statusFactory
    }

    public var state: CoordinatorState { coordinator.state }

    public func currentStatus() -> HelperStatus {
        statusFactory(coordinator.state, coordinator.currentSnapshot)
    }

    /// 处理一行原始数据；解析失败时返回错误响应而不是抛出。
    public func handle(line: Data) -> HelperResponse {
        do {
            let request = try HelperProtocol.decodeRequest(line)
            return handle(request: request)
        } catch {
            // 尽量把请求编号带回去，方便客户端把错误对应到具体请求。
            let id = HelperProtocol.peekRequestID(line)
            return HelperResponse(id: id, ok: false, error: error.localizedDescription, status: currentStatus())
        }
    }

    public func handle(request: HelperRequest) -> HelperResponse {
        do {
            try request.validate()
            switch request.command {
            case .ping, .status:
                // 纯查询：不改变状态，也不取得连接归属。
                break

            case .setMode:
                guard let mode = request.mode else {
                    throw HelperError.invalidArgument("setMode 缺少 mode")
                }
                switch mode {
                case .off:
                    coordinator.forceRestore()
                    enabledByThisSession = false
                case .auto:
                    coordinator.setRequest(.auto)
                    enabledByThisSession = true
                case .manual:
                    coordinator.setRequest(.manual)
                    enabledByThisSession = true
                case .timed:
                    throw HelperError.invalidArgument("请使用 startTimer 设置定时常醒")
                }

            case .startTimer:
                guard let minutes = request.minutes else {
                    throw HelperError.invalidArgument("startTimer 缺少 minutes")
                }
                let until = coordinator.now.addingTimeInterval(Double(minutes) * 60)
                coordinator.setRequest(.timed(minutes: minutes, until: until))
                enabledByThisSession = true

            case .cancelTimer:
                if case .timed = coordinator.state.request {
                    coordinator.setRequest(.none)
                }

            case .setThreshold:
                guard let threshold = request.threshold else {
                    throw HelperError.invalidArgument("setThreshold 缺少 threshold")
                }
                coordinator.setLowBatteryThreshold(threshold)

            case .restore:
                coordinator.forceRestore()
                enabledByThisSession = false

            case .restoreToDefault:
                coordinator.forceRestoreToDefault()
                enabledByThisSession = false

            case .shutdown:
                coordinator.forceRestore()
                enabledByThisSession = false
            }

            return HelperResponse(id: request.id, ok: true, error: nil, status: currentStatus())
        } catch {
            return HelperResponse(id: request.id,
                                  ok: false,
                                  error: error.localizedDescription,
                                  status: currentStatus())
        }
    }

    /// 连接断开：若本连接启用了常醒，则恢复系统睡眠并清空请求（崩溃恢复）。
    public func handleDisconnect() {
        guard enabledByThisSession else { return }
        enabledByThisSession = false
        coordinator.handleClientGone()
    }
}
