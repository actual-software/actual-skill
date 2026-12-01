# Evidence for actual-skill#83 and actual-cli#985

Evidence only; this branch holds no code and is not meant to merge.

Builds:
- actual-cli #985 at 375c9badc998a22f367554b9e5f6ef4abfe9f4c3 (`ACTUAL_RELEASE_BUILD=1 cargo build --release`)
- actual-skill plugin-thin-client at 89e599d (8c3d040 adds only a docs sentence)
- Codex 0.172.0 (real TUI in tmux, signed in, isolated `CODEX_HOME`)
- Linux orb x86_64, and macOS 27.2 arm64 with Homebrew 7.0.18

Each `*.png` is a rendered `tmux capture-pane -e` of the real session. Each `*.screen.txt` is the plain-text capture of the same pane, and `logs/` holds the console output of the runs with exit codes.

| Folder | What it shows |
|---|---|
| `codex/fresh/` | Fresh install with `actual plugin update`. One trust prompt (10 hooks), then plugin releases 2.0.1 and 2.0.2 with no re-trust, CLI over budget, offline, refusals and uninstall. Log: `logs/final-cx-fresh.log` |
| `codex/migrate/` | Plugin 1.15.0 (bundled hooks) → 2.0.0. In M2 the upgrade runs and the old path becomes a real directory with an `.actual-bridge` marker; no "Hook failed". M3 asks once for trust (8 hooks). Log: `logs/final-cx-migrate.log` |
| `codex/midswap/` | One thread: turn 1 on 1.15.0 makes 15 hook calls; `actual plugin update` runs; turn 2 makes 0 hook calls and shows no errors. This is the accepted gap. Log: `logs/midswap.log` |
| `codex/cli-behind/` | CLI 0.18.0 with 0.19.0 out: SessionStart runs `update --auto --agent codex --budget 20`, npm installs, and `actual --version` reads 0.19.0. The next thread is clean. Log: `logs/final-cx-cli.log` |
| `codex/refusals/` | Hooks set up the #83 way, one thread per case: current (governed), missing CLI, CLI 0.7.0, CLI below the registry minimum, real plugin 1.13.1 (from before the gate, so it runs), plugin claiming 1.13.0 (refused), `ACTUAL_PLAN_GATE=off`, and the update lock held with no CLI. Log: `logs/codex-refusals.log` |
| `npm-linux/` | The real `npm install -g --prefix … @actualai/actual@latest`, run by `update --auto`, while the turn-start hook fires every ~50 ms. 5 runs per plugin tree. Log: `logs/npm-linux.log` |
| `macos/` | The real Homebrew upgrade on macOS. `brew install actual-software/actual/actual` installs 0.18.0 from GitHub, then `update --auto` runs `brew update` and `brew upgrade` against a local tap serving the #985 build as 0.19.0. 3 runs per tree plus one tmux capture each, and 10 real npm windows per tree. Log: `logs/macos.log` |
| `claude-tui/` | Interactive Claude Code 2.1.331 (TUI in tmux, `--plugin-dir`) on the #985 375c9ba build, Linux. `normal-after`: governed, rule id given, "BRIEFED 1 ADR · 1 rule". `missing-before115` (plugin 1.15.0): the agent itself offers to install, so nothing blocks the turn. `missing-after`: the prompt is blocked with install advice and the off switch. `updating-after`: the prompt is blocked with "The actual CLI is updating right now" |
| `main-92d18f7/` | Rerun on the release build of actual-cli main 92d18f7 (#985 merged; same source tree as 375c9ba, `44b2137`). Codex: migration, midswap, fresh and CLI-behind. Claude Code: normal, missing and updating. Results match 375c9ba. Logs in `main-92d18f7/logs/` |
