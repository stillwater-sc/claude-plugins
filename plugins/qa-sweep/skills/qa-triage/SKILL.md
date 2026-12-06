---
name: qa-triage
description: Triage a QA sweep issue filed by /qa-sweep. Assess every finding against main, the open issues and the user's recorded decisions, group the findings into PR-sized tracking issues with checklists, and post a back-link map on the sweep issue so the sweep can be worked through one tracking issue at a time. Use when the user asks to triage, split, categorize or work through a qa-sweep issue.
user-invocable: true
argument-hint: "<sweep-issue-number>"
allowed-tools: Agent, Bash, Read, Write, Glob, Grep
---

# Triage a QA sweep issue

A `/qa-sweep` issue lists findings under **Functional bugs**, **Regression gaps**, **Performance**
and **Still open**. This skill turns it into a set of tracking issues, each sized for one PR, so the
sweep can be resolved with `/resolve-issue <n>, full cycle`, one tracking issue at a time.

**CI is the bottleneck.** One PR's CI cycle (draft fast tier, review fixes, full tier) takes
1-2 hours and costs real compute. Each tracking issue becomes one PR, so the number of
tracking issues *is* the number of CI cycles. QA sweeps generate many findings, and they must
still collapse into **2-3 tracking issues per sweep, never more than 3**, so a sweep can be
cleared in a day. Group aggressively: put related or composable findings in one
issue, even when that makes it a long checklist.

The user asking for a triage authorizes creating the tracking issues and posting **one** map
comment on the sweep issue. Do not comment on any other issue, and do not close anything.

## 1. Read the sweep

```bash
gh issue view <N> --json title,body,labels,state,comments
```

Check the `qa-sweep` label and note the `Swept commit:` sha. If the sweep already has a map
comment (a table of tracking issues), stop and report it. Do not triage twice.

Number every finding: every bullet under Functional bugs, Regression gaps and Performance, and
every minor or unconfirmed item inside a bullet. The map in step 6 must account for each one.

## 2. Assess each finding against main

The sweep is a snapshot, so check each finding before filing it, against the current main, not
the checkout you happen to be on. Run `git fetch origin` first. If `HEAD` is not `origin/main`,
read files with `git show origin/main:<path>`, and run repros in a detached worktree of it
(`git worktree add --detach <scratchpad>/main origin/main`; remove it when done). Leave the
caller's branch alone.

- **What changed since the swept commit:** `git diff --stat <swept>..origin/main`. For a finding
  whose file changed, re-read the code. If the change could have fixed it, re-run the repro
  (scratch programs go in the session scratchpad: for C++, built with the project's
  direct-compile flags and gcc, then clang; for Python, against a build of origin/main, and
  check `module.__file__` to confirm which copy was imported). If
  the file is unchanged, say so in the tracking issue ("the headers are unchanged since <sha>")
  instead of re-running every repro.
- **Already tracked:** search the open issues for the file, symbol or symptom
  (`gh issue list --state open --search '<symbol> in:title,body'`). An item that an open issue
  covers is mapped to that issue, not filed again. A "Still open" issue that has since closed is
  reported in the map as resolved, with its PR.
- **Recorded decisions:** check the finding against the user's decisions in memory, in
  `docs/`, and in code comments that cite an issue. A finding that contradicts a decision is
  **not a bug**. It becomes a *decision item*: state the decision, where it is recorded, and what
  the sweep found, and leave the choice to the user. Also check whether the decision's scope covers
  the type in question, or only a sibling (for example, a convention set for dd/qd but not
  ereal).
- **Intended behaviour:** a finding marked "may be intended", or one that contradicts only a
  comment, gets a check-first item, not a fix item.
- **Self-review of recent work:** a regression gap aimed at a test added in a recent session
  (for example "this test cannot fail before the fix") is assessed honestly. Say whether the
  claim holds, and what would make the test discriminating, or whether the test should be
  relabelled.
- **Performance:** separate "slow" from "asymptotically wrong" and from "a claim in a commit
  that does not reproduce". Machine-dependent numbers are not defects on their own.

## 3. Group into tracking issues

Group by **what one PR can change and test in one CI cycle**. The unit is a type, or a family
of closely related types, not a concern within a type:

- **One issue per type or subsystem**, covering all its findings: arithmetic, comparisons, special values,
  limits, print/parse and its test gaps together. Never split a type: the 3-issue cap wins over checklist length.
- **Merge across types** when they share a header, a convention or a test file, and when the
  fixes have the same shape. For example: print/parse at exponent extremes in two elastic float
  types; C99 special values in two math libraries; one numeric_limits convention across
  types.
- **Small findings from several types** (one or two items each, often in recent commits) go
  into a single "follow-ups" issue, as stillwater-sc/universal#1991 did for #1984, whichever types they touch.
- **Regression gaps** go with the bug whose fix adds the test. A gap with no bug goes with the
  same type's issue.
- **Performance items** go with the type's issue when the code is the same. Defer a
  performance item with no defect behind it ("not a regression, no action"), rather than
  spending a CI cycle on it.
- **Cross-cutting test infrastructure** (for example tolerances that compare through
  `double`) goes in the issue of the type whose tests it changes, unless it spans many types.
- **Decision items** stay in their type's issue, marked **Decision needed**. Do not resolve
  them. Each one should be answerable before the PR starts, so it does not cost a CI cycle.

Target 2-3 tracking issues, never more than 3. One is fine for a small sweep. Group by
subsystem: for example, stillwater-sc/universal#2029 (40 bugs, 17 gaps) became limb blocks / legacy and digit
internals / multi-component and elastic. A long checklist is cheaper than an extra CI cycle.

Check composability before filing: two issues that would edit the same header must be one
issue, or else their PRs collide (CI runs on each, then they need re-testing together).

Before filing, show the user the proposed grouping as one table (issue title and the finding
numbers it covers) when a grouping choice changes scope, or when the findings will not fit in 3.
Otherwise proceed.

## 4. Write each tracking issue

Title: `<type>: <the defects, briefly>`, in the style of the existing tracking issues
(`gh issue view 1987 -R stillwater-sc/universal` is a model). Label `bug` when it has a functional bug, otherwise
`enhancement`. Body:

```markdown
Tracking issue for the <type> <concern> findings of the QA sweep in #<N> (swept commit <short sha>).
<unchanged-since statement, or what was re-checked on main and how>

| expression | result | expected |
|---|---|---|
| ... | ... | ... |

## Checklist

- [ ] <defect>: `<file:line>`. <what to change, or what to check first>.
- [ ] **Decision needed:** <decision, where it is recorded, what the sweep found, the options>.
- [ ] Tests: <the test file and the cases each fix must add, which must fail before the fix>.

Relates to #<N>
```

- Keep the sweep's file:line references and repro values. Add the expected value for each.
- Write `Relates to #<N>`, never `Resolves`, because the sweep closes only when every tracking
  issue is done.
- Write the body to a scratchpad file and pass `--body-file`. Do not inline it in the command.

```bash
gh issue create --title "..." --label bug --body-file <scratchpad>/t<k>.md
```

## 5. Check coverage

Before posting the map, check that every finding numbered in step 1 is in exactly one tracking
issue, or mapped to an existing issue, or explicitly marked as not filed with a reason (for
example "not a regression, no action"). Nothing is silently dropped.

## 6. Post the map on the sweep issue

One comment on the sweep issue, in the form used on stillwater-sc/universal#1984:

```markdown
The findings of this sweep are grouped into <k> tracking issues. Every functional bug, regression
gap, performance item and design note is assigned to exactly one of them.

| Tracking issue | Findings it covers |
|---|---|
| #<a> <short title> | <findings, in the sweep's words> |
| ... | ... |

<what changed on main since the swept commit, and what that means for the findings>
<items mapped to existing issues, decision items, and items not filed, each with the reason>
```

Do not close the sweep issue. The last tracking issue to close does that, with a comment that
maps each tracking issue to its PR, as on stillwater-sc/universal#1984.

## 7. Report

Give the user the order of work, chosen to minimize CI cycles. A PR can resolve two tracking
issues when they turn out to touch the same files; say so when it applies. Give:
- the table of tracking issues with their URLs;
- the decision items, each as a question they can answer;
- the suggested order to work through them: functional bugs that give wrong values first,
  then crashes, UB and non-terminating calls, then test gaps, then performance;
- anything the assessment changed relative to the sweep (already fixed, intended, or not
  reproducible).

## Rules

- Assess before filing. A tracking issue claims each item still holds on main.
- One finding, one place. No duplicates across tracking issues or with open issues.
- Never fabricate a repro value. Copy it from the sweep, or measure it.
- Decisions belong to the user. Record them as decision items, never as fixes.
