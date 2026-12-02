// override-dialog.js - what to ask the user when plan-check or impl-check
// denies, and what the answer means. Pure: register.js asks ($.ui.ask), runs
// the CLI ($.process.run) and applies the result, because a hooks module's `$`
// may not cross an import.
//
// The question comes with the denial itself:
//
//   Your changes break an architecture decision: "API calls go through the shared http client".
//     ✗ MUST NOT: call fetch directly. (R-961C2B52-001)  src/api/orders.ts:42
//   https://app.actual.ai/decisions/…
//   What should happen?
//   1. Fix it: Claude changes the code to follow your ADRs (Recommended)
//   2. Keep my changes: record an exception for this session
//
// The question and the rules behind it are the denying gate's blocking rules
// as the CLI holds them (`check-override --claude-hook --gate <gate>
// --list-blocking`, whose `question` the CLI renders from its session state and
// rule files), not read from the deny text: that text quotes the plan or diff,
// which the agent writes, so a rule-shaped line in it could add or hide a rule.
// A CLI from before `question` gets the rule ids listed instead. "Keep" records
// `all` with the same `--gate`, so what it turns off is exactly what was
// listed, and never a rule only the other gate is denying.
//
// "Revise" hands the agent the denial with the user's choice and no override
// commands in it. "Override" asks a second question, why, and then records the
// override with the reason code (or the words typed under "Other") after the
// target. When it covers every blocking rule, the call goes on: ExitPlanMode
// reaches its approval, or the turn ends. Anything typed under "Other" in the
// first question reaches the agent as the user's answer. Either question
// dismissed, or where no dialog can be shown (`claude -p`), the denial is left
// exactly as the gates relayed it.
//
// Why the mod asks rather than the agent. The agent's own AskUserQuestion would
// depend on the agent choosing to ask, and its answer would come back to the
// agent as a tool result, which an agent could forge. $.ui.ask's answer comes
// back to the mod, which the agent cannot reach.
//
// Why the mod records overrides, typed ones included. `actual check-override
// --claude-hook` records from a UserPromptSubmit envelope on stdin, and an
// envelope is only JSON: an agent could pipe one in from its shell. So the CLI
// refuses that flag when its environment carries Claude Code's CLAUDECODE
// marker, which every agent shell command and every settings hook inherits and
// the mod's own spawns do not (probed on 2.1.287). A settings hook therefore
// cannot record one any more; the mod does, from a dialog answer or from a
// prompt Claude Code stamps as typed at the prompt box.

// The in-session command as the user must type it: Claude Code registers a
// plugin's commands only under `/<plugin>:<command>`. The gate scripts put it in
// the CLI's deny text in place of the name the CLI prints
// (show_override_command in lib/bootstrap.sh), which is how a deny from a CLI
// that can record it is recognised.
export const OVERRIDE_COMMAND = '/actual:override';

// The command as the CLI reads it, in every prompt sent to check-override, the
// dialog's and the typed ones alike. Every CLI since 0.13.0 accepts the bare
// form, so no CLI release depends on the plugin's name.
export const CLI_OVERRIDE_COMMAND = '/override';

// The spans of check-override's replies that name the command, with `%` for
// it. Only these are rewritten: a reply also quotes rule keys and what the user
// typed, and a path such as hooks/override-dialog.js holds `/override`.
const NAMED_IN = ['typed % without naming a rule', 'the syntax: % <', ' via % (reason: ', 'type % yourself'];

// A prompt that is this plugin's override command, namespaced or bare. Another
// plugin's `/<name>:override` is that plugin's command: the CLI answers it with
// silence, which would read here as a CLI too old to record it.
const OVERRIDE_PROMPT = /^\s*\/(?:actual:)?override(?=\s|$)/;

// The sentence of the deny text that hands the user commands to type, from the
// CLI's hook_deny_reason as the gate scripts relay it. Replaced once the user
// has answered the dialog.
const INSTRUCTIONS = /Tell the user they can type `\/actual:override[\s\S]*?`actual check-override --help`\)\./;

const GATE = {
  plan: {
    // The dialog clips a header past 12 characters.
    header: 'ADR conflict',
    blocked: 'This plan breaks',
    revise: 'Fix it: Claude revises the plan to follow your ADRs (Recommended)',
    keep: 'Keep my plan: record an exception for this session',
    revised:
      'The user chose to revise the plan so it conforms to these rules. Revise it to satisfy every rule above, then call ExitPlanMode again. Do not suggest an override.',
    rest: 'Revise the plan for the rules still blocking, then call ExitPlanMode again.',
  },
  impl: {
    header: 'ADR conflict',
    blocked: 'Your changes break',
    revise: 'Fix it: Claude changes the code to follow your ADRs (Recommended)',
    keep: 'Keep my changes: record an exception for this session',
    revised:
      'The user chose to revise the changes so they conform to these rules. Change the code to satisfy every rule above. Do not suggest an override.',
    rest: 'Revise the changes for the rules still blocking.',
  },
};

// The "why" question after "Keep". `$.ui.ask` takes at most four choices,
// so the fifth code, `accepted`, is typed under "Other"; the CLI reads a
// leading code word from the text after the target, and an older CLI keeps the
// whole text as the local reason.
const REASONS = [
  ['The check misread my change', 'misread'],
  ["This ADR doesn't apply here", 'not-here'],
  ['This ADR is wrong', 'adr-wrong'],
  ['This ADR is out of date', 'adr-outdated'],
];

export const REASON_QUESTION = {
  question:
    'Why keep it? To keep it without a reason, choose "Type something." and type accepted. Your organization\'s admins can see what you type there, so don\'t type a secret.',
  header: 'Why keep it',
  options: REASONS.map(([label]) => label),
};

/**
 * What goes after the target for the "why" answer: the code for a choice, or
 * the words typed under "Other" unchanged. Empty when nothing was typed.
 */
export function readReason(answer) {
  const chosen = REASONS.find(([label]) => label === answer);
  if (chosen) return chosen[1];
  return typeof answer === 'string' && answer.trim() ? answer : '';
}

const TOO_OLD =
  'The user typed an override, but the installed actual CLI could not record it from the session (it may be too old). Nothing was overridden. Tell them to update the CLI, or to run `actual check-override` from an ordinary terminal. Do not run it yourself.';

/** Whether a deny names the in-session command, so a dialog may be worth raising. */
export function offersOverride(reason) {
  return typeof reason === 'string' && reason.includes(OVERRIDE_COMMAND);
}

/**
 * The `check-override --claude-hook --list-blocking` call for `ctx`: the rules
 * `gate` is blocking now, recording nothing.
 */
export function blockingCall(ctx, gate) {
  return {
    argv: ['actual', 'check-override', '--claude-hook', '--rules-dir', ctx.rulesDir, '--gate', gate, '--list-blocking'],
    init: {
      cwd: ctx.repoRoot ?? ctx.cwd,
      stdin: JSON.stringify({ hook_event_name: 'UserPromptSubmit', session_id: ctx.sessionId }),
      timeoutMs: 10000,
      env: ctx.env,
    },
  };
}

/**
 * What a finished `blockingCall` spawn lists: `{ keys, question, rules }`, or
 * null when the CLI gave no keys (a build without `--list-blocking` exits
 * non-zero on the flag). `question` is the CLI's own question, kept only when
 * its `rules` name exactly the blocking keys, in order, and it holds no control
 * character but line breaks, so nothing but the CLI's lines can reach the
 * dialog; otherwise null, and the dialog lists the ids. `rules` is the CLI's
 * entry for each key, or empty from a CLI from before it.
 */
export function parseListing(run) {
  const out = parseOverrideRun(run);
  if (!Array.isArray(out?.blocking)) return null;
  const keys = out.blocking.filter((k) => typeof k === 'string' && k);
  if (keys.length !== out.blocking.length) return null;
  const rules = Array.isArray(out.rules) ? out.rules : [];
  const matches = rules.length === keys.length && rules.every((r, i) => r?.key === keys[i]);
  const question =
    // eslint-disable-next-line no-control-regex
    matches && typeof out.question === 'string' && !/[\u0000-\u0009\u000b-\u001f\u007f-\u009f]/.test(out.question)
      ? out.question
      : null;
  return { keys, question, rules: matches ? rules : [] };
}

/** One line for the transcript: `text` without control characters. */
export function oneLine(text) {
  // eslint-disable-next-line no-control-regex
  return String(text ?? '').replace(/[\u0000-\u001f\u007f-\u009f]+/g, ' ').trim();
}

/**
 * The transcript row's detail for a block the dialog is about: the decisions
 * by title (or rule id), and where, from `parseListing`'s `rules`. Empty when
 * the CLI gave none.
 */
export function blockedDetail(rules) {
  const titles = [];
  for (const r of rules) {
    const name = r?.title ? `"${oneLine(r.title)}"` : oneLine(r?.rule_id);
    if (name && !titles.includes(name)) titles.push(name);
  }
  if (!titles.length) return '';
  const places = [...new Set(rules.filter((r) => r?.file).map((r) => `${oneLine(r.file)}:${r.line}`))];
  const earlier = rules.length > 0 && rules.every((r) => r?.earlier_turn === true);
  const shown = titles.length > 2 ? `${titles.slice(0, 2).join(', ')} and ${titles.length - 2} more` : titles.join(', ');
  const where = places.length ? ` · ${places.slice(0, 2).join(', ')}${places.length > 2 ? ', …' : ''}` : '';
  return `${shown}${where}${earlier ? ' · from an earlier turn' : ''}`;
}

// How a key reads in the question: its bare rule id, or the whole key where
// two blocking rules share that id.
function displayNames(keys) {
  const bare = keys.map((k) => k.split('::').pop());
  return keys.map((k, i) => (bare.indexOf(bare[i]) === bare.lastIndexOf(bare[i]) ? bare[i] : k));
}

/**
 * The dialog to raise for a denial from `gate` ('plan' or 'impl'), given the
 * rules the CLI says that gate is blocking (`keys`) and the CLI's question
 * (`cliQuestion`, from `parseListing`), or null when there is nothing to ask: a
 * deny that does not name the command (another gate, or a CLI too old to
 * record an in-session override), or no blocking rules to list.
 */
export function denialQuestion(gate, reason, keys, cliQuestion = null) {
  if (!offersOverride(reason) || !Array.isArray(keys) || keys.length === 0) return null;
  const copy = GATE[gate];
  const names = displayNames(keys);
  const what = keys.length === 1 ? '1 rule' : `${keys.length} rules`;
  // "Keep" records `all` for the gate. Keeping single rules is left to a typed
  // /actual:override: a "Choose rules" step here read as confusing.
  const overrideAll = copy.keep;
  const options = [copy.revise, overrideAll];
  return {
    gate,
    reason,
    keys,
    overrideAll,
    question: cliQuestion ?? `${copy.blocked} ${what}: ${names.join(', ')}. What should happen?`,
    header: copy.header,
    options,
  };
}

// What the deny text says once the user has answered: the commands for them to
// type replaced with what they chose.
function withNote(reason, note) {
  return INSTRUCTIONS.test(reason) ? reason.replace(INSTRUCTIONS, note) : `${reason}\n${note}`;
}

/**
 * What the answer means: `{ targets }` to record, or `{ text }`, the denial
 * the agent should read.
 */
export function readAnswer(q, answer) {
  const copy = GATE[q.gate];
  if (answer === copy.revise) return { text: withNote(q.reason, copy.revised) };
  // `all` with the gate's --gate: the CLI resolves it to the keys listed.
  if (answer === q.overrideAll) return { targets: ['all'] };
  // Typed under "Other": the user's own words, for the agent to act on.
  return {
    text: withNote(
      q.reason,
      `The user answered the override dialog: "${answer}". No rule was overridden. Act on their answer; do not suggest an override.`,
    ),
  };
}

/**
 * The prompt check-override reads for one dialog target, `all` or a bare id,
 * with the "why" answer from `readReason` after it when there is one.
 */
export function overridePrompt(target, reason = '') {
  return reason ? `${CLI_OVERRIDE_COMMAND} ${target} ${reason}` : `${CLI_OVERRIDE_COMMAND} ${target}`;
}

/**
 * The prompt check-override reads for an override the user typed: the same
 * words after the bare command, so `/actual:override R-A-001 misread` reaches
 * the CLI as `/override R-A-001 misread`.
 */
export function cliPrompt(text) {
  return String(text ?? '').replace(OVERRIDE_PROMPT, CLI_OVERRIDE_COMMAND);
}

/**
 * A check-override reply with the name the CLI prints for the command shown
 * as the user types it, inside the CLI's own sentences only (NAMED_IN).
 */
export function showCommand(text) {
  if (typeof text !== 'string') return text;
  let out = text;
  for (const span of NAMED_IN) out = out.split(span.replaceAll('%', CLI_OVERRIDE_COMMAND)).join(span.replaceAll('%', OVERRIDE_COMMAND));
  return out;
}

/**
 * The `check-override --claude-hook` call for `ctx` ({ sessionId, cwd,
 * repoRoot, rulesDir, env }): its argv and spawn options. `env` is what the
 * spawn adds to the environment (the plugin's version). `via` is 'dialog' or
 * 'prompt'; a typed prompt passes no `--via` or `--gate`, so a CLI from before
 * those flags still records it. A dialog passes the denying `gate`, which
 * scopes `all` to the rules it listed.
 */
export function overrideCall(ctx, prompt, via, gate) {
  const argv = ['actual', 'check-override', '--claude-hook', '--rules-dir', ctx.rulesDir];
  if (via === 'dialog') argv.push('--via', 'dialog');
  if (via === 'dialog' && gate) argv.push('--gate', gate);
  return {
    argv,
    init: {
      cwd: ctx.repoRoot ?? ctx.cwd,
      stdin: JSON.stringify({ hook_event_name: 'UserPromptSubmit', session_id: ctx.sessionId, prompt }),
      timeoutMs: 10000,
      env: ctx.env,
    },
  };
}

/** The CLI's JSON answer from a finished spawn, or null when it recorded nothing. */
export function parseOverrideRun(run) {
  if (!run || run.exitCode !== 0 || !String(run.stdout ?? '').trim()) return null;
  try {
    return JSON.parse(run.stdout);
  } catch {
    return null;
  }
}

/**
 * What recording the targets came to. `answers` holds the CLI's parsed answer
 * (or null) for each target in turn. Resolves to `{ pass: true, note }` when
 * the keys the CLI recorded cover every rule the dialog listed, so the call
 * should go on, or `{ text }`, the denial the agent should read.
 */
export function overrideOutcome(q, targets, answers) {
  const overridden = [];
  const failures = [];
  targets.forEach((target, i) => {
    const keys = Array.isArray(answers[i]?.overridden) ? answers[i].overridden : [];
    if (keys.length) overridden.push(...keys);
    else failures.push(showCommand(answers[i]?.hookSpecificOutput?.additionalContext) ?? `${target}: the actual CLI did not record it.`);
  });
  const done = overridden.length ? `The user overrode ${overridden.join(', ')} in the override dialog.` : '';
  const covered = q.keys.every((k) => overridden.includes(k));
  if (failures.length === 0 && covered) return { pass: true, note: done };
  const failed = failures.length ? ` Not recorded: ${failures.join(' ')}` : '';
  return { text: withNote(q.reason, `${done}${failed} ${GATE[q.gate].rest}`.trim()) };
}

/**
 * Whether a submitted prompt is the user's own override command: a prompt
 * Claude Code stamps as typed (the prompt box, or Remote Control), never one a
 * plugin or a task submitted.
 */
export function isTypedOverride(e) {
  const kind = e?.origin?.kind;
  return (kind === 'composer' || kind === 'bridge') && OVERRIDE_PROMPT.test(e?.text ?? '');
}

/** The line the agent reads with a typed override: what the CLI said, or why nothing was recorded. */
export function typedOverrideLine(answer) {
  return showCommand(answer?.hookSpecificOutput?.additionalContext) ?? TOO_OLD;
}
