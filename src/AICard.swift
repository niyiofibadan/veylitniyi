// The AI tab: a prompt for any of your AI apps, what goes with it, and what your agents are up to.
// When one of them asks to do something, the whole of it is shown here before you say yes.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AICard: View {
    static let row: CGFloat = 34
    private static let composer: CGFloat = 58 + 26 + 28 + Space.s * 2
    private static let request: CGFloat = 178

    @MainActor static var height: CGFloat {
        let hub = AgentHub.shared
        if hub.showsRequest { return request }
        return composer + CGFloat(strips) * (row + Space.s) + (rows == 0 ? 0 : CGFloat(rows) * (row + 4) + 4)
    }
    /// One-line notes above and below the prompt.
    @MainActor private static var strips: Int {
        let hub = AgentHub.shared
        return (hub.requests.isEmpty ? 0 : 1) + (hub.leftovers.isEmpty ? 0 : 1) + (hub.problem == nil ? 0 : 1) + (hub.board.sessions.isEmpty && !hub.connected ? 1 : 0)
    }
    @MainActor private static var rows: Int { min(strips > 1 ? 1 : strips == 1 ? 2 : 3, AgentHub.shared.board.sessions.count) }

    var body: some View {
        let hub = AgentHub.shared
        Group {
            if hub.showsRequest, let r = hub.requests.first {
                RequestView(request: r, more: hub.requests.count - 1).id(r.id).transition(.opacity)
            } else {
                VStack(spacing: Space.s) {
                    if let r = hub.requests.first {
                        Strip(symbol: "hand.raised.fill", tint: Ink.alarm, text: "\(r.source.title) is asking: \(r.title.lowercased())") {
                            Button("Review") { withAnimation(Motion.pick(Motion.morph)) { hub.reviewing = true } }.buttonStyle(ChipButtonStyle(tinted: Ink.alarm))
                        }
                    }
                    if let p = hub.problem {
                        Strip(symbol: "exclamationmark.triangle.fill", tint: Ink.alarm, text: p) { CloseButton { hub.problem = nil } }
                    }
                    Composer()
                    if !hub.leftovers.isEmpty { Leftovers(files: hub.leftovers) }
                    if !hub.board.sessions.isEmpty {
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(spacing: 4) { ForEach(hub.board.ordered) { SessionRow(session: $0) } }
                        }
                        .frame(height: CGFloat(Self.rows) * (Self.row + 4) - 4)
                    } else if !hub.connected {
                        Strip(symbol: "dot.radiowaves.left.and.right", tint: Ink.ai, text: "See when Claude Code needs you, right here") {
                            Button("Set Up") { AppDelegate.shared?.openSettings(pane: .agents) }.buttonStyle(ChipButtonStyle())
                        }
                    }
                }
            }
        }
        .frame(height: Self.height, alignment: .top)
    }
}

// MARK: - The prompt

private struct Composer: View {
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var hub = AgentHub.shared
        VStack(spacing: Space.s) {
            TextField("Ask \(hub.target.title) anything", text: $hub.draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...3)
                .focused($focused)
                .onSubmit { if hub.writing { hub.send() } }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 58, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Ink.fillHover : Ink.fill))
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
                .accessibilityLabel("Prompt")
            HStack(spacing: 6) {
                AddMenu()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) { ForEach(hub.contexts) { ContextChip(context: $0) } }
                }
                if hub.contexts.isEmpty {
                    Text("Add copies, or drag files to the notch").font(.system(size: 11)).foregroundStyle(Ink.tertiary).lineLimit(1).layoutPriority(1)
                }
            }
            .frame(height: 26)
            HStack(spacing: 2) {
                HStack(spacing: 2) {
                    ForEach(AgentTarget.allCases) { t in TargetPill(target: t, selected: hub.target == t) { withAnimation(Motion.pick(Motion.snappy)) { hub.target = t } } }
                }
                .padding(2).background(Capsule().fill(Ink.well))
                Spacer(minLength: Space.s)
                Button(hub.writing ? "Open in \(hub.target.title)" : "Open App") { hub.send() }
                    .buttonStyle(ChipButtonStyle(prominent: hub.writing)).lineLimit(1).fixedSize()
                    .help(hub.writing ? "Opens \(hub.target.title) with your prompt. You send it there." : "Opens \(hub.target.title)")
            }
            .frame(height: 28)
        }
        .onChange(of: focused) { _, on in hub.typing = on }
        .onAppear { DispatchQueue.main.async { if IslandController.shared?.panel.isKeyWindow == true { focused = true } } }
        .onDisappear { hub.typing = false }
    }
}

private struct TargetPill: View {
    let target: AgentTarget
    let selected: Bool
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(target.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(selected || hover ? Ink.primary : Ink.secondary)
                .padding(.horizontal, IslandModel.shared.compact ? 7 : 9).frame(height: 24)
                .background(Capsule().fill(selected ? Ink.selected : (hover ? Ink.fill : Color.clear)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct AddMenu: View {
    var body: some View {
        let locked = Unlock.Place.clips.on && !Unlock.fresh(Unlock.shared.lastYes)
        let clips = Array(ClipboardModel.shared.items.sorted { $0.date > $1.date }.prefix(12)), shelf = Activities.shared.files
        Menu {
            Section("Copied") {
                if locked { Button("Unlock Clipboard…") { Unlock.shared.open(.clips) { IslandController.shared?.open(.ai) } } }
                else if clips.isEmpty { Text("Nothing copied yet") }
                else { ForEach(clips) { c in Button { AgentHub.shared.add(c) } label: { Label(String((AgentBoard.line(c.text) ?? c.title).prefix(48)), systemImage: c.symbol) } } }
            }
            if !shelf.isEmpty {
                Section("On the Shelf") { ForEach(shelf, id: \.self) { f in Button { AgentHub.shared.attach([f]) } label: { Label(f.lastPathComponent, systemImage: "doc.fill") } } }
            }
            Divider()
            Button("Choose Files…") { AgentHub.shared.chooseFiles() }
        } label: {
            Image(systemName: "plus").font(.system(size: 11, weight: .bold))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26, height: 26)
        .background(Circle().fill(Ink.fill))
        .help("Add something to your prompt").accessibilityLabel("Add context")
    }
}

private struct ContextChip: View {
    let context: AgentContext
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: context.kind == .file ? "doc.fill" : context.kind == .link ? "link" : "text.alignleft").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.ai)
            Text(context.title).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 120)
            Button { AgentHub.shared.remove(context) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Ink.secondary).frame(width: 14, height: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityLabel("Remove \(context.title)")
        }
        .padding(.leading, 9).padding(.trailing, 5).frame(height: 24)
        .background(Capsule().fill(Ink.fill))
        .help(String(context.value.prefix(600)))
    }
}

// MARK: - One-line notes

private struct Strip<Trailing: View>: View {
    let symbol: String, tint: Color, text: String
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail).help(text)
            Spacer(minLength: Space.s)
            trailing
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(height: AICard.row)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.1)))
    }
}

private struct CloseButton: View {
    let action: () -> Void
    var body: some View {
        Button { withAnimation(Motion.pick(Motion.morph)) { action() } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
            .buttonStyle(IconButtonStyle(size: 24)).accessibilityLabel("Dismiss")
    }
}

/// Files a link can't carry. Drag them into the chat from here.
private struct Leftovers: View {
    let files: [URL]
    var body: some View {
        HStack(spacing: Space.s) {
            Text("Drag in").font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(files, id: \.self) { f in
                        HStack(spacing: 5) { FileIcon(url: f, size: 18); Text(f.lastPathComponent).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130) }
                            .padding(.horizontal, 8).frame(height: 26).background(Capsule().fill(Ink.fill))
                            .onDrag { NSItemProvider(object: f as NSURL) }
                    }
                }
            }
            CloseButton { AgentHub.shared.clearLeftovers() }
        }
        .padding(.leading, 12).padding(.trailing, 4).frame(height: AICard.row)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Ink.well))
    }
}

// MARK: - Agents

private struct SessionRow: View {
    let session: AgentSession
    @State private var hover = false
    var body: some View {
        Button { AgentHub.shared.show(session) } label: {
            HStack(spacing: Space.s) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint).frame(width: 16)
                    .symbolEffect(.pulse, options: .repeating, isActive: session.state == .working && !Motion.reduceMotion)
                Text(session.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.primary).lineLimit(1)
                Text(session.detail.isEmpty ? session.project : session.detail).font(.system(size: 11)).foregroundStyle(Ink.secondary).lineLimit(1)
                Spacer(minLength: Space.s)
                Text(hover ? "Open" : state).font(.system(size: 11, weight: .semibold)).foregroundStyle(hover ? Ink.primary : tint).fixedSize()
            }
            .padding(.horizontal, 12).frame(height: AICard.row)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(hover ? Ink.fillHover : Ink.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help("\(session.source.title) in \(session.project)")
        .accessibilityLabel("\(session.source.title), \(session.title), \(state)")
    }
    private var state: String {
        switch session.state {
        case .needsYou: return "Needs you"
        case .working: return "Working"
        case .done: return "Finished"
        case .ready: return "Ready"
        }
    }
    private var symbol: String {
        switch session.state {
        case .needsYou: return "hand.raised.fill"
        case .working: return "sparkles"
        case .done: return "checkmark.circle.fill"
        case .ready: return "circle"
        }
    }
    private var tint: Color {
        switch session.state {
        case .needsYou: return Ink.alarm
        case .working: return Ink.ai
        case .done: return Ink.focus
        case .ready: return Ink.tertiary
        }
    }
}

private struct RequestView: View {
    let request: AgentRequest
    let more: Int
    var body: some View {
        let hub = AgentHub.shared
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Image(systemName: "hand.raised.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.alarm)
                Text(request.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text("\(request.source.title) in \(request.project)").font(.system(size: 12)).foregroundStyle(Ink.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if more > 0 { Text("\(more) more").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.alarm).fixedSize() }
            }
            .frame(height: 20)
            ScrollView([.vertical]) {
                Text(request.detail).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading).padding(10)
            }
            .frame(height: 112)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Ink.fill))
            HStack(spacing: Space.s) {
                if hub.writing { Button("Back to Prompt") { withAnimation(Motion.pick(Motion.morph)) { hub.reviewing = false } }.buttonStyle(ChipButtonStyle()) }
                if let s = hub.board.sessions.first(where: { $0.id == request.session }) { Button("Open") { hub.show(s) }.buttonStyle(ChipButtonStyle()).help("Go to where it's running") }
                Spacer()
                Button("Deny") { hub.answer(request, .deny) }.buttonStyle(ChipButtonStyle())
                Button("Allow Once") { hub.answer(request, .allow) }.buttonStyle(ChipButtonStyle(prominent: true))
            }
            .frame(height: 28)
        }
    }
}

// MARK: - The closed island

struct AgentCompactLeading: View {
    var body: some View {
        let needs = AgentHub.shared.needing > 0
        Image(systemName: needs ? "hand.raised.fill" : "sparkles").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(needs ? Ink.alarm : Ink.ai)
    }
}

// MARK: - Settings

struct AgentsPane: View {
    @AppStorage("aiTab") private var tab = true
    @AppStorage("agentApprovals") private var approvals = true
    @AppStorage("agentQuiet") private var quiet = true
    @AppStorage("petAgents") private var pet = true
    @State private var changed = 0
    var body: some View {
        let hub = AgentHub.shared
        Form {
            Section { PaneHeader(pane: .agents, detail: "Write a prompt from the notch, add what you've copied, and open it in the AI app you like. See when an agent needs you.") }
            Section("Prompts") {
                Toggle("Show the AI tab", isOn: $tab).onChange(of: tab) { _, on in if !on, IslandModel.shared.tab == .ai { IslandModel.shared.tab = .media } }
                let _ = changed
                ForEach(AgentTarget.allCases) { t in
                    LabeledContent(t.title) {
                        HStack {
                            Text(AgentHub.app(for: t)?.deletingPathExtension().lastPathComponent ?? "Opens the website").foregroundStyle(.secondary)
                            Button("Choose…") { choose(t) }
                        }
                    }
                }
                Text("Your prompt opens in the app and you send it there. It's also put on the clipboard, in case the app doesn't fill it in.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Claude Code") {
                Toggle("Tell me what Claude Code is doing", isOn: Binding(get: { hub.connected }, set: { hub.connect($0) }))
                Toggle("Allow or deny from the notch", isOn: $approvals).disabled(!hub.connected)
                    .onChange(of: approvals) { _, _ in if hub.connected { hub.connect(true) } }
                if let p = hub.connectionProblem { Text(p).font(.caption).foregroundStyle(.red) }
                Text("This adds hooks to ~/.claude/settings.json, and turning it off removes them. The file as it was is kept beside it. Sessions already open may need a restart. Everything stays on this Mac.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Alerts") {
                Toggle("Hold “finished” until my meeting or focus session ends", isOn: $quiet)
                Toggle("Let my pet react to agents", isOn: $pet).onChange(of: pet) { _, _ in hub.moodChanged() }
            }
        }
        .formStyle(.grouped)
    }
    private func choose(_ t: AgentTarget) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]; panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose the app to open for \(t.title)"
        if panel.runModal() == .OK, let u = panel.url { P.set(u.path, "aiApp.\(t.rawValue)"); changed += 1 }
    }
}
