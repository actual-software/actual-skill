---
name: report-bug
description: >-
  Report a bug in Actual's own tools (the actual CLI, the plugin's hooks, or a
  plan-check or impl-check verdict) to Actual, with actual report-bug. Shows
  the user the exact report and sends it only once they agree. Use when the
  actual CLI crashes or panics, a plugin hook fails or blocks for no reason,
  the user agrees a verdict is wrong, or a sync fails while signed in for a
  reason that isn't their network. Don't use it for bugs in the user's own code, for
  a rule that correctly flags their change, for a CLI that is only out of
  date, or when nobody is there to agree (headless runs, CI, the impl-check
  judge).
---

# Report a bug to Actual

`actual report-bug` sends a short report to Actual: the user's description of
what went wrong, the error, the `actual` command (subcommand and flag names
only), the rules involved, the exit code, and the CLI version, OS and coding
agent. Without `--send` it sends nothing. It prints the exact report and an id.
`--send <id>` sends that report, and only if nothing has changed since it was
shown.

## When to use it

- The `actual` CLI crashed, panicked, or failed with an error that isn't
  explained by the user's setup (see the `actual` skill's troubleshooting
  first).
- A plugin hook (plan gate, Stop gate, rules brief, session end) failed, hung
  or blocked when it shouldn't have.
- A `plan-check` or `impl-check` verdict that the user agrees is wrong: the
  rule doesn't apply, or the verdict contradicts the plan or diff.
- `whoami` or a sync failed while signed in, and it isn't the user's network.
  A report needs a working sign-in: if `actual login` itself fails, don't run
  `report-bug`. Point the user to the bug form at
  https://github.com/actual-software/actual-plugin/issues/new/choose instead.

## When not to use it

- A bug in the user's own code, tests or tools. This reports bugs in Actual
  only.
- A rule that correctly flags the change. That's the check working.
- An old CLI. Offer the upgrade instead, the way the CLI was installed (the
  `actual` skill's "Too old" advice names the command).
- Anything the user hasn't seen.
- A session with nobody there to agree: headless `claude -p`, CI, or when
  you are the impl-check judge. Never send a report without a person's yes.

**For a wrong verdict, unblock the user first.** Tell them how to override
the rule (`/actual:override <rule-id> <code>` in Claude Code, `actual
override <rule-id> <code>` in Codex), with `not-here` when the rule doesn't
apply here or `misread` when the verdict contradicts the plan or diff. Then
offer a report as a separate question, and say that sending one doesn't clear
the block.

Offer a report once per problem per session, at a natural pause. If the user
says no, don't offer again for that problem.

## Steps

1. **Check the CLI has the command.** Run `actual report-bug --help`. If it
   fails, `report-bug` needs `actual` 0.21.0 or later: offer the upgrade the
   way the CLI was installed (the `actual` skill's "Too old" advice names the
   command) and send nothing.

2. **Show the report.** Run it without `--send`:

   ```bash
   actual report-bug \
     --summary '<what went wrong, in your own words>' \
     --error '<the error actual printed, if any>' \
     --command '<the actual command that failed>' \
     --rule '<doc-slug>::<rule-id>' \
     --exit-code '<n>'
   ```

   - **The summary is your own description.** Never paste in source code,
     file contents, diffs, the verdict's `span` or `reason` (they quote the
     user's plan or code), secrets, or customer data.
   - **Take rule keys from `plan-check --json` or `impl-check --json`:**
     `doc_slug::rule_id`. The rules brief's `doc-slug/rule-id` form works too.
   - **Quote every value in single quotes**, `--rule` included, writing each
     `'` inside it as `'\''`, so the shell runs nothing from an error message,
     a file name or a rule name.
   - Leave out any flag you have nothing for.
   - **If the output says you're signed out** (`signed_in: false` with
     `--json`), don't ask yet: ask the user to run `actual login`, then show
     the report again. A signed-out report can't be sent.

3. **Ask.** Show the user the printed report verbatim and ask whether to send
   it. Use an interactive question tool where you have one (for example
   `AskUserQuestion` in Claude Code). In Codex, ask in your reply and end your
   turn on the question. Don't add `--send` until they answer yes. If they
   want a change, change the arguments and show the report again: its id
   changes with it.

4. **Send.** Run exactly the same command again with `--send <id>`, using the
   id from step 2's output. If anything changed, the CLI refuses (exit 2) and
   sends nothing. Show the report again and ask again.

5. **Tell the user the result.**

   | Result | What to tell the user |
   |--------|-----------------------|
   | `Sent to Actual. Your report ID is …` | It was sent; they can quote the id if they contact Actual |
   | Signed out (exit 2, `actual login`) | Their sign-in ended after step 2. They run `actual login`, then you show the report again; nothing was sent |
   | Another organization (exit 2) | Sign in to the right organization with `actual login`, then show it again |
   | Too many reports (exit 3) | Wait the minutes it names; don't retry before then |
   | Can't be sent from this installation (exit 3) | Their installation doesn't take reports; they can contact their Actual admin. Don't retry |
   | Any other failure (exit 3) | It wasn't sent. If the error says to try again, offer to send the same report later |

`--json` prints the report as `{"sent": false, "report_id", "signed_in",
"report"}`, and after sending `{"sent": true, "id"}`.

## Privacy

Before the report is shown, the CLI replaces secrets, tokens and email
addresses with `[redacted]` and the home directory with `~`. It reads no file.
The redaction matches patterns, so the user should still read the report
before agreeing. Actual records it under the user's analytics id, never their
email or IP address. Actual's internal notification carries the report's
metadata, not its text. See "Bug reports" in the CLI's `PRIVACY.md`.
