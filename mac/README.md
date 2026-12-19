# Agent Factory for Mac

A native SwiftUI app that shows and drives an agent-factory team: Overview, Teams, Board, tickets,
Sessions with live tmux terminals (Watch or Type), Messages, Shared notes, Assign, Land, Stand-up,
notifications and a menu bar item. The files under `agentops/` stay the source of truth; the app
writes only through `agentops/bin` (plus `agentops/away-minutes`) and never runs a real `land` itself.

## Build

Needs macOS 14+, the Command Line Tools (no Xcode), tmux 3.2+ and python3.

    scripts/build-app.sh          # → build/Agent Factory.app (release, ad-hoc signed)
    swift test                    # parser golden tests against Tests/.../Fixtures
    swift run TermCheck <socket>  # Phase 1 tmux check (run scripts/fake-team.sh <socket> first)

## Try it on a demo team

    python3 scripts/make-fixtures.py --keep /tmp/demo      # a throwaway shop-web repo
    scripts/fake-team.sh afdemo agents-shop-web            # fake agents in tmux
    AFAPP_TMUX_SOCKET=afdemo AFAPP_REPO=/tmp/demo/shop-web "build/Agent Factory.app/Contents/MacOS/AgentFactory"

## Notes

- `Local` is a typealias for SwiftUI's `State`: the macOS 27 SDK makes `@State` a macro whose plugin
  ships only with Xcode, so the views use `@Local` to build with the Command Line Tools.
- Icon: `swift scripts/make-icon.swift Resources` then `iconutil -c icns`. Fonts: Inter and
  JetBrains Mono (SIL OFL, licences in `Resources/Fonts`), registered for the app's process only.
