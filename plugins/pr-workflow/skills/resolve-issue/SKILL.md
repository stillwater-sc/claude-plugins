---
name: resolve-issue
description: End-to-end GitHub issue resolution — fetches the issue, analyzes it, plans a fix, creates a TODO checklist, implements and tests the solution (gcc and clang for C++), and opens a PR for the full cycle. Use when the user wants to fully resolve a GitHub issue in one shot.
user-invocable: true
argument-hint: "<issue-number>"
allowed-tools: Agent, Bash, Read, Edit, Write, Glob, Grep, WebFetch, TaskCreate, TaskGet, TaskList, TaskUpdate
---

# Resolve a GitHub Issue End-to-End

Given a GitHub issue number, drive the full lifecycle: analyze, plan, implement, test, commit, and open a draft PR.

## Arguments

`$ARGUMENTS` — the GitHub issue number (e.g., `509`). If not provided, ask the user.

---

## Phase 1: Fetch and Understand the Issue

Retrieve the issue details:

```bash
ISSUE_NUMBER="$ARGUMENTS"
if ! printf '%s\n' "$ISSUE_NUMBER" | grep -Eq '^[0-9]+$'; then
  echo "Error: issue number must be a numeric ID (got: '$ISSUE_NUMBER')." >&2
  exit 1
fi

# Auto-detect repo from git remote (works for any GitHub repo)
REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)
if [ -z "$REPO" ]; then
  echo "Error: not in a GitHub repository. Run from within a git repo." >&2
  exit 1
fi

gh issue view "$ISSUE_NUMBER" --repo "$REPO" --json title,body,labels,state,comments,assignees,createdAt,updatedAt
```

Extract and summarize:
- **Title and core problem** — what's broken or missing
- **Affected components** — the types, modules or subsystems the issue names
- **Issue type** — bug, feature request, enhancement, documentation, Epic
- **Severity** — crash, wrong results, missing feature, performance
- **Reproduction steps** — any code snippets or test cases in the issue
- **Comments** — additional context from discussion

Present a concise summary to the user before proceeding.

---

## Phase 2: Analyze Related Code

Find the code the issue touches before planning. For a small, well-located issue, read the files
yourself. For a broad one, launch an `Explore` agent ("very thorough") with the issue's title,
symptoms and repro, and ask it for:
1. the affected source files and tests, with `file:line` references;
2. related open or closed issues and PRs (`gh issue list --search`, `gh pr list --search`);
3. whether the issue still reproduces on main, or was already fixed.

Review its findings against the code before relying on them, and synthesize the key points.

---

## Phase 3: Plan the Resolution

Based on the analysis, classify the issue complexity:

| Complexity | Criteria | Approach |
|-----------|----------|----------|
| **Trivial** | Typo, missing include, one-line fix | Implement directly |
| **Moderate** | New function, algorithm fix, test addition (1-3 files) | Implement; the user can object to the plan |
| **Significant** | Cross-type change, new subsystem (4+ files) | Present detailed plan, ask before implementing |
| **Epic** | Major feature, multi-PR effort | Present roadmap, suggest breakdown into sub-issues |

Create a structured resolution plan:

```markdown
## Resolution Plan for Issue #NNN

### Root Cause / Design Goal
[What's causing the bug or what the feature needs to achieve]

### Approach
[High-level strategy]

### Steps
1. [Step 1 — specific file and change]
2. [Step 2 — specific file and change]
3. [Step 3 — build and test]
...

### Files to Modify
- `path/to/file.hpp` — [what changes]
- `path/to/test.cpp` — [what tests to add/modify]

### Risk Assessment
- [What could go wrong]
- [What to verify doesn't break]
```

Present this plan to the user. For **Significant** or **Epic** issues, wait for explicit approval before proceeding. For **Trivial** or **Moderate** issues, proceed unless the user objects.

---

## Phase 4: Create TODO Checklist

Create tasks to track progress through the implementation:

Use `TaskCreate` to create a task for each step in the plan. The tasks should cover:

1. **Create feature branch** — `fix/issue-NNN-short-description` or `feat/issue-NNN-short-description`
2. **Implement changes** — one task per file or logical group of changes
3. **Build with gcc** — compile affected targets
4. **Test with gcc** — run affected tests
5. **Build with clang** — compile affected targets
6. **Test with clang** — run affected tests
7. **Commit changes** — with proper message referencing the issue
8. **Create draft PR** — push and open PR

Update each task's status as you work through them.

---

## Phase 5: Implement the Fix

### Step 5a: Create the Feature Branch

Derive a short kebab-case slug from the issue title (e.g., "cfloat fdp wrong result" → `cfloat-fdp-wrong-result`) and store the full branch name:

```bash
# SHORT_DESC derived from the issue title, e.g. "cfloat-fdp-wrong-result"
BRANCH_NAME="fix/issue-$ARGUMENTS-$SHORT_DESC"
BASE=$(gh repo view --json defaultBranchRef -q .defaultBranchRef.name)
git fetch origin "$BASE"
git checkout -b "$BRANCH_NAME" "origin/$BASE"
```

Use `fix/` prefix for bugs, `feat/` for features/enhancements.

### Step 5b: Make Code Changes

Follow existing patterns in the codebase:
- Read similar implementations before writing new code
- Follow the repository's CLAUDE.md: its conventions, invariants and build commands
- Add a regression test that fails without the fix

### Step 5c: Build and Test with Both Compilers

Use the build and test commands in the repository's CLAUDE.md. The steps below are for a C++
CMake build; a Python package runs its test suite instead (with its native extension built at
`-j4`, as below).

**CRITICAL Safety Rules** (violating these previously caused a load=400 server incident (CPU load average)):
- **ONE build at a time** — NEVER run concurrent builds
- **Max `-j4`** — NEVER use `-j$(nproc)`
- **Check the load first** — start a build only when the 1-minute load average plus 4 is at most
  15 (`cat /proc/loadavg`). Never gate on `pgrep -a make` alone.
- **Sequential compilers** — gcc FIRST, then clang

Look for pre-configured build directories. Common conventions:

| Directory | Compiler | Purpose |
|-----------|----------|---------|
| `build_ci/` or `build/` | gcc | Primary build |
| `build_ci_clang/` or `build_clang/` | clang | Portability validation |

If these don't exist, create them with cmake. Build sequence for each affected target:

```bash
# 1. Safety check: load average + 4 <= 15. Above that, wait (re-check every few minutes); do not build.
cat /proc/loadavg

# 2-3. Build and run the test with gcc (subshells: each starts at the repository root)
(cd <gcc_build_dir> && cmake --build . --target TARGET -j4 && ./path/to/TARGET)

# 4-5. Then with clang (find or create the clang build directory)
(cd <clang_build_dir> && cmake --build . --target TARGET -j4 && ./path/to/TARGET)
```

If a build or test fails:
- Report the error clearly
- Diagnose the root cause
- Fix and retry (do NOT brute-force past failures)
- For C++, NEVER skip the clang build — CI uses clang

### Step 5d: Run Related Regression Tests

Beyond the specific target, run any closely related tests to check for regressions.

---

## Phase 6: Commit and Create Draft PR

### Step 6a: Stage and Commit

Stage only the files you changed (never `git add -A`). First check that nothing else is staged
(`git diff --cached --name-only`); if something is, ask the user before committing over it.

```bash
git add path/to/changed/files...
```

Commit with a descriptive message:

```bash
git commit -m "$(cat <<'EOF'
fix(TYPE): description of what was fixed

Detailed explanation of the change and why it resolves the issue.

Resolves #NNN

Co-Authored-By: <the attribution line this session gives>
EOF
)"
```

Use `fix(TYPE):` for bugs, `feat(TYPE):` for features, `refactor(TYPE):` for refactoring.
For partial fixes, use `Relates to #NNN` instead of `Resolves #NNN`.
For Epic issues, never use `Resolves` — they track multi-step efforts.

### Step 6b: Push and Create Draft PR

Before the push, run CodeRabbit's local review on the committed changes. Fix the valid findings
first, unless `coderabbit usage` shows 1 or 0 included reviews left: the CLI and the GitHub app
share them. Keep the last one for the GitHub review. See "CodeRabbit reviews" in
the full-cycle skill (`${CLAUDE_PLUGIN_ROOT}/skills/full-cycle/SKILL.md`).

```bash
coderabbit usage                  # 1 or 0 left: skip the next line, keep it for GitHub
coderabbit review --agent --committed --base "$BASE" --fresh   # never --use-credits
# Fixed a finding? Commit the fix (step 6a), then review again if the allowance permits.
git status --short                # nothing left uncommitted before the push
git push -u origin "$BRANCH_NAME"
```

**`@coderabbitai ignore`:** a docs-only PR (session log, CHANGELOG wrap-up) puts this line in its
body so it spends no review. A code PR never does: it needs CodeRabbit's GitHub review.

Create the PR as **draft** to only trigger the fast CI tier (~8 min):

```bash
gh pr create --draft --title "fix(TYPE): short description" --body "$(cat <<'EOF'
## Summary
- [What this PR does]
- [Root cause / design rationale]

## Changes
- `path/to/file.hpp` — [what changed]
- `path/to/test.cpp` — [what tests were added/modified]

## Test Results
| Target | gcc build | gcc test | clang build | clang test |
|--------|-----------|----------|-------------|------------|
| target_name | OK | PASS | OK | PASS |

## Test plan
- [ ] Fast CI passes (gcc + clang CI_LITE)
- [ ] CodeRabbit review resolved

Resolves #NNN   (Relates to #NNN for a partial fix or an Epic, as in the commit)

🤖 Generated with [Claude Code](https://claude.com/claude-code)
EOF
)"
```

### Step 6c: Promote the PR so CodeRabbit reviews it

CodeRabbit does not auto-review draft PRs unless the repo's `.coderabbit.yaml` sets
`reviews.auto_review.drafts: true`. A draft left in draft gets a review only from a manual
`@coderabbitai review`, and every such request is spent from the included allowance (as low as
one an hour). Leaving PRs in draft is what stalled the review cycle before.

- **The repo's CI does not tier on draft status** (no `draft` condition in `.github/workflows/`):
  promote now. The local gcc and clang runs have already passed: `gh pr ready PPP`.
- **The CI does tier on draft status** (a fast tier for drafts): promote once that fast tier passes.
- **The repo's `.coderabbit.yaml` reviews drafts:** the draft is reviewed as it is; promote it when
  the fast tier passes, as above.

```bash
# Only a workflow expression on the draft flag counts, in either form
# (pull_request.draft, pull_request['draft']); comment lines are ignored.
if ! grep -rhv '^[[:space:]]*#' .github/workflows/ | grep -qE "pull_request(\.draft|\[.draft.\])"; then
  gh pr ready "$PR_NUMBER"
fi
```

Then hand the PR to the review loop: `/full-cycle PPP` (or follow
`${CLAUDE_PLUGIN_ROOT}/skills/full-cycle/SKILL.md`). It waits on
`${CLAUDE_PLUGIN_ROOT}/scripts/pr-watch.sh`, never on a long timer.

### Step 6d: Report the Result

Present the final summary:

```markdown
## Issue #NNN Resolved

**Branch**: `$BRANCH_NAME`
**PR**: #PPP (ready for review, or draft until its fast CI tier passes)
**Status**: All local tests passing (C++: gcc + clang)

### What was done
- [Summary of changes]

### Next steps
- `/full-cycle PPP`: wait on CI and CodeRabbit with `pr-watch.sh`, resolve the findings, and merge
  when CI is green and CodeRabbit has reviewed the head commit with no findings
```

---

## Critical Rules

### When to Stop and Ask
- If the issue is labeled **Epic** — present a roadmap, don't try to solve everything
- If the fix requires changes to 5+ files — present the plan first
- If the analysis reveals the issue is a duplicate or already fixed — report this
- If the issue is unclear or ambiguous — ask the user for clarification
- If a build or test fails repeatedly — report the issue, don't loop

### Code Quality Invariants
- Follow existing patterns — read similar implementations before writing
- Follow the repository's CLAUDE.md
- For C++, test with BOTH gcc AND clang — clang catches different issues
- Reference the issue number in the commit message

### Communication
- Do NOT comment on the GitHub issue automatically
- If the user wants to notify the issue thread, they will ask explicitly
- Always present the PR URL when done so the user can review it
