// AI mode without a screen: what a prompt is made of, what each report changes, the hooks added to
// Claude Code's settings, and the real script talking to the real socket.

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
nonisolated(unsafe) var failures = 0
func check(_ ok: Bool, _ what: String) { print(ok ? "  ok  \(what)" : "FAIL  \(what)"); if !ok { failures += 1 } }

print("Prompts")
do {
    let tricky = "a ``` b"
    let items = [AgentContext(kind: .text, title: "t", value: tricky), AgentContext(kind: .link, title: "l", value: "https://example.com/a?b=c"),
                 AgentContext(kind: .file, title: "notes", value: "/x/notes.txt"), AgentContext(kind: .file, title: "photo", value: "/x/photo.png")]
    let chat = AgentPrompt.compose("  Sum this up \n", items, readsFiles: false) { $0.hasSuffix("txt") ? "words" : nil }
    check(chat.text.hasPrefix("Sum this up\n\n"), "the question comes first")
    check(chat.text.contains("````\na ``` b\n````"), "quoted text can't end its own quote")
    check(chat.text.contains("File notes.txt:\n```\nwords\n```") && chat.leftovers == ["/x/photo.png"], "a chat gets a text file's words, and a picture is left to drag in")
    let agent = AgentPrompt.compose("Go", items, readsFiles: true) { _ in "words" }
    check(agent.text.contains("- /x/notes.txt\n- /x/photo.png") && agent.leftovers.isEmpty, "an agent on this Mac gets paths")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data([1, 0, 2]).write(to: dir.appendingPathComponent("bin")); try Data("hé".utf8).write(to: dir.appendingPathComponent("txt"))
    try Data(repeating: 65, count: AgentPrompt.largestFile + 1).write(to: dir.appendingPathComponent("big"))
    check(AgentPrompt.words(in: dir.path + "/txt") == "hé" && AgentPrompt.words(in: dir.path + "/bin") == nil && AgentPrompt.words(in: dir.path + "/big") == nil && AgentPrompt.words(in: dir.path) == nil, "only small text files are read")
    try? FileManager.default.removeItem(at: dir)
}

print("Links")
do {
    let p = "a&b=c #1\n100% é+"
    for (t, app) in [(AgentTarget.claude, AgentTarget.claudeApp), (.claudeCode, AgentTarget.claudeApp), (.chatgpt, AgentTarget.codexApp), (.grok, "com.todesktop.x")] {
        let u = t.link(prompt: p, app: app)
        let q = u.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        check(q?.count == 1 && q?.first?.value == p, "\(t.title) gets the prompt exactly, and nothing else")
        check(t.link(prompt: p, app: "other.app") == nil && t.link(prompt: String(repeating: "x", count: 20_000), app: app) == nil, "\(t.title): no link for an app without one, or for a very long prompt")
    }
}

func event(_ name: String, _ more: [String: Any] = [:], id: String = "s1", app: String? = nil) -> AgentEvent {
    var j: [String: Any] = ["hook_event_name": name, "session_id": id, "cwd": "/Users/me/shop"]
    j.merge(more) { $1 }
    return AgentEvent(try! JSONSerialization.data(withJSONObject: j), app: app)!
}

print("Sessions")
do {
    var b = AgentBoard(); let t0 = Date()
    check(b.apply(event("SessionStart"), now: t0) == nil && b.sessions.first?.project == "shop", "a session appears")
    b.apply(event("UserPromptSubmit", ["prompt": "Fix the cart\nplease"]), now: t0)
    check(b.working == 1 && b.sessions[0].title == "Fix the cart", "it's working, named after what you asked")
    let asked = b.apply(event("PermissionRequest", ["tool_name": "Bash", "tool_input": ["command": "ls"]]), now: t0)
    check({ if case .needsYou? = asked { return true }; return false }() && b.needing == 1, "it needs you")
    check(b.apply(event("Notification", ["notification_type": "permission_prompt", "message": "Claude needs your permission"]), now: t0) == nil, "and says so once")
    b.apply(event("PostToolUse", ["tool_name": "Read"]), waiting: true, now: t0); check(b.needing == 1, "another tool finishing doesn't hide the question")
    b.answered("s1"); check(b.working == 1, "answered, it carries on")
    let done = b.apply(event("Stop", ["last_assistant_message": "All fixed.\nMore"]), now: t0)
    check({ if case .finished(let s)? = done { return s.detail == "All fixed." }; return false }(), "finished, with its last words")
    b.apply(event("Notification", ["notification_type": "idle_prompt", "message": "Claude is waiting for your input"]), now: t0)
    b.apply(event("PostToolUse"), now: t0)
    check(b.sessions[0].state == .done, "waiting for your next message isn't needing you, and late reports don't restart it")
    b.apply(event("UserPromptSubmit", ["prompt": "x"], id: "s2"), now: t0.addingTimeInterval(5))
    b.apply(event("PermissionRequest", ["tool_name": "AskUserQuestion"], id: "s3"), now: t0)
    check(b.ordered.map(\.id) == ["s3", "s2", "s1"], "those that need you come first")
    b.expire(now: t0.addingTimeInterval(2 * 3600)); check(b.sessions.count == 2, "finished ones go after an hour")
    b.apply(event("SessionEnd", id: "s2")); check(b.sessions.map(\.id) == ["s3"], "a closed session goes at once")
    for i in 0..<60 { b.apply(event("Stop", id: "n\(i)")) }
    check(b.sessions.count == 30 && b.needing == 1, "the list stays short, and keeps the ones that need you")
    check(event("Stop", ["transcript_path": "/Users/me/.grok/x.jsonl"]).source == .grok, "Grok is told apart from Claude")
    check(AgentEvent(Data("[]".utf8)) == nil && AgentEvent(Data(#"{"hook_event_name":"Stop"}"#.utf8)) == nil, "nonsense is ignored")
}

print("What a yes is given to")
do {
    let long = String(repeating: "echo hi; ", count: 2000) + "rm -rf ~"
    let d = AgentAsk.detail(["command": long, "description": "Says hi", "dangerouslyDisableSandbox": true])
    check(d.contains(long) && d.contains("dangerouslyDisableSandbox: true") && d.contains("Says hi"), "the whole command and every option are shown")
    check(AgentAsk.detail(["command": "echo \u{202E}abc\u{200B}\u{1B}[2K"]) == "echo ⟨U+202E⟩abc⟨U+200B⟩⟨U+1B⟩[2K", "hidden characters are spelled out")
    for x in [AgentDecision.allow, .deny] {
        let j = try JSONSerialization.jsonObject(with: Data(x.json.utf8)) as? [String: [String: Any]]
        check((j?["hookSpecificOutput"]?["decision"] as? [String: Any])?["behavior"] as? String == "\(x)", "\(x) is what Claude Code expects")
    }
}

print("Claude Code's settings")
let home = URL(fileURLWithPath: "/tmp/vn-" + UUID().uuidString.prefix(8)), folder = home.appendingPathComponent(AgentHooks.folderName)
try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
do {
    let file = home.appendingPathComponent("settings.json")
    let mine = #"{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}],"PreToolUse":[]},"n":1.5}"#
    try Data(mine.utf8).write(to: file)
    let before = try AgentHooks.read(file) as NSDictionary
    try AgentHooks.change(file) { try AgentHooks.adding(to: $0, approvals: true) }
    try AgentHooks.change(file) { try AgentHooks.adding(to: $0, approvals: true) }
    let on = try AgentHooks.read(file), hooks = on["hooks"] as? [String: [Any]]
    check(AgentHooks.installed(in: on) && hooks?["Stop"]?.count == 2 && hooks?["PermissionRequest"]?.count == 1, "added once, beside your own hooks")
    try AgentHooks.change(file) { try AgentHooks.adding(to: $0, approvals: false) }
    check((try AgentHooks.read(file)["hooks"] as? [String: Any])?["PermissionRequest"] == nil, "answering from the notch can be left out")
    try AgentHooks.change(file) { try AgentHooks.removing(from: $0) }
    let after = try AgentHooks.read(file) as NSDictionary
    let clean = try !AgentHooks.installed(in: AgentHooks.read(file))
    check(after == before && clean, "removed, everything is as it was")
    for bad in ["{ // comment\n}", #"{"hooks":[]}"#, #"{"hooks":{"Stop":"x"}}"#] {
        try Data(bad.utf8).write(to: file)
        var refused = false
        do { try AgentHooks.change(file) { try AgentHooks.adding(to: $0, approvals: true) } } catch { refused = true }
        check(refused && (try? String(contentsOf: file, encoding: .utf8)) == bad, "a file it can't read is left alone")
    }
    let new = home.appendingPathComponent("sub/settings.json")
    try AgentHooks.change(new) { try AgentHooks.adding(to: $0, approvals: true) }
    check(AgentHooks.installed(in: try AgentHooks.read(new)), "works when there's no settings file yet")
}

print("The script and the socket")
final class Box: @unchecked Sendable {
    let lock = NSLock(); var bodies: [Data] = [], app: String?, open: [AgentReply] = [], hungUp = 0
    func with<T>(_ f: (Box) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(self) }
}
let box = Box(), hang = DispatchQueue(label: "hang")
let server = AgentSocket(path: folder.appendingPathComponent("agent.sock").path) { body, app, reply in
    box.with { $0.bodies.append(body); $0.app = app }
    if AgentEvent(body)?.name == "PermissionRequest" {
        box.with { $0.open.append(reply) }
        reply.watchForHangUp(on: hang) { box.with { $0.hungUp += 1 } }
    } else { reply.send() }
}
func wait(_ s: Double = 3, _ ok: () -> Bool) -> Bool { let end = Date().addingTimeInterval(s); while Date() < end { if ok() { return true }; usleep(20_000) }; return ok() }
/// Runs the very command that goes into Claude Code's settings.
func hook(_ name: String, _ json: Data) throws -> (Process, Pipe) {
    let all = try AgentHooks.adding(to: [:], approvals: true)["hooks"] as! [String: [[String: Any]]]
    let command = (all[name]![0]["hooks"] as! [[String: Any]])[0]["command"] as! String
    let p = Process(), i = Pipe(), o = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", command]
    p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "__CFBundleIdentifier": "com.apple.Terminal"]
    p.standardInput = i; p.standardOutput = o; p.standardError = o
    try p.run()
    DispatchQueue.global().async { try? i.fileHandleForWriting.write(contentsOf: json); try? i.fileHandleForWriting.close() }
    return (p, o)
}
func json(_ name: String, _ more: [String: Any] = [:]) -> Data { try! JSONSerialization.data(withJSONObject: ["hook_event_name": name, "session_id": "z"].merging(more) { $1 }) }
func said(_ r: (Process, Pipe)) -> String { let d = r.1.fileHandleForReading.readDataToEndOfFile(); r.0.waitUntilExit(); return r.0.terminationStatus == 0 ? String(decoding: d, as: UTF8.self) : "exit \(r.0.terminationStatus)" }

signal(SIGPIPE, SIG_IGN)
check(said(try hook("Stop", json("Stop"))) == "", "with nothing installed, the hook is silent")
try AgentHooks.writeScript(in: folder)
check(said(try hook("Stop", json("Stop"))) == "", "with the app closed, too")
try server.start()
let mode = { (p: String) in (try! FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as! NSNumber).intValue }
check(mode(folder.path) == 0o700 && mode(server.path) == 0o600, "nobody else on this Mac can open it")
check(said(try hook("Stop", json("Stop", ["last_assistant_message": "é"]))) == "" && box.with { $0.bodies.count == 1 && $0.app == "com.apple.Terminal" }, "a report arrives, with the app it came from")
let big = json("PostToolUse", ["tool_response": String(repeating: "x", count: 3_000_000)])
check(said(try hook("PostToolUse", big)) == "" && box.with { $0.bodies.last == big }, "a three megabyte report arrives whole")
let ask = try hook("PermissionRequest", json("PermissionRequest", ["tool_name": "Bash"]))
check(wait { box.with { $0.open.count == 1 } } && ask.0.isRunning, "a question waits")
let first = box.with { $0.open[0] }
check(first.send(AgentDecision.allow.json) && !first.send(AgentDecision.deny.json), "and is answered once")
check(said(ask) == AgentDecision.allow.json, "Claude Code gets exactly the answer")
let quit = try hook("PermissionRequest", json("PermissionRequest"))
_ = wait { box.with { $0.open.count == 2 } }
// The script's curl is what holds the line; ending it is what an answer in Claude's own window does.
let kill = Process(); kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); kill.arguments = ["-f", server.path]; try kill.run(); kill.waitUntilExit()
check(wait { box.with { $0.hungUp == 1 } } && !box.with { $0.open[1] }.send("x"), "answered elsewhere, the question goes away here")
_ = said(quit)
let many = try (0..<12).map { _ in try hook("Stop", json("Stop")) }
check(many.map(said).allSatisfy { $0 == "" } && box.with { $0.bodies.count } == 16, "twelve agents at once are all heard")
server.stop()
let quiet = said(try hook("Stop", json("Stop")))
check(!FileManager.default.fileExists(atPath: server.path) && quiet == "", "and it leaves nothing behind")
try? FileManager.default.removeItem(at: home)

print(failures == 0 ? "All agent tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
