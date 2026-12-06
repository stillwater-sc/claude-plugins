# cpp

Skills for the C++ repositories (universal, mtl5, kpu-sim, ...).

```bash
claude plugin marketplace add stillwater-sc/claude-plugins
claude plugin install cpp@stillwater-plugins
```

| Skill | What it does |
|---|---|
| `/cpp-review <path>` | A modern C++ (17/20/23) review: standards use, performance, safety, API design, with line-by-line suggestions. Runs only when asked. |
| `/cpp-modernize <path>` | Replaces legacy constructs with modern ones, with before/after comparisons. Runs only when asked. |
| `/cpp-optimize <path>` | Performance analysis: complexity, memory layout, compiler optimizations, concurrency. Runs only when asked. |
| `cpp-model-invariant` | Before writing a stateful class: the data model, its invariants and each operation's contract, confirmed with the user phase by phase, then the code with the checks traced to them. Loads by itself when Claude is asked to write such code. |
| `cpp-pr-checks` | Local checks before a push: build, ctest, clang-format and clang-tidy on the changed lines only, and an optional ASan build. Script: `skills/cpp-pr-checks/scripts/check-pr-ready.sh`. |

If another command uses the same name, use the namespaced form (`/cpp:cpp-review`).

The issue-to-merge flow (`/resolve-issue`, `/full-cycle`, ...) is the
[`pr-workflow`](../pr-workflow/README.md) plugin's. `cpp-pr-checks` is the C++ step it can run
before a push.

## Requirements

`cmake`, `ninja`, `clang-format` with `clang-format-diff`, `clang-tidy`, `clang` (for `--asan`),
`git`, `python3` and `bc`.
