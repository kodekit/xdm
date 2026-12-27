import Foundation

/// Runs a command-line tool and collects what it prints.
///
/// Each tool gets a process group of its own, so cancelling also ends the helpers it started
/// (yt-dlp runs FFmpeg and a JavaScript engine).
public enum Subprocess {
    public struct Result: Sendable {
        public var status: Int32
        public var output: Data
        public var errors: String
        public var text: String { String(decoding: output, as: UTF8.self) }
    }

    private static let launching = NSLock()
    private struct State { var pid: pid_t = 0; var isRunning = false; var isCancelled = false }

    /// - Parameters:
    ///   - onLine: receives standard output line by line; the lines are then not collected. An error from it
    ///     ends the program and is passed on.
    ///   - onOutput: receives everything the program prints the moment it does; nothing is collected then.
    public static func run(_ executable: URL, _ arguments: [String], environment: [String: String] = [:], in folder: URL? = nil,
                           onLine: (@Sendable (String) throws -> Void)? = nil, onOutput: (@Sendable (Data) -> Void)? = nil) async throws -> Result {
        let state = Locked(State())
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Reading blocks, so it gets threads of its own instead of occupying the shared pool.
                Thread.detachNewThread {
                    continuation.resume(with: Swift.Result { try execute(executable, arguments, environment, folder, state, onLine, onOutput) })
                }
            }
        } onCancel: {
            terminate(state)
        }
    }

    private static func terminate(_ state: Locked<State>) {
        let pid = state.with { s -> pid_t in s.isCancelled = true; return s.isRunning ? s.pid : 0 }
        guard pid > 0 else { return }
        kill(-pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            state.with { if $0.isRunning { kill(-$0.pid, SIGKILL) } }
        }
    }

    private static func execute(_ executable: URL, _ arguments: [String], _ extra: [String: String], _ folder: URL?,
                                _ state: Locked<State>, _ onLine: (@Sendable (String) throws -> Void)?, _ onOutput: (@Sendable (Data) -> Void)?) throws -> Result {
        // One at a time, so that no process inherits a pipe that was just opened for another.
        launching.lock()
        var isLaunching = true
        defer { if isLaunching { launching.unlock() } }

        var out: [Int32] = [-1, -1], err: [Int32] = [-1, -1]
        guard makePipe(&out) == 0, makePipe(&err) == 0 else { throw XDMError(.missingTool, "Too many files are open.") }
        defer { close(out[0]); close(err[0]) }

        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t(), attributes = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_adddup2(&actions, onOutput == nil ? err[1] : out[1], 2)
        if let folder { posix_spawn_file_actions_addchdir_np(&actions, folder.path) }
        posix_spawnattr_setpgroup(&attributes, 0)
        // XDM ignores some signals. A tool that inherited that would not notice when it is told to stop.
        var defaults = sigset_t(), blocked = sigset_t()
        sigemptyset(&defaults)
        sigemptyset(&blocked)
        for signal in [SIGPIPE, SIGTERM, SIGINT] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &blocked)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        #if canImport(Darwin)
        posix_spawnattr_setflags(&attributes, Int16(flags | POSIX_SPAWN_CLOEXEC_DEFAULT))
        #else
        posix_spawnattr_setflags(&attributes, Int16(flags))
        #endif

        var environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }
        environment["LC_ALL"] = environment["LC_ALL"] ?? "en_US.UTF-8"
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let failure = state.with { s -> Int32 in
            if s.isCancelled { return -1 }
            let code = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
            if code == 0 { s.pid = pid; s.isRunning = true }
            return code
        }
        close(out[1])
        close(err[1])
        launching.unlock()
        isLaunching = false
        if failure == -1 { throw CancellationError() }
        guard failure == 0 else {
            throw XDMError(.missingTool, "Could not start \(executable.lastPathComponent): \(String(cString: strerror(failure)))")
        }

        let errors = Locked(Data()), errorsDone = DispatchSemaphore(value: 0), errorPipe = err[0]
        Thread.detachNewThread {
            read(errorPipe) { chunk in errors.with { $0.append(chunk) } }
            errorsDone.signal()
        }
        var output = Data(), refusal: Error?
        if let onOutput {
            read(out[0], onOutput)
        } else if let onLine {
            func pass(_ line: Data) {
                guard refusal == nil else { return }
                do { try onLine(String(decoding: line, as: UTF8.self)) } catch {
                    refusal = error
                    terminate(state)
                }
            }
            var partial = Data()
            read(out[0]) { chunk in
                var rest = chunk
                while let end = rest.firstIndex(of: 10) {
                    pass(partial + rest[..<end])
                    partial.removeAll()
                    rest = rest[(end + 1)...]
                }
                partial += rest
            }
            if !partial.isEmpty { pass(partial) }
        } else {
            read(out[0]) { output.append($0) }
        }
        errorsDone.wait()

        var status: Int32 = 0
        // Wait without reaping first, so that the id cannot be reused while `terminate` might still signal it.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
        state.with { $0.isRunning = false }
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        if let refusal { throw refusal }
        if state.current.isCancelled { throw CancellationError() }
        let signal = status & 0x7f
        return Result(status: signal == 0 ? (status >> 8) & 0xff : 128 + signal, output: output, errors: String(decoding: errors.current, as: UTF8.self))
    }

    private static func read(_ fd: Int32, _ body: (Data) -> Void) {
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            #if canImport(Darwin)
            let n = Darwin.read(fd, &buffer, buffer.count)
            #else
            let n = Glibc.read(fd, &buffer, buffer.count)
            #endif
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return }
            body(Data(buffer[0..<n]))
        }
    }

    private static func makePipe(_ fds: inout [Int32]) -> Int32 {
        let result = pipe(&fds)
        if result == 0 { fds.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) } }
        return result
    }
}
