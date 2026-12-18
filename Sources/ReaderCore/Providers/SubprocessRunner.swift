import Foundation

/// One command to run: everything a subscription tool needs, as plain data (so tests can check it).
public struct SubprocessSpec: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    /// Written to the process's stdin, then stdin is closed. Nil: stdin is closed at once.
    public var stdin: String?
    public var workingDirectory: URL
    /// Names removed from the inherited environment.
    public var removedEnvironment: [String]
    /// Variables added to the environment (after the system proxy and PATH are set, so these win).
    public var environment: [String: String]
    public var timeout: TimeInterval

    public init(executable: URL, arguments: [String], stdin: String? = nil, workingDirectory: URL,
                removedEnvironment: [String] = [], environment: [String: String] = [:],
                timeout: TimeInterval = SubscriptionTool.questionTimeout) {
        self.executable = executable
        self.arguments = arguments
        self.stdin = stdin
        self.workingDirectory = workingDirectory
        self.removedEnvironment = removedEnvironment
        self.environment = environment
        self.timeout = timeout
    }
}

/// The process ended with a non-zero status (stdout was already delivered line by line).
public struct SubprocessFailure: Error, Sendable, Equatable {
    public var exitCode: Int32
    /// First ~4 KB of stderr.
    public var stderr: String
}

/// Runs a spec and delivers stdout line by line. Cancelling the consumer terminates the process.
public protocol SubprocessLauncher: Sendable {
    func launch(_ spec: SubprocessSpec) -> AsyncThrowingStream<String, any Error>
}

/// `posix_spawn`, entirely off the main thread. Ends with `ReaderError.timeout` after `spec.timeout`,
/// `ReaderError.toolNotLaunchable` if the executable can't start, `SubprocessFailure` on a non-zero exit.
/// The tool runs in its own process group, so timeout and Stop end it together with any children it started.
/// After the tool exits, its output is read for at most `ProcessBox.drainGrace` more, so a background child
/// that keeps stdout open can't keep the answer spinning.
public struct ProcessRunner: SubprocessLauncher {
    public init() {}

    public func launch(_ spec: SubprocessSpec) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let box = ProcessBox()
            let pipes: ProcessBox.Pipes
            do {
                pipes = try box.start(spec)
            } catch {
                continuation.finish(throwing: error)
                return
            }
            nonisolated(unsafe) let timer = DispatchWorkItem { box.expire() } // cancel() is thread-safe
            DispatchQueue.global().asyncAfter(deadline: .now() + spec.timeout, execute: timer)
            continuation.onTermination = { _ in box.terminate() }

            // Blocking work on plain threads, never on the Swift concurrency pool.
            let stderrDone = DispatchSemaphore(value: 0)
            let errText = TextBox()
            Thread.detachNewThread {
                box.pump(fd: pipes.stderr) { line in errText.append(line, limit: 4_096) }
                stderrDone.signal()
            }
            Thread.detachNewThread {
                ProcessBox.writeAll(spec.stdin, to: pipes.stdin)
            }
            Thread.detachNewThread {
                box.reap()
            }
            Thread.detachNewThread {
                box.pump(fd: pipes.stdout) { continuation.yield($0) }
                let code = box.waitForExit()
                timer.cancel()
                stderrDone.wait()
                box.finished()
                if box.didExpire {
                    continuation.finish(throwing: ReaderError.timeout)
                } else if box.wasStopped {
                    continuation.finish(throwing: CancellationError())
                } else if code != 0 {
                    continuation.finish(throwing: SubprocessFailure(exitCode: code, stderr: errText.value))
                } else {
                    continuation.finish()
                }
            }
        }
    }
}

/// Collected stderr text. Lock-protected.
private final class TextBox: @unchecked Sendable {
    // Safe: `text` is only read and written under `lock`.
    private let lock = NSLock()
    private var text = ""
    func append(_ line: String, limit: Int) { lock.withLock { if text.count < limit { text += line + "\n" } } }
    var value: String { lock.withLock { text } }
}

/// Owns one spawned process (and its process group). Safe to share because every mutable field is read and
/// written under `lock`; the file descriptors are each owned by exactly one thread after `start`.
final class ProcessBox: @unchecked Sendable {
    struct Pipes { let stdin: Int32, stdout: Int32, stderr: Int32 }

    /// How long output is still read after the tool itself exited.
    static let drainGrace: TimeInterval = 2
    /// SIGTERM → SIGKILL delay on timeout/Stop.
    static let killGrace: TimeInterval = 2

    private let lock = NSLock()
    private let exited = DispatchSemaphore(value: 0)
    private var pid: pid_t = 0
    private var expired = false
    private var stopRequested = false
    private var done = false
    private var exitCode: Int32?
    /// Set when the tool exits: reading stops at this time even without EOF.
    private var readDeadline: Date?
    /// Reading stopped at `readDeadline` rather than at EOF: something of the tool still holds the pipe.
    private var drainCutOff = false

    var didExpire: Bool { lock.withLock { expired } }
    var wasStopped: Bool { lock.withLock { stopRequested } }

    func start(_ spec: SubprocessSpec) throws -> Pipes {
        let inPipe = try Self.makePipe(), outPipe = try Self.makePipe(), errPipe = try Self.makePipe()
        // The parent's ends must not leak into other children the app may spawn.
        for fd in [inPipe.write, outPipe.read, errPipe.read] { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        // Writing to a tool that already exited must fail with EPIPE, not kill the app with SIGPIPE.
        _ = fcntl(inPipe.write, F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe.read, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe.write, 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe.write, 2)
        posix_spawn_file_actions_addchdir(&actions, spec.workingDirectory.path)

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Own process group (pgid = pid); every other descriptor closed in the child; default signal handling.
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                              | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attr, 0)
        var defaults: sigset_t = (1 << (UInt32(SIGPIPE) - 1)) | (1 << (UInt32(SIGINT) - 1)) | (1 << (UInt32(SIGTERM) - 1))
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var noMask: sigset_t = 0
        posix_spawnattr_setsigmask(&attr, &noMask)

        let env = Self.childEnvironment(spec: spec, inherited: ProcessInfo.processInfo.environment,
                                        proxy: SystemProxy.current())
        let path = spec.executable.path
        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + spec.arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var child: pid_t = 0
        let rc = posix_spawn(&child, path, &actions, &attr, argv, envp)
        // The child's ends belong to the child now.
        for fd in [inPipe.read, outPipe.write, errPipe.write] { close(fd) }
        guard rc == 0 else {
            for fd in [inPipe.write, outPipe.read, errPipe.read] { close(fd) }
            throw ReaderError.toolNotLaunchable(spec.executable.lastPathComponent)
        }
        lock.withLock { pid = child }
        return Pipes(stdin: inPipe.write, stdout: outPipe.read, stderr: errPipe.read)
    }

    /// The environment of the child: the app's own, minus `removedEnvironment`, plus macOS's system proxy (only
    /// where the environment doesn't already set one), a PATH that includes the usual tool folders, then
    /// `spec.environment`.
    static func childEnvironment(spec: SubprocessSpec, inherited: [String: String], proxy: SystemProxy,
                                 home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String: String] {
        var env = inherited
        for name in spec.removedEnvironment { env.removeValue(forKey: name) }
        env.merge(proxy.environment(existing: env)) { old, _ in old }
        env["PATH"] = SubscriptionTool.searchPath(existing: env["PATH"], home: home)
        env.merge(spec.environment) { _, new in new }
        return env
    }

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw ReaderError.other("Couldn't start the tool (no pipe).") }
        return (fds[0], fds[1])
    }

    /// Writes the prompt and closes stdin. A tool that exits early just ends the write (EPIPE, no signal).
    static func writeAll(_ text: String?, to fd: Int32) {
        defer { close(fd) }
        guard let text else { return }
        let bytes = Array(text.utf8)
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { return }
        }
    }

    /// Waits for the tool to exit (blocking). Run on its own thread.
    func reap() {
        let child = lock.withLock { pid }
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(child, &status, 0) } while result < 0 && errno == EINTR
        let signal = status & 0x7f
        let code: Int32 = result < 0 ? -1 : (signal == 0 ? (status >> 8) & 0xff : 128 + signal)
        lock.withLock {
            exitCode = code
            readDeadline = Date().addingTimeInterval(Self.drainGrace)
        }
        exited.signal()
    }

    func waitForExit() -> Int32 {
        exited.wait()
        exited.signal() // later callers don't block
        return lock.withLock { exitCode ?? -1 }
    }

    /// Reads `fd` line by line until EOF, or until `drainGrace` after the tool exited; then closes it.
    func pump(fd: Int32, line: (String) -> Void) {
        defer { close(fd) }
        var pending: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        func emit(_ bytes: ArraySlice<UInt8>) {
            var bytes = bytes
            if bytes.last == 13 { bytes = bytes.dropLast() }
            line(String(decoding: bytes, as: UTF8.self))
        }
        while true {
            if let deadline = lock.withLock({ readDeadline }), Date() >= deadline {
                lock.withLock { drainCutOff = true }
                break
            }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, 100)
            if ready < 0 { if errno == EINTR { continue } else { break } }
            if ready == 0 { continue }
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 { if errno == EINTR || errno == EAGAIN { continue } else { break } }
            if n == 0 { break }
            pending.append(contentsOf: chunk[0..<n])
            var start = 0
            while let nl = pending[start...].firstIndex(of: 10) {
                emit(pending[start..<nl])
                start = nl + 1
            }
            if start > 0 { pending.removeFirst(start) }
        }
        if !pending.isEmpty { emit(pending[...]) }
    }

    /// The stream is over: anything of the tool still running (a background child holding stdout) is ended.
    func finished() {
        let (child, leftover) = lock.withLock { () -> (pid_t, Bool) in
            let leftover = !done && drainCutOff
            done = true
            return (pid, leftover)
        }
        // Only when a member of the group still held the pipe: the group exists, so its id is still ours.
        guard leftover, child > 0 else { return }
        kill(-child, SIGKILL)
    }

    func expire() {
        lock.withLock { expired = true }
        terminate()
    }

    /// SIGTERM to the whole group now; SIGKILL two seconds later.
    func terminate() {
        let (child, skip) = lock.withLock { () -> (pid_t, Bool) in
            let skip = stopRequested || done
            if !done { stopRequested = true }
            return (pid, skip)
        }
        guard !skip, child > 0 else { return }
        kill(-child, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGrace) { [self] in
            if !lock.withLock({ done }) { kill(-child, SIGKILL) }
        }
    }
}
