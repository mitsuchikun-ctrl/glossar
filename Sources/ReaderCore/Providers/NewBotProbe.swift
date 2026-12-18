import Foundation

// "Set Up" for an AI app Glossar doesn't know by name: find its program on this Mac, try
// the usual one-shot ways to ask it one question, keep the first that answers. Pure logic with injectable file
// checks and runner, so tests never start a real program.

public enum NewBotProbe {
    public enum Outcome: Sendable, Equatable {
        /// A way worked: the recipe (enabled, not saved yet).
        case works(ToolRecipe)
        /// No program for that name on this Mac (or the name is not allowed).
        case notFound
        /// The program is here but none of the ways got an "OK" back.
        case noWay
    }

    /// The whole run may take this long; one try at most `eachTimeout`.
    public static let totalTimeout: TimeInterval = 45
    public static let eachTimeout: TimeInterval = 20

    // MARK: Safety

    /// Folders whose programs are never run.
    static let blockedFolders = ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/System/"]

    /// Versioned names of a denied program ("python3.12", "node22", "pip3.11") count as that program.
    static let versionedPrefixes = ["python", "pip", "node", "ruby", "perl", "php", "lua", "tclsh", "pwsh", "deno", "bun"]

    /// Shell and system tools that must never be run, whatever the user types.
    static let denylist: Set<String> = [
        "sh", "bash", "zsh", "dash", "fish", "ksh", "csh", "tcsh", "env", "exec", "eval", "xargs", "sudo", "su", "doas",
        "rm", "rmdir", "mv", "cp", "ln", "dd", "chmod", "chown", "tee", "find", "awk", "sed", "tar", "zip", "unzip",
        "curl", "wget", "nc", "ncat", "telnet", "ftp", "sftp", "ssh", "scp", "rsync",
        "osascript", "open", "launchctl", "kill", "killall", "pkill", "shutdown", "reboot", "halt",
        "defaults", "security", "diskutil", "hdiutil", "dscl", "sysadminctl", "passwd", "networksetup", "mount", "umount",
        "python", "python3", "perl", "ruby", "node", "php", "lua", "swift", "xcrun", "make",
        "deno", "bun", "pwsh", "tclsh", "expect", "nohup", "nice", "time", "timeout", "git", "docker", "sqlite3", "ditto",
        "brew", "npm", "npx", "pip", "pip3", "cargo", "go", "sandbox-exec", "say", "pbcopy", "pbpaste", "screencapture",
    ]

    /// Whether `path` (an absolute program path) may be run. Checks the folder and the file name, also after
    /// following symlinks, so a link named like an AI app that points at /bin/sh is refused.
    public static func isSafe(path: String,
                              resolve: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) -> Bool {
        for candidate in [path, resolve(path)] {
            // Folder names are not case-sensitive on a Mac: "/USR/BIN/x" is /usr/bin/x.
            let folder = candidate.lowercased()
            if blockedFolders.contains(where: { folder.hasPrefix($0.lowercased()) }) { return false }
            if isDenied((candidate as NSString).lastPathComponent) { return false }
        }
        return true
    }

    /// A program name that must never be run: on the list, or a versioned copy of a listed one ("python3.12").
    static func isDenied(_ name: String) -> Bool {
        let file = name.lowercased()
        if denylist.contains(file) { return true }
        return versionedPrefixes.contains { prefix in
            file.hasPrefix(prefix) && file.dropFirst(prefix.count).allSatisfy { $0.isNumber || $0 == "." || $0 == "-" }
                && file.count > prefix.count
        }
    }

    // MARK: Names

    /// "Grok CLI" -> ["grok", "grokcli", "grok-cli"]: first word alone only when the rest is a noise word.
    public static func nameVariants(_ typed: String) -> [String] {
        let words = typed.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !words.isEmpty else { return [] }
        let noise: Set<String> = ["cli", "app", "ai", "code", "desktop"]
        var out: [String] = []
        if words.count > 1, words.dropFirst().allSatisfy({ noise.contains($0) }) { out.append(words[0]) }
        out.append(words.joined())
        if words.count > 1 { out.append(words.joined(separator: "-")) }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// Every place to look, in order: the user's PATH and the usual tool folders, then inside the app of that name.
    /// Only names that pass the denylist give any path.
    public static func candidatePaths(for typed: String, home: URL, path: String?) -> [String] {
        let variants = nameVariants(typed).filter { !isDenied($0) }
        guard !variants.isEmpty else { return [] }
        let h = home.path
        let extra = ["\(h)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(h)/.npm-global/bin", "\(h)/.bun/bin", "\(h)/.cargo/bin"]
        var dirs: [String] = []
        // A relative PATH entry ("." or "bin") would run whatever sits in the current folder: absolute entries only.
        for dir in (path ?? "").split(separator: ":").map(String.init) + extra where dir.hasPrefix("/") && !dirs.contains(dir) {
            dirs.append(dir)
        }
        var out: [String] = []
        for variant in variants { for dir in dirs { out.append("\(dir)/\(variant)") } }
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        var appNames = [trimmed]
        let capitalized = trimmed.capitalized
        if capitalized != trimmed { appNames.append(capitalized) }
        for app in appNames where !app.isEmpty && !app.contains("/") && !app.contains("..") {
            for root in ["/Applications", "\(h)/Applications"] {
                // Command-line helpers inside an app only; never Contents/MacOS (that opens the app on screen).
                for sub in ["Resources", "Helpers"] {
                    for variant in variants { out.append("\(root)/\(app).app/Contents/\(sub)/\(variant)") }
                }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// The first safe, executable candidate.
    public static func locate(_ typed: String, home: URL, path: String?, isExecutable: (String) -> Bool,
                              resolve: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }) -> String? {
        candidatePaths(for: typed, home: home, path: path)
            .first { isExecutable($0) && isSafe(path: $0, resolve: resolve) }
    }

    // MARK: The ways to ask

    /// The usual one-shot ways, in order: -p, exec, --prompt, bare argument, then the prompt on stdin.
    public static func candidateRecipes(name: String, program: String) -> [ToolRecipe] {
        let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = RecipeValidation.makeID(from: shown)
        func recipe(_ args: [String], _ input: ToolRecipe.Input) -> ToolRecipe {
            ToolRecipe(id: id, name: shown, program: program, arguments: args, input: input, output: .text,
                       textField: nil, models: [], enabled: true, source: .manual)
        }
        return [recipe(["-p", "{prompt}"], .argument), recipe(["exec", "{prompt}"], .argument),
                recipe(["--prompt", "{prompt}"], .argument), recipe(["{prompt}"], .argument), recipe([], .stdin)]
    }

    /// An answer counts when it contains the word "ok" (any case; "grok" or "token" do not count) and isn't the
    /// question echoed back (a program that prints its arguments is not an AI).
    public static func isGoodAnswer(_ reply: String) -> Bool {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.range(of: "reply with", options: .caseInsensitive) == nil,
              text.range(of: "few words as possible", options: .caseInsensitive) == nil else { return false }
        return text.range(of: "\\bok\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Run

    /// Finds the program, tries each way, returns the first that works. `runner` runs one recipe with a time limit
    /// and returns its text, or nil if it failed. `didFind` is called once the program is found (before trying).
    public static func run(
        name: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        path: String? = ProcessInfo.processInfo.environment["PATH"],
        isExecutable: @Sendable (String) -> Bool = { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        },
        resolve: @Sendable (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
        now: @Sendable () -> Date = { Date() },
        didFind: @Sendable () async -> Void = {},
        runner: @Sendable (ToolRecipe, TimeInterval) async -> String?
    ) async -> Outcome {
        guard let program = locate(name, home: home, path: path, isExecutable: isExecutable, resolve: resolve) else {
            return .notFound
        }
        await didFind()
        let start = now()
        for recipe in candidateRecipes(name: name, program: program) {
            if Task.isCancelled { return .noWay }
            let left = totalTimeout - now().timeIntervalSince(start)
            guard left > 1 else { break }
            if let reply = await runner(recipe, min(eachTimeout, left)), isGoodAnswer(reply) {
                return .works(recipe)
            }
        }
        return .noWay
    }

    /// The real runner: the same `RecipeProvider` the app uses, asking "Reply with OK".
    public static func liveRunner(launcher: any SubprocessLauncher = ProcessRunner())
        -> @Sendable (ToolRecipe, TimeInterval) async -> String? {
        { recipe, timeout in
            let provider = RecipeProvider(recipe: recipe, model: "", launcher: launcher, timeout: timeout)
            var reply = ""
            do {
                for try await event in provider.stream(ToolRecipeRunner.testRequest) {
                    if case .text(let text) = event { reply += text }
                    if reply.count > 300 { break }
                }
            } catch {
                return nil
            }
            return reply
        }
    }
}
