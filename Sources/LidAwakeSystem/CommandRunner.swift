import Foundation

public enum SleepCommandError: LocalizedError, Equatable {
    case commandFailed(executable: String, status: Int32, output: String)
    case verificationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let executable, let status, let output):
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = detail.isEmpty ? "" : "：\(detail)"
            return "\(executable) 退出码 \(status)\(suffix)"
        case .verificationFailed(let detail):
            return detail
        }
    }
}

/// 执行外部命令的最小能力。永远使用固定可执行文件 + 参数数组，不经过 shell。
public protocol CommandRunning: AnyObject {
    @discardableResult
    func run(executable: String, arguments: [String]) throws -> String
}

public final class ProcessRunner: CommandRunning {
    public init() {}

    public func run(executable: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            throw SleepCommandError.commandFailed(executable: executable, status: -1, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        if process.terminationStatus != 0 {
            throw SleepCommandError.commandFailed(executable: executable,
                                                 status: process.terminationStatus,
                                                 output: output)
        }
        return output
    }
}
