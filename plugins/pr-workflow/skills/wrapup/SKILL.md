---
name: wrapup
description: Wrap up the day's work with a CHANGELOG entry and a session log in docs/sessions. Use when the user asks to wrap up, or after a PR merges in the full cycle.
---

Wrap up the day's activities with a changelog entry and a sessions doc.

- Add an entry to `CHANGELOG.md`, under its Unreleased section, in the file's existing style.
- Create or extend the session log `docs/sessions/<YYYY-MM-DD>.md`: what was done, the PRs and
  issues with their numbers, the decisions made and why, and what is still open.
- Put both on a branch as one docs-only PR, with `@coderabbitai ignore` in its body. It merges on
  green CI (the watcher reports `CR_IGNORED docs_only=1`).
