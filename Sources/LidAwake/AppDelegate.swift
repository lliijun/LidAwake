import AppKit
import LidAwakeCore
import LidAwakeSystem

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var menuController: MenuController!
    private let client = HelperClient()
    private let preferences = AppPreferences()
    private let powerReader = SystemPowerReader()
    private let displayController = DisplayController()
    private var loginItemManager: LaunchAgentManager!

    /// 与主实例之间的"把我显示出来"握手（重复实例用它请求主实例显示自己）。
    private let activation: ActivationRequestStore
    /// 单实例租约：只有主实例拿得到，也只有主实例有助手连接。
    private let lease: InstanceLease
    /// 菜单第一行的文字，作为状态栏提示。
    private var statusTooltip = "合盖常醒"
    /// 菜单是否正在弹出（避免弹出期间心跳再次弹出）。
    private var isPresentingMenu = false

    init(activation: ActivationRequestStore, lease: InstanceLease) {
        self.activation = activation
        self.lease = lease
        self.recoveryDriver = HelperKeepAwakeDriver(client: client)
        super.init()
    }

    private var helperAvailability: HelperAvailability = .connecting
    private var lastStatus: HelperStatus?
    private var snapshot = PowerSnapshot.unknown
    private var legacyPending = false
    private var loginItemState: LoginItemState = .disabled
    private var timer: Timer?
    private var tickCount = 0
    private var quitting = false
    private var nextRequestID = 1
    private var pendingActions: [Int: String] = [:]
    /// 自动纠偏器：发现系统睡眠被外部复位时，有界地重新下发并验证。
    /// 重试间隔不小于 5 秒（任务书要求 ≥ 3 秒，这里取更保守的 5 秒）。
    private let corrector = KeepAwakeCorrector(minimumInterval: 5, maximumAttempts: 5)
    /// 纠偏目标：一旦开始就必须记住，直到成功或被取消。
    /// 释放成功但重新接管失败时，助手会变成"未常醒"，此时仍要按目标继续重试。
    private var recoveryTarget: KeepAwakeRecoveryPlanner.Target?
    /// 本次常醒真正的开始时刻（纠偏不会清零）。
    private let sessionTracker = AwakeSessionTracker()
    /// 用现有助手协议（restore/setMode/startTimer）执行纠偏。
    private let recoveryDriver: HelperKeepAwakeDriver
    /// 是否正在执行一次纠偏（避免并发重复下发）。
    private var recoveryInFlight = false
    /// 等待"清理 1.0 遗留记录"结果确认的请求编号。
    private var pendingLegacyCleanupID: Int?

    func applicationDidFinishLaunching(_ notification: Notification) {
        loginItemManager = LaunchAgentManager(inspector: LaunchctlInspector())
        menuController = MenuController(statusItem: statusItem,
                                        target: self,
                                        selector: #selector(handleMenuAction(_:)))
        legacyPending = LegacyMigration.hasLegacyMarker()
        loginItemState = loginItemManager.state()
        repairLoginItemIfNeeded()
        // 客户端回调在后台队列触发，这里切回主线程再更新界面。
        client.onResponse = { [weak self] response in
            DispatchQueue.main.async { self?.handle(response) }
        }
        client.onDisconnect = { [weak self] in
            DispatchQueue.main.async { self?.handleDisconnect() }
        }
        connectHelper()
        startTimer()
        refresh()
    }

    /// 访达里再次打开应用：系统通常直接发这个回调而不起新进程。
    /// 这里和"重复实例请求"共用同一个可见入口，保证用户一定找得到操作面板。
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presentVisibleEntry()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateNow }
        quitting = true
        // 正常退出前请求恢复系统睡眠；即使助手没收到，连接断开也会触发它的崩溃恢复。
        // 只有主实例才有助手连接，重复实例绝不会触发恢复睡眠。
        if lease.role == .primary {
            cancelRecoveryTarget()
            send(HelperRequest(id: makeRequestID(), command: .restore))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - 连接与状态

    private func connectHelper() {
        if client.connect() {
            helperAvailability = .ready
            send(HelperRequest(id: makeRequestID(), command: .status))
            // 用户登记过的"自动模式"意愿在应用重新启动（例如重新登录）后继续生效。
            if preferences.prefersAutoMode {
                send(HelperRequest(id: makeRequestID(), command: .setMode, mode: .auto))
            }
        } else {
            helperAvailability = HelperInstaller.isInstalled()
                ? .failed("已安装但无法连接，请重新安装")
                : .notInstalled
        }
        refresh()
    }

    private func handleDisconnect() {
        helperAvailability = .failed("与特权助手的连接已断开")
        lastStatus = nil
        refresh()
    }

    private func handle(_ response: HelperResponse) {
        if let status = response.status {
            lastStatus = status
            helperAvailability = .ready
        }
        if response.ok == false, let error = response.error {
            if let id = response.id, let description = pendingActions.removeValue(forKey: id) {
                if id == pendingLegacyCleanupID {
                    pendingLegacyCleanupID = nil
                    presentAlert(title: "清理 1.0 遗留记录失败",
                                 message: "\(error)\n\n系统睡眠未被改动，遗留记录仍然保留，可以稍后重试。")
                } else {
                    presentAlert(title: "\(description)失败", message: error)
                }
            }
        } else if let id = response.id, id == pendingLegacyCleanupID {
            // 只有确认恢复成功之后，才删除 1.0 的遗留记录。
            pendingLegacyCleanupID = nil
            do {
                try LegacyMigration.clearLegacyMarker()
                legacyPending = false
            } catch {
                presentAlert(title: "清理 1.0 遗留记录失败", message: error.localizedDescription)
            }
        }
        refresh()
    }

    private func startTimer() {
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        tickCount += 1
        if tickCount % 10 == 0 {
            loginItemState = loginItemManager.state()
            repairLoginItemIfNeeded()
            send(HelperRequest(id: makeRequestID(), command: .ping))
            if helperAvailability != .ready && !client.isConnected {
                connectHelper()
            }
        }
        // 有重复实例被再次打开：恢复闪电图标，并保证有可见的操作入口。
        if activation.consumeActivationRequest() {
            presentVisibleEntry()
        }
        checkAndRecover()
        refresh()
    }

    private func refresh() {
        snapshot = powerReader.read()
        // 关屏逻辑只在"本程序正在常醒"时生效。
        displayController.update(snapshot: snapshot, keepAwakeActive: lastStatus?.keepAwake ?? false)

        // 系统实际睡眠状态必须用三态读取：读不到就是 nil，不能当作"没有被停用"。
        let actual = powerReader.readSleepDisabled()
        let truth = KeepAwakeTruthBuilder.build(status: lastStatus,
                                                actualSleepDisabled: actual,
                                                recovering: corrector.isRecovering,
                                                recoveryError: corrector.currentError)
        // 纠偏期间助手推送的 keepAwake=false 是瞬态释放，不能清空会话起点。
        sessionTracker.handle(status: lastStatus,
                              recoveryActive: recoveryTarget != nil,
                              now: Date())
        persistSession()

        let context = MenuContext(helper: helperAvailability,
                                  status: lastStatus,
                                  snapshot: snapshot,
                                  loginItem: loginItemState,
                                  legacyPending: legacyPending,
                                  rememberedThreshold: preferences.lowBatteryThreshold,
                                  now: Date(),
                                  truth: truth,
                                  sessionStartedAt: sessionTracker.startedAt)
        let items = MenuModelBuilder.build(context)
        menuController.rebuild(items)
        let tooltip = items.first?.title ?? "合盖常醒"
        statusTooltip = tooltip
        menuController.updateIcon(keepingAwake: lastStatus?.keepAwake ?? false,
                                  helperMissing: helperAvailability == .notInstalled,
                                  tooltip: tooltip)
    }

    /// 可见操作入口的统一实现：重复实例请求、主实例被再次打开都走这里。
    private func presentVisibleEntry() {
        guard !isPresentingMenu else { return }
        isPresentingMenu = true
        defer { isPresentingMenu = false }
        refresh()
        menuController.restoreIcon(keepingAwake: lastStatus?.keepAwake ?? false,
                                   helperMissing: helperAvailability == .notInstalled,
                                   tooltip: statusTooltip)
        // 直接弹出可用的菜单：不依赖 performClick 是否成功，也不依赖菜单栏还有没有空位。
        NSApp.activate(ignoringOtherApps: true)
        menuController.popUpMenu()
    }

    // MARK: - 菜单动作

    @objc private func handleMenuAction(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? ActionBox else { return }
        perform(box.action)
    }

    /// 统一的动作入口：菜单项与"菜单栏放不下时的兜底面板"共用同一套逻辑。
    private func perform(_ action: MenuAction) {
        switch action {
        case .enableAuto:
            requireHelper {
                self.cancelRecoveryTarget()
                if self.lastStatus?.mode == .auto {
                    // 再点一次 = 关闭常醒，并且登录后不再自动恢复。
                    self.preferences.prefersAutoMode = false
                    self.send(HelperRequest(id: self.makeRequestID(), command: .restore))
                } else {
                    self.preferences.prefersAutoMode = true
                    self.sendMode(.auto)
                }
            }
        case .enableManual:
            requireHelper {
                self.cancelRecoveryTarget()
                self.sendMode(.manual)
            }
        case .disable:
            requireHelper {
                // 手动关闭后不再在登录时自动恢复。
                self.cancelRecoveryTarget()
                self.preferences.prefersAutoMode = false
                self.send(HelperRequest(id: self.makeRequestID(), command: .restore))
            }
        case .startTimer(let minutes):
            requireHelper {
                self.cancelRecoveryTarget()
                let id = self.makeRequestID()
                self.pendingActions[id] = "定时常醒"
                self.send(HelperRequest(id: id, command: .startTimer, minutes: minutes))
            }
        case .cancelTimer:
            requireHelper {
                self.cancelRecoveryTarget()
                self.send(HelperRequest(id: self.makeRequestID(), command: .cancelTimer))
            }
        case .setThreshold(let value):
            preferences.lowBatteryThreshold = value
            requireHelper {
                let id = self.makeRequestID()
                self.pendingActions[id] = "修改低电量阈值"
                self.send(HelperRequest(id: id, command: .setThreshold, threshold: value))
            }
        case .installHelper:
            performInstall()
        case .uninstallHelper:
            performUninstall()
        case .toggleLoginItem:
            toggleLoginItem()
        case .retryRestore:
            requireHelper {
                let id = self.makeRequestID()
                self.pendingActions[id] = "恢复系统睡眠"
                self.send(HelperRequest(id: id, command: .restore))
            }
        case .retryKeepAwake:
            requireHelper {
                // 用户主动要求立刻重新接管：清掉等待时间与失败计数。
                self.corrector.requestImmediateRetry()
                self.checkAndRecover()
            }
        case .quit:
            self.cancelRecoveryTarget()
            NSApp.terminate(nil)
        case .cleanupLegacy:
            performLegacyCleanup()
        }
    }

    private func requireHelper(_ action: () -> Void) {
        guard helperAvailability == .ready else {
            presentAlert(title: "需要先安装特权助手",
                         message: "开启常醒需要修改系统睡眠设置，需要一次性管理员授权安装特权助手。\n\n安装后，日常开关常醒不再需要管理员授权。")
            return
        }
        action()
    }

    private func sendMode(_ mode: OperatingMode) {
        let id = makeRequestID()
        pendingActions[id] = "切换到\(mode.displayName)"
        send(HelperRequest(id: id, command: .setMode, mode: mode))
    }

    private func send(_ request: HelperRequest) {
        if !client.send(request) {
            helperAvailability = .failed("与特权助手的连接已断开")
            refresh()
        }
    }

    private func makeRequestID() -> Int {
        nextRequestID += 1
        return nextRequestID
    }

    // MARK: - 安装 / 卸载 / 登录启动

    private func performInstall() {
        presentAlert(title: "即将安装特权助手",
                     message: "将要弹出 macOS 的管理员授权对话框。\n\n安装内容固定为：把随应用附带的 lidawake-helper 安装到 /Library/Application Support/LidAwake/，并注册为 launchd 系统守护进程。\n\n授权只用于这一次；之后的日常开关不再需要管理员授权。")
        // 安装要等管理员授权，放到后台线程，避免卡住界面刷新。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                try HelperInstaller.install()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self.connectHelper()
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.presentAlert(title: "安装特权助手失败", message: error.localizedDescription)
                }
            }
        }
    }

    private func performUninstall() {
        // 先确认系统睡眠已经恢复；恢复失败就不卸载助手，避免留下"永远不睡"的状态。
        DispatchQueue.global(qos: .userInitiated).async {
            let response = self.client.requestSync(HelperRequest(id: self.makeRequestID(), command: .restore),
                                                   timeout: 5.0)
            DispatchQueue.main.async {
                guard let response, response.ok else {
                    let detail = response?.error ?? "没有收到助手的回应"
                    self.presentAlert(title: "卸载已取消",
                                      message: "系统睡眠还没有恢复成功，为避免留下\"永远不睡\"的状态，本次没有卸载特权助手。\n\n\(detail)\n\n请先解决恢复失败的问题，再重试卸载。")
                    return
                }
                self.client.send(HelperRequest(id: self.makeRequestID(), command: .shutdown))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    do {
                        try HelperInstaller.uninstall()
                        self.helperAvailability = .notInstalled
                        self.lastStatus = nil
                        self.refresh()
                    } catch {
                        self.presentAlert(title: "卸载特权助手失败", message: error.localizedDescription)
                    }
                }
            }
        }
    }

    /// 登录启动项指向了另一个副本（例如旧版留下的）时，修正成当前这个副本。
    /// 只改指向，不覆盖系统设置里的禁用状态。
    private func repairLoginItemIfNeeded() {
        let executable = Bundle.main.bundlePath + "/Contents/MacOS/LidAwake"
        guard loginItemManager.pointsToOtherCopy(executablePath: executable) else { return }
        try? loginItemManager.enable(executablePath: executable)
        loginItemState = loginItemManager.state()
    }

    private func toggleLoginItem() {
        let executable = Bundle.main.bundlePath + "/Contents/MacOS/LidAwake"
        switch loginItemState {
        case .enabled, .disabledBySystem:
            loginItemManager.disable()
            loginItemState = loginItemManager.state()
        case .disabled, .brokenPath:
            do {
                try loginItemManager.enable(executablePath: executable)
                loginItemState = loginItemManager.state()
                if loginItemState != .enabled {
                    presentAlert(title: "登录启动项未生效",
                                 message: "已写入 \(loginItemManager.plistURL.path)，但系统没有加载它。\n请在「系统设置 → 通用 → 登录项」中检查是否被禁用。")
                }
            } catch {
                presentAlert(title: "设置登录启动失败", message: error.localizedDescription)
            }
        }
        refresh()
    }

    private func performLegacyCleanup() {
        requireHelper {
            let id = self.makeRequestID()
            self.pendingActions[id] = "清理 1.0 遗留记录"
            self.pendingLegacyCleanupID = id
            // restoreToDefault：把系统睡眠恢复为默认（disablesleep 0），
            // 而不是回写"本程序接管前"的值——那样会保留 1.0 留下的禁用状态。
            self.send(HelperRequest(id: id, command: .restoreToDefault))
        }
    }

    // MARK: - 提示

    // MARK: - 自动纠偏

    /// 每秒核对一次系统实际睡眠状态；被外部复位时自动重新接管。
    private func checkAndRecover() {
        let now = Date()
        let actual = powerReader.readSleepDisabled()
        let target = recoveryTarget
        let mode = target?.mode ?? lastStatus?.mode
        let deadline = target?.deadline ?? lastStatus?.timerDeadline
        let allows = policyAllowsKeepAwake(mode: mode, deadline: deadline, snapshot: snapshot)
        let action = KeepAwakeRecoveryPlanner.action(status: lastStatus,
                                                    target: target,
                                                    actualSleepDisabled: actual,
                                                    policyAllows: allows,
                                                    now: now,
                                                    corrector: corrector)
        switch action {
        case .recovered:
            // 真的恢复了：目标结束，但会话起点保持不变。
            recoveryTarget = nil
            corrector.reset()
        case .cancel:
            // 条件不再允许常醒：取消目标并停止重试。
            cancelRecoveryTarget()
        case .recover(let mode, let minutes):
            performRecovery(mode: mode, timerMinutes: minutes)
        case .wait, .none:
            break
        }
    }

    /// 策略是否仍然要求常醒（拔电、低电量保护、模式关闭时立即停止纠偏）。
    private func policyAllowsKeepAwake(mode: OperatingMode?,
                                       deadline: Date?,
                                       snapshot: PowerSnapshot) -> Bool {
        guard let mode, mode != .off else { return false }
        let request: AwakeRequest
        switch mode {
        case .auto: request = .auto
        case .manual: request = .manual
        case .timed:
            let minutes = max(1, (deadline?.timeIntervalSinceNow ?? 60) / 60)
            request = .timed(minutes: Int(minutes.rounded(.down)), until: deadline ?? Date().addingTimeInterval(60))
        case .off: return false
        }
        let threshold = lastStatus?.threshold ?? preferences.lowBatteryThreshold
        let decision = PolicyEngine.decide(request: request,
                                            snapshot: snapshot,
                                            config: PolicyConfig(lowBatteryThreshold: threshold),
                                            now: Date())
        return decision.keepAwake
    }

    /// 取消纠偏目标（用户关闭模式、拔电、低电量保护或定时到期时）。
    private func cancelRecoveryTarget() {
        recoveryTarget = nil
        corrector.reset()
    }

    /// 执行一次纠偏（后台线程，不阻塞界面）。
    private func performRecovery(mode: OperatingMode, timerMinutes: Int?) {
        guard !recoveryInFlight else { return }
        recoveryInFlight = true
        // 记住目标：即使助手随后变成"未常醒"，也要按这个目标继续重试。
        if recoveryTarget == nil {
            recoveryTarget = KeepAwakeRecoveryPlanner.Target(mode: mode,
                                                              deadline: lastStatus?.timerDeadline)
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let result = KeepAwakeRecovery.perform(driver: self.recoveryDriver,
                                                   mode: mode,
                                                   timerMinutes: timerMinutes)
            var failure = result.error
            let helperStatus = result.takeOverStatus ?? result.releaseStatus
            if failure == nil {
                // 必须看到主程序本地读到的实际值才算成功；读不到一律算失败（任务书第 5 条），
                // 助手的回报不能代替本地读数。
                let local = self.powerReader.readSleepDisabled()
                switch KeepAwakeRecoveryVerifier.verify(localSleepDisabled: local) {
                case .succeeded:
                    failure = nil
                case .failed(let message):
                    failure = message
                }
            }
            DispatchQueue.main.async {
                self.recoveryInFlight = false
                // 助手状态同步回主线程，不依赖可能迟到的广播。
                if let helperStatus { self.lastStatus = helperStatus }
                self.corrector.record(success: failure == nil, error: failure, now: Date())
                self.refresh()
            }
        }
    }

    /// 保存本次常醒的开始时刻（纠偏不会改变它）。
    private func persistSession() {
        guard let startedAt = sessionTracker.startedAt, let mode = sessionTracker.mode else {
            if AwakeSessionFile.shared.load() != nil {
                AwakeSessionFile.shared.clear()
            }
            return
        }
        let record = AwakeSessionRecord(mode: mode, startedAt: startedAt, timerMinutes: lastStatus?.timerMinutes)
        if AwakeSessionFile.shared.load() != record {
            AwakeSessionFile.shared.save(record)
        }
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
