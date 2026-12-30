// AI mode: hands prompts to Claude, ChatGPT and Grok, and keeps an eye on the agents that report here.
//
// Prompts go out through each app's own link, or the clipboard when it has none. Nothing is sent from
// here and nothing goes over the network. AgentCore.swift has the rules, AgentSocket.swift the line in.

import AppKit
import SwiftUI
import Observation

extension P {
    static var aiTab: Bool { bool("aiTab", true) }
    static var agentApprovals: Bool { bool("agentApprovals", true) }
    /// Keep "finished" for later during a focus session or a meeting. Being needed always gets through.
    static var agentQuiet: Bool { bool("agentQuiet", true) }
    static var petAgents: Bool { bool("petAgents", true) }
}

extension Ink { static let ai = Color(red: 0.76, green: 0.62, blue: 1.0) }

/// A question an agent is waiting on.
struct AgentRequest: Identifiable {
    let id = UUID()
    let session: String
    let source: AgentSource
    let project: String
    let tool: String
    let title: String
    let detail: String
    let arrived = Date()
    let reply: AgentReply
}

@MainActor @Observable
final class AgentHub {
    static let shared = AgentHub()

    // MARK: writing a prompt

    var draft = ""
    var contexts: [AgentContext] = []
    var target: AgentTarget = AgentTarget(rawValue: P.defaults.string(forKey: "aiTarget") ?? "") ?? .claude { didSet { P.set(target.rawValue, "aiTarget") } }
    /// Pictures and the like from the last prompt, which only a person can drag in.
    var leftovers: [URL] = []
    /// The prompt box has the keyboard.
    var typing = false
    /// The question is being looked at, even though there's a prompt half written.
    var reviewing = false
    var problem: String?

    var writing: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !contexts.isEmpty }
    /// While there's something half written, the pointer wandering off doesn't close the island.
    var holdsOpen: Bool { IslandModel.shared.tab == .ai && (typing || writing || menuOpen) }
    /// The + menu hangs below the island, so the pointer leaves to use it.
    @ObservationIgnored private var menuOpen = false

    // MARK: agents

    private(set) var board = AgentBoard()
    private(set) var requests: [AgentRequest] = []
    private(set) var connected = false
    private(set) var connectionProblem: String?
    @ObservationIgnored private var socket: AgentSocket?
    @ObservationIgnored private var held: [AgentSession] = []
    @ObservationIgnored private var lastTidy = Date()

    var needing: Int { board.needing }
    var working: Int { board.working }
    var showsRequest: Bool { !requests.isEmpty && (reviewing || !(typing || writing)) }

    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(AgentHooks.folderName) }
    static var claudeSettings: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json") }

    func start() {
        DroppedFiles.waiting(.ask).forEach(DroppedFiles.letGo)
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in MainActor.assumeIsolated { AgentHub.shared.menuOpen = true } }
        nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { AgentHub.shared.menuOpen = false } }
        }
        connected = (try? AgentHooks.installed(in: AgentHooks.read(Self.claudeSettings))) ?? false
        if connected { listen() }
    }

    func stop() { requests.forEach { $0.reply.send() }; requests = []; socket?.stop(); socket = nil }

    private func listen() {
        guard socket == nil else { return }
        let s = AgentSocket(path: Self.folder.appendingPathComponent("agent.sock").path) { body, app, reply in
            guard let event = AgentEvent(body, app: app) else { reply.send(); return }
            if event.name != "PermissionRequest" { reply.send() }
            nonisolated(unsafe) let e = event
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentHub.shared.heard(e, reply) } }
        }
        do { try AgentHooks.writeScript(in: Self.folder); try s.start(); socket = s; connectionProblem = nil }
        catch { connectionProblem = "Couldn't listen for agents. \(error.localizedDescription)" }
    }

    /// Adds the hooks to Claude Code's settings, or takes them out.
    func connect(_ on: Bool) {
        do {
            if on { listen(); if socket == nil { return } }
            try AgentHooks.change(Self.claudeSettings) { try on ? AgentHooks.adding(to: $0, approvals: P.agentApprovals) : AgentHooks.removing(from: $0) }
            connected = on; connectionProblem = nil
            if !on { stop(); withAnimation(Motion.pick(Motion.morph)) { board = AgentBoard() }; moodChanged() }
        } catch {
            if on, !connected { stop() }
            connectionProblem = (error as? AgentHooks.Problem) == .unreadable
                ? "Claude Code's settings file has something Veylit can't read, so it was left alone. It's at ~/.claude/settings.json."
                : "Couldn't change Claude Code's settings. \(error.localizedDescription)"
        }
    }

    // MARK: reports

    func heard(_ e: AgentEvent, _ reply: AgentReply) {
        // Moving on in its own window settles what was asked here.
        if ["Stop", "SessionEnd", "UserPromptSubmit"].contains(e.name) { drop { $0.session == e.session } }
        if e.name == "PostToolUse", let tool = e.tool { let what = AgentAsk.detail(e.input); drop { $0.session == e.session && $0.tool == tool && $0.detail == what } }

        var news: AgentBoard.News?
        withAnimation(Motion.pick(Motion.morph)) { news = board.apply(e, waiting: requests.contains { $0.session == e.session }) }
        if e.name == "PermissionRequest" {
            // A question in words can only be answered in its own window.
            if e.isQuestion || !P.agentApprovals || !P.aiTab { reply.send() } else { ask(e, reply) }
        }
        switch news {
        case .needsYou(let s): announce(s)
        case .finished(let s): PetStage.shared.celebrate(); if quiet { held.append(s) } else { finished([s]) }
        case nil: break
        }
        moodChanged()
    }

    private func ask(_ e: AgentEvent, _ reply: AgentReply) {
        let tool = e.tool ?? "a tool"
        let r = AgentRequest(session: e.session, source: e.source, project: e.project, tool: tool, title: AgentAsk.title(tool: tool), detail: AgentAsk.detail(e.input), reply: reply)
        withAnimation(Motion.pick(Motion.morph)) { requests.append(r) }
        reply.watchForHangUp(on: .main) { MainActor.assumeIsolated { AgentHub.shared.hungUp(r.id) } }
    }

    /// It stopped waiting: answered in its own window, or out of time and asking there now.
    private func hungUp(_ id: UUID) { withAnimation(Motion.pick(Motion.morph)) { requests.removeAll { $0.id == id } }; tidied() }

    private func drop(_ which: (AgentRequest) -> Bool) {
        let gone = requests.filter(which)
        guard !gone.isEmpty else { return }
        gone.forEach { $0.reply.send() }
        withAnimation(Motion.pick(Motion.morph)) { requests.removeAll(where: which) }
        tidied()
    }
    private func tidied() { if requests.isEmpty { reviewing = false } }

    func answer(_ request: AgentRequest, _ decision: AgentDecision) {
        // A question that slid in under the pointer isn't what the click was for.
        guard requests.contains(where: { $0.id == request.id }), Date().timeIntervalSince(request.arrived) > 0.6 else { return }
        let went = request.reply.send(decision.json)
        withAnimation(Motion.pick(Motion.morph)) {
            requests.removeAll { $0.id == request.id }
            if went, !requests.contains(where: { $0.session == request.session }) { board.answered(request.session) }
        }
        if !went { problem = "It had already stopped waiting. Answer it in its own window." }
        haptic(); tidied(); moodChanged()
    }

    private func announce(_ s: AgentSession) {
        LiveCenter.shared.post(title: "\(s.source.title) needs you", detail: "\(s.project) · \(s.detail)", kind: "agent")
        if !Activities.shared.privacy { NSSound(named: "Tink")?.play() }
    }
    private func finished(_ all: [AgentSession]) {
        guard let s = all.last else { return }
        LiveCenter.shared.post(title: all.count == 1 ? "\(s.source.title) finished" : "\(all.count) agents finished",
                               detail: all.count == 1 ? "\(s.title) · \(s.detail)" : all.map(\.project).joined(separator: ", "), kind: "agentDone")
    }

    private var quiet: Bool {
        guard P.agentQuiet else { return false }
        if Activities.shared.running || Activities.shared.privacy { return true }
        let c = CalendarModel.shared, now = Date()
        guard let start = c.start, let end = c.end else { return false }
        return start <= now && now < end
    }

    /// Once a second, from the app's clock.
    func tick() {
        if !held.isEmpty, !quiet { let all = held; held = []; finished(all) }
        guard Date().timeIntervalSince(lastTidy) > 60 else { return }
        lastTidy = Date()
        var next = board; next.expire()
        if next.sessions != board.sessions { withAnimation(Motion.pick(Motion.morph)) { board = next }; moodChanged() }
    }

    var mood: PetActor.Mood { !P.petAgents ? .calm : needing > 0 ? .waiting : working > 0 ? .working : .calm }
    func moodChanged() { PetStage.shared.feel(mood) }

    // MARK: context

    func add(_ clip: ClipItem) {
        switch clip.kind {
        case .file: attach(clip.filePaths.map { URL(fileURLWithPath: $0) })
        case .image: if let name = clip.imageFile { attach([ClipboardModel.folder.appendingPathComponent(name)], copying: true) }
        case .link: add(AgentContext(kind: .link, title: URL(string: clip.text)?.host ?? "Link", value: clip.text))
        case .text, .color: add(AgentContext(kind: .text, title: AgentBoard.line(clip.text) ?? "Text", value: clip.text))
        }
    }
    private func add(_ c: AgentContext) {
        guard !contexts.contains(where: { $0.kind == c.kind && $0.value == c.value }) else { return }
        withAnimation(Motion.pick(Motion.snappy)) { contexts.append(c) }
    }
    /// `copying`: the clipboard clears its own pictures, so a prompt keeps a copy.
    func attach(_ files: [URL], copying: Bool = false) {
        for f in files where FileManager.default.fileExists(atPath: f.path) {
            guard let u = copying ? DroppedFiles.copy(f, named: "Picture.\(f.pathExtension)", for: .ask) : f else { continue }
            add(AgentContext(kind: .file, title: u.lastPathComponent, value: u.path))
        }
    }
    func remove(_ c: AgentContext) {
        withAnimation(Motion.pick(Motion.snappy)) { contexts.removeAll { $0.id == c.id } }
        if c.kind == .file { DroppedFiles.letGo(URL(fileURLWithPath: c.value)) }
    }
    func clearLeftovers() { withAnimation(Motion.pick(Motion.morph)) { leftovers = [] } }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.message = "Choose files to add to your prompt"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { answer in
            MainActor.assumeIsolated {
                if answer == .OK { AgentHub.shared.attach(panel.urls) }
                IslandController.shared?.open(.ai)
            }
        }
    }

    // MARK: handing over

    static func app(for t: AgentTarget) -> URL? {
        if let path = P.defaults.string(forKey: "aiApp.\(t.rawValue)"), FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        for id in t.bundleIDs { if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return u } }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for name in t.appNames { for folder in ["/Applications", home + "/Applications"] {
            let path = "\(folder)/\(name).app"
            if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        } }
        return nil
    }

    /// Opens the chosen app with the prompt. The person reads it there and sends it.
    func send() {
        guard writing else { return openApp() }
        let t = target, app = Self.app(for: t), bundle = app.flatMap { Bundle(url: $0)?.bundleIdentifier }
        let handoff = AgentPrompt.compose(draft, contexts, readsFiles: t.readsFiles(app: bundle))
        let link = t.link(prompt: handoff.text, app: bundle)
        // Also on the clipboard, in case the app doesn't fill it in.
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(handoff.text, forType: .string)
        pb.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))      // not something to keep in clipboard history
        problem = nil
        open(link ?? (app == nil ? t.website : nil), in: app) { [draft, contexts] ok in
            let hub = AgentHub.shared
            guard ok else {
                hub.problem = "Couldn't open \(t.title). Your prompt is on the clipboard."
                IslandController.shared?.open(.ai); return
            }
            // Only what was sent goes. Anything typed since stays.
            if hub.draft == draft { hub.draft = "" }
            hub.contexts.removeAll { c in contexts.contains(c) }
            hub.leftovers = handoff.leftovers.map { URL(fileURLWithPath: $0) }
            hub.typing = false
            IslandController.shared?.collapse()
            let next = link == nil ? "Press ⌘V to paste your prompt" : "Read it over, then send it there"
            LiveCenter.shared.post(title: "Ready in \(t.title)", detail: handoff.leftovers.isEmpty ? next : "\(next). Files are waiting in the AI tab", kind: "ai", notify: false)
        }
    }

    func openApp() { let app = Self.app(for: target); open(app == nil ? target.website : nil, in: app) { if $0 { IslandController.shared?.collapse() } } }

    /// Goes to where a session is running.
    func show(_ s: AgentSession) {
        let id = s.app ?? AgentTarget.claudeApp
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { problem = "Couldn't find the app this is running in."; return }
        let link = id == AgentTarget.claudeApp && s.state == .needsYou ? URL(string: "claude://code/needs-input") : nil
        open(link, in: app) { if $0 { IslandController.shared?.collapse() } }
    }

    private func open(_ url: URL?, in app: URL?, then done: @escaping @MainActor (Bool) -> Void) {
        let how = NSWorkspace.OpenConfiguration()
        let finish: @Sendable (NSRunningApplication?, (any Error)?) -> Void = { _, error in
            let ok = error == nil
            DispatchQueue.main.async { MainActor.assumeIsolated { done(ok) } }
        }
        if let url, let app { NSWorkspace.shared.open([url], withApplicationAt: app, configuration: how, completionHandler: finish) }
        else if let app { NSWorkspace.shared.openApplication(at: app, configuration: how, completionHandler: finish) }
        else if let url { done(NSWorkspace.shared.open(url)) }
    }
}
