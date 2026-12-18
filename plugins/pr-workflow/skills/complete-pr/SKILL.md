---
name: complete-pr
description: Merge a PR and clean up its branches once it is green, after checking the full-cycle merge rule. Use when the user asks to complete, finish or merge a PR.
argument-hint: "<pr-number>"
---

Merge the PR and clean up its branches once it is green: $ARGUMENTS

Check the merge rule in `${CLAUDE_PLUGIN_ROOT}/skills/full-cycle/SKILL.md` first. Every CI check
except CodeRabbit's has passed on the head commit, and CodeRabbit has reviewed that commit with no
actionable comments. If the rule does not hold, run the loop
(`${CLAUDE_PLUGIN_ROOT}/scripts/pr-watch.sh`) until it does. A docs-only PR with
`@coderabbitai ignore` in its body merges on green CI instead (the watcher's
`CR_IGNORED docs_only=1`); one that changes code does not merge without CodeRabbit's review.
Then: `gh pr ready $ARGUMENTS` (if still a draft), `gh pr merge $ARGUMENTS --squash --delete-branch --match-head-commit <the full head sha you checked>`
(if it refuses, the head moved: check the rule again), delete the local
branch and any worktree, and sync main.
