# Contributing

## Bump the plugin version in every user-facing pull request

The plugin ships to two agents, Claude Code and Codex, and each updates an installed copy only when the manifest's `version` changes. Claude Code compares `version` in [`.claude-plugin/plugin.json`](.claude-plugin/plugin.json) with the installed copy, for auto-update and for `claude plugin update`. Codex reads [`.codex-plugin/plugin.json`](.codex-plugin/plugin.json) and installs each version into a cache folder of its own, `~/.codex/plugins/cache/<marketplace>/<plugin>/<version>/`, so it keeps running the old folder until the version moves. A change merged without a new version reaches people who install afterwards, and nobody who already has the plugin gets it until a later pull request raises the version. Merging to `main` is the release.

The hook scripts are shared, so the two manifests carry one version, and a pull request raises both together; the hook harness fails when they differ. A pull request that changes anything under these paths raises it, in the same pull request:

- `hooks/`, including `hooks/lib/`, `hooks/hooks.json`, `hooks/codex-hooks.json` (which stays empty), `hooks/codex-user-hooks.json` and the mod, `hooks/register.js`
- `skills/`
- `commands/`
- `.claude-plugin/`
- `.codex-plugin/`
- `assets/`, which the Codex manifest names for its logo

When the plugin gains another component either agent loads, such as an `agents/` directory or a `.mcp.json`, add its path to this list.

Everything else can merge without a bump, because none of it changes what runs in a session. That covers the tests that sit under `hooks/` (`hooks/tests/` and the `*.test.ts` files) and the docs.

A pull request that raises the version needs an approving review from a teammate, because [`.github/CODEOWNERS`](.github/CODEOWNERS) owns `.claude-plugin/` and `.codex-plugin/`. It owns `.github/workflows/` too, since a workflow on `main` can use the app key that tags releases, so a pull request that changes a workflow needs one as well. Any other pull request can merge without one.

### Keep the Codex hook entries stable

Codex loads no hooks from the plugin. The CLI copies each release to `~/.actualai/actual/codex-plugin/<version>/`, points `codex-plugin/current` at it, and writes the entries in [`hooks/codex-user-hooks.json`](hooks/codex-user-hooks.json) into the user's `~/.codex/hooks.json`, with `${ACTUAL_CODEX_PLUGIN}` replaced by the path of `current`. Codex trusts each of those entries by its command, timeout, matcher and position, not by the scripts behind it. So a release that changes only the scripts never asks users to trust the hooks again, and one that adds, removes or reorders an entry, or changes its command, matcher or timeout, does. Change those only when the behavior needs it, and say so in the changelog. Two rules hold even then:

- Keep the number of groups each event lists. The CLI rewrites its groups where they stand, so a template with fewer groups for an event moves the user's later groups, which Codex then asks them to trust again.
- Keep every hook script that a released template names, at the same path. A thread that is already running keeps calling the old commands through `current` after the CLI swaps in a new version.

### Choosing the number

Raise the minor number for something new, such as a hook, a mod feature or a skill capability; 1.3.0 added the implementation gate. A fix, or a change to something that already exists, raises the patch number, the way 1.4.1 stopped `turn-start.sh` running on a CLI too old for it. Bump in a commit of its own on top of the change, `chore(release): bump plugin version to X.Y.Z`, so the history shows where each release starts.

### Check the number again before you merge

Two pull requests that raise the version to the same number merge without a conflict, because git sees the same edit on both sides. The second to merge ships under a version people may already have. Anyone who updated between the two merges doesn't get it until the version moves again. So before you merge, compare your `version` with the one on `main`, and raise it again if `main` already has it.

## Record each user-facing change in CHANGELOG.md

[CHANGELOG.md](CHANGELOG.md) uses the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) format, as actual-cli's does. Each pull request that the [documentation ADR](docs/adr/dd50a7e0-9a6a-4e55-abdf-8dd77dfba656-update-docs-actual-ai-with-every-user-facing-plugin-change.md) covers adds a line under `## [Unreleased]`, in an `Added`, `Changed` or `Fixed` group. The line says what changed for someone using the plugin and links the docs.actual.ai page that its docs pull request updates:

```markdown
### Changed
- <What changed, for someone using the plugin>. See [<Page title>](https://docs.actual.ai/plugin/<page>)
```

A change that needs a newer Actual CLI names that minimum version in the same line.

Merging to `main` is the release, so the commit that bumps the version also moves the lines under `## [Unreleased]` to a heading for the new version, `## [X.Y.Z] - YYYY-MM-DD`, dated the day it merges. When you raise the number again before merging, change the heading with it.

## Tags and GitHub Releases

Merging a version bump to `main` also tags it and publishes a GitHub Release for it. When a push to `main` changes either plugin manifest, [`tag-release.yml`](.github/workflows/tag-release.yml) reads the version and tags the merged commit `v<version>` with the release GitHub App's token. The tag starts [`release.yml`](.github/workflows/release.yml), which publishes a GitHub Release titled with the tag, with the version's section of `CHANGELOG.md` as its notes.

Tag Release does nothing when the version's tag already exists, as after a manifest change that keeps the version. It fails, and tags nothing, when the two manifests carry different versions, when the version isn't newer than the latest release, or when `CHANGELOG.md` has no notes under the version's heading. A version whose run failed that way gets no tag, so fix the cause in a pull request that raises the version again. Release publishes only a tag that is on `main`, matches both manifests and is newer than the latest release. A tag ending in `-alpha`, `-beta`, `-rc` or `-test`, with or without a number after it, publishes nothing.

A pull request that changes either manifest, `CHANGELOG.md` or a release workflow runs Release as a dry run. It reads the version and writes the notes the release would carry to the run's summary, so a missing section shows up before the merge, and it publishes nothing.
