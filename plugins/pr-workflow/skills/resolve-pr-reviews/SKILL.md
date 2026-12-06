---
name: resolve-pr-reviews
description: Resolve a PR's CI failures and CodeRabbit findings, reply to each finding, and keep going until no new reviews arrive. Stops before the merge. Use when the user asks to address or resolve the reviews on a PR.
argument-hint: "<pr-number>"
---

Retrieve the PR's reviews and resolve them, then keep going until no new reviews arrive: $ARGUMENTS

Follow the loop in `${CLAUDE_PLUGIN_ROOT}/skills/full-cycle/SKILL.md` up to, but not including, the
merge. Wait with `${CLAUDE_PLUGIN_ROOT}/scripts/pr-watch.sh` in the background, never on a long
timer. Resolve CI failures and CodeRabbit findings, inline and outside the diff. Reply to each
finding. Stop when the watcher reports SETTLED, and report that the PR is ready to merge.
