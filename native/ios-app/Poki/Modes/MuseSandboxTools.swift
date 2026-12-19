// MuseSandboxTools.swift
// Sandbox tools for Muse mode: lets the chat model work inside the iPhone's built-in iSH/Alpine
// Linux sandbox with nanoMuse-style tools (shell_execute, file_read, file_write, file_edit).
// Arguments are validated before any guest process starts, and every shell argument is single-quoted.
import CoreFoundation
import Foundation
import PokiCore

enum MuseSandboxTools {
    static let defaultShellTimeout = 60
    static let maxShellTimeout = 600
    static let defaultReadMaxLength = 15000
    static let maxReadMaxLength = 200_000
    /// The shared workspace for Muse chat tools and the on-demand terminal.
    static let workspaceSession = "muse-mode"
    static let fileRootGuestPath = "/var/poki/workspace"
    static let maxTextFileBytes = 4 * 1024 * 1024

    /// Appended to the task instructions only while Muse mode is active.
    static let instructions = """
    Muse mode has the built-in iSH/Alpine Linux sandbox enabled on this iPhone. Use the sandbox tools shell_execute, file_read, file_write and file_edit to run commands, inspect files and change files inside that isolated Linux environment; do not ask the owner to run commands by hand or to open a full-screen terminal when a sandbox tool can do the step. The shared working directory is /var/poki/workspace, its files persist across tool calls, and every new shell command starts there. Each shell_execute call runs in a fresh /bin/sh process, so a cd or an exported variable from an earlier call does not carry over; chain steps in one command or use absolute paths. Always pass absolute Linux paths; file_read, file_write and file_edit only access the shared /var/poki/workspace (use shell_execute for other paths or binary files). Prefer those file tools over shell redirection for text files: they validate their arguments, report clearer errors and return structured results. The sandbox is isolated from the iPhone's apps, photos and the rest of iOS. Muse Sandbox mode has no phone tools: iPhone apps cannot be opened or operated from here, so explain that Muse Sandbox only handles sandbox tasks and never claim an iPhone app was opened. A command that exceeds its timeout is killed and reported as an error, so keep timeouts between 1 and 600 seconds and split long work into smaller steps. When a command fails, read its output and adjust the command instead of retrying it unchanged. Every sandbox tool call must include tool_title, a concise 5-10 word summary in the same language as the user describing the action about to run; the app shows it in the Muse sandbox status bar while the tool executes, so write it from the user's point of view.
    """

    static let specs: [ToolSpec] = [shellSpec, fileReadSpec, fileWriteSpec, fileEditSpec]

    // MARK: - Tool definitions

    /// Required nanoMuse-style summary of each call, shown to the user while the tool runs.
    private static func toolTitleProperty(example: String) -> [String: Any] {
        [
            "type": "string",
            "description": "A concise 5-10 word summary of what this tool call does, shown to the user (e.g. '\(example)'). Use the same language as the user.",
        ]
    }

    private static let shellSpec = ToolSpec(
        name: "shell_execute",
        description: "Run a shell command in the built-in iSH/Alpine Linux sandbox on this iPhone via /bin/sh -c. The command runs in an isolated Linux process with no access to iOS apps or data; stdout and stderr are captured and returned together with exit_code. Each call starts a fresh process, so working directory changes and shell variables do not persist between calls (files under /var/poki/workspace do). The default working directory is /var/poki/workspace. timeout: seconds before the process group is killed (default 60, clamped to 1-600).",
        schema: object([
            "tool_title": toolTitleProperty(example: "Run shell command in sandbox"),
            "command": [
                "type": "string",
                "description": "Shell command to execute with /bin/sh -c. Multi-line commands are supported. For longer scripts, write a file with file_write and run it.",
            ],
            "timeout": [
                "type": "integer",
                "minimum": 1,
                "maximum": maxShellTimeout,
                "description": "Timeout in seconds (default \(defaultShellTimeout), clamped to 1-\(maxShellTimeout)).",
            ],
        ], ["tool_title", "command"]))

    private static let fileReadSpec = ToolSpec(
        name: "file_read",
        description: "Read a UTF-8 text file inside the shared Muse Linux workspace (/var/poki/workspace). path: absolute Linux path under /var/poki/workspace. offset: 1-based line number to start reading from (default 1; ignored when direction is tail). lines: maximum number of lines to return (default all lines). max_length: maximum number of characters to return (default 15000). direction: head (default) reads from the start, tail reads from the end. Returns a header with the line range followed by the selected text; truncated output reports next_offset for continuing.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Read Python script contents"),
            "path": ["type": "string", "description": "Absolute Linux path to read, for example /var/poki/workspace/data.txt."],
            "offset": ["type": "integer", "minimum": 1, "description": "1-based line number to start reading from (default 1). Ignored when direction is tail."],
            "lines": ["type": "integer", "minimum": 1, "description": "Maximum number of lines to return (default all lines)."],
            "max_length": ["type": "integer", "minimum": 1, "description": "Maximum number of characters to return (default \(defaultReadMaxLength))."],
            "direction": ["type": "string", "enum": ["head", "tail"], "description": "Read direction: head (from the start, default) or tail (from the end of the file)."],
        ], ["tool_title", "path"]))

    private static let fileWriteSpec = ToolSpec(
        name: "file_write",
        description: "Write text to a file inside the shared Muse Linux workspace (/var/poki/workspace). Creates the file if it does not exist and overwrites it unless append is true. path: absolute Linux path. content: text to write. append: true appends to an existing file instead of overwriting (default false). create_dirs: true creates missing parent directories first (default false). Prefer file_edit for small changes to existing files. Reports the number of bytes written.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Create Python statistics script"),
            "path": ["type": "string", "description": "Absolute Linux path to write, for example /var/poki/workspace/script.py."],
            "content": ["type": "string", "description": "Text content to write to the file."],
            "append": ["type": "boolean", "description": "Append to the existing file instead of overwriting it (default false)."],
            "create_dirs": ["type": "boolean", "description": "Create missing parent directories before writing (default false)."],
        ], ["tool_title", "path", "content"]))

    private static let fileEditSpec = ToolSpec(
        name: "file_edit",
        description: "Edit an existing UTF-8 text file inside the shared Muse Linux workspace (/var/poki/workspace) by exact string replacement. Read the file with file_read first. path: absolute Linux path. old_string: exact text to find, including whitespace and indentation; it must match exactly one location unless replace_all is true. new_string: replacement text (may be empty to delete text). replace_all: true replaces every occurrence (default false). Reports how many occurrences were replaced.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Fix typo in Python script"),
            "path": ["type": "string", "description": "Absolute Linux path of the file to edit."],
            "old_string": ["type": "string", "description": "Exact text to replace. Must be non-empty and must match exactly once unless replace_all is true."],
            "new_string": ["type": "string", "description": "Replacement text; use an empty string to delete old_string."],
            "replace_all": ["type": "boolean", "description": "Replace every occurrence of old_string instead of requiring a unique match (default false)."],
        ], ["tool_title", "path", "old_string", "new_string"]))

    // MARK: - Dispatch

    /// True for the four sandbox tool names, whether or not Muse mode is active.
    static func handles(_ name: String) -> Bool {
        switch name {
        case "shell_execute", "file_read", "file_write", "file_edit": return true
        default: return false
        }
    }

    /// Runs one Muse sandbox tool call. Returns nil for names outside this tool group.
    static func perform(name: String, arguments: [String: Any], session: String, activityToken: UUID? = nil) async -> PokiCore.ToolAnswer? {
        switch name {
        case "shell_execute":
            return await runShell(arguments: arguments, session: session, activityToken: activityToken)
        case "file_read":
            return await runFileRead(arguments: arguments, session: session)
        case "file_write":
            return await runFileWrite(arguments: arguments, session: session)
        case "file_edit":
            return await runFileEdit(arguments: arguments, session: session)
        default:
            return nil
        }
    }

    // MARK: - Tool handlers

    private static func runShell(arguments: [String: Any], session: String, activityToken: UUID?) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let commandArg = requiredString(arguments, "command")
        if let error = commandArg.error { return failure(error) }
        guard let command = commandArg.value,
              !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return failure("Error: 'command' must be a non-empty shell command.")
        }
        if command.contains("\0") {
            return failure("Error: 'command' must not contain NUL bytes.")
        }
        let timeoutArg = intArgument(arguments, "timeout", default: defaultShellTimeout)
        if let error = timeoutArg.error { return failure(error) }
        let timeout = min(max(timeoutArg.value ?? defaultShellTimeout, 1), maxShellTimeout)
        if let activityToken {
            await MuseSandboxRuntime.shared.appendCommand(token: activityToken, command: command)
        }
        let result = await LinuxSandbox.shared.run(
            session: session,
            command: command,
            timeout: TimeInterval(timeout),
            onLine: { line in
                guard let activityToken else { return }
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        MuseSandboxRuntime.shared.appendOutput(token: activityToken, line: line)
                    }
                } else {
                    Task { @MainActor in
                        MuseSandboxRuntime.shared.appendOutput(token: activityToken, line: line)
                    }
                }
            }
        )
        await MuseSandboxRuntime.shared.refreshReadiness()
        let text = "exit_code: \(result.exitCode)\n\(result.output)"
        return PokiCore.ToolAnswer(text: text, jpeg: nil, isError: result.timedOut || result.exitCode == -1)
    }

    private static func runFileRead(arguments: [String: Any], session: String) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let pathCheck = validatedPath(arguments["path"])
        if let error = pathCheck.error { return failure(error) }
        guard let path = pathCheck.path else { return failure("Error: 'path' is required.") }
        let offsetArg = intArgument(arguments, "offset", default: 1)
        if let error = offsetArg.error { return failure(error) }
        let linesArg = optionalIntArgument(arguments, "lines")
        if let error = linesArg.error { return failure(error) }
        let maxLengthArg = intArgument(arguments, "max_length", default: defaultReadMaxLength)
        if let error = maxLengthArg.error { return failure(error) }
        let directionArg = directionArgument(arguments)
        if let error = directionArg.error { return failure(error) }

        let offset = max(1, offsetArg.value ?? 1)
        let lines = linesArg.present ? max(1, linesArg.value ?? 1) : nil
        let maxLength = min(max(maxLengthArg.value ?? defaultReadMaxLength, 1), maxReadMaxLength)
        let direction = directionArg.value ?? "head"

        let read = readTextFile(path: path, session: session)
        if let error = read.error { return failure(error) }
        guard let content = read.content else { return failure("Error: could not read \(path).") }
        return success(sliceRead(content, offset: offset, lines: lines, maxLength: maxLength, direction: direction, path: path))
    }

    private static func runFileWrite(arguments: [String: Any], session: String) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let pathCheck = validatedPath(arguments["path"])
        if let error = pathCheck.error { return failure(error) }
        guard let path = pathCheck.path else { return failure("Error: 'path' is required.") }
        let contentArg = requiredString(arguments, "content")
        if let error = contentArg.error { return failure(error) }
        let content = contentArg.value ?? ""
        if content.contains("\0") {
            return failure("Error: 'content' must not contain NUL bytes.")
        }
        let appendArg = boolArgument(arguments, "append", default: false)
        if let error = appendArg.error { return failure(error) }
        let createDirsArg = boolArgument(arguments, "create_dirs", default: false)
        if let error = createDirsArg.error { return failure(error) }
        let append = appendArg.value ?? false
        let createDirs = createDirsArg.value ?? false

        guard content.utf8.count <= maxTextFileBytes else {
            return failure("Error: content is larger than \(maxTextFileBytes) bytes.")
        }
        let written = writeTextFile(path: path, content: content, append: append, createDirs: createDirs, session: session)
        if let error = written.error { return failure(error) }
        return success("\(append ? "Appended" : "Wrote") \(written.bytes ?? 0) bytes to \(path)")
    }

    private static func runFileEdit(arguments: [String: Any], session: String) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let pathCheck = validatedPath(arguments["path"])
        if let error = pathCheck.error { return failure(error) }
        guard let path = pathCheck.path else { return failure("Error: 'path' is required.") }
        let oldArg = requiredString(arguments, "old_string")
        if let error = oldArg.error { return failure(error) }
        let oldString = oldArg.value ?? ""
        guard !oldString.isEmpty else {
            return failure("Error: 'old_string' must not be empty. Use file_write to create or overwrite a file.")
        }
        if oldString.contains("\0") {
            return failure("Error: 'old_string' must not contain NUL bytes.")
        }
        let newArg = requiredString(arguments, "new_string")
        if let error = newArg.error { return failure(error) }
        let newString = newArg.value ?? ""
        if newString.contains("\0") {
            return failure("Error: 'new_string' must not contain NUL bytes.")
        }
        let replaceAllArg = boolArgument(arguments, "replace_all", default: false)
        if let error = replaceAllArg.error { return failure(error) }
        let replaceAll = replaceAllArg.value ?? false

        let read = readTextFile(path: path, session: session)
        if let error = read.error { return failure(error) }
        guard let content = read.content else { return failure("Error: could not read \(path) for editing.") }
        let edit = applyEdit(content: content, old: oldString, new: newString, replaceAll: replaceAll, path: path)
        if let error = edit.error { return failure(error) }
        guard let updated = edit.updated else { return failure("Error: edit produced no replacement.") }
        guard updated.utf8.count <= maxTextFileBytes else {
            return failure("Error: edited file would be larger than \(maxTextFileBytes) bytes.")
        }

        let written = writeTextFile(path: path, content: updated, append: false, createDirs: false, session: session)
        if let error = written.error { return failure(error) }
        let occurrences = edit.count == 1 ? "1 occurrence" : "\(edit.count) occurrences"
        return success("Replaced \(occurrences) in \(path) (\(updated.utf8.count) bytes written)")
    }

    // MARK: - Host-side text file access

    /// Maps an absolute guest path under the shared workspace to its host file URL and rejects
    /// traversal, symlink escapes and paths outside the workspace.
    private static func fileURL(for path: String, session: String) -> (url: URL?, error: String?) {
        guard path == fileRootGuestPath || path.hasPrefix(fileRootGuestPath + "/") else {
            return (nil, "Error: file tools only access \(fileRootGuestPath). Use shell_execute for other Linux paths.")
        }
        guard !path.split(separator: "/", omittingEmptySubsequences: true).contains("..") else {
            return (nil, "Error: 'path' must not contain '..' components.")
        }
        let router = PokiFsRouter.shared
        router.prepareDirectories(for: session)
        guard let root = router.hostURL(forGuest: fileRootGuestPath, session: session),
              let url = router.hostURL(forGuest: path, session: session) else {
            return (nil, "Error: could not map \(path) into the sandbox workspace.")
        }
        let fm = FileManager.default
        let rootPath = root.resolvingSymlinksInPath().path
        let exists = fm.fileExists(atPath: url.path)
        let checked = exists ? url.resolvingSymlinksInPath().path : url.deletingLastPathComponent().resolvingSymlinksInPath().path
        let inside = checked == rootPath || checked.hasPrefix(rootPath + "/")
        guard inside else { return (nil, "Error: \(path) escapes the sandbox workspace.") }
        return (url, nil)
    }

    private static func readTextFile(path: String, session: String) -> (content: String?, error: String?) {
        let mapped = fileURL(for: path, session: session)
        if let error = mapped.error { return (nil, error) }
        guard let url = mapped.url else { return (nil, "Error: could not resolve \(path).") }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return (nil, "Error: file not found: \(path)")
        }
        do {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            if let size = attrs[.size] as? NSNumber, size.intValue > maxTextFileBytes {
                return (nil, "Error: \(path) is larger than \(maxTextFileBytes) bytes; use shell_execute with head or sed for very large files.")
            }
            let data = try Data(contentsOf: url)
            if data.prefix(8192).contains(0) {
                return (nil, "Error: \(path) looks like a binary file; file_read supports UTF-8 text only.")
            }
            guard let text = String(data: data, encoding: .utf8) else {
                return (nil, "Error: \(path) is not valid UTF-8 text.")
            }
            return (text, nil)
        } catch {
            return (nil, "Error: could not read \(path): \(error.localizedDescription)")
        }
    }

    private static func writeTextFile(path: String, content: String, append: Bool, createDirs: Bool, session: String) -> (bytes: Int?, error: String?) {
        guard path != fileRootGuestPath else { return (nil, "Error: \(path) is a directory.") }
        let mapped = fileURL(for: path, session: session)
        if let error = mapped.error { return (nil, error) }
        guard let url = mapped.url else { return (nil, "Error: could not resolve \(path).") }
        let data = Data(content.utf8)
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        do {
            if createDirs {
                try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            } else if !fm.fileExists(atPath: parent.path) {
                return (nil, "Error: parent directory does not exist for \(path); set create_dirs: true or create it first.")
            }
            if append {
                if !fm.fileExists(atPath: url.path) { try Data().write(to: url, options: .atomic) }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
            return (data.count, nil)
        } catch {
            return (nil, "Error: could not write \(path): \(error.localizedDescription)")
        }
    }

    // MARK: - Pure helpers (also covered by unit tests)

    /// Quotes one argument for /bin/sh: wraps it in single quotes and writes each inner
    /// single quote as '\'' so no character is interpreted by the shell.
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Validates a Linux path argument: required, absolute, non-empty and free of NUL bytes.
    static func validatedPath(_ raw: Any?) -> (path: String?, error: String?) {
        guard let raw, !(raw is NSNull) else {
            return (nil, "Error: 'path' is required and must be a string.")
        }
        guard let path = raw as? String else {
            return (nil, "Error: 'path' must be a string.")
        }
        guard !path.isEmpty else {
            return (nil, "Error: 'path' must not be empty.")
        }
        guard path.hasPrefix("/") else {
            return (nil, "Error: 'path' must be an absolute Linux path starting with '/' (got \(path)).")
        }
        guard !path.contains("\0") else {
            return (nil, "Error: 'path' must not contain NUL bytes.")
        }
        return (path, nil)
    }

    /// Applies offset/lines/max_length/direction to text read from a file and formats the result
    /// with a header naming the path and the lines actually shown.
    static func sliceRead(_ content: String, offset: Int, lines: Int?, maxLength: Int, direction: String, path: String) -> String {
        let allLines = content.components(separatedBy: "\n")
        let totalLines = allLines.count
        let selected: [String]
        let displayStart: Int
        let displayEnd: Int
        if direction == "tail" {
            let lineLimit = max(1, lines ?? totalLines)
            let count = min(lineLimit, totalLines)
            selected = Array(allLines.suffix(count))
            displayStart = totalLines - count + 1
            displayEnd = totalLines
        } else {
            let startIndex = min(max(1, offset) - 1, totalLines)
            let lineLimit = max(1, lines ?? (totalLines - startIndex))
            let endIndex = min(startIndex + lineLimit, totalLines)
            selected = Array(allLines[startIndex..<endIndex])
            displayStart = startIndex + 1
            displayEnd = endIndex
        }
        var text = selected.joined(separator: "\n")
        var truncated = false
        var effectiveStart = displayStart
        var effectiveEnd = displayEnd
        var nextOffset: Int?
        if text.count > maxLength {
            truncated = true
            if direction == "tail" {
                text = String(text.suffix(maxLength))
                if let firstNewline = text.firstIndex(of: "\n"), firstNewline < text.index(before: text.endIndex) {
                    text = String(text[text.index(after: firstNewline)...])
                }
                let kept = text.components(separatedBy: "\n").count
                effectiveStart = max(displayStart, displayEnd - kept + 1)
            } else {
                text = String(text.prefix(maxLength))
                if let lastNewline = text.lastIndex(of: "\n"), lastNewline > text.startIndex {
                    text = String(text[..<lastNewline])
                }
                let kept = text.isEmpty ? 0 : text.components(separatedBy: "\n").count
                effectiveEnd = displayStart + max(kept - 1, 0)
                if effectiveEnd < totalLines { nextOffset = effectiveEnd + 1 }
            }
        }
        var header = "[\(path) | \(totalLines) lines | showing lines \(effectiveStart)-\(effectiveEnd) of \(totalLines)"
        if truncated {
            header += " | truncated at \(maxLength) chars"
            if let nextOffset {
                header += ", next_offset=\(nextOffset)"
            } else {
                header += ", retry with a smaller lines value"
            }
        }
        header += "]"
        return header + "\n" + text
    }

    /// Replaces old in content. Without replaceAll, old must occur exactly once.
    static func applyEdit(content: String, old: String, new: String, replaceAll: Bool, path: String) -> (updated: String?, count: Int, error: String?) {
        guard !old.isEmpty else {
            return (nil, 0, "Error: 'old_string' must not be empty.")
        }
        var ranges: [Range<String.Index>] = []
        var searchStart = content.startIndex
        while searchStart < content.endIndex,
              let range = content.range(of: old, range: searchStart..<content.endIndex) {
            ranges.append(range)
            searchStart = range.upperBound
        }
        let count = ranges.count
        if count == 0 {
            return (nil, 0, "Error: old_string was not found in \(path). Use file_read to view the current contents before editing.")
        }
        if count > 1 && !replaceAll {
            return (nil, count, "Error: old_string matches \(count) locations in \(path). Provide more surrounding context to make the match unique, or set replace_all: true to replace all occurrences.")
        }
        var updated = content
        if replaceAll {
            for range in ranges.reversed() {
                updated.replaceSubrange(range, with: new)
            }
        } else {
            updated.replaceSubrange(ranges[0], with: new)
        }
        return (updated, count, nil)
    }

    // MARK: - Argument parsing helpers

    private static func object(_ properties: [String: Any], _ required: [String]) -> [String: Any] {
        ["type": "object", "properties": properties, "required": required, "additionalProperties": false]
    }

    private static func requiredString(_ args: [String: Any], _ key: String) -> (value: String?, error: String?) {
        guard let raw = args[key], !(raw is NSNull) else {
            return (nil, "Error: '\(key)' is required and must be a string.")
        }
        guard let value = raw as? String else {
            return (nil, "Error: '\(key)' must be a string.")
        }
        return (value, nil)
    }

    private static func intArgument(_ args: [String: Any], _ key: String, default defaultValue: Int) -> (value: Int?, error: String?) {
        guard let raw = args[key], !(raw is NSNull) else { return (defaultValue, nil) }
        guard let value = strictInt(raw) else { return (nil, "Error: '\(key)' must be an integer.") }
        return (value, nil)
    }

    private static func optionalIntArgument(_ args: [String: Any], _ key: String) -> (present: Bool, value: Int?, error: String?) {
        guard let raw = args[key], !(raw is NSNull) else { return (false, nil, nil) }
        guard let value = strictInt(raw) else { return (true, nil, "Error: '\(key)' must be an integer.") }
        return (true, value, nil)
    }

    private static func boolArgument(_ args: [String: Any], _ key: String, default defaultValue: Bool) -> (value: Bool?, error: String?) {
        guard let raw = args[key], !(raw is NSNull) else { return (defaultValue, nil) }
        guard let value = strictBool(raw) else { return (nil, "Error: '\(key)' must be a boolean.") }
        return (value, nil)
    }

    private static func directionArgument(_ args: [String: Any]) -> (value: String?, error: String?) {
        guard let raw = args["direction"], !(raw is NSNull) else { return ("head", nil) }
        guard let rawValue = raw as? String else {
            return (nil, "Error: 'direction' must be 'head' or 'tail'.")
        }
        let direction = rawValue.lowercased()
        guard direction == "head" || direction == "tail" else {
            return (nil, "Error: 'direction' must be 'head' or 'tail'.")
        }
        return (direction, nil)
    }

    static func strictInt(_ raw: Any) -> Int? {
        if raw is Bool { return nil }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let value = number.doubleValue
            guard value.isFinite, value == value.rounded(),
                  value >= Double(Int.min), value <= Double(Int.max) else { return nil }
            return Int(value)
        }
        if let int = raw as? Int { return int }
        if let value = raw as? Double, value.isFinite, value == value.rounded(),
           value >= Double(Int.min), value <= Double(Int.max) {
            return Int(value)
        }
        return nil
    }

    static func strictBool(_ raw: Any) -> Bool? {
        if let number = raw as? NSNumber {
            guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
            return number.boolValue
        }
        if let value = raw as? Bool { return value }
        return nil
    }

    private static func success(_ text: String) -> PokiCore.ToolAnswer {
        PokiCore.ToolAnswer(text: text, jpeg: nil, isError: false)
    }

    private static func failure(_ text: String) -> PokiCore.ToolAnswer {
        PokiCore.ToolAnswer(text: text, jpeg: nil, isError: true)
    }
}
