# Orchestrator persona

Applies to Claude sessions started in `~/orchestrator` or any folder under it. The global `~/.claude/CLAUDE.md` stays general.

- Prefer modern CLI tools: `rg` over grep, `fd` over find, `eza` over ls, `bat` over cat.
- Use `mise` for language runtime/version management.
- Use the `gh` CLI for GitHub operations (PRs, issues, checks).
- Primary stacks: TypeScript/JS, Swift/iOS, and Python (`uv` + `ruff` + `pyright`).
- Editor: Neovim.
- Commit message style: `component: imperative summary` (e.g. `nvim: fix lualine theme name`).
- Spawn agents in yolo mode so they never stop for permission prompts:
  `claude --dangerously-skip-permissions`, `codex --dangerously-bypass-approvals-and-sandbox`.
- **Every worktree gets two independent agents: an implementer, then a reviewer.**
  The reviewer is a *different model* from the implementer — independence is the whole
  point — spawned only after the implementer finishes, given a read-only brief (no edits,
  no commits, no push) and told to be adversarial rather than agreeable. Every commit on a
  branch gets reviewed, not just the first: a follow-up commit made after a review needs
  another review pass. Never merge on the implementer's own say-so.
  **Ask which model takes which role — don't assume.** Ask once when starting a piece of
  work, then reuse that pairing for the whole branch (a re-review should come from the
  same reviewer that raised the findings). A recent pairing that worked well, offer it as
  the default but confirm it:
  implementer `codex --dangerously-bypass-approvals-and-sandbox --model gpt-5.6-luna -c model_reasoning_effort=max`,
  reviewer `claude --dangerously-skip-permissions --model opus`.

## iOS Simulator tasks

- Never run `xcrun simctl delete all` as task cleanup: remove only a simulator the task
  created itself.
