# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed
- adr-bootstrap no longer caps its foundation set at ten ADRs. It drafts one for every decision in scope that warrants an ADR, ranked by how much code each governs, and a large set is answered the way 2.2.0 added: Accept all, group by group, or in a review file. A pattern the code follows only in part is drafted only when it's clear which way the code is going, and is otherwise named in the report as undecided

## [2.2.0] - 2026-12-01

### Changed
- adr-bootstrap no longer has you read and tick every draft. It lists each in one line (title, MUST and SHOULD counts, scope) and asks once: Accept all (recommended), Review one by one (Accept, Edit or Skip, with the full text only there), or Choose some. Past about 15 drafts it groups them by area and asks per group, and for 100 or more, or whenever you'd rather choose in your editor, it writes a review file under `docs/adr/drafts/` with a `keep` column and creates what you keep. Converting many files with `normalize` asks a question shared by many files once, grouped the same way, instead of once per file. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap#your-picks)

## [2.1.3] - 2026-12-01

### Changed
- The plugin marketplace lists austin@actual.ai as its contact address

## [2.1.1] - 2026-12-01

### Fixed
- In a repository with hundreds of ADRs that aren't normalized, the prompt hook no longer times out on every prompt: it reads the refresh's report in linear time, 1.2 s instead of 13 s for a report of about 200 KB. A report a hook claimed and then was killed before reading is handed on at the next prompt instead of being left behind. See [Hooks](https://docs.actual.ai/plugin/hooks#the-rule-file-refresh)

## [2.1.0] - 2026-12-01

### Changed
- When `docs/adr/` holds ADRs in another format, the plugin offers to convert them with `actual adr normalize` instead of offering `adr-bootstrap`, which drafted them again beside the originals. The `adr-bootstrap` skill now converts those files first, after a dry run and only on your yes, and drafts only decisions they don't already cover. The offer to convert needs Actual CLI newer than 0.18.0; with an older CLI, `adr-bootstrap` still converts first when it runs. See [ADRs in another format](https://docs.actual.ai/plugin/skills/adr-bootstrap#adrs-in-another-format)
- When `docs/adr/` holds many files written elsewhere, such as hundreds a tool generated, `adr-bootstrap` offers a foundation set drafted from them as well as converting them all. The drafts name the files they came from, and once they're created it offers to move the originals out of `docs/adr/` with `git mv`, only on your yes. See [ADRs in another format](https://docs.actual.ai/plugin/skills/adr-bootstrap#adrs-in-another-format)

## [2.0.0] - 2026-12-01

### Changed
- The plugin's ids follow its name: plugin `actual-cli` is now `actual`, marketplace `actual-cli-skills` is now `actual-ai`, and the repository is `actual-software/actual-plugin`. See [Install the plugin](https://docs.actual.ai/install-plugin)
- The override command is `/actual:override`, and the checks' denials name it that way whichever Actual CLI wrote them. See [Slash command](https://docs.actual.ai/plugin/slash-command) and [Hooks](https://docs.actual.ai/plugin/hooks)
- The drafting skills run as `/actual:adr-draft` and `/actual:adr-bootstrap` in Claude Code. See [The adr-draft skill](https://docs.actual.ai/plugin/skills/adr-draft) and [The adr-bootstrap skill](https://docs.actual.ai/plugin/skills/adr-bootstrap)
- The `actual` and `adr-draft` skills show a signed-out rule id with eight hex digits of the decision id, such as `R-0B6F2A1E-001`, the form Actual CLI 0.18.0 prints and `actual adr update` takes. Needs Actual CLI 0.18.0. See [Write and draft decisions](https://docs.actual.ai/guides/write-and-draft-decisions) and [The actual skill](https://docs.actual.ai/plugin/skills/actual)

## [1.15.0] - 2026-11-29

### Changed
- The plan and implementation gates rank the candidate rules before they judge. With Actual CLI 0.18.0 or later, `plan-check` and `impl-check` run from the gates ask your configured model to score the rules their first pass found, whenever it found more than the check judges, and the judge then reads only the rules that scored as applying: over 25 merged pull requests, a larger share of the rules judged were ones that govern the change. The rank keeps to 35 seconds and falls back to the first pass when it misses, and the gates' hook timeout is now 200 seconds (was 180) to make room for it. Set `ACTUAL_GATE_RANK=off` to skip the rank and keep the judge as each check's only model call. See [Settings](https://docs.actual.ai/plugin/settings) and [Hooks](https://docs.actual.ai/plugin/hooks)

## [1.14.0] - 2026-11-27

### Added
- Before anything else, every hook except the session-end one brings `.actual/rules/` in step with your decisions, the accepted ADRs in `docs/adr/` signed out and your decisions in Actual AI signed in, so a newly published decision reaches the checks and briefing within minutes. On tool calls it runs at most once every five minutes per repository. `ACTUAL_ADR_REFRESH=off` turns it off and `ACTUAL_ADR_REFRESH_EVERY` sets the interval in seconds. Needs Actual CLI 0.17.0; signed in, a repository whose decisions Actual AI can't read within a second keeps its rule files until the CLI release that reads only what changed. See [Hooks](https://docs.actual.ai/plugin/hooks#the-rule-file-refresh)
