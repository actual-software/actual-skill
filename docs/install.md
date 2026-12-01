# Install the Actual.AI Plugin

## Claude Code plugin

The plugin brings the plan and change checks, rule briefing and in-session overrides, along with the `actual` skill. Run each step as its own copy/paste.

Step 1 — add this repo as a marketplace:

```
/plugin marketplace add actual-software/actual-skill
```

Step 2 — install the plugin:

```
/plugin install actual-cli@actual-cli-skills
```

Step 3 — reload plugins so Claude Code CLI loads the newly installed plugin:

```
/reload-plugins
```

Step 4 — run the skill in your coding agent:

```
/actual
```

The first time you run it, the skill asks for your permission to install the Actual CLI for you. For example:

```
/actual

The `actual` CLI is not installed. Should I install it with:

    npm install -g @actualai/actual

Then I'll verify it with `actual --version`.
```

## Codex plugin

Add this repository as a plugin marketplace, then install the plugin:

```bash
codex plugin marketplace add actual-software/actual-skill
codex plugin add actual-cli@actual-cli-skills
actual self-update
actual plugin update
```

The plugin brings the `actual`, `adr-draft` and `adr-bootstrap` skills, and `actual plugin update` (actual 0.19.0 or later) turns on its governance hooks. Your next Codex thread asks you to review them once: choose **Trust all and continue**, or trust them in `/hooks` (**Settings → Hooks** in the app). Until you trust them, the hooks don't run. They're added to your own `~/.codex/hooks.json`, after any hooks of yours, which stay as they are.

If you already use the plugin (1.15.0 or earlier), actual 0.19.0 moves you over by itself. In the Codex thread where that happens, Actual's checks stop from the moment the background update swaps the plugin until that thread ends; no errors are shown. The next thread asks you once to trust the hooks, and the checks run again from there.

Codex has no equivalent of Claude Code's plan-approval step for the plan check to run before, so it checks a plan when the turn that proposes it ends. You see the first draft of a plan that conflicts with your rules, and then you choose whether the agent revises it or you override the rule (see [Governance in Codex](reference.md#governance-in-codex)). Claude Code blocks a conflicting plan before you see it.

When a thread starts, the CLI checks for a new version of itself and the plugin, waiting at most 20 seconds, and the new version runs from the next thread. A plugin update asks you to trust the hooks again only when it changes the hooks themselves; the changelog says when. To update by hand, run `actual plugin update`. Set `ACTUAL_NO_UPDATE_CHECK=1` to turn the update off.

To remove the plugin, run `codex plugin remove actual-cli@actual-cli-skills`, then delete the entries in `~/.codex/hooks.json` whose command contains `.actualai/actual/codex-plugin/current`. Until you do, the hooks keep running.

This plugin can't be listed in Codex's public plugin directory, because OpenAI doesn't list plugins that carry hooks there ([Build plugins](https://developers.openai.com/plugins/build), "Bundled MCP servers and lifecycle hooks"). If you only want the skills, without governance, install them on their own as below.

## Skill only

These install the plugin's skills, `actual`, `adr-draft` and `adr-bootstrap`, without the checks, briefing or overrides, which need the plugin's hooks in Claude Code or Codex.

### skills.sh (any agent)

```bash
npx skills add actual-software/actual-skill
```

This installs the `actual`, `adr-draft` and `adr-bootstrap` skills into the agents you pick.

### Codex

```
$skill-installer install the actual skill from actual-software/actual-skill
```

On first use, the actual skill will offer to install the `actual` CLI if it is not already on your `PATH`. For example:

```
$actual

The `actual` CLI is still not installed. Should I install it with:

    npm install -g @actualai/actual

Then I'll verify it with `actual --version`.
```

In Codex, you can also call the skill directly by starting the prompt with `$actual`.

The drafting skills install the same way, `$skill-installer install the adr-draft skill from actual-software/actual-skill` and `$skill-installer install the adr-bootstrap skill from actual-software/actual-skill`, and run with `$adr-draft` and `$adr-bootstrap`. `adr-bootstrap` creates ADRs through `adr-draft`, so install both.

### OpenCode, Cursor or manual

Clone and symlink to your global skills directory:

```bash
git clone https://github.com/actual-software/actual-skill.git ~/.local/share/actual-skill

# For OpenCode
ln -s ~/.local/share/actual-skill/skills/actual ~/.config/opencode/skills/actual

# For Cursor
ln -s ~/.local/share/actual-skill/skills/actual ~/.cursor/skills/actual

# For Claude Code (alternative to marketplace)
ln -s ~/.local/share/actual-skill/skills/actual ~/.claude/skills/actual

# For Codex (alternative to $skill-installer)
ln -s ~/.local/share/actual-skill/skills/actual ~/.agents/skills/actual
```

Link `skills/adr-draft` and `skills/adr-bootstrap` beside it the same way for the drafting skills, for example `ln -s ~/.local/share/actual-skill/skills/adr-draft ~/.claude/skills/adr-draft` and `ln -s ~/.local/share/actual-skill/skills/adr-bootstrap ~/.claude/skills/adr-bootstrap`.

## Keep the Actual.AI Plugin up to date — Claude Code CLI

With actual 0.19.0 or later, the CLI keeps itself and the plugin up to date for you: it checks as each new session starts, waiting at most 20 seconds, and a new plugin version loads in your next session. Set `ACTUAL_NO_UPDATE_CHECK=1` to turn this off. You can also run `actual plugin update` yourself. Claude Code's own auto-update, below, also works without the CLI.

Claude Code updates the plugin for you once auto-update is on for the `actual-cli-skills` marketplace. It's off by default for a third-party marketplace like this one, so turn it on once: run `/plugin`, open the **Marketplaces** tab, select `actual-cli-skills`, and choose **Turn on auto-update** (**Enable auto-update** in older versions of Claude Code).

The same switch in a settings file is `"autoUpdate": true` on the marketplace's `extraKnownMarketplaces` entry. In `~/.claude/settings.json`, add that line to the `actual-cli-skills` entry if one is already there, or add the whole entry:

```json
{
  "extraKnownMarketplaces": {
    "actual-cli-skills": {
      "source": { "source": "github", "repo": "actual-software/actual-skill" },
      "autoUpdate": true
    }
  }
}
```

An organization can put the same entry in its [managed settings](https://code.claude.com/docs/en/plugins/org#set-update-policy) to turn auto-update on for everyone, and setting `autoUpdate` there locks the toggle in `/plugin`.

With auto-update on, Claude Code checks for a new version in the background, up to ten minutes after the first message of each interactive session. The new version loads in your next session, or straight away if you run `/reload-plugins` when Claude Code tells you the plugin was updated. Setting `DISABLE_AUTOUPDATER`, `DISABLE_UPDATES` or `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` turns these background updates off unless `FORCE_AUTOUPDATE_PLUGINS=1` is set as well.

To update by hand, refresh the marketplace, then update the plugin:

```
claude plugin marketplace update actual-cli-skills
claude plugin update actual-cli@actual-cli-skills
```

Then restart Claude Code, or run `/reload-plugins` in a session that's already open. If `claude plugin update` reports that the plugin is already at the latest version, there's no newer release yet.

## Requirements

- Claude Code or Codex, for the checks, briefing and overrides. The skill alone also runs in ChatGPT, Cursor and OpenCode.
- Architecture decisions with the rule files under `.actual/rules/` that the checks read. Signed out, `actual adr create` (`actual` 0.17.0 or later, or `actual adr new` from 0.14.0) writes a decision into `docs/adr/` with its rule file. Signed in, it saves the decision to Actual AI and writes an accepted one's rule file, and the sync pull request [app.actual.ai](https://app.actual.ai) opens writes both files for each accepted decision. For ADRs already in `docs/adr/`, `actual adr normalize` writes the missing rule files (see the `actual adr discover` report). In a repository without those rule files, the plugin only passes on what its refresh reports, once, such as that no decision governs the repository yet, and a session start says so when `docs/adr/` holds decisions that have no rule files.
- The `actual` CLI 0.8.0 or later ([actual-software/actual-cli](https://github.com/actual-software/actual-cli)). Install it with `npm install -g @actualai/actual` or `brew install actual-software/actual/actual`. In a repository with rules, a CLI that is missing or older than the plugin needs blocks the session's prompts with what to install or run. To upgrade, run `actual self-update` (0.12.0 or later; before 0.19.0 it prints the Homebrew or npm command to run instead), or `brew update && brew upgrade actual-software/actual/actual` or `npm install -g @actualai/actual@latest`.
  - The `actual adr` commands need `actual` 0.14.0 or later, and the `adr-draft` and `adr-bootstrap` skills need 0.17.0 or later, whose `create`, `update` and `delete` work on `docs/adr/` signed out. Upgrade with `npm install -g @actualai/actual@latest` or `brew upgrade actual-software/actual/actual`. Check with `actual --version`.
  - The refresh that keeps `.actual/rules/` in step with `docs/adr/` or Actual AI, which every hook but the session-end one runs first, needs `actual` 0.17.0 or later. With an older CLI the hooks skip it and work as they did before. Check with `actual adr --help`, which lists `refresh` on a CLI that has it.
  - Governance in Codex needs `actual` 0.19.0 or later, whose `actual plugin update` turns the hooks on. Check with `actual --version`.
  - Rule files with a YAML header need `actual` 0.9.0 or later. Check with `actual --version`.
