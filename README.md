<p align="center">
  <img src="docs/media/logo.png" width="92" alt="">
</p>
<h1 align="center">Agent Factory</h1>
<p align="center"><strong>Run Claude Code teams in parallel. Decide what lands on main.</strong></p>

<p align="center">
  <a href="docs/media/demo.mp4"><img src="docs/media/demo.gif" width="896" alt="Two leads coordinate four engineers. A lead asks for approval, a cart fix moves to Done, and a new engineer takes the next ticket."></a>
</p>
<p align="center">
  <img src="docs/media/badges.png" width="430" alt="macOS 14+ · Claude Code · Python 3.10+ · tmux">
</p>
<p align="center">
  <a href="docs/media/demo.mp4">Watch with sound · 36s · 1080p</a> &nbsp; · &nbsp;
  <a href="#quick-start">Quick start</a> &nbsp; · &nbsp;
  <a href="#screenshots">Screenshots</a>
</p>

## Why

When six agents are working, which one needs you? Agent Factory puts the whole repo on one canvas. See who owns each ticket, open a live terminal, and review the exact commit a lead wants to merge.

<table>
  <tr>
    <td width="50%" valign="top"><strong>Split the work</strong><br>Give each lead a team. Every engineer gets a separate branch and Git worktree.</td>
    <td width="50%" valign="top"><strong>Assign by @mention</strong><br>Tag an engineer in a ticket. Type a new name to start an agent with your comment as its first instruction.</td>
  </tr>
  <tr>
    <td valign="top"><strong>Step into any terminal</strong><br>Click a card to watch output. Switch to Type to take the keyboard. Agents keep running when you quit the app.</td>
    <td valign="top"><strong>Approve each merge</strong><br>See the ticket’s changed files, its test command and the ownership check, then Approve, Deny or Tell it what to change. Only you can answer: agents can’t press the buttons for each other.</td>
  </tr>
</table>

## How it works

<img src="docs/media/workflow.png" width="896" alt="Web and API leads each oversee two engineers. Every agent has its own window in the repo’s tmux session. Tickets, handoffs and work logs live in Git under agentops/.">

Every agent runs in its own window in the repo’s tmux session. The Mac app and the `af` CLI share the same files. Commit `agentops/` to keep tickets, handoffs and work logs with the code. Agent Factory itself lives in `~/.agent-factory`.

## Quick start

**60 seconds after the first build.** Start with macOS 14+, Command Line Tools, Git, Python 3.10+, tmux 3.2+ and a signed-in Claude Code CLI. Landing pull requests also requires a signed-in GitHub CLI.

**1. Install the Mac app.** Run this from the root of your Agent Factory clone.

```sh
mac/scripts/build-app.sh --install
```

The app opens and installs `af`. The first build can take a few minutes.

**2. Set up your project.** Run these commands in the Git repo where your team will work.

```sh
export PATH="$HOME/.agent-factory/bin:$PATH"
af init
```

Keep the export in your shell profile for future terminals. Review `agentops/config` and commit the setup files before starting your team.

**3. Start the first lead.** Use the same shell so it can find `af`.

```sh
af up
```

Choose **Open Repo** in the app and select your project. Open **Board**, create a ticket, then tag an engineer in a comment.

## Good to know

- **Permissions.** Agents start with your Claude Code permission settings (`af` passes no `--permission-mode`). Agent Factory’s guards block the risky commands and ask you before anything lands on main; keep your Bash allow list narrow and turn on branch protection for main on GitHub.
- **Conversation logs are committed.** Every turn’s prompt and reply goes to `agentops/conversations/` and is pushed when a lead lands a ticket. Don’t paste secrets into an agent; `land` refuses to push logs that contain a known key format or a `.env` value.
- **Transcripts are copied** to `claude-code-transcripts/` in the repo (gitignored) and to `~/claude-archive/`.
- **Codex** support is parked in this version.
- **Uninstall:** quit the app, delete it, and `rm -rf ~/.agent-factory`. See [the harness guide](harness/README.md#uninstall).

## Screenshots

| [Agents](docs/media/canvas.png) | [Board](docs/media/board.png) |
| :--- | :--- |
| [![Two teams with a review request on lead-web](docs/media/canvas.png)](docs/media/canvas.png) | [![The cart fix in Done alongside work in progress](docs/media/board.png)](docs/media/board.png) |
| **[Review](docs/media/review.png)** | **[Terminal](docs/media/terminal.png)** |
| [![Pre-checks for the cart fix and the lead’s approval prompt](docs/media/review.png)](docs/media/review.png) | [![Live search tests beside the team canvas](docs/media/terminal.png)](docs/media/terminal.png) |

[Mac app guide](mac/README.md) · [Roles, tickets and guardrails](harness/README.md)

## License

[MIT](LICENSE). The bundled Inter and JetBrains Mono fonts keep their own licences, in `mac/Resources/Fonts/`.

---

Built by [Vishruth Shambhat](https://vshamb.dev). More about this one [on my site](https://vshamb.dev/projects/agent-factory).
