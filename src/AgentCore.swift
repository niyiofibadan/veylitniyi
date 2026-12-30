// AI mode, the part with no windows in it: where a prompt goes, what it's made of, what the agents
// are doing, and how Claude Code is told to report here.
//
// Only Foundation, so all of it can be tested without a screen. Agents.swift connects it to the app.

import Foundation

// MARK: - Where a prompt can go

enum AgentTarget: String, CaseIterable, Identifiable, Sendable {
    case claude, claudeCode, chatgpt, grok
    var id: String { rawValue }
    var title: String {
        switch self {
        case .claude: return "Claude"
        case .claudeCode: return "Claude Code"
        case .chatgpt: return "ChatGPT"
        case .grok: return "Grok"
        }
    }
    static let claudeApp = "com.anthropic.claudefordesktop"
    /// ChatGPT and Codex are one app now. The older ChatGPT, "Classic", doesn't know codex:// links.
    static let codexApp = "com.openai.codex"
    var bundleIDs: [String] {
        switch self {
        case .claude, .claudeCode: return [Self.claudeApp]
        case .chatgpt: return [Self.codexApp, "com.openai.chat"]
        case .grok: return []        // Grok Build shares Cursor's identifier, so it's found by name instead
        }
    }
    var appNames: [String] {
        switch self {
        case .claude, .claudeCode: return ["Claude"]
        case .chatgpt: return ["ChatGPT", "Codex"]
        case .grok: return ["Grok Build", "Grok"]
        }
    }
    var website: URL {
        switch self {
        case .claude: return URL(string: "https://claude.ai/new")!
        case .claudeCode: return URL(string: "https://claude.ai/code")!
        case .chatgpt: return URL(string: "https://chatgpt.com/")!
        case .grok: return URL(string: "https://grok.com/")!
        }
    }
    /// Agents on this Mac can open a file by its path. A plain chat can't.
    func readsFiles(app bundleID: String?) -> Bool {
        switch self {
        case .claude: return false
        case .claudeCode: return bundleID == Self.claudeApp
        case .chatgpt: return bundleID == Self.codexApp
        case .grok: return Self.isGrokBuild(bundleID)
        }
    }
    static func isGrokBuild(_ bundleID: String?) -> Bool { bundleID?.hasPrefix("com.todesktop.") == true }

    /// A link that opens the app with the prompt already typed. None of them send it: the person does.
    /// Nil when the app has no such link, or the prompt is too long for one.
    func link(prompt: String, app bundleID: String?) -> URL? {
        let base: String, limit: Int
        switch self {
        case .claude where bundleID == Self.claudeApp: base = "claude://claude.ai/new?q="; limit = 14_000
        case .claudeCode where bundleID == Self.claudeApp: base = "claude://code/new?q="; limit = 14_000
        case .chatgpt where bundleID == Self.codexApp: base = "codex://new?prompt="; limit = 8_000
        case .grok where Self.isGrokBuild(bundleID): base = "cursor://anysphere.cursor-deeplink/prompt?text="; limit = 8_000
        default: return nil
        }
        guard !prompt.isEmpty, let text = prompt.addingPercentEncoding(withAllowedCharacters: Self.plain), text.count <= limit else { return nil }
        return URL(string: base + text)
    }
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}

// MARK: - What a prompt is made of

struct AgentContext: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable { case text, link, file }
    var id = UUID()
    var kind: Kind
    var title: String
    /// The words themselves, the address, or the file's path.
    var value: String
}

struct AgentHandoff: Equatable, Sendable {
    var text: String
    /// Files the words can't carry, to drag in by hand.
    var leftovers: [String]
}

enum AgentPrompt {
    static let largestFile = 60_000

    static func compose(_ prompt: String, _ contexts: [AgentContext], readsFiles: Bool, read: (String) -> String? = AgentPrompt.words(in:)) -> AgentHandoff {
        var parts: [String] = [], paths: [String] = [], leftovers: [String] = []
        let ask = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ask.isEmpty { parts.append(ask) }
        for c in contexts {
            switch c.kind {
            case .link: parts.append("Link: \(c.value)")
            case .text: parts.append("Copied text:\n" + fenced(c.value))
            case .file:
                let name = (c.value as NSString).lastPathComponent
                if readsFiles { paths.append(c.value) }
                else if let words = read(c.value) { parts.append("File \(name):\n" + fenced(words)) }
                else { leftovers.append(c.value) }
            }
        }
        if !paths.isEmpty { parts.append("Files on this Mac:\n" + paths.map { "- \($0)" }.joined(separator: "\n")) }
        if !leftovers.isEmpty { parts.append("I'm attaching: " + leftovers.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")) }
        return AgentHandoff(text: parts.joined(separator: "\n\n"), leftovers: leftovers)
    }

    /// A fence longer than any inside, so what's quoted can't end the quote.
    static func fenced(_ s: String) -> String {
        var longest = 0, run = 0
        for c in s { run = c == "`" ? run + 1 : 0; longest = max(longest, run) }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\n\(s)\n\(fence)"
    }

    /// The file's words, if it's a small text file.
    static func words(in path: String) -> String? {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? .max
        guard size > 0, size <= largestFile, let data = FileManager.default.contents(atPath: path), !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - What the agents say

enum AgentSource: String, Sendable {
    case claude, grok
    var title: String { self == .claude ? "Claude" : "Grok" }
}

/// One report from an agent's hook.
struct AgentEvent {
    var name: String
    var session: String
    var source: AgentSource = .claude
    /// The app the agent runs in: Claude, a terminal, an editor.
    var app: String?
    var folder = ""
    var prompt: String?
    var message: String?
    var notice: String?
    var tool: String?
    var input: [String: Any] = [:]

    init?(_ data: Data, app: String? = nil) {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = j["hook_event_name"] as? String, let session = j["session_id"] as? String, !session.isEmpty else { return nil }
        self.name = name; self.session = session; self.app = app?.isEmpty == false ? app : nil
        // Grok also runs the hooks it finds in Claude Code's settings.
        if (j["transcript_path"] as? String)?.contains("/.grok/") == true || AgentTarget.isGrokBuild(app) { source = .grok }
        folder = j["cwd"] as? String ?? ""
        prompt = j["prompt"] as? String
        message = j["last_assistant_message"] as? String ?? j["message"] as? String
        notice = j["notification_type"] as? String
        tool = j["tool_name"] as? String
        input = j["tool_input"] as? [String: Any] ?? [:]
    }

    var project: String { folder.isEmpty ? source.title : (folder as NSString).lastPathComponent }
    /// These need an answer in words, which a yes or no can't give.
    var isQuestion: Bool { tool == "AskUserQuestion" || tool == "ExitPlanMode" }
}

/// What a tool is about to do, in full. Nothing is left out or shortened: this is what a yes is given to.
enum AgentAsk {
    static func title(tool: String) -> String {
        switch tool {
        case "Bash": return "Run a command"
        case "Write": return "Write a file"
        case "Edit", "MultiEdit", "NotebookEdit": return "Edit a file"
        case "WebFetch": return "Open a web page"
        default: return "Use \(visible(tool))"
        }
    }
    static func detail(_ input: [String: Any]) -> String {
        let first = ["command", "file_path", "notebook_path", "url", "path"]
        let keys = first.filter { input[$0] != nil } + input.keys.filter { !first.contains($0) }.sorted()
        return visible(keys.map { key in
            let value = text(input[key]!)
            return key == "command" ? value : value.contains("\n") ? "\(key):\n\(value)" : "\(key): \(value)"
        }.joined(separator: "\n"))
    }
    private static func text(_ v: Any) -> String {
        if let s = v as? String { return s }
        if JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) { return String(decoding: d, as: UTF8.self) }
        if let d = try? JSONSerialization.data(withJSONObject: [v]) { return String(String(decoding: d, as: UTF8.self).dropFirst().dropLast()) }
        return "\(v)"
    }
    /// Characters that hide or reorder text are spelled out, so a command can't look like another one.
    static func visible(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control where u != "\n" && u != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                out.append(contentsOf: "⟨U+\(String(u.value, radix: 16, uppercase: true))⟩".unicodeScalars)
            default: out.append(u)
            }
        }
        return String(out)
    }
}

enum AgentDecision {
    case allow, deny
    var json: String {
        switch self {
        case .allow: return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        case .deny: return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"The user said no to this. Ask them how they'd like to go on."}}}"#
        }
    }
}

// MARK: - What the agents are doing

struct AgentSession: Identifiable, Equatable {
    enum State: Equatable { case ready, working, needsYou, done }
    let id: String
    var source: AgentSource
    var app: String?
    var project: String
    var title: String
    var state: State
    var detail = ""
    var updated: Date
}

/// Every session heard from, and what each report changes.
struct AgentBoard {
    enum News: Equatable { case needsYou(AgentSession), finished(AgentSession) }
    private(set) var sessions: [AgentSession] = []

    /// Those that need you, then the busy ones, then the rest. Newest first in each.
    var ordered: [AgentSession] {
        func rank(_ s: AgentSession) -> Int { s.state == .needsYou ? 0 : s.state == .working ? 1 : 2 }
        return sessions.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.updated > $1.updated }
    }
    var needing: Int { sessions.filter { $0.state == .needsYou }.count }
    var working: Int { sessions.filter { $0.state == .working }.count }

    /// `waiting`: a question from this session is still open here.
    @discardableResult
    mutating func apply(_ e: AgentEvent, waiting: Bool = false, now: Date = Date()) -> News? {
        if e.name == "SessionEnd" { sessions.removeAll { $0.id == e.session }; return nil }
        var s = sessions.first { $0.id == e.session } ?? AgentSession(id: e.session, source: e.source, app: e.app, project: e.project, title: e.project, state: .ready, updated: now)
        let was = s.state
        s.updated = now; s.app = e.app ?? s.app
        if !e.folder.isEmpty { s.project = e.project }
        switch e.name {
        case "UserPromptSubmit":
            s.state = .working; s.detail = ""
            if let line = Self.line(e.prompt) { s.title = line }
        case "PostToolUse":
            if waiting { s.state = .needsYou } else if s.state != .done { s.state = .working; s.detail = "" }     // a late report doesn't restart what finished
        case "PermissionRequest":
            s.state = .needsYou
            s.detail = e.isQuestion ? "Has a question for you" : AgentAsk.title(tool: e.tool ?? "a tool")
        case "Notification":
            // "Still waiting for your next message" isn't asking for anything.
            let asks = ["permission_prompt", "elicitation_dialog"].contains(e.notice ?? "") || (e.notice == nil && e.message?.lowercased().contains("permission") == true)
            if asks { s.state = .needsYou; if was != .needsYou { s.detail = Self.line(e.message) ?? "Needs your answer" } }
        case "Stop":
            s.state = .done; s.detail = Self.line(e.message) ?? "Finished"
        default: break
        }
        sessions.removeAll { $0.id == s.id }
        sessions.append(s)
        if sessions.count > 30, let oldest = ordered.last { sessions.removeAll { $0.id == oldest.id } }
        if s.state == .needsYou, was != .needsYou { return .needsYou(s) }
        if s.state == .done, was != .done { return .finished(s) }
        return nil
    }

    /// Answered here: it carries on.
    mutating func answered(_ id: String) {
        guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
        sessions[i].state = .working; sessions[i].detail = ""
    }
    mutating func forget(_ id: String) { sessions.removeAll { $0.id == id } }

    /// An agent that crashed never says goodbye.
    mutating func expire(now: Date = Date()) {
        sessions.removeAll { now.timeIntervalSince($0.updated) > ($0.state == .working || $0.state == .needsYou ? 4 : 1) * 3600 }
    }

    static func line(_ s: String?) -> String? {
        let l = s?.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return l.isEmpty ? nil : String(l.prefix(120))
    }
}

// MARK: - Connecting Claude Code

/// Adds this app's hooks to Claude Code's settings, and takes them out again, leaving everything else alone.
enum AgentHooks {
    static let folderName = ".veylitniyi"
    static let mark = "/\(folderName)/hook.sh"
    /// How long a question waits here before Claude goes on asking in its own window.
    static let wait = 120

    /// Reads the report on stdin and passes it on. It never fails and never says anything, so with the app
    /// closed or deleted Claude Code carries on as if it weren't there.
    static let script = """
    #!/bin/sh
    # Tells Veylit Niyi what this agent is doing. Added from Settings > AI & Agents.
    s="$HOME/\(folderName)/agent.sock"
    [ -S "$s" ] || exit 0
    curl -sf --max-time "${1:-2}" --unix-socket "$s" -H "X-App: ${__CFBundleIdentifier:-}" -H "Content-Type: application/json" -H "Expect:" --data-binary @- http://localhost/hook 2>/dev/null
    exit 0

    """

    enum Problem: Error, Equatable { case unreadable }

    private static func events(approvals: Bool) -> [(name: String, seconds: Int)] {
        [("SessionStart", 2), ("UserPromptSubmit", 2), ("PostToolUse", 2), ("Notification", 2), ("Stop", 2), ("SessionEnd", 1)] + (approvals ? [("PermissionRequest", wait)] : [])
    }

    static func adding(to settings: [String: Any], approvals: Bool) throws -> [String: Any] {
        var out = try removing(from: settings)
        var hooks = out["hooks"] as? [String: Any] ?? [:]
        for e in events(approvals: approvals) {
            let command = "[ -x \"$HOME\(mark)\" ] && \"$HOME\(mark)\" \(e.seconds) || true"
            hooks[e.name] = (hooks[e.name] as? [Any] ?? []) + [["hooks": [["type": "command", "command": command, "timeout": e.seconds + 5] as [String: Any]]] as [String: Any]]
        }
        out["hooks"] = hooks
        return out
    }

    static func removing(from settings: [String: Any]) throws -> [String: Any] {
        guard let raw = settings["hooks"] else { return settings }
        guard var hooks = raw as? [String: Any] else { throw Problem.unreadable }
        for (name, value) in hooks {
            guard let groups = value as? [Any] else { throw Problem.unreadable }
            let kept: [Any] = groups.compactMap { group in
                guard var g = group as? [String: Any], let list = g["hooks"] as? [Any] else { return group }
                let rest = list.filter { !isOurs($0) }
                if rest.count == list.count { return group }
                g["hooks"] = rest
                return rest.isEmpty ? nil : g
            }
            hooks[name] = kept.isEmpty && !groups.isEmpty ? nil : kept
        }
        var out = settings
        out["hooks"] = hooks.isEmpty ? nil : hooks
        return out
    }

    private static func isOurs(_ hook: Any) -> Bool { ((hook as? [String: Any])?["command"] as? String)?.contains(mark) == true }

    static func installed(in settings: [String: Any]) -> Bool {
        (settings["hooks"] as? [String: Any])?.values.contains { ($0 as? [Any])?.contains { (($0 as? [String: Any])?["hooks"] as? [Any])?.contains(where: isOurs) == true } == true } == true
    }

    // MARK: files

    static func read(_ file: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try Data(contentsOf: file)
        if data.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return [:] }
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Problem.unreadable }
        return j
    }

    /// Changes the settings file, keeping a copy of how it was. A file that can't be read is never touched.
    static func change(_ file: URL, _ edit: ([String: Any]) throws -> [String: Any]) throws {
        let file = file.resolvingSymlinksInPath(), fm = FileManager.default
        let next = try edit(try read(file))
        let data = try JSONSerialization.data(withJSONObject: next, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var mode: Any = 0o600
        if fm.fileExists(atPath: file.path) {
            mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] ?? mode
            let copy = file.appendingPathExtension("before-veylitniyi")
            if fm.fileExists(atPath: copy.path) { try fm.removeItem(at: copy) }
            try fm.copyItem(at: file, to: copy)
        }
        try data.write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }

    static func writeScript(in folder: URL) throws {
        let file = folder.appendingPathComponent("hook.sh")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try Data(script.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
}
