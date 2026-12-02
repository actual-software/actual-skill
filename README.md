<p align="center">
  <a href="https://actual.ai/developers">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/logo-white-text.png">
      <img src="assets/logo-black-text.png" alt="Actual AI" width="240">
    </picture>
  </a>
</p>

<h1 align="center">Architectural context for coding agents</h1>

<p align="center"><strong>Align coding agents with your architecture decisions</strong></p>

<p align="center">
  <a href="https://github.com/actual-software/actual-plugin/releases"><img src="https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fraw.githubusercontent.com%2Factual-software%2Factual-plugin%2Fmain%2F.claude-plugin%2Fplugin.json&query=%24.version&label=version" alt="Version"></a>
  <a href="https://skills.sh/actual-software/actual-plugin"><img src="https://img.shields.io/badge/skills.sh-actual--plugin-black" alt="skills.sh"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/actual-software/actual-plugin" alt="License"></a>
  <a href="https://github.com/actual-software/actual-plugin/stargazers"><img src="https://img.shields.io/github/stars/actual-software/actual-plugin?style=flat" alt="Stars"></a>
</p>

In Claude Code, the Actual.AI Plugin checks your coding agent's work against the architecture rules committed in `.actual/rules/`: its plan before you see the approval dialog, and its changes at the end of every turn. A conflict goes back to the agent with the reason. As the agent reads a file, it's briefed on the rules that govern it, and you can override a denied rule from the session. The [actual CLI](https://github.com/actual-software/actual-cli) does the checking. The plugin's `actual` skill runs and troubleshoots it for your agent, and its `adr-draft` and `adr-bootstrap` skills write ADRs with you, one at a time or as a repository's first set. The same checks and briefing run in Codex, with [a few differences](https://docs.actual.ai/guides/codex).

Documentation for the plugin and the actual CLI is at [docs.actual.ai](https://docs.actual.ai).

## Getting started

1. Install the Actual.AI Plugin in Claude Code:

   ```
   /plugin marketplace add actual-software/actual-plugin
   /plugin install actual@actual-ai
   /reload-plugins
   ```

2. Switch on auto-update, so you get each new version of the plugin without updating it yourself. It's off for this marketplace until you turn it on: run `/plugin`, open the **Marketplaces** tab, select `actual-ai` and choose **Turn on auto-update** (**Enable auto-update** in older versions of Claude Code). [Updates in Claude Code](https://docs.actual.ai/install-plugin#updates-in-claude-code).

3. Install the actual CLI, which runs the checks:

   ```bash
   npm install -g @actualai/actual
   ```

   [Homebrew and other install options](https://docs.actual.ai/install-cli).

4. Optionally, run `actual login` to sign in to Actual AI. The checks, `actual rules` and drafting ADRs run signed out. Signed in, new ADRs go to Actual AI instead of `docs/adr/`.

5. Add your team's architecture decisions. Signed out, `actual adr create` (`new` is its alias) writes each one into `docs/adr/` as accepted, along with the rule file under `.actual/rules/` that the checks read:

   ```bash
   actual adr create "Use Postgres for storage" --policy "MUST: Services store relational data in Postgres."
   ```

   Signed in, the same command saves the decision to Actual AI and writes an accepted one's rule file under `.actual/rules/`. The sync pull request [app.actual.ai](https://app.actual.ai) opens also writes both files for each accepted decision. You can have your agent draft decisions with you too: `/actual:adr-draft <a decision>` for one, or `/actual:adr-bootstrap` to propose a foundation set from the code. `actual rules ls` lists the rule files the checks read and marks a draft as not enforced.

   ADRs already in `docs/adr/`, written by hand or by an agent, aren't checked until they have a rule file. `actual adr discover` lists them, and `actual adr normalize --all` converts them, and turns anything it can't tell from the file into a question. Both run signed out, on a CLI whose `actual adr --help` lists them.

From then on, every plan and every turn in that repository is checked against those decisions.

To install the plugin in Codex, see [Codex plugin](https://docs.actual.ai/install-plugin#codex). `npx skills add actual-software/actual-plugin` installs the skills alone, without the checks, in Claude Code or another agent.

## Use

The checks run on their own. You can also ask your agent:

- "Which of our architecture rules govern `src/payments/`?"
- "Check my uncommitted changes against our architecture rules."
- "Bring the ADRs in `docs/adr/` under governance."
- "Diagnose why Actual is failing."
- "Draft an ADR for how we call the payment provider."
- "Propose the foundation ADRs for this repository."
- "List our draft decisions in Actual AI."

When a check denies, Claude Code asks whether to revise or override; `/actual:override <rule-id|all> [code] [reason]` overrides from the prompt at any time. The docs cover [the checks](https://docs.actual.ai/concepts/plan-and-change-checks), [overrides](https://docs.actual.ai/guides/overrides), [rule briefing](https://docs.actual.ai/guides/rule-briefs), [settings](https://docs.actual.ai/plugin/settings) and [troubleshooting](https://docs.actual.ai/resources/troubleshooting). The `adr-draft` skill creates, changes or removes one ADR with you, and `adr-bootstrap` proposes a set from the code, your ADR files and, if you agree, your past sessions in the repository, then creates the ones you pick through `adr-draft`. Signed out, each is an accepted file in `docs/adr/` that the checks enforce at once, and signed in, a decision in Actual AI, accepted or a draft as you choose ([Write and draft decisions](https://docs.actual.ai/guides/write-and-draft-decisions)). The `actual` skill still runs adr-bot and the Advisor when you ask for them: [Context files with adr-bot](https://docs.actual.ai/guides/context-files-with-adr-bot) and [Ask the Advisor](https://docs.actual.ai/guides/ask-the-advisor).

## License

[Apache-2.0](LICENSE)
