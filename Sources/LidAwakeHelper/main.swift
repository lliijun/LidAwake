import Foundation
import LidAwakeCore
import LidAwakeSystem
import LidAwakeHelperKit

var options = HelperServer.Options()

var arguments = Array(CommandLine.arguments.dropFirst())
var index = 0
while index < arguments.count {
    let argument = arguments[index]
    switch argument {
    case "--socket":
        index += 1
        if index < arguments.count { options.socketPath = arguments[index] }
    case "--state":
        index += 1
        if index < arguments.count { options.statePath = arguments[index] }
    case "--snapshot":
        index += 1
        if index < arguments.count { options.snapshotPath = arguments[index] }
    default:
        break
    }
    index += 1
}

let reader = SystemPowerReader()
let snapshotStore = FileSleepSnapshotStore(url: URL(fileURLWithPath: options.snapshotPath))
let controller = SystemSleepController(runner: ProcessRunner(),
                                      store: snapshotStore,
                                      sleepDisabledReader: { reader.readSleepDisabled() })
let stateStore = FileHelperStateStore(url: URL(fileURLWithPath: options.statePath))
let server = HelperServer(options: options,
                          controller: controller,
                          snapshotStore: snapshotStore,
                          snapshotProvider: { reader.read() },
                          stateStore: stateStore)

guard server.start() else {
    FileHandle.standardError.write(Data("合盖常醒助手：无法启动，请检查 socket 路径 \(options.socketPath)\n".utf8))
    exit(1)
}
server.serve()
