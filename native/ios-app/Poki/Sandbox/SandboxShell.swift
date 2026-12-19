// SandboxShell.swift — pokimuse
// A small shell over SandboxFileSystem. It parses one command line (quotes, backslash escapes,
// and > / >> output redirection), runs built-in commands without any system shell, keeps command
// history, and reports every failure as a normal result so the CLI can show it in red.
import Foundation

struct SandboxCommandResult: Equatable {
    var output: String = ""
    var isError: Bool = false
    /// `clear` asks the terminal view to wipe its transcript.
    var clearsScreen: Bool = false
}

enum SandboxParser {
    enum Redirect: Equatable {
        case overwrite(String)
        case append(String)
    }

    struct Parsed: Equatable {
        var tokens: [String]
        var redirect: Redirect?
    }

    struct ParseFailure: Error, Equatable {
        let message: String
    }

    private enum RedirectKind { case overwrite, append }

    /// Splits a line into words. Single quotes are literal, double quotes allow \" \\ \$ \` escapes,
    /// a backslash outside quotes escapes the next character, and an unquoted > or >> starts
    /// output redirection. The redirect target is the next word (it may be quoted).
    static func parse(_ line: String) throws -> Parsed {
        let chars = Array(line)
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quote: Character?
        var redirectKind: RedirectKind?
        var redirectTarget: String?
        var expectingRedirectTarget = false
        var index = 0

        func flushToken() {
            if inToken {
                tokens.append(current)
                current = ""
                inToken = false
            }
        }
        func flushRedirectTarget() {
            if expectingRedirectTarget && inToken {
                redirectTarget = current
                current = ""
                inToken = false
                expectingRedirectTarget = false
            }
        }

        while index < chars.count {
            let ch = chars[index]
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                } else if activeQuote == "\"", ch == "\\", index + 1 < chars.count {
                    let next = chars[index + 1]
                    if next == "\"" || next == "\\" || next == "$" || next == "`" {
                        current.append(next)
                    } else {
                        current.append(ch)
                    }
                    index += 1
                } else {
                    current.append(ch)
                }
                index += 1
                continue
            }
            switch ch {
            case "'", "\"":
                quote = ch
                inToken = true
                index += 1
            case "\\":
                inToken = true
                if index + 1 < chars.count {
                    current.append(chars[index + 1])
                    index += 1
                }
                index += 1
            case " ", "\t", "\n", "\r":
                if expectingRedirectTarget { flushRedirectTarget() } else { flushToken() }
                index += 1
            case ">":
                flushRedirectTarget()
                flushToken()
                if redirectKind != nil { throw ParseFailure(message: "multiple redirections are not supported") }
                if index + 1 < chars.count, chars[index + 1] == ">" {
                    redirectKind = .append
                    index += 2
                } else {
                    redirectKind = .overwrite
                    index += 1
                }
                expectingRedirectTarget = true
            default:
                inToken = true
                current.append(ch)
                index += 1
            }
        }
        if quote != nil { throw ParseFailure(message: "unterminated quote") }
        if expectingRedirectTarget { flushRedirectTarget() }
        flushToken()
        var redirect: Redirect?
        if let redirectKind {
            guard !expectingRedirectTarget, let target = redirectTarget, !target.isEmpty else {
                throw ParseFailure(message: "missing redirection target")
            }
            redirect = redirectKind == .append ? .append(target) : .overwrite(target)
        }
        return Parsed(tokens: tokens, redirect: redirect)
    }
}

final class SandboxShell {
    let fs: SandboxFileSystem
    let historyLimit: Int
    private(set) var cwd: String = "/"
    private(set) var previousDirectory: String?
    private(set) var history: [String]
    private var historyCursor: Int?
    private var historyDraft = ""

    init(fs: SandboxFileSystem = SandboxFileSystem(), history: [String] = [], historyLimit: Int = 200) {
        self.fs = fs
        self.historyLimit = max(1, historyLimit)
        self.history = Array(history.suffix(max(1, historyLimit)))
    }

    /// The prompt text shown before the input field, e.g. `poki@sandbox:/docs$`.
    var prompt: String { "poki@sandbox:\(cwd)$" }

    static let helpText: String = [
        "PokiMuse sandbox commands:",
        "  ls [-a] [-l] [path...]          list directory contents",
        "  pwd                             print working directory",
        "  cd [path|-]                     change directory (no argument or - goes to /)",
        "  cat file...                     print file contents",
        "  mkdir [-p] dir...               create directories",
        "  touch file...                   create empty files or update timestamps",
        "  rm [-r] [-f] path...            remove files or directories",
        "  cp [-r] src... dst              copy files or directories",
        "  mv src... dst                   move or rename files and directories",
        "  echo [-n] [text...] [> file | >> file]  print text or write it to a file",
        "  find [path] [-name glob]        list entries below a path (* and ? match names)",
        "  grep [-i] [-n] [-r] pattern [file...]  search text (basic regular expressions)",
        "  df                              show sandbox storage",
        "  date                            print the current date and time",
        "  whoami                          print the current user",
        "  history                         print command history",
        "  clear                           clear the terminal screen",
        "  help                            show this help",
        "",
        "Paths live inside the sandbox root (/). '~' also means /, '..' at / is rejected, and symbolic",
        "links that point outside the sandbox are never followed. Use the Up and Down keys for history.",
    ].joined(separator: "\n")

    // MARK: - Execution

    /// Runs one command line. Never throws: errors come back as `isError` results.
    @discardableResult
    func execute(_ line: String) -> SandboxCommandResult {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        resetHistoryNavigation()
        guard !trimmed.isEmpty else { return SandboxCommandResult() }
        if history.last != trimmed {
            history.append(trimmed)
            if history.count > historyLimit { history.removeFirst(history.count - historyLimit) }
        }
        let parsed: SandboxParser.Parsed
        do {
            parsed = try SandboxParser.parse(trimmed)
        } catch let failure as SandboxParser.ParseFailure {
            return failureResult("sandbox: syntax error: \(failure.message)")
        } catch {
            return failureResult("sandbox: \(error.localizedDescription)")
        }
        guard let command = parsed.tokens.first else { return SandboxCommandResult() }
        let args = Array(parsed.tokens.dropFirst())
        var result: SandboxCommandResult
        do {
            result = try run(command: command, args: args)
        } catch let error as SandboxError {
            result = failureResult("\(command): \(error.errorDescription ?? "error")")
        } catch {
            result = failureResult("\(command): \(error.localizedDescription)")
        }
        if let redirect = parsed.redirect, !result.isError {
            do {
                switch redirect {
                case .overwrite(let target):
                    try fs.writeText(try absolutePath(target), text: result.output, append: false)
                case .append(let target):
                    try fs.writeText(try absolutePath(target), text: result.output, append: true)
                }
                result.output = ""
            } catch let error as SandboxError {
                return failureResult("\(command): \(error.errorDescription ?? "error")")
            } catch {
                return failureResult("\(command): \(error.localizedDescription)")
            }
        }
        return result
    }

    /// Up-arrow: step back through the history, remembering the unfinished input.
    func historyPrevious(_ currentInput: String) -> String? {
        guard !history.isEmpty else { return nil }
        if let cursor = historyCursor {
            let next = max(0, cursor - 1)
            historyCursor = next
            return history[next]
        }
        historyDraft = currentInput
        historyCursor = history.count - 1
        return history[historyCursor ?? 0]
    }

    /// Down-arrow: step forward, returning the unfinished input after the newest entry.
    func historyNext() -> String? {
        guard let cursor = historyCursor else { return nil }
        if cursor + 1 < history.count {
            historyCursor = cursor + 1
            return history[cursor + 1]
        }
        historyCursor = nil
        return historyDraft
    }

    private func resetHistoryNavigation() {
        historyCursor = nil
        historyDraft = ""
    }

    private func absolutePath(_ raw: String) throws -> String {
        if raw.contains("\0") { throw SandboxError.invalidPath(raw) }
        guard let normalized = SandboxPath.normalize(raw, cwd: cwd) else {
            throw SandboxError.escapesRoot(raw)
        }
        return normalized
    }

    private func failureResult(_ message: String) -> SandboxCommandResult {
        SandboxCommandResult(output: message.hasSuffix("\n") ? message : message + "\n", isError: true)
    }

    private func textResult(_ text: String) -> SandboxCommandResult {
        guard !text.isEmpty else { return SandboxCommandResult() }
        return SandboxCommandResult(output: text.hasSuffix("\n") ? text : text + "\n")
    }

    /// Parses combined short options such as -la. "-" alone and everything after "--" are operands.
    private func parseOptions(_ args: [String], allowed: Set<Character>, command: String) throws -> (flags: Set<Character>, operands: [String]) {
        var flags: Set<Character> = []
        var operands: [String] = []
        var endOfOptions = false
        for arg in args {
            if endOfOptions {
                operands.append(arg)
            } else if arg == "--" {
                endOfOptions = true
            } else if arg.hasPrefix("-"), arg.count > 1 {
                for ch in arg.dropFirst() {
                    guard allowed.contains(ch) else {
                        throw SandboxError.invalidOperation("\(command): invalid option -- '\(ch)'")
                    }
                    flags.insert(ch)
                }
            } else {
                operands.append(arg)
            }
        }
        return (flags, operands)
    }

    // MARK: - Dispatch

    private func run(command: String, args: [String]) throws -> SandboxCommandResult {
        switch command {
        case "ls": return try ls(args)
        case "pwd": return SandboxCommandResult(output: cwd + "\n")
        case "cd": return try cd(args)
        case "cat": return try cat(args)
        case "mkdir": return try mkdir(args)
        case "touch": return try touch(args)
        case "rm": return try rm(args)
        case "cp": return try cp(args)
        case "mv": return try mv(args)
        case "echo": return try echo(args)
        case "find": return try find(args)
        case "grep": return try grep(args)
        case "clear": return SandboxCommandResult(clearsScreen: true)
        case "help": return SandboxCommandResult(output: Self.helpText + "\n")
        case "df": return try df()
        case "date": return SandboxCommandResult(output: Self.dateFormatter.string(from: Date()) + "\n")
        case "whoami": return SandboxCommandResult(output: "pokimuse\n")
        case "history": return historyResult()
        default:
            return failureResult("sandbox: \(command): command not found")
        }
    }

    // MARK: - Directory commands

    private func cd(_ args: [String]) throws -> SandboxCommandResult {
        if args.count > 1 { throw SandboxError.invalidOperation("cd: too many arguments") }
        var target: String
        var announcement = ""
        if let argument = args.first {
            if argument == "-" {
                guard let previous = previousDirectory else { throw SandboxError.invalidOperation("cd: OLDPWD not set") }
                target = previous
                announcement = previous + "\n"
            } else {
                target = try absolutePath(argument)
            }
        } else {
            target = "/"
        }
        guard try fs.isDirectory(target) else { throw SandboxError.notADirectory(target) }
        if target != cwd {
            previousDirectory = cwd
            cwd = target
        }
        return SandboxCommandResult(output: announcement)
    }

    private func ls(_ args: [String]) throws -> SandboxCommandResult {
        let (flags, operands) = try parseOptions(args, allowed: ["a", "l", "1", "h"], command: "ls")
        let showAll = flags.contains("a")
        let longFormat = flags.contains("l")
        let targets = operands.isEmpty ? ["."] : operands
        var sections: [String] = []
        for target in targets {
            let absolute = try absolutePath(target)
            let entries: [SandboxEntry]
            if try fs.isDirectory(absolute) {
                entries = try fs.list(absolute, includeHidden: showAll)
            } else {
                entries = [try fs.stat(absolute)]
            }
            let body = formatEntries(entries, long: longFormat)
            if targets.count > 1 {
                sections.append(target + ":\n" + body)
            } else {
                sections.append(body)
            }
        }
        return textResult(sections.joined(separator: "\n\n"))
    }

    private func formatEntries(_ entries: [SandboxEntry], long: Bool) -> String {
        if long {
            return entries.map { entry in
                let typeChar = entry.isSymbolicLink ? "l" : (entry.isDirectory ? "d" : "-")
                let permissions = entry.isSymbolicLink ? "rwxrwxrwx" : (entry.isDirectory ? "rwxr-xr-x" : "rw-r--r--")
                let modified = entry.modified.map { Self.lsDateFormatter.string(from: $0) } ?? "-"
                let suffix = entry.isSymbolicLink ? "@" : ""
                return "\(typeChar)\(permissions) \(entry.size) \(modified) \(entry.name)\(suffix)"
            }.joined(separator: "\n")
        }
        return entries.map { entry in
            if entry.isSymbolicLink { return entry.name + "@" }
            return entry.isDirectory ? entry.name + "/" : entry.name
        }.joined(separator: "\n")
    }

    private func mkdir(_ args: [String]) throws -> SandboxCommandResult {
        let (flags, operands) = try parseOptions(args, allowed: ["p"], command: "mkdir")
        guard !operands.isEmpty else { throw SandboxError.invalidOperation("mkdir: missing operand") }
        for directory in operands {
            try fs.createDirectory(try absolutePath(directory), intermediates: flags.contains("p"))
        }
        return SandboxCommandResult()
    }

    private func touch(_ args: [String]) throws -> SandboxCommandResult {
        guard !args.isEmpty else { throw SandboxError.invalidOperation("touch: missing file operand") }
        for file in args { try fs.touch(try absolutePath(file)) }
        return SandboxCommandResult()
    }

    private func rm(_ args: [String]) throws -> SandboxCommandResult {
        let (flags, operands) = try parseOptions(args, allowed: ["r", "R", "f", "d"], command: "rm")
        guard !operands.isEmpty else { throw SandboxError.invalidOperation("rm: missing operand") }
        let recursive = flags.contains("r") || flags.contains("R")
        let force = flags.contains("f")
        for target in operands {
            try fs.remove(try absolutePath(target), recursive: recursive, force: force)
        }
        return SandboxCommandResult()
    }

    private func cat(_ args: [String]) throws -> SandboxCommandResult {
        guard !args.isEmpty else { throw SandboxError.invalidOperation("cat: missing file operand") }
        var output = ""
        for file in args where file != "-" {
            output += try fs.readText(try absolutePath(file))
        }
        return textResult(output)
    }

    private func echo(_ args: [String]) throws -> SandboxCommandResult {
        var parts = args
        var newline = true
        if parts.first == "-n" {
            newline = false
            parts.removeFirst()
        }
        let text = parts.joined(separator: " ")
        return SandboxCommandResult(output: newline ? text + "\n" : text)
    }

    // MARK: - Copy and move

    private func cp(_ args: [String]) throws -> SandboxCommandResult {
        let (flags, operands) = try parseOptions(args, allowed: ["r", "R", "f"], command: "cp")
        guard operands.count >= 2 else { throw SandboxError.invalidOperation("cp: missing file operand") }
        let sources = Array(operands.dropLast())
        let destinationRaw = operands[operands.count - 1]
        let destination = try absolutePath(destinationRaw)
        let destinationIsDirectory = (try? fs.isDirectory(destination)) ?? false
        if sources.count > 1, !destinationIsDirectory {
            throw SandboxError.invalidOperation("cp: target '\(destinationRaw)' is not a directory")
        }
        let recursive = flags.contains("r") || flags.contains("R")
        for source in sources {
            let sourcePath = try absolutePath(source)
            if sourcePath == "/" { throw SandboxError.rootProtected }
            let target = destinationIsDirectory
                ? SandboxPath.appending(destination, SandboxPath.lastComponent(of: sourcePath))
                : destination
            if sourcePath == target {
                throw SandboxError.invalidOperation("cp: '\(source)' and '\(destinationRaw)' are the same file")
            }
            try fs.copy(from: sourcePath, to: target, recursive: recursive)
        }
        return SandboxCommandResult()
    }

    private func mv(_ args: [String]) throws -> SandboxCommandResult {
        let (flags, operands) = try parseOptions(args, allowed: ["f"], command: "mv")
        _ = flags
        guard operands.count >= 2 else { throw SandboxError.invalidOperation("mv: missing file operand") }
        let sources = Array(operands.dropLast())
        let destinationRaw = operands[operands.count - 1]
        let destination = try absolutePath(destinationRaw)
        let destinationIsDirectory = (try? fs.isDirectory(destination)) ?? false
        if sources.count > 1, !destinationIsDirectory {
            throw SandboxError.invalidOperation("mv: target '\(destinationRaw)' is not a directory")
        }
        for source in sources {
            let sourcePath = try absolutePath(source)
            if sourcePath == "/" { throw SandboxError.rootProtected }
            let target = destinationIsDirectory
                ? SandboxPath.appending(destination, SandboxPath.lastComponent(of: sourcePath))
                : destination
            if sourcePath == target { continue }
            try fs.move(from: sourcePath, to: target)
        }
        return SandboxCommandResult()
    }

    // MARK: - Search

    private func find(_ args: [String]) throws -> SandboxCommandResult {
        var path: String?
        var pattern: String?
        var index = 0
        while index < args.count {
            let argument = args[index]
            if argument == "-name" {
                guard index + 1 < args.count else { throw SandboxError.invalidOperation("find: missing argument to '-name'") }
                pattern = args[index + 1]
                index += 2
            } else if argument.hasPrefix("-"), argument != "-" {
                throw SandboxError.invalidOperation("find: unknown predicate '\(argument)'")
            } else if path == nil {
                path = argument
                index += 1
            } else {
                throw SandboxError.invalidOperation("find: unexpected argument '\(argument)'")
            }
        }
        let absolute = try absolutePath(path ?? ".")
        let found = try fs.find(from: absolute, namePattern: pattern)
        return textResult(found.joined(separator: "\n"))
    }

    private func grep(_ args: [String]) throws -> SandboxCommandResult {
        let (flags, operands) = try parseOptions(args, allowed: ["i", "n", "r", "R", "s"], command: "grep")
        guard let pattern = operands.first else { throw SandboxError.invalidOperation("grep: missing pattern") }
        var files = Array(operands.dropFirst())
        let recursive = flags.contains("r") || flags.contains("R")
        if files.isEmpty, recursive { files = ["."] }
        if files.isEmpty { throw SandboxError.invalidOperation("grep: missing file operand") }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: flags.contains("i") ? [.caseInsensitive] : [])
        } catch {
            throw SandboxError.invalidOperation("grep: invalid regular expression '\(pattern)'")
        }
        let showNumbers = flags.contains("n")
        var targets: [(virtual: String, explicit: Bool)] = []
        var searchedDirectory = false
        for file in files {
            let absolute = try absolutePath(file)
            let isDir = try fs.isDirectory(absolute)
            if isDir {
                if !recursive { throw SandboxError.isADirectory(absolute) }
                searchedDirectory = true
                for item in try fs.find(from: absolute, namePattern: nil) {
                    // Skip anything that cannot be resolved inside the root (for example an external symlink) and directories.
                    guard (try? fs.isDirectory(item)) == false, (try? fs.resolve(item)) != nil else { continue }
                    targets.append((item, false))
                }
            } else {
                targets.append((absolute, true))
            }
        }
        let showFileNames = targets.count > 1 || searchedDirectory
        var lines: [String] = []
        for target in targets {
            let text: String
            if target.explicit {
                text = try fs.readText(target.virtual)
            } else {
                guard let readable = try? fs.readText(target.virtual) else { continue }
                text = readable
            }
            var contentLines = text.components(separatedBy: "\n")
            if contentLines.last == "" { contentLines.removeLast() }
            for (lineIndex, rawLine) in contentLines.enumerated() {
                let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                guard regex.firstMatch(in: line, options: [], range: range) != nil else { continue }
                var prefix = ""
                if showFileNames { prefix += target.virtual + ":" }
                if showNumbers { prefix += "\(lineIndex + 1):" }
                lines.append(prefix + line)
            }
        }
        return textResult(lines.joined(separator: "\n"))
    }

    // MARK: - Info commands

    private func historyResult() -> SandboxCommandResult {
        guard !history.isEmpty else { return SandboxCommandResult() }
        let numbered = history.enumerated().map { index, command in
            String(format: "%4d  %@", index + 1, command)
        }
        return SandboxCommandResult(output: numbered.joined(separator: "\n") + "\n")
    }

    private func df() throws -> SandboxCommandResult {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfFileSystem(forPath: fs.rootURL.path)
        } catch {
            throw SandboxError.io("df: \(error.localizedDescription)")
        }
        let total = (attributes[.systemSize] as? NSNumber)?.int64Value ?? 0
        let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let used = max(0, total - free)
        let percent = total > 0 ? Int((Double(used) / Double(total) * 100).rounded()) : 0
        let lines = [
            "Filesystem  Size  Used  Avail  Use%  Mounted on",
            "sandbox  \(Self.formatBytes(total))  \(Self.formatBytes(used))  \(Self.formatBytes(free))  \(percent)%  /",
        ]
        return SandboxCommandResult(output: lines.joined(separator: "\n") + "\n")
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes))
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return unit == 0 ? "\(Int(value)) B" : String(format: "%.1f %@", value, units[unit])
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss ZZZZZ"
        return formatter
    }()

    private static let lsDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}
