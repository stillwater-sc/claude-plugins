# pr-workflow

Takes a GitHub issue to a merged PR, with CodeRabbit as the reviewer and CI as the gate.

```bash
claude plugin marketplace add stillwater-sc/claude-plugins
claude plugin install pr-workflow@stillwater-plugins
```

| Skill | What it does |
|---|---|
| `/resolve-issue <n>` | Analyze the issue, plan, implement with a regression test, build and test locally, run a local CodeRabbit review, and open the PR. |
| `/full-cycle <pr>` | Drive the PR to merged: wait on CI and CodeRabbit with `pr-watch.sh`, fix failures and findings, reply to each finding, and merge once the merge rule holds. Also takes a list of issues ("430, then 427"), resolving and merging them one at a time. |
| `/resolve-pr-reviews <pr>` | The full-cycle loop without the merge: stops when the PR is ready. |
| `/complete-pr <pr>` | Check the merge rule, merge, and clean up the branches. |
| `/wrapup` | A CHANGELOG entry and a session log in `docs/sessions/`, as one docs-only PR. |

If another command already uses a short name such as `/full-cycle`, use the namespaced form
(`/pr-workflow:full-cycle`).

## The merge rule

A PR merges only when, on its head commit, CI ran and every check passed (CodeRabbit's, Codacy's
and Coveralls' checks never block), CodeRabbit reviewed that commit and the review is clean (no
actionable comments, or each one rejected with a reply), and every earlier finding has a reply. The full rule, and how CodeRabbit's hourly review allowance is
spent, are in [`skills/full-cycle/SKILL.md`](skills/full-cycle/SKILL.md).

## Scripts

The skills call these through `${CLAUDE_PLUGIN_ROOT}/scripts/`.

- `pr-watch.sh <pr>`: run in the background. It polls the PR and exits with one line naming
  the event that needs the agent (`CI_FAILED`, `CR_FINDINGS`, `CR_LIMIT`, `SETTLED`,
  `CR_IGNORED` for a PR CodeRabbit will not review, ...). It
  never posts anything. After a push, `--expect <sha>` makes it wait until GitHub shows that
  commit as the head. After `cr-ondemand.sh` returns `REQUESTED`, `--ondemand` makes it wait
  for the bought review instead of ending on an earlier request's refusal.
- `cr-ondemand.sh <pr>`: requests CodeRabbit's billed on-demand review of the head commit, only
  when CodeRabbit's estimate is within budget (`--max`, default $2.00).

## Tests

```bash
bash plugins/pr-workflow/tests/pr-watch-test.sh
```

Runs `pr-watch.sh` against a stub `gh` serving fixture PRs, through the script's own jq queries.
Needs `jq`.

## Requirements

`gh` (authenticated), `python3`, `bc`, and the CodeRabbit CLI (`coderabbit`) for local reviews.
