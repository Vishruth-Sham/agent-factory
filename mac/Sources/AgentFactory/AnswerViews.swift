import AgentFactoryCore
import SwiftUI

/// Approve, Deny and Tell it… for an agent that waits on you, without opening its terminal.
///
/// The prompt is read from the agent's own pane by `af answer <name> --show` (polled while the agent
/// waits: a guard marks the session waiting a moment before Claude Code draws the prompt), and shown
/// so you see what you approve. Approve and Deny run `af answer <name> approve|deny --expect-digest
/// <digest of the whole prompt>`, which refuses if any line of the prompt changed. Approve is offered
/// only when the whole command is on screen and you have seen all of it: a long command must be
/// expanded first, and a prompt that can't be read whole (or shows no command) is answered in the
/// terminal. On a card, a land prompt's primary button opens the Land screen and its pre-checks.
/// Tell it… denies a showing prompt and then sends your text with `af msg`.
struct AnswerBar<Trailing: View>: View {
    @Environment(AppModel.self) var app
    let repo: RepoModel
    let s: TeamSession
    var large = false
    @ViewBuilder var trailing: () -> Trailing

    @Local private var prompt: AnswerResult?
    @Local private var busy = false
    @Local private var outcome: (ok: Bool, text: String)?
    @Local private var telling = false
    @Local private var expanded = false
    /// The prompt an answer was sent to that still shows: its buttons stay off until it changes,
    /// so a second press can't type the number again.
    @Local private var answeredDigest: String?

    static var shownLines: Int { 8 }

    var showing: Bool { prompt?.ok == true }
    var detail: [String] { prompt?.detail ?? [] }
    var hidden: Int { max(0, detail.count - (large ? Self.shownLines : 1)) }
    var stale: Bool { answeredDigest != nil && answeredDigest == prompt?.digest }
    var landAsk: Bool { !large && repo.team.isLandAsk(s) }
    /// Approve needs a prompt read whole, with a command, every line of it seen.
    var canApprove: Bool { (prompt?.approvable ?? false) && !stale && (hidden == 0 || expanded) }

    var approveHelp: String {
        guard let p = prompt, p.ok else { return "No approval prompt on screen" }
        if p.complete == false { return "Can’t read the whole prompt (\(p.problem ?? "cut off")): answer it in the terminal" }
        if detail.isEmpty { return "The prompt shows no command: answer it in the terminal" }
        if stale { return "Already answered; waiting for the prompt to change" }
        if hidden > 0 && !expanded { return "Show all \(detail.count) lines first" }
        return "Choose “1. Yes” (this once) in \(s.displayName)’s prompt"
    }

    var body: some View {
        if s.asksTrust { TrustAsk(s: s) } else { answers }
    }

    var answers: some View {
        VStack(alignment: .leading, spacing: large ? Space.s : 6) {
            promptView
            HStack(spacing: 6) {
                if landAsk {
                    Button("Review…") { app.openLand(repo.team.askedTicket(s)) }
                        .buttonStyle(.primary)
                        .help("Open the Land screen: the ticket’s files, tests and checks, then Approve there")
                } else {
                    Button { Task { await answer(approve: true) } } label: {
                        HStack(spacing: 5) {
                            if busy { ProgressView().controlSize(.mini).tint(.white) }
                            Text("Approve")
                        }
                    }
                    .buttonStyle(.primary).disabled(busy || !canApprove)
                    .help(approveHelp)
                }
                Button("Deny") { Task { await answer(approve: false) } }
                    .buttonStyle(.ghost).disabled(busy || !showing || stale)
                    .help(stale ? "Already answered; waiting for the prompt to change" : "Choose “No” in \(s.displayName)’s prompt")
                Button("Tell it…") { telling = true }
                    .buttonStyle(.ghost).disabled(busy || s.isHuman)
                    .help(showing ? "Deny, then tell \(s.displayName) what to do instead" : "Message \(s.displayName)")
                trailing()
                Spacer(minLength: 0)
            }
            if let o = outcome {
                Text(o.text).font(Theme.caption).foregroundStyle(o.ok ? Theme.textSecondary : Theme.danger)
                    .lineLimit(large ? 4 : 2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: "\(s.id)|\(s.status.isWaiting)") { await poll() }
        .onChange(of: prompt?.digest) { expanded = false }
        .sheet(isPresented: $telling) {
            TellItSheet(repo: repo, s: s, prompt: showing ? prompt : nil) { text in
                outcome = (true, text)
                Task { await refresh() }
            }
        }
    }

    @ViewBuilder var promptView: some View {
        if let p = prompt, p.ok {
            if large {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(p.question ?? "Do you want to proceed?").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        if let t = p.title, !t.isEmpty { Text(t).font(Theme.micro).foregroundStyle(Theme.textTertiary) }
                        if detail.isEmpty {
                            Text("No command is shown on screen.").font(Theme.caption).foregroundStyle(Theme.danger)
                        }
                        ForEach(Array(detail.prefix(expanded ? detail.count : Self.shownLines).enumerated()), id: \.offset) { _, l in
                            Text(l).font(Theme.mono).textSelection(.enabled)
                        }
                        if hidden > 0 {
                            Button(expanded ? "Show fewer lines" : "Show \(hidden) more line\(hidden == 1 ? "" : "s")") { expanded.toggle() }
                                .buttonStyle(.plain).font(Theme.caption.weight(.medium)).foregroundStyle(Theme.accentText)
                        }
                    }
                    .padding(Space.s).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    if p.complete == false {
                        Text("Can’t read the whole prompt (\(p.problem ?? "cut off")). Answer it in the terminal.")
                            .font(Theme.caption).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.oneLine.isEmpty ? (p.question ?? "") : p.oneLine).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                        .lineLimit(1).truncationMode(.tail)
                    if hidden > 0 || p.complete == false || detail.isEmpty {
                        HStack(spacing: 6) {
                            if p.complete == false {
                                Text("can’t read it whole: open the terminal").foregroundStyle(Theme.danger)
                            } else if detail.isEmpty {
                                Text("no command shown: open the terminal").foregroundStyle(Theme.danger)
                            } else {
                                Button(expanded ? "hide" : "+\(hidden) more line\(hidden == 1 ? "" : "s")") { expanded.toggle() }
                                    .buttonStyle(.plain).foregroundStyle(Theme.accentText)
                            }
                        }
                        .font(Theme.caption)
                    }
                    if expanded {
                        ForEach(Array(detail.enumerated()), id: \.offset) { _, l in
                            Text(l).font(Theme.monoSmall).textSelection(.enabled).lineLimit(nil)
                        }
                    }
                }
                .help(([p.question ?? ""] + (p.title.map { [$0] } ?? []) + detail).joined(separator: "\n"))
            }
        } else if prompt != nil {
            Text(s.runtime == "codex" ? "Codex prompt: answer it in the terminal" : "No approval prompt on screen")
                .font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
        } else {
            Text("Reading the prompt…").font(Theme.caption).foregroundStyle(Theme.textTertiary).lineLimit(1)
        }
    }

    func poll() async {
        guard s.status.isWaiting, !s.isHuman else { return }
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(showing ? 4 : 1.5))
        }
    }

    func refresh() async {
        guard !busy else { return }
        let r = await repo.peek(.answerShow(s.name))
        prompt = AnswerResult.from(r) ?? AnswerResult(refused: r.err.trimmed)
        if answeredDigest != nil, answeredDigest != prompt?.digest { answeredDigest = nil }
    }

    func answer(approve: Bool) async {
        guard let p = prompt, p.ok, !stale else { return }
        if approve, !canApprove { return }
        busy = true
        let r = await repo.run(.answer(s.name, approve: approve, digest: p.digest), reportErrors: false)
        busy = false
        let res = AnswerResult.from(r)
        if let res, res.ok {
            outcome = (true, approve ? "✓ Approved: \(p.summary ?? "")" : "✓ Denied. Tell it what to do instead with Tell it….")
        } else if let res, let sent = res.sent {
            answeredDigest = p.digest
            outcome = (false, "Sent \(sent), but the prompt still shows. Open the terminal; the buttons come back when the prompt changes.")
        } else {
            outcome = (false, res?.refused ?? (r.err.isEmpty ? r.out : r.err).trimmed)
        }
        await refresh()
    }
}

/// Claude Code's "do you trust this folder?", which only the person answers, in Claude Code itself:
/// the button opens the agent's terminal with the keyboard on it.
struct TrustAsk: View {
    @Environment(AppModel.self) var app
    let s: TeamSession
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Claude asks if you trust this folder").font(Theme.caption).foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
            Button("Answer…") { app.typeRequest = s.id; app.openTerminal(s.id) }
                .buttonStyle(.primary)
                .help("Open \(s.displayName)’s terminal, ready to type: press ↓, then Return, to say yes")
        }
    }
}

extension AnswerBar where Trailing == EmptyView {
    init(repo: RepoModel, s: TeamSession, large: Bool = false) {
        self.init(repo: repo, s: s, large: large) { EmptyView() }
    }
}

/// Free text for a waiting agent. With a prompt showing it is answered "No" first (the agent stops
/// and reads your text as its next prompt); otherwise the text goes the usual `af msg` way.
struct TellItSheet: View {
    let repo: RepoModel
    let s: TeamSession
    let prompt: AnswerResult?
    let done: (String) -> Void
    @Environment(\.dismiss) var dismiss
    @Local private var text = ""
    @Local private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tell \(s.displayName)").font(Theme.title)
            if let p = prompt {
                Text("Denies “\(p.oneLine)”, then sends this as its next instruction.")
                    .font(Theme.small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            MentionField(repo: repo, text: $text, placeholder: "What should \(s.displayName) do instead?", minHeight: 110)
            if let error { Text("✕ \(error)").font(Theme.small).foregroundStyle(Theme.danger) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                RunButton(title: prompt == nil ? "Send" : "Deny and send", prominent: true) { await send() }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 480)
    }

    func send() async {
        if let p = prompt {
            let r = await repo.run(.answer(s.name, approve: false, digest: p.digest), reportErrors: false)
            let res = AnswerResult.from(r)
            // Refused because the prompt is already gone is fine: the agent no longer waits on it.
            if res?.ok != true, !(res?.refused ?? "").contains("not showing an approval prompt") {
                let why = res?.refused ?? (r.err.isEmpty ? r.out : r.err).trimmingCharacters(in: .whitespacesAndNewlines)
                error = res?.sent != nil
                    ? "Sent “No”, but the prompt still shows: open the terminal. Your text is kept."
                    : "Couldn’t deny the prompt: \(why.isEmpty ? "no reason given" : why). Your text is kept."
                return
            }
            try? await Task.sleep(for: .milliseconds(600))  // let Claude Code return to its input box
        }
        let r = await repo.run(.msg(s.name, text, ticket: s.ticket), reportErrors: false)
        switch Delivery.from(r) {
        case .delivered: done(prompt == nil ? "✓ Sent to \(s.displayName)" : "✓ Denied and told \(s.displayName)"); dismiss()
        case .queued: done("◔ Queued for \(s.displayName)’s next turn"); dismiss()
        case .failed(let e): error = e
        }
    }
}
