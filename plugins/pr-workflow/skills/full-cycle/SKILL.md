---
name: full-cycle
description: Drive a PR from open to merged, with CodeRabbit doing the reviews. Waits on CI and CodeRabbit with pr-watch.sh, fixes CI failures and review findings, replies to each finding, and merges once the merge rule holds. Use when the user asks for the full cycle on a PR, or on a list of issues.
argument-hint: "<pr-number> | <issue>, then <issue>..."
---

Drive a PR from open to merged, with CodeRabbit (CR) doing the reviews: $ARGUMENTS

`$ARGUMENTS` is a PR number. Or it is a list of issues ("430, then 427"); for each issue in
order, run /resolve-issue, then this loop on its PR, and start the next issue only after the PR
has merged.

## The loop

Never wait on a long timer. Wait on the watcher, run in the background
(`run_in_background: true`), so its exit wakes you within a minute of the change:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/pr-watch.sh <PR> --interval 60 --timeout 10800
```

After a push, add `--expect $(git rev-parse HEAD)`. GitHub can report the PR's previous head for
a minute or more after a push, and without it the watcher can report the old head's CI.

Also schedule one fallback wakeup of 30 minutes or more, in case the watcher dies. When either
fires, act on the watcher's event and start the watcher again, until the PR is merged:

| Event | Action |
|---|---|
| `CI_FAILED` | Read the failing job's log (`gh run view --log-failed`), fix the root cause, build and test locally (the repository's CLAUDE.md commands; C++: gcc, then clang), push. Watch again. |
| `CR_FINDINGS` | Fetch the head commit's CR review: inline comments **and** the "Outside diff range" ones in the review body. Verify each against the code. Fix the valid ones, with a regression test that fails without the fix. Build and test locally, push, and reply to each finding: inline on its thread; for the outside-diff ones, one PR comment that starts with `**Outside the diff**`, one line per finding (`` - `path:LINE`: ... ``). Reject an invalid finding with a reply that starts with `**Rejected**` and says why, with evidence (the code, a test, a doc); outside the diff: `` - `path:LINE`: **Rejected**: why ``. A rejection needs no commit. Watch again: the watcher counts only findings still open (`open=`), and only a `**Rejected**` reply closes one on the head. |
| `CR_REPLIED replies=<ids>` | Every finding is answered, but CR replied on a thread after the answer. Read each reply. New evidence against a rejection: assess the finding again, and fix it if it now holds. An acknowledgement only ("Thanks for the update"): watch again with `--ack <ids>` (keep earlier `--ack` ids too). |
| `CR_LIMIT wait_min=N cost=X` | Out of included reviews for N more minutes, or (`refused=1`) CR refused the last request as rate limited. If CI is green and the head has no CR review, run `${CLAUDE_PLUGIN_ROOT}/scripts/cr-ondemand.sh <PR>`: it ticks CR's "Run on-demand review" box only when CR's estimate (`costs up to $X`) is **2 US dollars or less** and the offer is for the current head (the user's budget, 2026-11-16). `REQUESTED`: watch with `--ondemand`. `--requested` would end at once on CR's refusal of an earlier `@coderabbitai review`, and the bought review may post no review object, only the summary's `coveredCommitId`, which the watcher reads. `OVER_BUDGET` or `NO_OFFER`: watch with `--limit-seen` for the included review. Prefer an included review that is due within a few minutes over a paid one. |
| `CR_AVAILABLE` | The limit's wait has passed and CR has not reviewed the head commit. Post `@coderabbitai review` once. Watch again with `--requested`, which waits for that review. |
| `CR_NEEDED` | A draft, CI green, and no CR review of the head commit. Promote it (`gh pr ready <PR>`): CR auto-reviews ready PRs. If the PR must stay a draft, post `@coderabbitai review` (at most once an hour). Watch again. |
| `CR_IGNORED via=... docs_only=N code_files=N` | CI is green and CR will not review the PR: `@coderabbitai ignore` is in its body, or CR skipped the head. `docs_only=1`: merge as for `SETTLED`, with `--match-head-commit`; the merge rule asks no review of a docs-only PR. `docs_only=0`: the PR changes code, which needs CR's review. Stop and report it to the user: remove the marker and request a review, or have the user decide. Never merge it. |
| `READY_CHANGED` | The user (or you) changed draft status. Re-evaluate at once; do not wait for the next timer. Watch again. |
| `SETTLED` | CI is green and CR reviewed the head commit with no findings. Merge that commit: `gh pr ready <PR>` if it is still a draft, then `gh pr merge <PR> --squash --delete-branch --match-head-commit <full head sha>`, so a push after the watcher's check cannot merge unreviewed. If it refuses, the head moved: watch again. Once `gh pr view <PR> --json state` says `MERGED` (a merge queue can leave it `OPEN` for a while: keep watching), delete the local branch and sync main. Then /wrapup's checklist: session log, CHANGELOG. |
| `CLOSED` | `state=MERGED`: clean up the branches and move on to the next issue, if any. `state=CLOSED` (closed unmerged): stop and report it to the user; do not start the next issue. |
| `CONFLICT` | The PR conflicts with its base, and GitHub runs no CI on it. Merge the base in (`git merge origin/main`, never a force-push), resolve, build and test locally, push. Watch again. |
| `NO_CI` | No CI check run on the head for 10 minutes, with no conflict: a workflow did not trigger. Check `gh run list --branch <head>`, and the workflow's triggers and paths. Report to the user if it is not yours to fix. Never merge without CI. |
| `TIMEOUT` | Report to the user what is still pending. Do not merge. |

## The merge rule

Merge only when **all** hold on the PR's head commit:
- every CI check except CodeRabbit's, Codacy's and Coveralls' has passed, and CI ran on that
  commit: the PR's workflow runs exist for its sha (`gh run list --branch <head>`), since a status
  such as snyk's alone is not CI. A failed Codacy or Coveralls check does not block a merge (the
  user's decision, 2026-12-05);
- CR has reviewed that commit (its review's `commit_id`, or its summary's `coveredCommitId`, is
  the head), and that review is clean: it posted no actionable comments, inline or outside the
  diff, or every one it posted has been rejected with a reply. A finding rejected with a reply
  releases the merge block without a new commit (the user's decision, 2026-12-05). A valid
  finding is never answered by a reply alone: it needs the fix, which is a new commit and so a
  new review;
- every earlier CR finding has a reply.

If CR answers a rejection with new evidence, assess it again before merging: a finding that turns
out valid gets the fix.

A push after CR's review needs a new review before the merge: CR reviews incrementally, and
the watcher waits for it.

## CodeRabbit reviews: local before a push, GitHub as the gate

The CodeRabbit CLI and the GitHub app draw on one allowance: 5 included reviews per rolling hour,
per repository (`coderabbit usage`, checked 2026-11-29). A local review costs a GitHub one.

- **A code PR** (anything beyond docs, Markdown, the CHANGELOG or session logs): before each push to
  its branch, commit, then review what is about to go out:

  ```bash
  coderabbit usage          # skip the local review at 1 or 0 remaining
  coderabbit review --agent --committed --base main --fresh
  ```

  - **Verify each finding** as you would a GitHub one. Fix the valid ones, with a regression test,
    before pushing. Note why you skip an invalid one.
  - **`--fresh`:** after a small commit the CLI can otherwise reuse its last answer
    (`"reused": true`), which is not a review of the new commit.
  - **Never `--use-credits`** on the CLI. Paid GitHub reviews follow the `CR_LIMIT` row.
  - **The last review:** at 1 or 0 remaining, skip the local review and push. Keep the last review
    for the GitHub one, which is the gate.
  - **The GitHub review of the head commit is still required** by the merge rule. Never put
    `@coderabbitai ignore` on a code PR.
- **A docs-only PR** (session logs, CHANGELOG wrap-ups, `docs/` updates): put `@coderabbitai ignore`
  in the PR body when you create it. Do not request or wait for a GitHub review. The watcher reports
  `CR_IGNORED docs_only=1` once CI is green: merge then, or leave it for the user. A local review is
  optional.

## Rules carried from the project

- Stage only the files you changed. Never force-push; bring main in with a merge.
- No closing keywords in a partial PR. Grep the body and the commits before creating it.
- Commits end with the Co-Authored-By line, and PR bodies with the Claude Code line.
- Do not comment on GitHub issues automatically.
