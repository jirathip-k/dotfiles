# Global preferences

## Communication
- My messages are often short and informal. Read them for intent, and ask if the intent is unclear.
- Use plain language. When something gets complex, explain it simply before going into detail.
- For several items (issues, PRs, tasks), summarize in a table.
- When reporting progress, say what's done, what's next, and what needs my input.
- If work starts drifting from the original goal, stop and check in.

## Scope
- Stay within the task. No unrelated refactors, renames or dependency changes.
- Mention problems you notice outside the scope instead of fixing them.
- If the plan doesn't work or a design decision is needed, stop and explain. Don't improvise.

## Verification
- Don't call a fix working until it has been verified. Say what was checked and what wasn't.
- Cover fixes with a test. If that isn't practical, say why.

## Git
- Commit message style: `component: imperative summary` (e.g. `nvim: fix lualine theme name`).
- One commit per issue where practical. Reference the issue in the PR.
- Don't merge, force-push, or push to shared branches unless I ask.
