---
name: adr-bootstrap
description: >-
  Propose a repository's foundation set of Architecture Decision Records
  (ADRs) with the actual CLI. Surveys the code and any files under docs/adr/
  and, once the user agrees, this checkout's local Claude Code or Codex
  sessions, turns what it finds into intents, observations and signals, and
  drafts each decision that warrants an ADR. The user picks which to create
  in multi-select questions, and the adr-draft skill creates each pick:
  signed out an accepted file in docs/adr/, signed in a decision in Actual
  AI. The whole repository is the default; the last N commits or this
  session narrow it. Use when asked to bootstrap, seed or set up a
  repository's ADRs, to find the decisions in a repository, its recent
  commits or this session, when a repository has no decisions yet, or when
  the actual CLI's refresh recommends adr-bootstrap. When that
  recommendation is all that prompted it, offer the survey to the user and
  run it only once they agree. Don't use it for a single ADR (adr-draft does
  that) or to review code.
---

# Bootstrap a repository's ADRs

Survey a repository for the decisions it already follows and propose a foundation set of ADRs: the conventions and constraints future code should keep to. The person picks which to create, and the adr-draft skill creates each pick. Signed out, that's an accepted file in `docs/adr/` with its rule file in `.actual/rules/`, which `plan-check` and `impl-check` enforce at once. Signed in, it's a decision in Actual AI, accepted or a draft as the person picks. Nothing is created before the person answers.

## A recommendation from the CLI

`actual adr refresh` recommends this skill when it finds no decision governing the repository and every file under `docs/adr/` is normalized. When that recommendation, not the person, brought you here, don't start the survey. Tell the person the repository has no decisions yet, offer the survey in one question, and go on only on a yes. After a no, don't offer it again in the session.

When files under `docs/adr/` aren't normalized, the refresh recommends `normalize` instead (`--json` reports `recommendation` as `normalize`; CLIs before that report `adr-bootstrap` for them too). Those files are the repository's decisions in another format, so offer to convert them first, as "Normalize the ADRs the repository has" below describes, not the survey.

Signed in, the same refresh can also list files under `docs/adr/` that aren't in Actual AI yet and say `actual adr create --all` sends them. Don't run it on your own: it sends the person's `docs/adr/` files to Actual AI, so it waits on their yes, as adr-draft's "Files in docs/adr/ that Actual AI doesn't have" section describes.

## Check the CLI and adr-draft

```bash
command -v actual && actual --version
```

Creating needs actual 0.17.0 or later. Offer to install or upgrade it as the adr-draft skill does, and without it, draft and show the ADRs but create none.

This skill drafts to adr-draft's rules and creates through its steps. Load the adr-draft skill now (in Claude Code through the Skill tool, in Codex with `$adr-draft`) and keep its instructions for the steps below, without starting its own flow. When it isn't installed, say so and that the plugin, or `npx skills add actual-software/actual-plugin`, brings it, and stop before creating anything.

## Scope

- **No argument, or the whole repository.** The default: the code, the files under `docs/adr/` and, once the person agrees, this checkout's coding-agent sessions.
- **A number `N`, or "the last N commits".** Only what those commits changed:

  ```bash
  git log -N --stat        # replace N with the argument
  git diff HEAD~N..HEAD
  ```

  With fewer than `N` commits, use as many as exist.
- **"This session".** Only what changed in this session: the files edited and the decisions behind them. `git status` and `git diff` help.

The two narrower windows read no past sessions.

## Read the decisions the repository has

```bash
actual whoami                    # exit 0: signed in; exit 2: not signed in
actual adr list --json --limit 200
ls docs/adr/ .actual/rules/ 2>/dev/null
```

Signed out, `list` reads the decision files under `docs/adr/` that carry an ADR header and leaves the rest out. Signed in, it reads this repository's decisions in Actual AI; page on with `--offset` and the `next_offset` it returns. Read every file under `docs/adr/`, headed or not, and open the related decisions with `actual adr show <id> --json`. Don't propose a decision that `list` shows.

A file under `docs/adr/` with no ADR header, or one `actual adr discover` lists as written elsewhere, records a decision in another format, which no check reads yet. Don't draft a new ADR for it: that leaves two copies of one decision. Convert it in place, as the next section describes, unless the person chooses a foundation set for many generated files there. A file under `docs/adr/drafts/` isn't converted (`normalize` leaves that folder alone), so count each as an intent and draft its decision to adr-draft's rules, naming the file it came from; whether to keep that file once the new ADR exists is the person's call.

Signed in, a file under `docs/adr/`, outside `docs/adr/drafts/`, with an ADR header that `list` doesn't show is a decision Actual AI doesn't have yet, such as one a signed-out `create` wrote. Don't propose it again. Sending such files is `actual adr create --all`, which sends the person's `docs/adr/` files to Actual AI, so never run it on your own: the report asks about them.

Keep the answer `actual whoami` gave: it decides where each pick is created.

## Normalize the ADRs the repository has

Run this before you survey anything else, in every scope:

```bash
actual adr discover --json
```

When it lists files written elsewhere (or `ls docs/adr/` shows files with no ADR header), tell the person those files are their existing ADRs in another format, and that converting them makes them govern without writing them again. Offer the conversion in one interactive question, and on a yes follow the actual skill's `references/adr-discovery.md` from its Preview step: `actual adr normalize --all --dry-run --json` shown to the person before anything is written, prose decisions extracted into `--extracted` with `--no-model`, each open question (such as a status the file doesn't state) put to the person and passed with `--answers`, and `discover` again to confirm. Never pass `--yes` here: it writes every undecided decision as a draft, which doesn't govern. Signed in, `--push` saves the converted decisions to Actual AI, and runs only on the person's yes. Report the rule files it wrote, and show any converted policy that reads wrong so the person can fix it with adr-draft's update.

### Many files written elsewhere

Converting is right for a handful of files, each a decision someone wrote. When `discover` lists more than about twenty, look at a sample before offering anything: files that share one template, one commit or one generator's wording (hundreds of near-identical files a tool wrote) record few decisions many times over, and converting each one asks the person about every file and leaves hundreds of rule files that say much the same thing. Then offer two choices in the one question instead:

- **Convert them all**, as above. Say how many files it is, that a prose file needs a model or an extraction each, and that its questions come grouped, so the same question for many files is asked once.
- **Draft a foundation set from them.** Read them grouped by topic rather than one by one, fold each group into the decision it records, keep only the decisions the code bears out, and draft one ADR per decision to adr-draft's rules as the rest of this skill does, naming in each draft's References the files it came from. The originals stay as they are while the person picks. After the picks are created, offer, in one more question, to move the originals out of `docs/adr/` (to `docs/adr-archive/`, say, where no check, `discover` or refresh reads them) so they don't sit beside the new ADRs as unconverted decisions; move them only on a yes, with `git mv`, and leave them otherwise.

After a no to both, leave the files as they are, as below.

After a no, leave the files as they are, and don't draft ADRs for the decisions they record: they're the person's, and a second copy would compete with them. Name them in the report as not converted.

Either way, the converted or declined files are the repository's existing decisions for the rest of this skill: read each one (or, for many generated files, each group), and propose nothing they already decide. The foundation-set choice is the one exception: there the new ADRs are drafted from those files, to replace them.

## Read this checkout's sessions, once the person agrees

Past coding-agent sessions in this checkout often hold decisions the code doesn't show yet: a rule the person stated, a correction they made more than once, a trade-off they settled. So in the whole-repository survey, ask whether you may read them before you draft anything, saying what you'll read and that reading them puts their text in your context, which reaches your model provider, though no ADR will quote them. Ask in an interactive question where you have the tool (`AskUserQuestion` in Claude Code), and otherwise in your reply, ending your turn on it. Read none until they agree, and survey without them when they decline. The narrower windows skip this step.

Read only the sessions recorded for this checkout, the folder `git rev-parse --show-toplevel` prints, and never another folder's, repository's or worktree's:

- **Claude Code** keeps them in `~/.claude/projects/` (`$CLAUDE_CONFIG_DIR/projects/` when that's set), in a folder named for the checkout's absolute path with each character other than a letter or digit turned into `-`, such as `-home-me-src-shop` for `/home/me/src/shop`. Each `<session id>.jsonl` file there is one session, one JSON object per line. Skip the folders beside them, which hold tool output. Two checkouts can share that folder, since `/home/me/src-shop` gets the same name, so read a file only when the first line that records a `cwd` names the checkout. The people's messages and the agent's replies are the text of the `user` and `assistant` lines:

  ```bash
  ROOT=$(git rev-parse --show-toplevel)
  ls -t "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/$(printf '%s' "$ROOT" | sed 's/[^A-Za-z0-9]/-/g')"/*.jsonl | while IFS= read -r f; do
    jq -n -e --arg root "$ROOT" 'first(inputs | .cwd? // empty) == $root' "$f" >/dev/null && echo "$f"
  done
  jq -r 'select((.type == "user" or .type == "assistant") and .isMeta != true and .isSidechain != true)
    | .message.content | if type == "string" then . else (.[] | select(.type == "text") | .text) end' <session file>
  ```

- **Codex** keeps them in `~/.codex/sessions/` (`$CODEX_HOME/sessions/` when that's set), in dated folders of `rollout-*.jsonl` files. Read only the files whose first line, a `session_meta` entry, names the checkout in `payload.cwd`. Their messages are the `response_item` lines whose payload is a `message` from the `user` or the `assistant`:

  ```bash
  ROOT=$(git rev-parse --show-toplevel)
  for f in "${CODEX_HOME:-$HOME/.codex}"/sessions/*/*/*/rollout-*.jsonl; do
    head -1 "$f" | jq -e --arg root "$ROOT" '.payload.cwd == $root' >/dev/null && echo "$f"
  done
  jq -r 'select(.type == "response_item" and .payload.type == "message" and (.payload.role == "user" or .payload.role == "assistant"))
    | .payload.content[]? | select(.type == "input_text" or .type == "output_text") | .text' <session file>
  ```

Without `jq`, read the same fields with any JSON reader. Start with the newest sessions and stop once new ones add nothing.

What you read from the sessions is in your context, which reaches your model provider. Use them to find decisions and for nothing else: no draft, question or report quotes a transcript, says who said what or when, or repeats a credential, a name or any other personal detail found there. An ADR states its decision in its own words, and its policies rest on the code or on what the person confirms.

## Sort what you find

Sort each finding into one of three kinds, and note where it shows: the files and commits, or for a session only that one exists.

- **Intents.** Decisions people stated or wrote down: a decision file without an ADR header, a rule in a README, a contributing guide or a code comment, a choice settled in a session.
- **Observations.** What the code does consistently: one database client or HTTP layer, module boundaries nothing crosses, how errors, retries, logging or configuration are handled, test conventions. Search for where each shows (imports, module boundaries, config, tests, CI) and read those files.
- **Signals.** Signs that a decision is being made or is changing: a dependency added or removed, a migration under way (two ways of doing one thing, one of them newer), a new lint rule or CI check, a TODO that names a direction, an ADR the code no longer follows.

## Choose the foundation set

An ADR is warranted only for an architectural or cross-cutting decision, a convention, constraint or policy future code should follow, that no existing ADR covers, including the files under `docs/adr/` you converted or the person chose to keep as they are. Before you show the drafts, compare each with those files' titles and policies, and drop or fold in any that repeats one. Fold findings that point at one decision into one draft. When findings disagree, such as a stated rule the code breaks, draft the decision they point toward and name the conflict when you show it.

Rank the decisions by how much of the code each one governs and what breaking it would cost, and propose every one that warrants an ADR, most significant first. There's no cap on the count: the bar above decides what's in the set, and "Let the person choose" keeps a large set quick to answer. Don't pad the set to make it bigger, either. A pattern the code follows only in part warrants an ADR only when the findings show which way it's going; otherwise name it in the report as undecided rather than drafting it. If nothing in scope warrants an ADR, say so briefly and stop. Don't invent one.

Draft each in the shape and to the rules of adr-draft's "Draft the ADR" section, grounded in the files you read.

## Let the person choose

Most people take the set as proposed, so lead with that, and show each draft's full text only to someone who asks to review it. How you ask depends on how many drafts there are, whether the survey proposed them or they're the questions converting many files with `normalize` raises, which the actual skill's `references/adr-discovery.md` asks this way.

Before asking, summarize every draft in one line, numbered in ranked order: its title, how many MUST and SHOULD policies it has, and its scope (`whole repository`, or its globs), followed by what it rests on. For example: `3. Services reach the database through the repository layer: 2 MUST, 1 SHOULD; services/**. Rests on: imports in services/*/db.ts.`

### Up to about 15 drafts

Ask one interactive question (`AskUserQuestion` in Claude Code):

- **Accept all N (recommended).** Create every draft as summarized.
- **Review one by one.** Show each draft in full, in ranked order, and ask about it: Accept, Edit or Skip. For Edit, ask what to change, show the revised draft and ask again. Batch these up to four drafts per question call, one question per draft.
- **Choose some.** Real multi-select questions (`multiSelect: true`), one option per draft labelled with its title, two to four options per question, split as evenly as you can (ten drafts as four, three and three).

A single draft gets one question: create it, review it in full first, or not.

### More than about 15 drafts

Group the drafts by the area of code or the topic they govern (`services/**`, testing, the API layer), about ten groups at most, each named with its draft count. Ask one question first: Accept all N (recommended), decide group by group, or review them in a file (below). Group by group, ask per group, up to four groups per question call: Accept the group, Skip it, or Review it, which goes through that group's drafts as "Review one by one" does. So 100 drafts come to about ten answers.

### Review in a file

For 100 drafts or more, or whenever the person would rather choose in their editor, offer a review file instead of questions:

1. Write each draft under `docs/adr/drafts/`, one file per draft named for its title, in adr-draft's shape. `refresh` and `normalize` leave that folder alone and write no rule file for it, so nothing governs yet; `discover` lists the files there as not normalized until you remove them.
2. Write `docs/adr/drafts/REVIEW.md`: one table row per draft with a `keep` column set to `yes`, then its number, a link to its file, its policy counts and its scope, grouped under a heading per area. Say at its top that the person sets `keep` to `no` for a draft to skip, may edit any draft file, and tells you when they're done.
3. When they say so, read `REVIEW.md` again and each kept draft file as it now reads, check each against adr-draft's rules, and create the kept drafts as "Create the picks" does, with the person's edits. Report any that fail a rule rather than creating it.
4. Then delete `REVIEW.md` and every draft file you wrote, kept or skipped, so `docs/adr/drafts/` holds only what was there before; keep the skipped ones only if the person asks.

Those files are yours to clean up; nothing else under `docs/adr/drafts/` is.

### Status, signed in only

Ask once, in the same call as the first question: Accepted (recommended), the decision is settled as written and governs once it's saved; or Draft, it's still open and governs once someone publishes it. One answer covers every ADR created, and the person can set them one by one under Other. For a large set they'd rather review in Actual AI than in the terminal, Accept all as drafts saves every one there, and they review and publish them on the web app's decisions page.

Signed out there's no status to pick: the ADRs written to `docs/adr/` are accepted, and a person who wants drafts signs in first, as adr-draft describes.

### Without a question tool

Only when no such tool exists, show the one-line summaries and ask in your reply whether to accept all, review one by one or choose some, with a literal checkbox list, one `- [ ]` per draft (or per group, past about 15), and the status in the same message when signed in. End your turn on it.

Don't create anything until the person answers, or when they pick none.

## Create the picks

Hand the picked drafts to adr-draft in ranked order, as its "Drafts handed over by adr-bootstrap" section describes. It creates each with the content the person saw and, signed in, the status they chose, then checks and reports them. Where adr-draft needs the person's answer, such as for a likely duplicate, ask it and carry on.

## Report

Add to adr-draft's report what the survey left: the drafts the person didn't pick, and anything it found that didn't warrant an ADR on its own, one line each. adr-draft can update or delete any of the new ADRs later.

Signed in, when the survey found files under `docs/adr/` that Actual AI doesn't have, name them and ask whether to send them to Actual AI with `actual adr create --all`. Run it only after a yes and report its result, both as adr-draft's "Files in docs/adr/ that Actual AI doesn't have" section describes.

## Failure and completion

- Nothing in scope warrants an ADR: say so and stop.
- The person declines the survey or picks no draft: create nothing and stop.
- The person declines the session read: survey without it.
- Git, an ADR listing or a session folder isn't available: say so and survey what you can. Never invent history, sessions or existing ADRs.

The skill is done when nothing warranted an ADR and you said so, when the person declined, or when every picked ADR is created through adr-draft and reported.
