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
  if (( $(echo "$load + $JOBS > $cores - 5" | bc) )); then
    echo "load $load + -j$JOBS exceeds $cores cores less 5; not building now" >&2
    return 1
  fi
}

git rev-parse --verify --quiet "$BASE_REF" >/dev/null || { echo "unknown base: $BASE_REF" >&2; exit 2; }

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

CXX_GLOBS=('*.cpp' '*.cxx' '*.cc' '*.hpp' '*.hxx' '*.h' '*.ipp')

# 4. clang-format on the changed lines.
echo "=== clang-format (changed lines vs $BASE_REF) ==="
if [[ ! -f .clang-format ]]; then
  skip "clang-format: no .clang-format in the repository"
elif ! command -v clang-format-diff >/dev/null; then
  fail "clang-format: clang-format-diff not found"
else
  fmt_diff=$(git diff -U0 --no-color "$BASE_REF" -- "${CXX_GLOBS[@]}" | clang-format-diff -p1)
  if [[ -z "$(git diff --name-only "$BASE_REF" -- "${CXX_GLOBS[@]}")" ]]; then
    skip "clang-format: no C++ files changed"
  elif [[ -z "$fmt_diff" ]]; then
    ok "clang-format"
  else
    echo "$fmt_diff"
    fail "clang-format: changed lines need formatting (apply with: git diff -U0 $BASE_REF | clang-format-diff -p1 -i)"
  fi
fi

# 5. clang-tidy on the changed sources, warnings on changed lines only.
echo "=== clang-tidy (changed sources vs $BASE_REF) ==="
mapfile -t changed_src < <(git diff --name-only --diff-filter=ACMR "$BASE_REF" -- '*.cpp' '*.cxx' '*.cc')
if [[ ! -f .clang-tidy ]]; then
  skip "clang-tidy: no .clang-tidy in the repository"
elif [[ ${#changed_src[@]} -eq 0 ]]; then
  skip "clang-tidy: no C++ source files changed (headers are checked through the sources that include them)"
elif [[ ! -f "$BUILD_DIR/compile_commands.json" ]]; then
  fail "clang-tidy: $BUILD_DIR/compile_commands.json missing (configure with -DCMAKE_EXPORT_COMPILE_COMMANDS=ON)"
else
  tidy_out=$(clang-tidy -p "$BUILD_DIR" --quiet "${changed_src[@]}" 2>/dev/null)
  ranges=$(git diff -U0 --no-color "$BASE_REF" -- "${CXX_GLOBS[@]}")
  on_changed=$(TIDY="$tidy_out" RANGES="$ranges" ROOT="$(pwd)" python3 - <<'EOF'
import os, re
changed = {}
path = None
for line in os.environ["RANGES"].splitlines():
    if line.startswith("+++ "):
        path = None if line == "+++ /dev/null" else os.path.join(os.environ["ROOT"], line[6:])
    elif line.startswith("@@") and path:
        m = re.match(r"@@ -\S+ \+(\d+)(?:,(\d+))? @@", line)
        start, count = int(m.group(1)), int(m.group(2) or 1)
        changed.setdefault(os.path.realpath(path), set()).update(range(start, start + count))
for line in os.environ["TIDY"].splitlines():
    m = re.match(r"(.+?):(\d+):\d+: (warning|error): ", line)
    if m and int(m.group(2)) in changed.get(os.path.realpath(m.group(1)), ()):
        print(line)
EOF
)
  if [[ -z "$on_changed" ]]; then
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
  if { [[ -f "$asan_dir/CMakeCache.txt" ]] || cmake -S . -B "$asan_dir" -G Ninja \
         -DCMAKE_BUILD_TYPE=RelWithDebInfo \
         -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
         -DCMAKE_CXX_FLAGS="-fsanitize=address -fno-omit-frame-pointer" \
         -DCMAKE_EXE_LINKER_FLAGS="-fsanitize=address"; } \
     && build "$asan_dir" \
     && ctest --test-dir "$asan_dir" --output-on-failure -j "$JOBS" ${TESTS:+-R "$TESTS"}; then
    ok "asan"
  else
    fail "asan"
  fi
else
  skip "asan: not requested (--asan)"
fi

summary
