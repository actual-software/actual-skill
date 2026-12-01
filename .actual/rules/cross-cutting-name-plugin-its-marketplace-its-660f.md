---
version: 2
name: cross-cutting-name-plugin-its-marketplace-its-660f
description: Name the plugin, its marketplace and its repository for the Actual.AI brand
metadata:
  actual:
    adr_id: 660fe735-6764-4c0b-9df4-3d69c41cf169
    status: accepted
    source:
      origin: local
      path: docs/adr/660fe735-6764-4c0b-9df4-3d69c41cf169-name-the-plugin-its-marketplace-and-its-repository-for-the-actual-ai-brand.md
      digest: sha256:ea114a4e19e109651906d68fd8408613192af029a2d050f9eea003092e0a51f3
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

Scope: applies to `.claude-plugin/**`, `.codex-plugin/**`, `commands/**`, `hooks/override-dialog.js`, `hooks/plan-gate.sh`, `hooks/impl-gate.sh`.

### Rules

- **R-660FE735-001** MUST: The plugin id is `actual`, the marketplace id is `actual-ai` and the repository is `actual-software/actual-plugin`, and the marketplace entry and both plugin.json files carry the same plugin name. The diff shows this in `.claude-plugin/marketplace.json`, `.claude-plugin/plugin.json` and `.codex-plugin/plugin.json`.
- **R-660FE735-002** MUST NOT: A change renames the plugin id, the marketplace id or the repository unless a new ADR supersedes this one.
- **R-660FE735-003** MUST NOT: A change renames the identifiers that only share the old strings: the CLI's own name `actual-cli` (its crate, telemetry source and user agent), the web app's CLI sign-in client id, the cache folder `~/.cache/actual-skill`, the Codex override command `actual override` and the ClawHub variant.
- **R-660FE735-004** MUST: The plugin shows its override command as `/actual:override` and sends the CLI the bare `/override`, and the CLI's runtime text names only the bare `/override`, which the plugin presents as `/actual:override`, so no CLI release depends on the plugin id. The diff shows the bare form in every prompt `hooks/override-dialog.js` passes to `check-override`, and the presentation rewrite in `hooks/plan-gate.sh`, `hooks/impl-gate.sh` and `hooks/override-dialog.js`.
