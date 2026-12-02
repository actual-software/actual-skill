# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [3.6.1] - 2026-12-02

### Changed
- The actual, adr-draft and adr-bootstrap skills describe `actual adr create --all` as Actual CLI 0.20.0 runs it: each file marked accepted is published at once and renamed to the decision's names, also when your agent runs it, and a file whose scope or publish step failed is sent again on the next run. Before asking whether to run it, the agent now names which of the files are marked accepted and will govern in Actual AI at once. The skills no longer mention `--json`'s `merged` and `waits_for_merge`, which that release removes. Plugin version 3.6.1. See [Send every decision file to Actual AI](https://docs.actual.ai/guides/write-and-draft-decisions#send-every-decision-file-to-actual-ai), updated in [docs#56](https://github.com/actual-software/docs/pull/56)

## [3.6.0] - 2026-12-02

### Changed
- Your decisions reach Actual AI and your teammates without GitHub. Signed in, in a repository with decisions, the actual CLI adds it to Actual AI by itself and shares the decisions in `docs/adr/` with your team; your agent tells you once, with how to undo it. When it can't, or `CI` is set, the checks keep following `docs/adr/` and your agent tells you to run `actual repo add`. If an admin removed the repository, your agent says so and adds it back only when you ask. Your agent no longer asks you to connect a repository, and can use `actual repo show` (which repository a checkout uses), `actual repo add` and `actual repo link`, which writes `.actual/repo.json` for you to commit. Actual AI's pull request that writes rule files comes only for a repository connected to GitHub. Needs actual 0.20.0 or later. See [Install the plugin](https://docs.actual.ai/install-plugin), [Hooks](https://docs.actual.ai/plugin/hooks) and [Write and draft decisions](https://docs.actual.ai/guides/write-and-draft-decisions)

## [3.5.5] - 2026-12-02

### Changed
- The plugin now needs actual 0.19.2 or later, the first release that updates a bun or pnpm install itself. In a repository with rule files, an older CLI is blocked with the command for how it was installed, such as `pnpm add -g '@actualai/actual@>=0.19.2'` or `bun add -g @actualai/actual@latest`, and after that one upgrade the CLI keeps itself current. When a session starts with a CLI older than the plugin needs, the plugin first clears what the CLI's update check remembers, its registry answer and today's tries, so a Homebrew, npm or downloaded 0.19.0 or 0.19.1 that would have waited up to a day for its next check upgrades as the session starts and isn't blocked. Prompts don't retry it. Plugin version 3.5.5. See [Install the plugin](https://docs.actual.ai/install-plugin#requirements) and [When the plugin blocks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)

## [3.5.4] - 2026-12-02

### Changed
- Installing the plugin is now one clear path for you and your agent. The README's Getting started says the plugin does nothing without the actual CLI, so installing the plugin includes installing it, and ends with running `/actual:adr-bootstrap` in each repository. It says every setting works as it is, so the installer's options form or "not yet set" note needs nothing from you, and it moves signing in, Claude Code's auto-update and adding one decision by hand under Optional. When you ask your agent to install the plugin or the CLI, the `actual` skill installs the CLI as part of it, with npm or Homebrew.
- In Claude Code, in a repository without rules, the first prompt of each session tells the agent when the actual CLI is missing, which used to go unsaid while the plugin did nothing. If you asked it to install or set up Actual, it installs the CLI as part of that; otherwise it mentions it once and offers. See [Install the plugin](https://docs.actual.ai/install-plugin)

## [3.5.1] - 2026-12-02

### Fixed
- When the actual CLI is older than the plugin needs, or installed but doesn't run, the message names the command for how you installed it: Homebrew, npm, bun (`bun add -g @actualai/actual@latest`) or pnpm (`pnpm add -g '@actualai/actual@>=0.19.1'`, so a minimum release age can't pick an older release). Before, it named Homebrew's and npm's commands, and npm's installs a second copy beside a bun or pnpm one. A release build you downloaded is told to run `actual self-update`, which replaces it with the signed release, as the CLI reports for itself from 0.19.0 (`actual version --json`). Anything it can't tell, such as a build from source, keeps naming both. Plugin version 3.5.1. See [Hooks](https://docs.actual.ai/plugin/hooks#when-the-plugin-blocks)

## [3.5.0] - 2026-12-02

### Changed
- adr-bootstrap's survey for the decisions your ADRs don't cover, its third step, also reads `.claude/rules/`, beside the code, its history and your coding-agent sessions. A rule there that states an architectural or cross-cutting decision no ADR covers becomes a draft that names the file it came from; adr-bot's copies of its own ADRs, and rules about how your agent works, are left out. Once the drafts you pick are created as accepted ADRs, it offers to remove the rules they now carry from `.claude/rules/`, so Claude Code doesn't keep loading a second copy that won't change with the ADR; a rule whose ADR is a draft stays. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap)
- When adr-draft deletes an ADR, it names any copy of it under `.claude/rules/`, such as the one adr-bot wrote, which `actual adr delete` doesn't touch, and asks in the same question whether to remove that too. See [adr-draft](https://docs.actual.ai/plugin/skills/adr-draft)
- When you ask the actual skill to convert adr-bot's ADRs with `actual adr normalize --legacy`, it offers, once each is converted as accepted, to remove its `.claude/rules/` copy, which would repeat it. See [The actual skill](https://docs.actual.ai/plugin/skills/actual)

## [3.4.0] - 2026-12-02

### Changed
- adr-bootstrap sets up the ADRs a repository already has before it drafts new ones, in three steps. First it looks in `docs/adr/` and in the folders other ADR tools use (adr-tools' `doc/adr/` or the folder `.adr-dir` names, MADR's `docs/decisions/`, log4brains' `adrFolder`, Backstage's `backstage.io/adr-location`, and `docs/adrs/`, `docs/architecture/decisions/`, `architecture/decisions/`, `adr/` and `decisions/`), and asks once whether to convert every ADR the CLI reads on its own. On a yes it moves the ones outside `docs/adr/` there with `git mv`, points the tool's setting at `docs/adr/`, and runs `actual adr normalize`, whose own model writes the policies of a decision written as prose. Next it goes through the ADRs that still have questions with you. Last, whatever happened before, it asks whether to draft ADRs for what they don't cover. Plugin version 3.4.0. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap)
- When the session-start refresh finds ADRs in another format and no decision governing the repository, your agent offers adr-bootstrap, which converts them before it drafts anything, and the `actual` skill answers that recommendation the same way. It used to offer `actual adr normalize` alone and keep adr-bootstrap out. Each offer is still made once a session and starts only on a yes. See [Hooks](https://docs.actual.ai/plugin/hooks)
- adr-bootstrap no longer has you read and tick every draft. It lists each in one line (title, MUST and SHOULD counts, scope) and asks once: Accept all (recommended), Review one by one (Accept, Edit or Skip, with the full text only there), or Choose some. Past about 15 drafts it groups them by area and asks per group, and for 100 or more, or whenever you'd rather choose in your editor, it writes a review file under `docs/adr/drafts/` with a `keep` column and creates what you keep. The review only adds files there, each marked so `normalize` leaves it alone, and removes only the ones it lists; a later run offers to finish or remove a review left unfinished. Converting many files with `normalize` asks a question shared by many files once, grouped the same way, instead of once per file. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap#your-picks)
- adr-bootstrap no longer caps its foundation set at ten ADRs. It drafts one for every decision in scope that warrants an ADR, ranked by how much code each governs, and a large set is answered as the line above describes: Accept all, group by group, or in a review file. A pattern the code follows only in part is drafted only when it's clear which way the code is going, and is otherwise named in the report as undecided. See [adr-bootstrap](https://docs.actual.ai/plugin/skills/adr-bootstrap)

## [3.2.1] - 2026-12-02

### Changed
- The `actual` skill's links to the Actual CLI's documentation (ADR commands, adr-bot and the Advisor, further reading) point to docs.actual.ai, where those pages moved. This repository's docs pages, which only pointed there, are removed; the README, AGENTS.md and CLAUDE.md point to docs.actual.ai, and the decisions stay in `docs/adr/`. See [The actual skill](https://docs.actual.ai/plugin/skills/actual)

## [3.2.0] - 2026-12-01

### Changed
- When a check blocks in Claude Code, the dialog says which architecture decision the work breaks, by title, each rule with its level and where the check found it, and a link to the decision in Actual AI for a connected checkout. Its choices are "Fix it: Claude changes the code to follow your ADRs (Recommended)" and "Keep my changes: record an exception for this session" ("revises the plan" and "Keep my plan" for a plan), and the second question asks "why keep it?". Transcript rows say what happened: `BLOCKED` with the decision and where, `EXCEPTION` for what won't block again and why, `PASSED` or `FIXED` with how many rules were checked, and `LET THROUGH` when the round limit let a turn end over a conflict. The plugin now needs actual 0.19.1 or later. [Hooks](https://docs.actual.ai/plugin/hooks)
- In Codex, a session that starts or resumes in a repository with ADRs says "Actual AI checks this repository's changes against its N ADRs."

## [3.1.1] - 2026-12-01

### Fixed
- After a compaction or `/clear` in Claude Code, rules are briefed again on the next read of a file they govern. They were dropped from the agent's context but still counted as shown, so they never came back. The per-session briefing cap now starts over at a compaction or clear too, so a session that reached it is briefed again. In Codex, where the CLI keeps the cap, that needs an Actual CLI newer than 0.19.0. Plugin version 3.1.1. See [Hooks](https://docs.actual.ai/plugin/hooks)

## [3.1.0] - 2026-12-01

### Added
- Switches to turn off the plugin's hooks, all at once or one at a time: the plan check, the check of each turn's changes, rule briefing on file reads and rule briefing on file writes. Each is a row under `/plugin` and a variable, `ACTUAL_HOOKS`, `ACTUAL_PLAN_CHECK`, `ACTUAL_IMPL_CHECK`, `ACTUAL_RULES_BRIEF_READS` and `ACTUAL_RULES_BRIEF_WRITES`, set to `off`. `ACTUAL_PLAN_GATE=off` and `ACTUAL_RULES_BRIEF=off` work as before.

### Changed
- Turning off every hook (`ACTUAL_HOOKS=off`, `ACTUAL_PLAN_GATE=off` or the "Hooks: run Actual's hooks" row) now also hides the session summary row above the prompt in Claude Code, which used to stay. When the CLI can't govern a session, the message now names `ACTUAL_HOOKS=off` as the way to work without Actual. Plugin version 3.1.0. See [Settings](https://docs.actual.ai/plugin/settings)

## [3.0.0] - 2026-12-01

### Changed

- Codex's suggested prompt for the plugin is now "Show which ADRs govern this repository."
- The plugin needs `actual` 0.19.0 or later. In a repository with rules, a missing `actual` CLI, one that cannot run, or one older than that now blocks the session's prompts, plans, edits and turn ends with what to install or run, instead of an offer the agent could pass over. A CLI that refuses this plugin's version (actual 0.19.0 or later) is shown the same way. The message names the Homebrew and npm upgrade commands. Each of these messages also names `ACTUAL_PLAN_GATE=off`, which still turns it off. While actual is updating itself, you're told to try again in a minute instead. [Hooks](https://docs.actual.ai/plugin/hooks)
- In Claude Code and Codex, with actual 0.19.0 or later, the CLI keeps itself and the plugin up to date: it checks as each new session starts, waiting at most 20 seconds, and a new plugin version loads in your next session. Set `ACTUAL_NO_UPDATE_CHECK=1` to turn this off. [Install the plugin](https://docs.actual.ai/install-plugin)
- In Codex you trust the plugin's hooks once; a plugin update asks again only when it changes the hooks themselves. The hooks now live in your own `~/.codex/hooks.json`, after any hooks of yours. Run `actual plugin update` once after installing or updating to this version to turn the hooks on. Until then the hooks don't run. [Install the plugin](https://docs.actual.ai/install-plugin#codex-plugin)

## [2.2.2] - 2026-12-01

### Changed
- The plugin's homepage, the CLI install offer and the `actual` skill's documentation list point to docs.actual.ai, and this repository's README and docs pages now link there. See [Install the CLI](https://docs.actual.ai/install-cli) and [Install the plugin](https://docs.actual.ai/install-plugin)

## [2.2.1] - 2026-12-01

### Changed
- The `actual` skill's normalize steps answer the new `deciders` question as a string, and show the reason a `scope` question gives when Actual CLI found that a model's scope missed a path a policy names or reached only configuration or docs files. Needs an Actual CLI newer than 0.18.0 for those questions. See [actual adr normalize](https://docs.actual.ai/cli/adr#actual-adr-normalize)

## [2.2.0] - 2026-12-01

### Added
- Reads and writes outside the gates are briefed with your task in mind. With Actual CLI 0.19.0 or later, your first prompt of a session that says what the task is (20 characters or more) has your configured model score the rules it matches, in the background, so the prompt isn't held up; the plan and implementation checks add the scores their own rank gives against the plan and the diff, at no extra cost. When a file is governed by more decisions than a brief carries, the brief then names the ones the task is about first, and the ones scored unrelated last, where it used to order them by the file's path alone. It only reorders what the path search found: nothing is dropped or added. One model call per session, off the prompt's path, and the ranking keeps rule ids and scores only, never your prompt. Set `ACTUAL_PROMPT_RANK=off` to skip the call. Plugin version 2.2.0. See [Rule briefs](https://docs.actual.ai/guides/rule-briefs) and [Settings](https://docs.actual.ai/plugin/settings), updated in [docs#29](https://github.com/actual-software/docs/pull/29)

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
