# Agent Factory for Mac

A native SwiftUI app that shows and drives an agent-factory team: the Agents canvas, Board, tickets,
Sessions with live tmux terminals (Watch or Type), Messages, Shared notes, Land, Stand-up,
notifications and a menu bar item. Overview, Teams and Assign are folded into Agents and Board; a
switch in Settings brings them back to the sidebar. The files under `agentops/` stay the source of truth; the app
writes only through `af` (plus `agentops/away-minutes`) and never runs a real `land` itself.

The app carries agent-factory inside it (`Contents/Resources/agent-factory`: `install.py` and
`harness/`) and installs or updates it in `~/.agent-factory` at every launch; commands run as
`~/.agent-factory/current/bin/af`. Nothing goes into a repo but its records and settings. A repo
without `agentops/config` shows **Set Up** (`af init`); one with the old in-repo code shows
**Migrate** (`af migrate`). During `swift run`, set `AFAPP_HARNESS` to an agent-factory checkout.

## Build

Needs macOS 14+, the Command Line Tools (no Xcode), tmux 3.2+ and python3.

    scripts/build-app.sh            # → build/out.noindex/Agent Factory.app (release, ad-hoc signed)
    scripts/build-app.sh --install  # same, then move to /Applications and open it
    swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
                                    # parser golden tests (the flag finds swift-testing's macros without Xcode)
    swift run TermCheck <socket>  # Phase 1 tmux check (run scripts/fake-team.sh <socket> first)

## Try it on a demo team

    python3 scripts/make-fixtures.py --keep /tmp/demo      # a throwaway shop-web repo
    scripts/fake-team.sh afdemo agents-shop-web            # fake agents in tmux (session name: tmux_session in its config)
    AFAPP_TMUX_SOCKET=afdemo AFAPP_REPO=/tmp/demo/shop-web "build/out.noindex/Agent Factory.app/Contents/MacOS/AgentFactory"

## Recording a demo

`AFAPP_RECORD=<folder>` makes the app write its own window as PNG frames (`AFAPP_RECORD_FPS`, default
20; `AFAPP_WINDOW=1440x900` sets the window size). It draws only its own window, so it needs no screen
recording permission. Turn the frames into a video with ffmpeg:

    ffmpeg -framerate 20 -i <folder>/f%05d.png -vf scale=1920:-2,format=yuv420p -c:v libx264 -crf 20 demo.mp4

## Notes

- `Local` is a typealias for SwiftUI's `State`: the macOS 27 SDK makes `@State` a macro whose plugin
  ships only with Xcode, so the views use `@Local` to build with the Command Line Tools.
- Icon: `swift scripts/make-icon.swift Resources` then `iconutil -c icns`. Fonts: Inter and
  JetBrains Mono (SIL OFL, licences in `Resources/Fonts`), registered for the app's process only.
