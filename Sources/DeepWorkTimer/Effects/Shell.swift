import Foundation

/// Runs a command-line tool off the main thread. Throws with its output if it fails.
enum Shell {
    struct Failure: Error, CustomStringConvertible {
        let tool: String, status: Int32, output: String
        var description: String { "\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(output)" }
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String], input: String? = nil) async throws -> String {
        try await Task.detached {
            let process = Process(), output = Pipe(), stdin = Pipe()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = output
            if input != nil { process.standardInput = stdin }
            try process.run()
            if let input {
                stdin.fileHandleForWriting.write(Data(input.utf8))
                try stdin.fileHandleForWriting.close()
            }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else { throw Failure(tool: tool, status: process.terminationStatus, output: text) }
            return text
        }.value
    }

    /// For callers that don't care how it went.
    static func spawn(_ tool: String, _ arguments: [String]) {
        Task { _ = try? await run(tool, arguments) }
    }
}
