import Foundation

package struct CommandResult: Sendable {
    package let status: Int32
    package let stdout: Data
    package let stderr: String

    package var succeeded: Bool { status == 0 }
    package var output: String { String(decoding: stdout, as: UTF8.self) }
}

package enum Command {
    /// Runs an executable off the calling thread. Uses the current environment unless one is given.
    package static func run(
        _ executable: URL, _ arguments: [String], environment: [String: String]? = nil
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                if let environment { process.environment = environment }
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                process.standardInput = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: CommandResult(status: -1, stdout: Data(), stderr: error.localizedDescription))
                    return
                }

                // Drain both pipes concurrently so a chatty `brew install` can't fill a buffer and block.
                nonisolated(unsafe) var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errData = err.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()

                continuation.resume(returning: CommandResult(
                    status: process.terminationStatus,
                    stdout: outData,
                    stderr: String(decoding: errData, as: UTF8.self)
                ))
            }
        }
    }
}
