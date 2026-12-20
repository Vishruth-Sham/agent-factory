import AgentFactoryCore
import SwiftUI

/// Approve, Deny and Tell it… for an agent that waits on you, without opening its terminal.
///
/// The prompt is read from the agent's own pane by `af answer <name> --show` (polled while the agent
/// waits: a guard marks the session waiting a moment before Claude Code draws the prompt), and shown
/// so you see what you approve. Approve and Deny run `af answer <name> approve|deny --expect <that
/// text>`, which refuses if the pane no longer shows the same prompt. Tell it… denies a showing
/// prompt and then sends your text with `af msg`, i.e. "No, and here is what to do instead".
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

    var showing: Bool { prompt?.ok == true }

    var body: some View {
        VStack(alignment: .leading, spacing: large ? Space.s : 6) {
            promptView
            HStack(spacing: 6) {
                Button { Task { await answer(approve: true) } } label: {
                    HStack(spacing: 5) {
                        if busy { ProgressView().controlSize(.mini).tint(.white) }
                        Text("Approve")
                    }
                }
                .buttonStyle(.primary).disabled(busy || !showing)
                .help(showing ? "Choose “1. Yes” (this once) in \(s.displayName)’s prompt" : "No approval prompt on screen")
                Button("Deny") { Task { await answer(approve: false) } }
                    .buttonStyle(.ghost).disabled(busy || !showing)
                    .help("Choose “No” in \(s.displayName)’s prompt")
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
                        ForEach(Array((p.detail ?? []).prefix(8).enumerated()), id: \.offset) { _, l in
                            Text(l).font(Theme.mono).textSelection(.enabled)
                        }
                    }
                    .padding(Space.s).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                }
            } else {
                Text(p.oneLine).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.tail)
                    .help(([p.question ?? ""] + (p.title.map { [$0] } ?? []) + (p.detail ?? [])).joined(separator: "\n"))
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
    }

    func answer(approve: Bool) async {
        guard let p = prompt, p.ok else { return }
        busy = true
        let r = await repo.run(.answer(s.name, approve: approve, expect: p.summary), reportErrors: false)
        busy = false
        let res = AnswerResult.from(r)
        if let res, res.ok {
            outcome = (true, approve ? "✓ Approved: \(p.summary ?? "")" : "✓ Denied. Tell it what to do instead with Tell it….")
        } else if let res, res.sent != nil {
            outcome = (false, "Sent \(res.sent!), but the prompt still shows. Open the terminal.")
        } else {
            outcome = (false, res?.refused ?? (r.err.isEmpty ? r.out : r.err).trimmed)
        }
        await refresh()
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
            let r = await repo.run(.answer(s.name, approve: false, expect: p.summary), reportErrors: false)
            let res = AnswerResult.from(r)
            // Refused because the prompt is already gone is fine: the agent no longer waits on it.
            if res?.ok != true, !(res?.refused ?? "").contains("not showing an approval prompt") {
                error = res?.refused ?? "couldn’t deny the prompt"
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
