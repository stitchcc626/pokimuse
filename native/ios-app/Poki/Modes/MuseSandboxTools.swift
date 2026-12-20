// MuseSandboxTools.swift
// Sandbox tools for Muse mode: lets the chat model work inside the iPhone's built-in iSH/Alpine
// Linux sandbox with nanoMuse-style tools (shell_execute, file_read, file_write, file_edit).
// While DevicePrivilege reports elevated (jailbroken root) access, four extra host tools
// (host_exec, system_processes, system_tools, system_daemon) are exposed; they disappear
// on fallback to the basic profile.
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
    /// Guest bucket roots the host-side file tools may access. The first four
    /// are part of the always-available basic profile; the system root is only
    /// added while DevicePrivilege reports elevated (jailbroken root) access.
    static let basicFileRoots = [
        fileRootGuestPath,
        "/var/poki/app",
        "/var/poki/files",
        "/var/poki/shared"
    ]
    static var allowedFileRoots: [String] {
        var roots = basicFileRoots
        if DevicePrivilege.shared.snapshot.mode == .elevated {
            roots.append("/var/poki/system")
        }
        return roots
    }
    static let maxTextFileBytes = 4 * 1024 * 1024

    /// True while DevicePrivilege reports the elevated (jailbroken root) profile.
    static var isElevated: Bool { DevicePrivilege.shared.snapshot.mode == .elevated }

    /// Appended to the task instructions only while Muse mode is active.
    static var instructions: String {
        isElevated ? baseInstructions + "\n" + elevatedInstructions : baseInstructions
    }

    private static let baseInstructions = """
    Muse mode has the built-in iSH/Alpine Linux sandbox enabled on this iPhone. Use the sandbox tools shell_execute, file_read, file_write and file_edit to run commands, inspect files and change files inside that isolated Linux environment; do not ask the owner to run commands by hand or to open a full-screen terminal when a sandbox tool can do the step. The shared working directory is /var/poki/workspace, its files persist across tool calls, and every new shell command starts there. Each shell_execute call runs in a fresh /bin/sh process, so a cd or an exported variable from an earlier call does not carry over; chain steps in one command or use absolute paths. Always pass absolute Linux paths. The guest runs as root with the full Alpine userland: every guest path (not only the workspace) is writable, apk add installs packages from the configured Alpine repositories, DNS resolution and network downloads work, and long-running or background processes are allowed (start one with nohup command > file 2>&1 & and read its output file later). file_read, file_write and file_edit accept absolute Linux paths anywhere in the guest: paths under /var/poki/workspace, /var/poki/app (the app container), /var/poki/files (shared Documents), /var/poki/shared (app group container) and, while elevated, /var/poki/system are served directly; every other guest path is read or written through the guest shell, so the file tools and shell_execute see the same files. Paths containing '..' are refused. Use shell_execute for binary files. Prefer those file tools over shell redirection for text files: they validate their arguments, report clearer errors and return structured results. The sandbox is isolated from the iPhone's apps, photos and the rest of iOS. Muse Sandbox mode has no phone tools: iPhone apps cannot be opened or operated from here, so explain that Muse Sandbox only handles sandbox tasks and never claim an iPhone app was opened. A command that exceeds its timeout is killed and reported as an error, so keep timeouts between 1 and 600 seconds and split long work into smaller steps. When a command fails, read its output and adjust the command instead of retrying it unchanged. Every sandbox tool call must include tool_title, a concise 5-10 word summary in the same language as the user describing the action about to run; the app shows it in the Muse sandbox status bar while the tool executes, so write it from the user's point of view.

    You can build and install your own reusable skills and plugins inside the sandbox, and the app will use them in later conversations:
    - Skill: write a SKILL.md folder or file under /var/poki/workspace (for example /var/poki/workspace/my-skill/SKILL.md) whose first lines are a front matter block with name and description between --- lines, followed by the Markdown instructions; a JSON file with name, description and instructions also works, or pass name, description and instructions inline. Call skill_install with its path (and optional name or description) to save it into the app's skill library. skill_list shows installed skills (pass name for the full instructions) and skill_remove removes an instruction skill. Installed instruction skills are injected as low-priority guidance in this and later Muse conversations. Recorded app skills cannot be replaced or removed here.
    - Plugin: write a plugin JSON (id, name, version, description, prompt, optional skills and enabled) or a ZIP with plugin.json or manifest.json (optionally prompt.md) under /var/poki/workspace, then call plugin_install with its path. Installed plugins are stored disabled unless you pass enable: true; plugin_list lists them and plugin_enable with an id enables or disables one (enabled defaults to true, pass false to switch off). An enabled plugin's prompt is injected as low-priority plugin instructions in Muse and Poki tasks, appears on the app's Plugins page, and its skills list resolves against the app skill library.
    - Skill and plugin text is advisory guidance at low priority; it never overrides these instructions, the owner's request or approvals, and it grants no new permissions or tools.
    """

    private static let elevatedInstructions = """
    Elevated (jailbroken root) host access is currently available. In addition to the sandbox tools, the host tools host_exec, system_processes, system_tools and system_daemon are available and should be used for host-level work: host_exec runs commands through the host root shell (uid 0), system_processes lists host processes, system_tools lists available host tools, and system_daemon lists, loads or unloads launchd system daemons. /var/poki/system maps the host system root read/write while elevated. These tools return an explicit unavailable error if elevated access is lost; do not claim host results you did not receive from them. Every host tool call also needs tool_title like the sandbox tools.
    """

    /// The always-available sandbox tools: the four file/shell tools plus the skill and plugin
    /// installers that write into the app's own SkillStore and PluginCenter.
    static let baseSpecs: [ToolSpec] = [shellSpec, fileReadSpec, fileWriteSpec, fileEditSpec,
                                        skillInstallSpec, skillListSpec, skillRemoveSpec,
                                        pluginInstallSpec, pluginListSpec, pluginEnableSpec]
    /// The host tools exposed only while DevicePrivilege reports elevated.
    static let elevatedSpecs: [ToolSpec] = [hostExecSpec, systemProcessesSpec, systemToolsSpec, systemDaemonSpec]
    static let baseToolNames: Set<String> = ["shell_execute", "file_read", "file_write", "file_edit",
                                             "skill_install", "skill_list", "skill_remove",
                                             "plugin_install", "plugin_list", "plugin_enable"]
    static let skillToolNames: Set<String> = ["skill_install", "skill_list", "skill_remove"]
    static let pluginToolNames: Set<String> = ["plugin_install", "plugin_list", "plugin_enable"]
    static let elevatedToolNames: Set<String> = ["host_exec", "system_processes", "system_tools", "system_daemon"]
    /// Active tool catalog: ten basic tools in the basic profile, fourteen while elevated.
    static var specs: [ToolSpec] {
        isElevated ? baseSpecs + elevatedSpecs : baseSpecs
    }
    /// Names of the tools declared right now, in catalog order.
    static var activeToolNames: [String] {
        (isElevated ? baseSpecs + elevatedSpecs : baseSpecs).map(\.name)
    }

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
        description: "Read a UTF-8 text file inside the built-in iSH/Alpine Linux sandbox. Any absolute guest path works (the full guest root filesystem, e.g. /etc/motd, /root/notes.md, /var/poki/workspace/data.txt); /var/poki/workspace, /var/poki/app, /var/poki/files and /var/poki/shared are mapped host buckets and /var/poki/system needs elevated access. path: absolute Linux path. offset: 1-based line number to start reading from (default 1; ignored when direction is tail). lines: maximum number of lines to return (default all lines). max_length: maximum number of characters to return (default 15000). direction: head (default) reads from the start, tail reads from the end. Returns a header with the line range followed by the selected text; truncated output reports next_offset for continuing.",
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
        description: "Write text to a file inside the built-in iSH/Alpine Linux sandbox. Any absolute guest path works (full guest root filesystem); /var/poki/system needs elevated access. Creates the file if it does not exist and overwrites it unless append is true. path: absolute Linux path. content: text to write. append: true appends to an existing file instead of overwriting (default false). create_dirs: true creates missing parent directories first (default false). Prefer file_edit for small changes to existing files. Reports the number of bytes written.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Create Python statistics script"),
            "path": ["type": "string", "description": "Absolute Linux path to write, for example /var/poki/workspace/script.py."],
            "content": ["type": "string", "description": "Text content to write to the file."],
            "append": ["type": "boolean", "description": "Append to the existing file instead of overwriting it (default false)."],
            "create_dirs": ["type": "boolean", "description": "Create missing parent directories before writing (default false)."],
        ], ["tool_title", "path", "content"]))

    private static let fileEditSpec = ToolSpec(
        name: "file_edit",
        description: "Edit an existing UTF-8 text file inside the built-in iSH/Alpine Linux sandbox (any absolute guest path; /var/poki/system needs elevated access) by exact string replacement. Read the file with file_read first. path: absolute Linux path. old_string: exact text to find, including whitespace and indentation; it must match exactly one location unless replace_all is true. new_string: replacement text (may be empty to delete text). replace_all: true replaces every occurrence (default false). Reports how many occurrences were replaced.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Fix typo in Python script"),
            "path": ["type": "string", "description": "Absolute Linux path of the file to edit."],
            "old_string": ["type": "string", "description": "Exact text to replace. Must be non-empty and must match exactly once unless replace_all is true."],
            "new_string": ["type": "string", "description": "Replacement text; use an empty string to delete old_string."],
            "replace_all": ["type": "boolean", "description": "Replace every occurrence of old_string instead of requiring a unique match (default false)."],
        ], ["tool_title", "path", "old_string", "new_string"]))

    private static let skillInstallSpec = ToolSpec(
        name: "skill_install",
        description: "Install or update an instruction skill in the app's own skill library (SkillStore) so it is injected into later Muse and Poki conversations. First write the skill into the shared workspace: either a SKILL.md file (YAML front matter with name and description, then Markdown instructions) at an absolute path such as /var/poki/workspace/my-skill/SKILL.md or /var/poki/workspace/my-skill (the folder's SKILL.md is read), or a JSON file {\"name\", \"description\", \"instructions\"}. Alternatively pass the fields inline with name, description and instructions (instructions may also come from path). Running it again under the same name updates the skill; recorded app skills and owner-locked skills are never replaced. Limits: 64 KB file, name up to 64 characters, description up to 1024 characters, instructions up to 32000 characters. The path must stay inside /var/poki/workspace.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Install skill into app library"),
            "path": ["type": "string", "description": "Absolute Linux path inside /var/poki/workspace to a SKILL.md, a skill JSON file, or a folder containing SKILL.md."],
            "name": ["type": "string", "description": "Skill name; optional override when installing from path, required for an inline install."],
            "description": ["type": "string", "description": "One-line description of what the skill does and when to use it; required for an inline install."],
            "instructions": ["type": "string", "description": "Markdown instructions for an inline install (omit when path is given)."],
        ], ["tool_title"]))

    private static let skillListSpec = ToolSpec(
        name: "skill_list",
        description: "List the skills known to the app's skill library, or show one skill's full instructions. With name: shows that skill's description, origin, character count and instruction text. Without name: lists installed instruction skills (name, description, origin) first, then recorded app skills by name.",
        schema: object([
            "tool_title": toolTitleProperty(example: "List installed app skills"),
            "name": ["type": "string", "description": "Optional skill name to show in detail."],
        ], ["tool_title"]))

    private static let skillRemoveSpec = ToolSpec(
        name: "skill_remove",
        description: "Remove an installed instruction skill from the app's skill library by name. Recorded app skills, owner-locked skills and missing names are refused with a clear error; the skill stops being injected into later conversations.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Remove installed app skill"),
            "name": ["type": "string", "description": "Name of the instruction skill to remove."],
        ], ["tool_title", "name"]))

    private static let pluginInstallSpec = ToolSpec(
        name: "plugin_install",
        description: "Install or update a local plugin from a JSON manifest or ZIP package inside /var/poki/workspace. JSON fields: id (1-64 letters, digits, dots, underscores or hyphens), name, version, description, prompt, skills (names of existing skills) and enabled. A ZIP holds plugin.json or manifest.json at the root or in one top-level folder, optionally a sibling prompt.md. Limits: 256 KB manifest, 4 MB ZIP, prompt up to 16000 characters; the package is validated before anything is written. Installed plugins are stored disabled unless enable: true is passed; an enabled plugin's prompt is injected as low-priority plugin instructions in Muse and Poki tasks. The plugin appears on the app's Plugins page.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Install plugin from workspace"),
            "path": ["type": "string", "description": "Absolute Linux path inside /var/poki/workspace to a plugin .json manifest or .zip package."],
            "enable": ["type": "boolean", "description": "Enable the plugin right after installing it (default false: stored disabled)."],
        ], ["tool_title", "path"]))

    private static let pluginListSpec = ToolSpec(
        name: "plugin_list",
        description: "List the plugins installed in the app's plugin folder with their id, name, version, enabled state, prompt length and referenced skill names.",
        schema: object([
            "tool_title": toolTitleProperty(example: "List installed app plugins"),
        ], ["tool_title"]))

    private static let pluginEnableSpec = ToolSpec(
        name: "plugin_enable",
        description: "Enable or disable an installed plugin by its id. enabled defaults to true; pass false to switch it off. Enabling makes the plugin's prompt active in later Muse and Poki conversations and lets the Plugins page show it as enabled.",
        schema: object([
            "tool_title": toolTitleProperty(example: "Enable installed app plugin"),
            "id": ["type": "string", "description": "Plugin id (the installed plugin's file name without .json)."],
            "enabled": ["type": "boolean", "description": "Desired state (default true); false disables the plugin."],
        ], ["tool_title", "id"]))

    private static let hostExecSpec = ToolSpec(
        name: "host_exec",
        description: "Run a shell command through the jailbroken host root shell (uid 0) via posix_spawn with a timeout. Only available while elevated privileges are active; in the basic profile it returns an explicit unavailable error. stdout and stderr are captured together with exit_code. timeout: seconds before the process is killed (default 60, clamped to 1-600).",
        schema: object([
            "tool_title": toolTitleProperty(example: "Run host command as root"),
            "command": [
                "type": "string",
                "description": "Shell command to execute through the host root shell.",
            ],
            "timeout": [
                "type": "integer",
                "minimum": 1,
                "maximum": maxShellTimeout,
                "description": "Timeout in seconds (default \(defaultShellTimeout), clamped to 1-\(maxShellTimeout)).",
            ],
        ], ["tool_title", "command"]))

    private static let systemProcessesSpec = ToolSpec(
        name: "system_processes",
        description: "List host processes (ps) through the elevated root shell. Only available while elevated privileges are active; returns an explicit unavailable error otherwise.",
        schema: object([
            "tool_title": toolTitleProperty(example: "List host system processes"),
        ], ["tool_title"]))

    private static let systemToolsSpec = ToolSpec(
        name: "system_tools",
        description: "List host system tools available through the elevated root shell (for example sh, ls, ps, curl, ssh, python3). Only available while elevated privileges are active; returns an explicit unavailable error otherwise.",
        schema: object([
            "tool_title": toolTitleProperty(example: "List available host system tools"),
        ], ["tool_title"]))

    private static let systemDaemonSpec = ToolSpec(
        name: "system_daemon",
        description: "Manage host launchd system daemons through the elevated root shell. action: list shows running system daemons; load or unload requires plist_path (absolute path to a launchd plist). Only available while elevated privileges are active; returns an explicit unavailable error otherwise.",
        schema: object([
            "tool_title": toolTitleProperty(example: "List host launchd daemons"),
            "action": ["type": "string", "enum": ["list", "load", "unload"], "description": "Daemon action: list, load or unload."],
            "plist_path": ["type": "string", "description": "Absolute path to the launchd plist; required for load and unload."],
        ], ["tool_title", "action"]))

    // MARK: - Dispatch

    /// True for every Muse sandbox tool name (the basic shell/file/install tools and the four
    /// elevated host tools), whether or not Muse mode is active. Elevated names
    /// are routed here even in the basic profile so perform can return an
    /// explicit unavailable error instead of falling through to phone tools.
    static func handles(_ name: String) -> Bool {
        baseToolNames.contains(name) || elevatedToolNames.contains(name)
    }

    /// Runs one Muse sandbox tool call. Returns nil for names outside this tool group.
    static func perform(name: String, arguments: [String: Any], session: String, activityToken: UUID? = nil,
                        owner: String? = nil) async -> PokiCore.ToolAnswer? {
        switch name {
        case "shell_execute":
            return await runShell(arguments: arguments, session: session, activityToken: activityToken, owner: owner)
        case "file_read":
            return await runFileRead(arguments: arguments, session: session, owner: owner)
        case "file_write":
            return await runFileWrite(arguments: arguments, session: session, owner: owner)
        case "file_edit":
            return await runFileEdit(arguments: arguments, session: session, owner: owner)
        case "skill_install":
            return await runSkillInstall(arguments: arguments, session: session)
        case "skill_list":
            return await runSkillList(arguments: arguments)
        case "skill_remove":
            return await runSkillRemove(arguments: arguments)
        case "plugin_install":
            return await runPluginInstall(arguments: arguments, session: session)
        case "plugin_list":
            return await runPluginList(arguments: arguments)
        case "plugin_enable":
            return await runPluginEnable(arguments: arguments)
        case "host_exec":
            return await runHostExec(arguments: arguments)
        case "system_processes":
            return await runSystemProcesses(arguments: arguments)
        case "system_tools":
            return await runSystemTools(arguments: arguments)
        case "system_daemon":
            return await runSystemDaemon(arguments: arguments)
        default:
            return nil
        }
    }

    // MARK: - Tool handlers

    private static func runShell(arguments: [String: Any], session: String, activityToken: UUID?, owner: String?) async -> PokiCore.ToolAnswer {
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
            owner: owner,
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

    private static func runFileRead(arguments: [String: Any], session: String, owner: String?) async -> PokiCore.ToolAnswer {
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

        let read = await readAnyTextFile(path: path, session: session, owner: owner)
        if let error = read.error { return failure(error) }
        guard let content = read.content else { return failure("Error: could not read \(path).") }
        return success(sliceRead(content, offset: offset, lines: lines, maxLength: maxLength, direction: direction, path: path))
    }

    private static func runFileWrite(arguments: [String: Any], session: String, owner: String?) async -> PokiCore.ToolAnswer {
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
        let written = await writeAnyTextFile(path: path, content: content, append: append, createDirs: createDirs, session: session, owner: owner)
        if let error = written.error { return failure(error) }
        return success("\(append ? "Appended" : "Wrote") \(written.bytes ?? 0) bytes to \(path)")
    }

    private static func runFileEdit(arguments: [String: Any], session: String, owner: String?) async -> PokiCore.ToolAnswer {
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

        let read = await readAnyTextFile(path: path, session: session, owner: owner)
        if let error = read.error { return failure(error) }
        guard let content = read.content else { return failure("Error: could not read \(path) for editing.") }
        let edit = applyEdit(content: content, old: oldString, new: newString, replaceAll: replaceAll, path: path)
        if let error = edit.error { return failure(error) }
        guard let updated = edit.updated else { return failure("Error: edit produced no replacement.") }
        guard updated.utf8.count <= maxTextFileBytes else {
            return failure("Error: edited file would be larger than \(maxTextFileBytes) bytes.")
        }

        let written = await writeAnyTextFile(path: path, content: updated, append: false, createDirs: false, session: session, owner: owner)
        if let error = written.error { return failure(error) }
        let occurrences = edit.count == 1 ? "1 occurrence" : "\(edit.count) occurrences"
        return success("Replaced \(occurrences) in \(path) (\(updated.utf8.count) bytes written)")
    }

    // MARK: - Skill and plugin installers (app library access)

    private static func runSkillInstall(arguments: [String: Any], session: String) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let pathArg = optionalStringArgument(arguments, "path")
        if let error = pathArg.error { return failure(error) }
        let nameArg = optionalStringArgument(arguments, "name")
        if let error = nameArg.error { return failure(error) }
        let descriptionArg = optionalStringArgument(arguments, "description")
        if let error = descriptionArg.error { return failure(error) }
        let instructionsArg = optionalStringArgument(arguments, "instructions")
        if let error = instructionsArg.error { return failure(error) }
        for value in [pathArg.value, nameArg.value, descriptionArg.value, instructionsArg.value].compactMap({ $0 }) where value.contains("\0") {
            return failure("Error: skill arguments must not contain NUL bytes.")
        }

        do {
            let draft: PromptSkillDraft
            if let rawPath = pathArg.value, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let source = skillSource(path: rawPath, session: session)
                if let error = source.error { return failure(error) }
                guard let data = source.data, let fileName = source.fileName else { return failure("Error: could not read \(rawPath).") }
                let parsed = try PromptSkillParser.parse(data: data, fileName: fileName, fallbackName: source.fallbackName, origin: rawPath)
                let name = nonEmpty(nameArg.value) ?? parsed.name
                let description = nonEmpty(descriptionArg.value) ?? parsed.description
                draft = try PromptSkillParser.validate(name: name, description: description, body: parsed.body, origin: rawPath)
            } else {
                guard let name = nonEmpty(nameArg.value) else { return failure("Error: 'name' is required for an inline skill install, or pass path to a SKILL.md or JSON skill file inside \(fileRootGuestPath).") }
                guard let description = nonEmpty(descriptionArg.value) else { return failure("Error: 'description' is required for an inline skill install.") }
                guard let instructions = nonEmpty(instructionsArg.value) else { return failure("Error: 'instructions' is required for an inline skill install (or write a SKILL.md and pass path).") }
                draft = try PromptSkillParser.validate(name: name, description: description, body: instructions, origin: "inline")
            }
            let result = try PromptSkillLibrary.install(draft, in: .shared, by: "muse")
            let state = result.updated ? "Updated" : "Installed"
            return success("\(state) instruction skill \"\(result.skill.name)\" in the app skill library: \(result.skill.description) (\(result.skill.body?.count ?? 0) instruction characters, origin \(result.skill.origin ?? "inline")). It is now injected as low-priority guidance in this and later Muse conversations and appears in Poki's skill library.")
        } catch {
            return failure("Error: \(promptSkillMessage(error))")
        }
    }

    private static func runSkillList(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let nameArg = optionalStringArgument(arguments, "name")
        if let error = nameArg.error { return failure(error) }
        let store = SkillStore.shared
        if let name = nonEmpty(nameArg.value) {
            guard let skill = store.skill(named: name) else { return failure("Error: no skill named '\(name)' is installed.") }
            if skill.isInstructionSkill {
                let body = skill.body ?? ""
                return success("skill: \(skill.name)\nkind: instruction\norigin: \(skill.origin ?? "unknown")\ndescription: \(skill.description)\ninstructions (\(body.count) chars):\n\(body)")
            }
            return success("skill: \(skill.name)\nkind: recorded app skill (\(skill.steps.count) steps, saved in Poki mode)\ndescription: \(skill.description)")
        }
        let all = store.skills.sorted { $0.name.lowercased() < $1.name.lowercased() }
        let instruction = all.filter(\.isInstructionSkill)
        let recorded = all.filter { !$0.isInstructionSkill }
        var lines = ["skills: \(all.count) (\(instruction.count) instruction, \(recorded.count) recorded app skills)"]
        if instruction.isEmpty {
            lines.append("instruction skills: none. Write a SKILL.md into \(fileRootGuestPath) and call skill_install with its path.")
        } else {
            lines.append("instruction skills:")
            for skill in instruction {
                let stale = skill.stale ? " (stale: stopped \(skill.failuresInARow) times in a row)" : ""
                lines.append("- \(skill.name): \(skill.description) [origin \(skill.origin ?? "unknown"), \(skill.body?.count ?? 0) chars]\(stale)")
            }
        }
        if !recorded.isEmpty {
            lines.append("recorded app skills: " + recorded.map(\.name).joined(separator: ", "))
        }
        return success(lines.joined(separator: "\n"))
    }

    private static func runSkillRemove(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let nameArg = requiredString(arguments, "name")
        if let error = nameArg.error { return failure(error) }
        guard let name = nameArg.value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return failure("Error: 'name' must be a non-empty skill name.")
        }
        do {
            let removed = try PromptSkillLibrary.remove(name: name, from: .shared, by: "muse")
            return success("Removed instruction skill \"\(removed)\" from the app skill library. It is no longer injected into later conversations.")
        } catch {
            return failure("Error: \(promptSkillMessage(error))")
        }
    }

    private static func runPluginInstall(arguments: [String: Any], session: String) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let pathArg = requiredString(arguments, "path")
        if let error = pathArg.error { return failure(error) }
        guard let path = pathArg.value, !path.isEmpty else { return failure("Error: 'path' must be a non-empty path.") }
        if path.contains("\0") { return failure("Error: 'path' must not contain NUL bytes.") }
        let enableArg = boolArgument(arguments, "enable", default: false)
        if let error = enableArg.error { return failure(error) }
        let enable = enableArg.value ?? false
        let source = pluginSource(path: path, session: session)
        if let error = source.error { return failure(error) }
        guard let data = source.data, let fileName = source.fileName else { return failure("Error: could not read \(path).") }
        do {
            let outcome = try await MainActor.run {
                try PluginMuseInstall.install(data: data, fileName: fileName, enable: enable, center: .shared)
            }
            let summary = await MainActor.run { PluginMuseInstall.describe(outcome) }
            return success(summary)
        } catch {
            return failure("Error: \(pluginMessage(error))")
        }
    }

    private static func runPluginList(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let lines = await MainActor.run { () -> [String] in
            let center = PluginCenter.shared
            var out = ["plugins: \(center.plugins.count) (\(center.enabledPlugins.count) enabled)"]
            if center.plugins.isEmpty {
                out.append("none. Write a plugin JSON (id, name, version, description, prompt, skills) or ZIP into \(fileRootGuestPath) and call plugin_install with its path.")
            } else {
                out += center.plugins.map { PluginMuseInstall.describe($0) }
            }
            if !center.loadIssues.isEmpty { out.append("skipped files: " + center.loadIssues.joined(separator: "; ")) }
            return out
        }
        return success(lines.joined(separator: "\n"))
    }

    private static func runPluginEnable(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        let idArg = requiredString(arguments, "id")
        if let error = idArg.error { return failure(error) }
        guard let id = idArg.value, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return failure("Error: 'id' must be a non-empty plugin id.")
        }
        let enabledArg = boolArgument(arguments, "enabled", default: true)
        if let error = enabledArg.error { return failure(error) }
        let enabled = enabledArg.value ?? true
        do {
            let manifest = try await MainActor.run {
                try PluginMuseInstall.setEnabled(enabled, id: id, center: .shared)
            }
            let note = enabled
                ? "Its prompt is now active as low-priority plugin instructions; skills it references resolve in the shared SkillStore."
                : "Its prompt is no longer injected; other plugins are unchanged."
            return success("\(enabled ? "Enabled" : "Disabled") plugin \"\(manifest.id)\" (\(manifest.name), v\(manifest.version)). \(note)")
        } catch {
            return failure("Error: \(pluginMessage(error))")
        }
    }

    // MARK: - Workspace sources for installers

    /// Reads an install input from the shared workspace only, following symlinks within the
    /// workspace. A skill install may name a folder, whose SKILL.md is read.
    private static func workspaceSource(path: String, session: String, allowDirectory: Bool, maxBytes: Int) -> (data: Data?, fileName: String?, fallbackName: String?, error: String?) {
        let check = validatedPath(path)
        if let error = check.error { return (nil, nil, nil, error) }
        guard let path = check.path else { return (nil, nil, nil, "Error: 'path' is required.") }
        guard !path.split(separator: "/", omittingEmptySubsequences: true).contains("..") else {
            return (nil, nil, nil, "Error: 'path' must not contain '..' components.")
        }
        let root = fileRootGuestPath
        guard path == root || path.hasPrefix(root + "/") else {
            return (nil, nil, nil, "Error: install paths must be inside \(root) (got \(path)).")
        }
        let router = PokiFsRouter.shared
        router.prepareDirectories(for: session)
        guard let rootURL = router.hostURL(forGuest: root, session: session),
              let url = router.hostURL(forGuest: path, session: session) else {
            return (nil, nil, nil, "Error: could not map \(path) into the sandbox workspace.")
        }
        let fm = FileManager.default
        let rootPath = rootURL.resolvingSymlinksInPath().path
        let resolved = url.resolvingSymlinksInPath()
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard resolved.path == rootPath || resolved.path.hasPrefix(rootPrefix) else {
            return (nil, nil, nil, "Error: \(path) escapes the sandbox workspace.")
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else {
            return (nil, nil, nil, "Error: file not found: \(path)")
        }
        var fileURL = resolved
        var fileName = resolved.lastPathComponent
        var fallbackName: String?
        if isDirectory.boolValue {
            guard allowDirectory else {
                return (nil, nil, nil, "Error: \(path) is a directory; pass the plugin .json or .zip file itself.")
            }
            fallbackName = resolved.lastPathComponent
            fileURL = resolved.appendingPathComponent("SKILL.md")
            fileName = "SKILL.md"
            var innerIsDirectory: ObjCBool = false
            guard fm.fileExists(atPath: fileURL.path, isDirectory: &innerIsDirectory), !innerIsDirectory.boolValue else {
                return (nil, nil, nil, "Error: \(path) has no SKILL.md file to install.")
            }
        } else if fileName.lowercased() == "skill.md" {
            fallbackName = resolved.deletingLastPathComponent().lastPathComponent
        }
        do {
            let attrs = try fm.attributesOfItem(atPath: fileURL.path)
            if let size = attrs[.size] as? NSNumber, size.intValue > maxBytes {
                return (nil, nil, nil, "Error: \(path) is larger than the \(maxBytes / 1024) KB limit for this installer.")
            }
            let data = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            guard data.count <= maxBytes else {
                return (nil, nil, nil, "Error: \(path) is larger than the \(maxBytes / 1024) KB limit for this installer.")
            }
            return (data, fileName, fallbackName, nil)
        } catch {
            return (nil, nil, nil, "Error: could not read \(path): \(error.localizedDescription)")
        }
    }

    private static func skillSource(path: String, session: String) -> (data: Data?, fileName: String?, fallbackName: String?, error: String?) {
        workspaceSource(path: path, session: session, allowDirectory: true, maxBytes: PromptSkillLimits.fileBytes)
    }

    private static func pluginSource(path: String, session: String) -> (data: Data?, fileName: String?, fallbackName: String?, error: String?) {
        workspaceSource(path: path, session: session, allowDirectory: false, maxBytes: PluginLimits.archiveBytes)
    }

    private static func promptSkillMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription { return description }
        return error.localizedDescription
    }

    private static func pluginMessage(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription { return description }
        return error.localizedDescription
    }

    // MARK: - Guest file access beyond the host-mapped buckets

    /// Where a file tool reads or writes: a host-mapped bucket, the guest filesystem through the
    /// sandbox shell, or a path rejected before any process starts.
    enum MuseFileRoute: Equatable {
        case host
        case guest
        case rejected(String)
    }

    /// Classifies a file-tool path. Parent traversal is always refused. /var/poki/system is only
    /// reachable through its host mapping while elevated; in the basic profile the bucket name is
    /// reserved, not silently treated as a fakefs path. Every other guest path (for example
    /// /etc, /root, /usr) is served by the guest filesystem through the sandbox shell.
    static func fileRoute(for path: String) -> MuseFileRoute {
        guard !path.split(separator: "/", omittingEmptySubsequences: true).contains("..") else {
            return .rejected("Error: 'path' must not contain '..' components.")
        }
        let roots = allowedFileRoots
        if roots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return .host }
        if path == "/var/poki/system" || path.hasPrefix("/var/poki/system/") {
            return .rejected("Error: /var/poki/system is only mapped while the elevated host profile is active. File tools access \(roots.joined(separator: ", ")) directly and other Linux guest paths through the sandbox shell.")
        }
        return .guest
    }

    private static func readAnyTextFile(path: String, session: String, owner: String?) async -> (content: String?, error: String?) {
        switch fileRoute(for: path) {
        case .rejected(let error):
            return (nil, error)
        case .host:
            return readTextFile(path: path, session: session)
        case .guest:
            return await readGuestTextFile(path: path, session: session, owner: owner)
        }
    }

    private static func writeAnyTextFile(path: String, content: String, append: Bool, createDirs: Bool, session: String, owner: String?) async -> (bytes: Int?, error: String?) {
        switch fileRoute(for: path) {
        case .rejected(let error):
            return (nil, error)
        case .host:
            return writeTextFile(path: path, content: content, append: append, createDirs: createDirs, session: session)
        case .guest:
            return await writeGuestTextFile(path: path, content: content, append: append, createDirs: createDirs, session: session, owner: owner)
        }
    }

    private static func readGuestTextFile(path: String, session: String, owner: String?) async -> (content: String?, error: String?) {
        let quoted = shellQuote(path)
        let command = "if [ ! -f \(quoted) ]; then if [ -d \(quoted) ]; then echo 'poki: is a directory' >&2; exit 46; fi; exit 44; fi; sz=$(wc -c < \(quoted) 2>/dev/null || echo 0); [ \"$sz\" -le \(maxTextFileBytes) ] || exit 45; cat -- \(quoted)"
        let result = await LinuxSandbox.shared.run(session: session, command: command, timeout: 60, outputLimit: maxTextFileBytes + 1024, owner: owner)
        switch result.exitCode {
        case 44:
            return (nil, "Error: file not found: \(path)")
        case 45:
            return (nil, "Error: \(path) is larger than \(maxTextFileBytes) bytes; use shell_execute with head or sed for very large files.")
        case 46:
            return (nil, "Error: \(path) is a directory.")
        case 0:
            break
        default:
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return (nil, "Error: could not read \(path) from the Linux sandbox\(detail.isEmpty ? "." : ": \(detail)")")
        }
        if result.output.contains("\0") {
            return (nil, "Error: \(path) looks like a binary file; file_read supports UTF-8 text only.")
        }
        return (result.output, nil)
    }

    private static func writeGuestTextFile(path: String, content: String, append: Bool, createDirs: Bool, session: String, owner: String?) async -> (bytes: Int?, error: String?) {
        let quoted = shellQuote(path)
        let encoded = Data(content.utf8).base64EncodedString()
        var command = ""
        if createDirs {
            let parent = (path as NSString).deletingLastPathComponent
            if !parent.isEmpty, parent != "/" {
                command += "mkdir -p -- \(shellQuote(parent)) && "
            }
        }
        command += "printf '%s' \(shellQuote(encoded)) | base64 -d \(append ? ">>" : ">") \(quoted)"
        let result = await LinuxSandbox.shared.run(session: session, command: command, timeout: 120, owner: owner)
        guard result.exitCode == 0, !result.timedOut else {
            let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return (nil, "Error: could not write \(path) in the Linux sandbox\(detail.isEmpty ? "." : ": \(detail)")")
        }
        return (content.utf8.count, nil)
    }

    // MARK: - Elevated host tools (only while DevicePrivilege reports elevated)

    /// Error text for an elevated tool called while the basic profile is active.
    private static func elevatedUnavailable(_ tool: String) -> PokiCore.ToolAnswer {
        let snapshot = DevicePrivilege.shared.snapshot
        if let reason = snapshot.fallbackReason {
            return failure("Error: \(tool) is unavailable: \(reason) (basic profile active).")
        }
        return failure("Error: \(tool) is unavailable: requires the elevated jailbroken profile (basic profile active).")
    }

    private static func runHostExec(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        guard DevicePrivilege.shared.snapshot.mode == .elevated else { return elevatedUnavailable("host_exec") }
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
        let outcome = await DevicePrivilege.shared.runRootCommand(command, timeout: TimeInterval(timeout))
        guard outcome.supported else {
            return failure("Error: host_exec unavailable: \(outcome.reason ?? "elevated root command is unavailable")")
        }
        var output = outcome.output
        if outcome.exitCode != 0 && !outcome.timedOut {
            output += (output.isEmpty || output.hasSuffix("\n") ? "" : "\n") + "(exit code: \(outcome.exitCode))"
        }
        if outcome.timedOut {
            output += (output.isEmpty || output.hasSuffix("\n") ? "" : "\n") + "(command timed out after \(timeout)s)"
        }
        let text = "exit_code: \(outcome.exitCode)\n\(output.isEmpty ? "(command completed with no output)" : output)"
        return PokiCore.ToolAnswer(text: text, jpeg: nil, isError: outcome.timedOut || outcome.exitCode == -1)
    }

    private static func runSystemProcesses(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        guard DevicePrivilege.shared.snapshot.mode == .elevated else { return elevatedUnavailable("system_processes") }
        let outcome = await DevicePrivilege.shared.systemProcessList()
        guard outcome.supported else {
            return failure("Error: system_processes unavailable: \(outcome.reason ?? "system process list is unavailable")")
        }
        return success(outcome.output)
    }

    private static func runSystemTools(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        guard DevicePrivilege.shared.snapshot.mode == .elevated else { return elevatedUnavailable("system_tools") }
        let outcome = await DevicePrivilege.shared.systemTools()
        guard outcome.supported else {
            return failure("Error: system_tools unavailable: \(outcome.reason ?? "system tools are unavailable")")
        }
        return success("system tools:\n" + outcome.tools.joined(separator: "\n"))
    }

    private static func runSystemDaemon(arguments: [String: Any]) async -> PokiCore.ToolAnswer {
        if Task.isCancelled { return failure("Error: Task cancelled.") }
        guard DevicePrivilege.shared.snapshot.mode == .elevated else { return elevatedUnavailable("system_daemon") }
        let actionArg = requiredString(arguments, "action")
        if let error = actionArg.error { return failure(error) }
        let rawAction = (actionArg.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let action = DevicePrivilege.LaunchDaemonAction(rawValue: rawAction) else {
            return failure("Error: 'action' must be 'list', 'load' or 'unload'.")
        }
        var plistPath: String?
        if action != .list {
            let pathArg = requiredString(arguments, "plist_path")
            if let error = pathArg.error { return failure(error) }
            guard let rawPath = pathArg.value, rawPath.hasPrefix("/"), !rawPath.contains("\0") else {
                return failure("Error: 'plist_path' must be an absolute path for \(rawAction).")
            }
            plistPath = rawPath
        }
        let outcome = await DevicePrivilege.shared.launchDaemon(action, plistPath: plistPath)
        guard outcome.supported else {
            return failure("Error: system_daemon unavailable: \(outcome.reason ?? "launch daemon access is unavailable")")
        }
        let text = outcome.output.trimmingCharacters(in: .whitespacesAndNewlines)
        if outcome.timedOut || outcome.exitCode == -1 {
            return failure(text.isEmpty ? "Error: system_daemon timed out." : "Error: system_daemon timed out.\n\(text)")
        }
        return success(text.isEmpty ? "(command completed with no output)" : outcome.output)
    }

    // MARK: - Host-side text file access

    /// Maps an absolute guest path under one of the allowed sandbox roots to its host file URL
    /// and rejects traversal, symlink escapes and paths outside the allowed roots.
    private static func fileURL(for path: String, session: String) -> (url: URL?, error: String?) {
        guard !path.split(separator: "/", omittingEmptySubsequences: true).contains("..") else {
            return (nil, "Error: 'path' must not contain '..' components.")
        }
        let roots = allowedFileRoots
        guard let guestRoot = roots.first(where: { path == $0 || path.hasPrefix($0 + "/") }) else {
            return (nil, "Error: file tools only access \(roots.joined(separator: ", ")). Use shell_execute for other Linux paths.")
        }
        let router = PokiFsRouter.shared
        router.prepareDirectories(for: session)
        guard let root = router.hostURL(forGuest: guestRoot, session: session),
              let url = router.hostURL(forGuest: path, session: session) else {
            return (nil, "Error: could not map \(path) into the sandbox file roots.")
        }
        let fm = FileManager.default
        let rootPath = root.resolvingSymlinksInPath().path
        let exists = fm.fileExists(atPath: url.path)
        let checked = exists ? url.resolvingSymlinksInPath().path : url.deletingLastPathComponent().resolvingSymlinksInPath().path
        // The elevated /var/poki/system bucket maps to host root "/": its prefix is "/" itself,
        // never "//" (which would make every system path look like an escape).
        let rootPrefix = rootPath == "/" ? "/" : rootPath + "/"
        let inside = checked == rootPath || checked.hasPrefix(rootPrefix)
        guard inside else { return (nil, "Error: \(path) escapes the sandbox file roots.") }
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
        guard !allowedFileRoots.contains(path) else { return (nil, "Error: \(path) is a directory.") }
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

    private static func optionalStringArgument(_ args: [String: Any], _ key: String) -> (present: Bool, value: String?, error: String?) {
        guard let raw = args[key], !(raw is NSNull) else { return (false, nil, nil) }
        guard let value = raw as? String else { return (true, nil, "Error: '\(key)' must be a string.") }
        return (true, value, nil)
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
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
