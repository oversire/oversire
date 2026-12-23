import Foundation
import OverSireCore
import OverSireSync

// The real I/O behind the adapters: URLSession, Process and the Keychain.

/// One log line for each HTTP request and each command. A success that only reads is verbose: Debug detail keeps it.
/// No headers, no bodies, no URL query, no stdin.
struct IOLog {
    var sink: any LogSink = AppLog()

    /// A user call that waits this long at the rate gate stays in the log with Debug detail off.
    static let slowWait = 2000

    /// `quiet`: a failure that is no fault to show (NetworkPath.quiet). Its line is verbose.
    /// `wait`: the wait at the rate gate. It comes from the gate wrapper of the request.
    func request(_ r: URLRequest, status: Int?, ms: Int, body: Data? = nil, error: String? = nil, quiet: Bool = false,
                 wait: GateWait? = GateWait.current) {
        let method = r.httpMethod ?? "GET"
        let path = r.url.map { $0.path.isEmpty ? "/" : $0.path } ?? "?"
        // A lease 409 names the other holder. It is an answer, not a fault, and it comes every 30 s.
        let held = status == 409 && path.hasPrefix("/v1/leases/")
        let failed = !held && (error != nil || (status ?? 0) >= 400)
        var msg = [method, path, status.map(String.init)].compactMap { $0 }.joined(separator: " ")
        if let id = r.value(forHTTPHeaderField: DaemonClient.requestID) { msg += " id=\(id)" }
        if let error {
            msg += ": " + error
        } else if failed, let body, !body.isEmpty {
            msg += ": " + Self.bodyText(body)
        }
        let host = r.url.map { u in (u.host ?? "") + (u.port.map { ":\($0)" } ?? "") }
        var e = LogEntry(level: failed ? .warn : .ok, area: .net, job: "HTTP", subject: "\(method) \(Self.route(path))", host: host, message: msg, ms: ms)
        if let wait, wait.ms > 0 { e.waitMs = wait.ms }
        let slowUserWait = wait.map { $0.priority == .user && $0.ms >= Self.slowWait } ?? false
        e.verbose = quiet || held || (!failed && method == "GET" && !slowUserWait)
        sink.write(e)
    }

    func command(_ exe: String, _ args: [String], status: Int32?, ms: Int, stderr: String = "", error: String? = nil) {
        let name = (exe as NSString).lastPathComponent
        let shown = args.prefix(12).map { $0.count > 80 ? $0.prefix(77) + "…" : $0 } + (args.count > 12 ? ["…"] : [])
        // gh exits 1 on a 304. GitHubKit takes it as a success.
        let notModified = name == "gh" && status == 1 && stderr.contains("HTTP 304")
        let failed = error != nil || (status != 0 && !notModified)
        var msg = ([name] + shown).joined(separator: " ")
        if let error { msg += ": " + error } else if notModified { msg += ": 304" } else if let status, status != 0 { msg += ": exit \(status)" }
        var e = LogEntry(level: failed ? .warn : .ok, area: .cmd, job: name, message: msg, ms: ms)
        e.exit = status.map(Int.init)
        if failed, !stderr.isEmpty { e.outputTail = String(stderr.suffix(300)) }
        e.verbose = !failed
        sink.write(e)
    }

    /// The path with each id as {id}: a segment with a digit (not v1) or of 24 or more characters. The problem key of a net line.
    static func route(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { s in
            let version = s.count > 1 && s.first == "v" && s.dropFirst().allSatisfy(\.isNumber)
            return !version && (s.contains(where: \.isNumber) || s.count >= 24) ? "{id}" : String(s)
        }.joined(separator: "/")
    }

    /// The text of an error body. An HTML error page (for example of a proxy) gives its title only.
    static func bodyText(_ body: Data) -> String {
        let s = String(decoding: body.prefix(4096), as: UTF8.self)
        guard s.drop { $0.isWhitespace }.hasPrefix("<") else { return excerpt(String(s.prefix(1024))) }
        let title = s.firstMatch(of: #/(?is)<title[^>]*>(.*?)</title>/#).map { excerpt(String($0.1), 120) }
        return "(error page" + (title.map { $0.isEmpty ? "" : ": " + $0 } ?? "") + ")"
    }

    static func excerpt(_ s: String, _ n: Int = 300) -> String {
        let one = s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return one.count > n ? one.prefix(n - 1) + "…" : one
    }

    static func ms(since t0: Date) -> Int { Int(Date().timeIntervalSince(t0) * 1000) }
}

struct URLSessionTransport: HTTPTransport {
    let session: URLSession
    var log = IOLog()

    init(session: URLSession = .shared) { self.session = session }

    /// The caller sees each redirect. A token then does not go to an other host.
    static let noRedirects = URLSessionTransport(session: URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil))

    /// Live feeds stay open for hours. Their own session keeps them out of the 6 connections of `URLSession.shared`.
    static let streams = URLSessionTransport(session: URLSession(configuration: .ephemeral))

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let t0 = Date()
        let (data, resp): (Data, URLResponse)
        do { (data, resp) = try await session.data(for: request) } catch {
            log.request(request, status: nil, ms: IOLog.ms(since: t0), error: error.localizedDescription, quiet: NetworkPath.shared.quiet(request, error))
            throw ProviderError.transport(error.localizedDescription)
        }
        guard let http = resp as? HTTPURLResponse else { throw ProviderError.transport("No HTTP answer") }
        log.request(request, status: http.statusCode, ms: IOLog.ms(since: t0), body: data)
        return (data, http)
    }
}

extension URLSessionTransport: HTTPStreaming {
    /// Yields at each line end, so SSE events arrive without delay. The end of the read cancels the request.
    func stream(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let t0 = Date()
        let (bytes, resp): (URLSession.AsyncBytes, URLResponse)
        do { (bytes, resp) = try await session.bytes(for: request) } catch {
            log.request(request, status: nil, ms: IOLog.ms(since: t0), error: error.localizedDescription, quiet: NetworkPath.shared.quiet(request, error))
            throw ProviderError.transport(error.localizedDescription)
        }
        guard let http = resp as? HTTPURLResponse else { throw ProviderError.transport("No HTTP answer") }
        log.request(request, status: http.statusCode, ms: IOLog.ms(since: t0))
        let stream = AsyncThrowingStream<Data, Error> { cont in
            let task = Task {
                var buf = Data()
                do {
                    for try await b in bytes {
                        buf.append(b)
                        if b == 0x0A || buf.count >= 16_384 {
                            cont.yield(buf)
                            buf.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buf.isEmpty { cont.yield(buf) }
                    cont.finish()
                } catch {
                    cont.finish(throwing: Task.isCancelled ? CancellationError() : ProviderError.transport(error.localizedDescription))
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
        return (http, stream)
    }
}

/// The HTTP of the daemons, on sessions of their own (OVERSIRE-426). `URLSession.shared` opens at most 6 connections to one
/// host, and the timeout of a request counts the wait for a connection. Slow calls then made the fast calls fail.
/// A request with a timeout over `shortLimit` (an ask, the workspaces, a stream) goes on the long session.
struct DaemonTransport: HTTPTransport, HTTPStreaming {
    static let shared = DaemonTransport()
    static let shortLimit: TimeInterval = 10
    static let connections = 16

    let short: any HTTPTransport
    let long: any HTTPTransport & HTTPStreaming
    /// The session of the long calls. The sockets of the daemons use it too.
    let longSession: URLSession

    init() {
        let longSession = Self.session()
        self.init(short: URLSessionTransport(session: Self.session()), long: URLSessionTransport(session: longSession), longSession: longSession)
    }

    init(short: any HTTPTransport, long: any HTTPTransport & HTTPStreaming, longSession: URLSession = .shared) {
        self.short = short
        self.long = long
        self.longSession = longSession
    }

    static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpMaximumConnectionsPerHost = connections
        c.urlCache = nil
        return URLSession(configuration: c)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await (request.timeoutInterval > Self.shortLimit ? long : short).send(request)
    }

    func stream(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        try await long.stream(request)
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

struct ProcessRunner: CommandRunner {
    let environment: [String: String]?   // nil keeps the environment of the app
    var log = IOLog()

    init(environment: [String: String]? = nil) { self.environment = environment }

    func run(_ exe: String, _ args: [String], stdin: Data?, timeout: Duration) async throws -> CommandOutput {
        let secs = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let child = Child()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .utility).async {
                    cont.resume(with: Result { try runSync(exe, args, stdin: stdin, timeout: secs, child: child) })
                }
            }
        } onCancel: {
            child.cancel()
        }
    }

    /// The process of one run. A task cancel stops it.
    final class Child: @unchecked Sendable {
        private let lock = NSLock()
        private var proc: Process?
        private(set) var cancelled = false

        func cancel() {
            let p: Process? = lock.withLock {
                cancelled = true
                return proc
            }
            if let p { ProcessRunner.stop(p) }
        }

        /// False when the task was cancelled before the start.
        func attach(_ p: Process) -> Bool {
            lock.withLock {
                proc = p
                return !cancelled
            }
        }
    }

    /// Terminates the process, and kills it 1 s later.
    static func stop(_ proc: Process) {
        guard proc.isRunning else { return }
        proc.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        }
    }

    // Blocks the caller. Stops the process after the timeout.
    func runSync(_ exe: String, _ args: [String], stdin: Data? = nil, timeout: TimeInterval? = nil, child: Child? = nil) throws -> CommandOutput {
        if child?.cancelled == true { throw CancellationError() }
        let t0 = Date()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = args
        if let environment { proc.environment = environment }
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let inPipe = stdin.map { _ in Pipe() }
        if let inPipe { proc.standardInput = inPipe } else { proc.standardInput = FileHandle.nullDevice }
        do { try proc.run() } catch {
            log.command(exe, args, status: nil, ms: IOLog.ms(since: t0), error: error.localizedDescription)
            throw error
        }
        if let child, !child.attach(proc) { ProcessRunner.stop(proc) }
        if let inPipe, let stdin {
            inPipe.fileHandleForWriting.write(stdin)
            try? inPipe.fileHandleForWriting.close()
        }
        if let timeout {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { ProcessRunner.stop(proc) }
        }
        // Read both pipes before the wait. A child that fills a 64 KB pipe buffer blocks waitUntilExit.
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        proc.waitUntilExit()
        if child?.cancelled == true { throw CancellationError() }
        let err = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        log.command(exe, args, status: proc.terminationStatus, ms: IOLog.ms(since: t0), stderr: err)
        return CommandOutput(status: proc.terminationStatus, stdout: outData, stderr: err)
    }
}

/// One run of a vendor CLI. The log shows `logWords`, never the args.
struct VendorLaunch: Sendable {
    let exe: String
    let args: [String]
    let environment: [String: String]
    let cwd: URL?
    let timeout: Duration
    let maxStdout: Int
    let maxStderr: Int
    /// The binary name, then the subcommand words.
    let logWords: [String]
}

struct VendorExit: Sendable, Equatable {
    let status: Int32
    let stdout: Data
    let stderr: Data
    let truncated: Bool
    let timedOut: Bool
    let ms: Int
}

protocol VendorProcessRunning: Sendable {
    func run(_ launch: VendorLaunch) async throws -> VendorExit
}

/// No TTY (stdin is /dev/null), only `environment`, the working folder `cwd`, a time limit, and an output limit.
/// The log line has no args and no stderr, so a token cannot reach the log.
struct VendorProcess: VendorProcessRunning {
    var log = IOLog()

    /// Waits this long for the pipes after the process ends. A child of the process can keep them open.
    static let pipeGrace: TimeInterval = 0.5

    func run(_ launch: VendorLaunch) async throws -> VendorExit {
        let child = ProcessRunner.Child()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .utility).async {
                    cont.resume(with: Result { try runSync(launch, child: child) })
                }
            }
        } onCancel: {
            child.cancel()
        }
    }

    /// Keeps the first `max` bytes of a pipe and reads on, so the child does not block.
    private final class Capture: @unchecked Sendable {
        private let lock = NSLock()
        private let max: Int
        private var data = Data()
        private var cut = false
        let done = DispatchSemaphore(value: 0)

        init(_ pipe: Pipe, max: Int) {
            self.max = max
            pipe.fileHandleForReading.readabilityHandler = { [self] h in
                let chunk = h.availableData
                guard !chunk.isEmpty else {
                    h.readabilityHandler = nil
                    done.signal()
                    return
                }
                lock.withLock {
                    let room = self.max - data.count
                    if chunk.count > room { cut = true }
                    if room > 0 { data.append(chunk.prefix(room)) }
                }
            }
        }

        var result: (data: Data, cut: Bool) { lock.withLock { (data, cut) } }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func set() { lock.withLock { on = true } }
        var value: Bool { lock.withLock { on } }
    }

    private func runSync(_ l: VendorLaunch, child: ProcessRunner.Child) throws -> VendorExit {
        if child.cancelled { throw CancellationError() }
        let t0 = Date()
        let words = Array(l.logWords.dropFirst())
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: l.exe)
        proc.arguments = l.args
        proc.environment = l.environment
        proc.currentDirectoryURL = l.cwd
        proc.standardInput = FileHandle.nullDevice
        let outPipe = Pipe(), errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        let out = Capture(outPipe, max: l.maxStdout), err = Capture(errPipe, max: l.maxStderr)
        do { try proc.run() } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            log.command(l.exe, words, status: nil, ms: IOLog.ms(since: t0), error: error.localizedDescription)
            throw error
        }
        if !child.attach(proc) { ProcessRunner.stop(proc) }
        let timedOut = Flag()
        let secs = Double(l.timeout.components.seconds) + Double(l.timeout.components.attoseconds) / 1e18
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + secs) {
            guard proc.isRunning else { return }
            timedOut.set()
            ProcessRunner.stop(proc)
        }
        proc.waitUntilExit()
        let deadline = DispatchTime.now() + Self.pipeGrace
        let outDone = out.done.wait(timeout: deadline) == .success
        let errDone = err.done.wait(timeout: deadline) == .success
        if !outDone { outPipe.fileHandleForReading.readabilityHandler = nil }
        if !errDone { errPipe.fileHandleForReading.readabilityHandler = nil }
        if child.cancelled { throw CancellationError() }
        let ms = IOLog.ms(since: t0)
        log.command(l.exe, words, status: proc.terminationStatus, ms: ms)
        let o = out.result, e = err.result
        return VendorExit(status: proc.terminationStatus, stdout: o.data, stderr: e.data, truncated: o.cut || e.cut, timedOut: timedOut.value, ms: ms)
    }
}

/// Plane tokens keep their old Keychain service. The secrets of other accounts share one service.
struct KeychainSecrets: SecretReader {
    /// Tests use their own service.
    var accountsService = "com.oversire.app.accounts"
    /// Tests keep the secrets here: a CI runner service cannot write the login Keychain.
    var memory: MemorySecrets? = nil

    func store(_ key: String) -> SecretStore {
        SecretStore(service: key.hasPrefix("PLANE_TOKEN_") ? "com.oversire.app.plane" : accountsService)
    }

    func secret(_ key: String) -> String? { memory.map { $0.get(key) } ?? store(key).get(key) }
    func set(_ key: String, _ value: String) { memory.map { $0.set(key, value) } ?? store(key).set(key, value) }
    func delete(_ key: String) { memory.map { $0.set(key, nil) } ?? store(key).delete(key) }
}

final class MemorySecrets: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    func get(_ key: String) -> String? { lock.withLock { values[key] } }
    func set(_ key: String, _ value: String?) { lock.withLock { values[key] = value } }
}

/// The cloud socket over URLSessionWebSocketTask.
struct URLSessionWebSockets: WebSocketConnecting {
    var session = URLSession.shared
    var log = IOLog()
    /// The largest message in bytes. Nil keeps the URLSession default.
    var maxMessage: Int? = nil

    func connect(_ request: URLRequest) async throws -> any WebSocketConnection {
        let t0 = Date()
        let socket = URLSessionWebSocket(task: session.webSocketTask(with: request))
        if let maxMessage { socket.task.maximumMessageSize = maxMessage }
        // Wait for the handshake, so a bad token fails here. A ping is not safe for this: the task handles a pong only while a
        // read is open, and a frame that comes before the pong blocks it (OVERSIRE-1299).
        do {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                socket.task.delegate = SocketOpening(c)
                socket.task.resume()
            }
        } catch {
            log.request(request, status: (socket.task.response as? HTTPURLResponse)?.statusCode, ms: IOLog.ms(since: t0),
                        error: error.localizedDescription, quiet: NetworkPath.shared.quiet(request, error))
            throw socket.mapped(error)
        }
        log.request(request, status: (socket.task.response as? HTTPURLResponse)?.statusCode ?? 101, ms: IOLog.ms(since: t0))
        return socket
    }
}

/// Resumes one time: at the open handshake, or at the end of a task that did not open.
private final class SocketOpening: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var waiter: CheckedContinuation<Void, Error>?

    init(_ waiter: CheckedContinuation<Void, Error>) { self.waiter = waiter }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        finish(.success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(.failure(error ?? URLError(.networkConnectionLost)))
    }

    private func finish(_ r: Result<Void, Error>) {
        lock.withLock { defer { waiter = nil }; return waiter }?.resume(with: r)
    }
}

final class URLSessionWebSocket: WebSocketConnection, @unchecked Sendable {
    let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) { self.task = task }

    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case .string(let s): return s
            case .data(let d): return String(decoding: d, as: UTF8.self)
            @unknown default: return ""
            }
        } catch {
            throw mapped(error)
        }
    }

    func send(_ text: String) async throws {
        do { try await task.send(.string(text)) } catch { throw mapped(error) }
    }

    func receiveMessage() async throws -> WebSocketMessage {
        do {
            switch try await task.receive() {
            case .string(let s): return .text(s)
            case .data(let d): return .data(d)
            @unknown default: return .text("")
            }
        } catch {
            throw mapped(error)
        }
    }

    func send(data: Data) async throws {
        do { try await task.send(.data(data)) } catch { throw mapped(error) }
    }

    func close() { task.cancel(with: .goingAway, reason: nil) }

    // 4001: the cloud removed this Mac.
    func mapped(_ error: Error) -> ProviderError {
        if task.closeCode.rawValue == 4001 || (task.response as? HTTPURLResponse)?.statusCode == 401 { return .unauthorized }
        return .transport(error.localizedDescription)
    }
}

extension URLSessionWebSockets {
    /// The sockets of the daemons: the event log and the live view of a session.
    /// The limit is 16 MiB for the `item.attach` frame of an app call.
    static let daemon = URLSessionWebSockets(session: DaemonTransport.shared.longSession, maxMessage: 16 << 20)
}
