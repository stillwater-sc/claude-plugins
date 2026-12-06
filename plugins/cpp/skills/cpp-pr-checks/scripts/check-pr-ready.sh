#!/usr/bin/env bash
# check-pr-ready.sh: local checks of a C++ change before it is pushed.
#
# Run from the repository root. Stages, in order:
#   1. configure  only if the build directory has no CMakeCache.txt
#   2. build      the given targets (default: all), with a capped -j
#   3. ctest      the tests matching --tests (default: all)
#   4. format     clang-format on the lines changed since the base (not whole files)
#   5. tidy       clang-tidy on the changed sources; only warnings on changed lines count
#   6. asan       opt-in (--asan): a separate clang ASan build and ctest
#
# Each stage prints [OK], [FAIL] or [SKIP] with a reason. A failed build stops the run;
# the other stages all run. Exit 1 if any stage failed.
#
# The repositories this targets are not formatted to their .clang-format and carry
# clang-tidy warnings, so whole-file checks would always fail. Both checks are limited
# to the lines the change adds or modifies (git diff -U0 against the base).

set -u
set -o pipefail

BUILD_DIR=build
BASE_REF=origin/main
JOBS="${CMAKE_BUILD_PARALLEL_LEVEL:-4}"
TARGETS=()
TESTS=""
RUN_ASAN=0

usage() {
  cat <<'EOF'
Usage: check-pr-ready.sh [--build-dir DIR] [--base REF] [--target T]... [--tests REGEX]
                         [-j N] [--asan]

  --build-dir DIR   CMake build directory (default: build)
  --base REF        base for the diff (default: origin/main)
  --target T        build only target T; repeatable (default: all targets)
  --tests REGEX     ctest -R REGEX (default: all tests)
  -j N              build and test parallelism (default: $CMAKE_BUILD_PARALLEL_LEVEL, else 4)
  --asan            also build and test with clang -fsanitize=address in DIR-asan
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --build-dir) BUILD_DIR="$2"; shift 2 ;;
    --base) BASE_REF="$2"; shift 2 ;;
    --target) TARGETS+=("$2"); shift 2 ;;
    --tests) TESTS="$2"; shift 2 ;;
    -j) JOBS="$2"; shift 2 ;;
    --asan) RUN_ASAN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "-j must be a positive integer" >&2; exit 2; }

report=()
status=0
ok()   { report+=("[OK]   $1"); }
fail() { report+=("[FAIL] $1"); status=1; }
skip() { report+=("[SKIP] $1"); }
summary() { echo; echo "=== Summary ==="; printf '%s\n' "${report[@]}"; exit "$status"; }

# Load gate: never start a build that would push the load past the core count less 5.
load_gate() {
  local cores load
  cores=$(nproc)
  load=$(cut -d' ' -f1 /proc/loadavg)
  local over
  over=$(echo "$load + $JOBS > $cores - 5" | bc 2>/dev/null)
  if [[ "$over" != 0 && "$over" != 1 ]]; then
    echo "could not compare the load average (is bc installed?); not building" >&2
    return 1
  elif [[ "$over" == 1 ]]; then
    echo "load $load + -j$JOBS exceeds $cores cores less 5; not building now" >&2
    return 1
  fi
}

git rev-parse --verify --quiet "$BASE_REF" >/dev/null || { echo "unknown base: $BASE_REF" >&2; exit 2; }
# Diff against the merge base, so commits that reached the base after the branch started are
# not counted as this change. The diffs include uncommitted edits to tracked files.
BASE=$(git merge-base "$BASE_REF" HEAD) || { echo "no merge base with $BASE_REF" >&2; exit 2; }

CXX_GLOBS=('*.cpp' '*.cxx' '*.cc' '*.hpp' '*.hxx' '*.hh' '*.h' '*.ipp')
# clang-format-diff skips extensions outside its default list (.ipp among them) unless told.
FMT_IREGEX='.*\.(cpp|cxx|cc|hpp|hxx|hh|h|ipp)'
# git diff does not show untracked files, so a new file would escape both lint stages.
mapfile -t untracked < <(git ls-files --others --exclude-standard -- "${CXX_GLOBS[@]}")
if [[ ${#untracked[@]} -gt 0 ]]; then
  echo "untracked C++ files, which the checks cannot see: ${untracked[*]}" >&2
  echo "add them first (git add, or git add -N to mark the intent only)" >&2
  exit 2
fi

# 1-2. Configure and build.
build() {
  local dir="$1"; shift
  local tflags=()
  for t in "${TARGETS[@]}"; do tflags+=(--target "$t"); done
  load_gate && cmake --build "$dir" "${tflags[@]}" -j "$JOBS"
}

if [[ -f "$BUILD_DIR/CMakeCache.txt" ]]; then
  skip "configure: $BUILD_DIR is configured"
elif cmake -S . -B "$BUILD_DIR" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
       -DCMAKE_EXPORT_COMPILE_COMMANDS=ON; then
  ok "configure"
else
  fail "configure"; summary
fi

echo "=== build ($BUILD_DIR, -j$JOBS) ==="
if build "$BUILD_DIR"; then ok "build"; else fail "build"; summary; fi

# 3. Tests.
echo "=== ctest ==="
ctest_args=(--test-dir "$BUILD_DIR" --output-on-failure -j "$JOBS")
[[ -n "$TESTS" ]] && ctest_args+=(-R "$TESTS")
if ! ctest "${ctest_args[@]}" -N | grep -qE 'Total Tests: [1-9]'; then
  fail "ctest: no tests matched${TESTS:+ $TESTS}"
elif ctest "${ctest_args[@]}"; then
  ok "ctest${TESTS:+ -R $TESTS}"
else
  fail "ctest${TESTS:+ -R $TESTS}"
fi

# 4. clang-format on the changed lines.
echo "=== clang-format (changed lines vs $BASE_REF, merge base ${BASE:0:10}) ==="
if [[ ! -f .clang-format ]]; then
  skip "clang-format: no .clang-format in the repository"
elif ! command -v clang-format-diff >/dev/null || ! command -v clang-format >/dev/null; then
  fail "clang-format: clang-format or clang-format-diff not found"
elif [[ -z "$(git diff --name-only "$BASE" -- "${CXX_GLOBS[@]}")" ]]; then
  skip "clang-format: no C++ files changed"
else
  # clang-format-diff exits 1 when it prints a formatting diff, and also when it fails.
  fmt_diff=$(git diff -U0 --no-color "$BASE" -- "${CXX_GLOBS[@]}" | clang-format-diff -p1 -iregex "$FMT_IREGEX")
  fmt_rc=$?
  if [[ $fmt_rc -eq 0 && -z "$fmt_diff" ]]; then
    ok "clang-format"
  elif [[ $fmt_rc -le 1 && "$fmt_diff" == *"(after formatting)"* ]]; then
    echo "$fmt_diff"
    fail "clang-format: changed lines need formatting (apply with: git diff -U0 $BASE | clang-format-diff -p1 -i -iregex '$FMT_IREGEX')"
  else
    fail "clang-format: clang-format-diff failed (exit $fmt_rc)"
  fi
fi

# 5. clang-tidy on the changed sources, warnings on changed lines only.
echo "=== clang-tidy (changed sources vs merge base ${BASE:0:10}) ==="
mapfile -t changed_src < <(git diff --name-only --diff-filter=ACMR "$BASE" -- '*.cpp' '*.cxx' '*.cc')
if [[ ! -f .clang-tidy ]]; then
  skip "clang-tidy: no .clang-tidy in the repository"
elif ! command -v clang-tidy >/dev/null; then
  fail "clang-tidy: not found"
elif [[ ${#changed_src[@]} -eq 0 ]]; then
  skip "clang-tidy: no C++ source files changed (headers are checked through the sources that include them)"
elif [[ ! -f "$BUILD_DIR/compile_commands.json" ]]; then
  fail "clang-tidy: $BUILD_DIR/compile_commands.json missing (configure with -DCMAKE_EXPORT_COMPILE_COMMANDS=ON)"
else
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  # --header-filter: warnings in headers are reported (the changed-line filter keeps only the
  # changed ones). --warnings-as-errors: warnings never set the exit status, so a nonzero exit
  # means clang-tidy could not analyze a file (a compile error), wherever it is.
  clang-tidy -p "$BUILD_DIR" --quiet --header-filter='.*' --warnings-as-errors='-*' \
    "${changed_src[@]}" >"$tmp/tidy" 2>"$tmp/tidy.err"
  tidy_rc=$?
  git diff -U0 --no-color "$BASE" -- "${CXX_GLOBS[@]}" >"$tmp/ranges"
  if [[ $tidy_rc -ne 0 ]]; then
    grep -E ': error: ' "$tmp/tidy" | head -20
    tail -5 "$tmp/tidy.err" >&2
    fail "clang-tidy: exited $tidy_rc, could not analyze the changed sources"
  elif ! on_changed=$(python3 - "$tmp/tidy" "$tmp/ranges" "$(pwd)" <<'EOF'
import os, re, sys
tidy, ranges, root = sys.argv[1:4]
changed = {}
path = None
for line in open(ranges, errors="replace").read().splitlines():
    if line.startswith("+++ "):
        path = None if line == "+++ /dev/null" else os.path.join(root, line[6:])
    elif line.startswith("@@") and path:
        m = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
        start, count = int(m.group(1)), int(m.group(2) or 1)
        changed.setdefault(os.path.realpath(path), set()).update(range(start, start + count))
for line in open(tidy, errors="replace").read().splitlines():
    m = re.match(r"(.+?):(\d+):\d+: (warning|error): ", line)
    if m and int(m.group(2)) in changed.get(os.path.realpath(m.group(1)), ()):
        print(line)
EOF
)
  then
    fail "clang-tidy: could not filter the warnings to the changed lines"
  elif [[ -z "$on_changed" ]]; then
    ok "clang-tidy: no warnings on changed lines (${#changed_src[@]} sources)"
  else
    echo "$on_changed"
    fail "clang-tidy: $(echo "$on_changed" | wc -l) warnings on changed lines"
  fi
fi

# 6. Optional ASan build and tests.
if [[ "$RUN_ASAN" -eq 1 ]]; then
  echo "=== asan ==="
  asan_dir="${BUILD_DIR}-asan"
  if [[ -f "$asan_dir/CMakeCache.txt" ]] \
     && ! grep -qE '^CMAKE_CXX_FLAGS(:[A-Z]+)?=.*-fsanitize=address' "$asan_dir/CMakeCache.txt"; then
    fail "asan: $asan_dir exists but is not configured with -fsanitize=address"
  elif { [[ -f "$asan_dir/CMakeCache.txt" ]] || cmake -S . -B "$asan_dir" -G Ninja \
         -DCMAKE_BUILD_TYPE=RelWithDebInfo \
         -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
         -DCMAKE_CXX_FLAGS="-fsanitize=address -fno-omit-frame-pointer" \
         -DCMAKE_EXE_LINKER_FLAGS="-fsanitize=address"; } \
     && build "$asan_dir" \
     && ctest --test-dir "$asan_dir" --output-on-failure --no-tests=error -j "$JOBS" ${TESTS:+-R "$TESTS"}; then
    ok "asan"
  else
    fail "asan"
  fi
else
  skip "asan: not requested (--asan)"
fi

summary
