---
version: 2
name: 660fe735-6764-4c0b-9df4-3d69c41cf169-name-the-plugin-its-marketplace-and-its-repository-for-the-actual-ai-brand
description: Name the plugin, its marketplace and its repository for the Actual.AI brand
metadata:
  actual:
    adr_id: 660fe735-6764-4c0b-9df4-3d69c41cf169
    status: accepted
  scope:
    root: .
    paths:
      - .claude-plugin/**
      - .codex-plugin/**
      - commands/**
      - hooks/override-dialog.js
      - hooks/plan-gate.sh
      - hooks/impl-gate.sh
---

# Name the plugin, its marketplace and its repository for the Actual.AI brand

Status: accepted
Date: 2026-12-01
Deciders: actual-skill maintainers

## Context

- Users type the plugin's identifiers in every install and update command. Both hosts key settings, install records, cache folders and every command and skill name on them, so changing an identifier after launch breaks existing installs and every copy of the install line at once.
- Neither Claude Code nor Codex can alias a marketplace, and Codex ignores Claude Code's `renames` map, so no rename can be hidden from users. Codex also refuses a `.codex-plugin/plugin.json` whose name differs from the marketplace entry's.
- The 2026-11-23 Product Vision meeting recorded that the repository name and the plugin name should match. On 2026-11-25 the owner chose `actual-plugin` for the repository and `actual` for the plugin id. TBD (owner): why the two names differ.
- Several identifiers share the strings `actual-cli` or `actual-skill` but belong to other things. Renaming the CLI would split its telemetry history, and renaming the web app's CLI sign-in client id would sign every CLI out.

## Decision

1. MUST: The plugin id is `actual`, the marketplace id is `actual-ai` and the repository is `actual-software/actual-plugin`, and the marketplace entry and both plugin.json files carry the same plugin name. The diff shows this in `.claude-plugin/marketplace.json`, `.claude-plugin/plugin.json` and `.codex-plugin/plugin.json`.
2. MUST_NOT: A change renames the plugin id, the marketplace id or the repository unless a new ADR supersedes this one.
3. MUST_NOT: A change renames the identifiers that only share the old strings: the CLI's own name `actual-cli` (its crate, telemetry source and user agent), the web app's CLI sign-in client id, the cache folder `~/.cache/actual-skill`, the Codex override command `actual override` and the ClawHub variant.
4. MUST: The plugin shows its override command as `/actual:override` and sends the CLI the bare `/override`, and the CLI's runtime text names only the bare `/override`, which the plugin presents as `/actual:override`, so no CLI release depends on the plugin id. The diff shows the bare form in every prompt `hooks/override-dialog.js` passes to `check-override`, and the presentation rewrite in `hooks/plan-gate.sh`, `hooks/impl-gate.sh` and `hooks/override-dialog.js`.

## Rationale

- Renaming once before launch costs less than any later rename, because no alias exists and every rename strands existing installs.
- Keeping the CLI's input and output on the bare `/override` decouples CLI releases from the plugin's name. Any future rename touches the plugin alone.
- Freezing the identifiers that share the old strings keeps the CLI's telemetry history whole and keeps every CLI signed in.

## Consequences

Positive:
- The install line reads `/plugin install actual@actual-ai` in Claude Code and `codex plugin add actual@actual-ai` in Codex, and future CLI releases carry no plugin name.

Negative:
- The repository name and the plugin id differ, which departs from what the 2026-11-23 Product Vision meeting recorded.
- Existing marketplace registrations, and the first command of old install lines, resolve `actual-software/actual-skill` only through GitHub's redirect, so that name is retired for good: nobody creates, fork-renames or transfers a repository to it.
- An existing install moves only with four commands: remove the plugin, remove the marketplace, add the marketplace again, then install the new id.
- The plugin keeps a permanent rewrite that shows the CLI's bare `/override` as `/actual:override`.


## References

- `.claude-plugin/marketplace.json`, `.claude-plugin/plugin.json` and `.codex-plugin/plugin.json`
- `hooks/override-dialog.js`, `hooks/plan-gate.sh` and `hooks/impl-gate.sh`
- https://docs.actual.ai
