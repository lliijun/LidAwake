import AppKit
import Foundation
import LidAwakeCore
import LidAwakeSystem

let arguments = Array(CommandLine.arguments.dropFirst())

// --check / --version 在任何单实例判定之前处理：它们只读、无副作用，
// 也不能因为"已经有实例在跑"而被影响。
switch AppStartup.mode(for: arguments) {
case .check(let json):
    exit(CheckCommand.run(json: json))
case .version:
    print("合盖常醒 \(HelperVersion.current)")
    exit(0)
case .interactive:
    break
}

// 单实例：拿到锁的才是主实例，才允许拥有状态栏图标与助手连接。
// 锁的位置与安装路径无关，所以不同路径的副本也只有一个能拿到。
let activation = ActivationRequestStore(directory: InstancePaths.sharedDirectory)
let lease: InstanceLease
switch SingleInstance.decide(lockURL: InstancePaths.lockURL, activation: activation) {
case .run(let acquired):
    lease = acquired
case .exitDuplicate:
    // 重复实例：不建图标、不连助手、退出时也不发恢复睡眠命令；
    // 已经给正在运行的实例留了"把我显示出来"的请求。
    exit(0)
case .abort(let reason):
    // 锁异常绝不放行第二个主实例：宁可起不来，也不能出现两个图标。
    FileHandle.standardError.write(Data("合盖常醒：单实例锁不可用（\(reason)），已退出以避免出现多个实例。\n".utf8))
    exit(1)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = AppDelegate(activation: activation, lease: lease)
application.delegate = delegate
application.run()
