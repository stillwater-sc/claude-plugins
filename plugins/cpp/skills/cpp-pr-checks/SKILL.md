---
name: cpp-pr-checks
description: Local checks of a C++ change before it is pushed - build, ctest, clang-format and clang-tidy on the changed lines only, and an optional ASan pass. Use on a C++ CMake repository after implementing a change and before committing or pushing it, for example in /resolve-issue's build-and-test step or before a review-fix push.
argument-hint: "[--build-dir DIR] [--target T] [--tests REGEX] [--asan]"
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/check-pr-ready.sh:*)
---

# C++ pre-push checks

Run from the repository root:

```bash
"${CLAUDE_SKILL_DIR}/scripts/check-pr-ready.sh" --build-dir <dir> --target <target> --tests '<regex>'
```

Pass `$ARGUMENTS` through when the user gave any.

The change is everything between the merge base with `--base` (default `origin/main`) and the
working tree: commits on the branch and uncommitted edits to tracked files. New files must be
added first (`git add`, or `git add -N` to mark the intent only); the script stops when it finds
untracked C++ files, since neither lint stage could see them.

## Choosing the arguments

- **Build directory:** reuse the repository's existing one (`build-ci`, `build`, `build_clang`, ...)
  rather than configuring a new one. The script configures only a directory with no
  `CMakeCache.txt`. To check with both compilers, run it once per directory: gcc first, then clang.
- **Targets and tests:** name the targets the change affects. Large repositories (universal,
  mtl5) take a long time to build in full.
- **Parallelism:** `-j` defaults to `$CMAKE_BUILD_PARALLEL_LEVEL`, else 4. The script refuses to
  start a build when the load average plus `-j` would exceed the core count less 5. Wait and retry
  then; never raise `-j` to get past it, and never run two builds at once.
- **`--asan`:** for a change to memory handling, indexing or lifetimes. It builds a separate
  `<dir>-asan` with clang, which is slow. UBSan and TSan are left to CI or to the qa-sweep deep pass.

## Reading the result

Each stage ends `[OK]`, `[FAIL]` or `[SKIP]` with its reason, and the summary lists them all.

- **clang-format** checks only the lines the change adds or modifies: the repositories are not
  formatted to their `.clang-format` as a whole. Apply its fixes with the command it prints, and
  do not reformat lines the change does not touch.
- **clang-tidy** runs on the changed `.cpp` files with every header's warnings enabled, and
  reports only the warnings on changed lines, in any file, so a changed header is covered through
  the changed sources that include it. A header-only change with no changed source is a `[SKIP]`,
  not a pass. A compile error anywhere fails the stage, since the analysis did not complete.
- **asan** builds `<dir>-asan`, and refuses to reuse a directory there that was not configured
  with `-fsanitize=address`.
- A `[SKIP]` for a missing `.clang-format` or `.clang-tidy` means the repository has no such
  gate.

Report exactly which stages ran, in which build directories, and which were skipped. "Built and
tested target X with gcc and clang; clang-format clean on the changed lines; no clang-tidy
config; ASan not run" is the right shape, never "all checks pass".
