# Instructions for coding agents

This repository is the Actual.AI Plugin for Claude Code and Codex: the skills in `skills/`, the hooks and the mod (`hooks/register.js`) in `hooks/`, the slash command in `commands/` and the manifests in `.claude-plugin/` and `.codex-plugin/`. The documentation for the plugin and the Actual CLI is at [docs.actual.ai](https://docs.actual.ai). Its [llms.txt](https://docs.actual.ai/llms.txt) lists every page, and each page also serves its markdown at its address with `.md` added.

- The repository's architecture decisions are in [`docs/adr/`](docs/adr/), and the rule files the plugin's checks read are in `.actual/rules/`.
- Read [CONTRIBUTING.md](CONTRIBUTING.md) before changing what the plugin ships. It says when to raise the version in both manifests and how to record a change in [CHANGELOG.md](CHANGELOG.md).
- `bash hooks/tests/run.sh` tests the hooks, and `CLAUDE_CODE_ENABLE_FUNCTION_HOOKS=1 claude plugin test .` tests the mod. Neither needs the network or an installed Actual CLI.
