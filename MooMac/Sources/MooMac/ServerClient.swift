import Foundation

enum ServerClientError: LocalizedError {
    case notRunning
    case serverBinaryMissing(String)
    case unexpectedEOF
    case rpcError(String)
    case encodingError

    var errorDescription: String? {
        switch self {
        case .notRunning:
            return "The game engine is not running."
        case .serverBinaryMissing(let path):
            return "The server binary was not found at \(path)."
        case .unexpectedEOF:
            return "The game engine stopped."
        case .rpcError(let msg):
            return msg
        case .encodingError:
            return "The JSON request could not be serialized."
        }
    }
}

/// Manages the child `MooServer` .NET 11 arm64 process and performs sequential newline-delimited JSON-RPC calls.
final class ServerClient: @unchecked Sendable {
    private let queue = DispatchQueue(label: "hatysa.rpc")
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var readBuffer = Data()
    private var nextId = 1
    /// El proceso terminó sin que nadie lo pidiera.
    var onUnexpectedExit: (@MainActor () -> Void)?

    /// Sin el motor del bundle (desarrollo): el compilado por construir.sh o por tools/compilar_servidor.sh, con el dotnet del sistema.
    private static let candidateServerPaths = [
        MooPaths.data + "/bin/MooServer/Release/net11.0/MooServer.dll",
        MooPaths.data + "/bin/MooServer/Debug/net11.0/MooServer.dll"
    ]

    /// MOO_SERVER_DLL (arnés) manda; después, el motor que trae la app.
    private static func engineCommand() -> (executable: String, arguments: [String])? {
        let override = ProcessInfo.processInfo.environment["MOO_SERVER_DLL"].map { [$0] } ?? []
        if override.isEmpty, let engine = MooPaths.bundledEngine { return (engine + "/MooServer", []) }
        guard let dll = (override + candidateServerPaths).first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        let dotnet = ["/opt/homebrew/bin/dotnet", "/usr/local/share/dotnet/dotnet"].first { FileManager.default.fileExists(atPath: $0) }
        return dotnet.map { ($0, [dll]) }
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                if self.process?.isRunning == true {
                    cont.resume()
                    return
                }
                guard let command = Self.engineCommand() else {
                    cont.resume(throwing: ServerClientError.serverBinaryMissing(Self.candidateServerPaths[1]))
                    return
                }

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: command.executable)
                proc.arguments = command.arguments
                proc.environment = ProcessInfo.processInfo.environment.merging(["MOO_DATA_DIR": MooPaths.data]) { _, new in new }

                let inPipe = Pipe()
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                // Drain stderr in background so pipe never blocks
                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty { handle.readabilityHandler = nil; return }   // motor cerrado: sin esto se llama sin parar
                    if let text = String(data: data, encoding: .utf8) {
                        for line in text.split(separator: "\n") {
                            fputs("[MooServer] \(line)\n", stderr)
                        }
                    }
                }

                proc.terminationHandler = { _ in
                    Task { @MainActor in self.onUnexpectedExit?() }
                }

                do {
                    try proc.run()
                    self.process = proc
                    self.stdinHandle = inPipe.fileHandleForWriting
                    self.stdoutHandle = outPipe.fileHandleForReading
                    self.readBuffer = Data()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Sin esperar la cola: puede estar bloqueada leyendo la respuesta de un turno largo, y es el fin del proceso lo que la suelta.
    func stop() {
        process?.terminationHandler = nil
        process?.terminate()
        queue.async {
            self.process = nil
            self.stdinHandle = nil
            self.stdoutHandle = nil
        }
    }

    func call<T: Decodable>(_ method: String, params: [String: Any]? = nil, as type: T.Type = T.self) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    guard let proc = self.process, proc.isRunning,
                          let stdin = self.stdinHandle,
                          let stdout = self.stdoutHandle else {
                        throw ServerClientError.notRunning
                    }

                    let reqId = self.nextId
                    self.nextId += 1

                    var envelope: [String: Any] = ["id": reqId, "method": method]
                    if let params = params {
                        envelope["params"] = params
                    }
                    var lineData = try JSONSerialization.data(withJSONObject: envelope, options: [])
                    lineData.append(0x0A) // '\n'
                    try stdin.write(contentsOf: lineData)

                    let responseLine = try self.readLineSync(from: stdout)
                    let decoder = JSONDecoder()
                    let parsed = try decoder.decode(RpcResponse<T>.self, from: responseLine)
                    if !parsed.ok {
                        throw ServerClientError.rpcError(parsed.error ?? "Unknown server error.")
                    }
                    guard let result = parsed.result else {
                        throw ServerClientError.rpcError("The server returned an empty response for \(method).")
                    }
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func readLineSync(from handle: FileHandle) throws -> Data {
        let newline = Data([0x0A])
        while true {
            if let range = readBuffer.range(of: newline) {
                let line = readBuffer.subdata(in: 0..<range.lowerBound)
                readBuffer.removeSubrange(0..<range.upperBound)
                if !line.isEmpty {
                    return line
                }
            }
            let chunk = handle.availableData
            if chunk.isEmpty {
                throw ServerClientError.unexpectedEOF
            }
            readBuffer.append(chunk)
        }
    }
}
