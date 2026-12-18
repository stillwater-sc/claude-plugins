#!/usr/bin/env bash
# Tests of scripts/pr-watch.sh against a stub `gh` on PATH.
#
# The stub serves one PR from fixtures: `gh pr view` and every `gh api` read
# apply the script's own jq program (-q) to the fixture, so the watcher's
# queries are tested as it writes them. Each case runs the watcher with a zero
# interval and a short timeout and checks the event it prints.
#
#   bash plugins/pr-workflow/tests/pr-watch-test.sh
#
# Needs jq and python3. Works with macOS's bash 3.2.

set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script=$here/../scripts/pr-watch.sh
command -v jq >/dev/null || { echo "skip: jq not installed"; exit 0; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"

# Fixtures, one file each: pr (state, isDraft, headRefOid, mergeable, body), runs
# (check runs), statuses, reviews, comments (issue comments), threads (review
# comments) and files (changed files). A missing file is an empty list.
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
prog=
prev=
for a in "$@"; do
  { [ "$prev" = "-q" ] || [ "$prev" = "--jq" ]; } && prog=$a
  prev=$a
done
fix() { if [ -f "$STUB_DIR/$1" ]; then cat "$STUB_DIR/$1"; else echo '[]'; fi; }
out() { if [ -n "$prog" ]; then jq -r "$prog"; else cat; fi; }
case "$1 $2" in
  "pr view") fix pr | out; exit ;;
esac
path=
for a in "$@"; do case "$a" in repos/*) path=$a ;; esac; done
case "$path" in
  */check-runs*) fix runs | jq '{check_runs: .}' | out ;;
  */commits/*/statuses*) fix statuses | out ;;
  */commits/*/status) fix statuses | jq '{statuses: .}' | out ;;
  */pulls/*/reviews*) fix reviews | out ;;
  */pulls/*/comments*) fix threads | out ;;
  */pulls/*/files*) fix files | out ;;
  */issues/*/comments*) fix comments | out ;;
  *) echo "stub: unexpected gh $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" STUB_DIR=$tmp/fix

HEAD=0123456789abcdef0123456789abcdef01234567
CI_GREEN='{"app": {"slug": "github-actions"}, "name": "build", "status": "completed", "conclusion": "success"}'
cr_check() {  # CodeRabbit's check run with the given conclusion
  printf '{"app": {"slug": "coderabbitai"}, "name": "CodeRabbit", "status": "completed", "conclusion": "%s"}' "$1"
}

# fixture <draft> <body> <runs json array> <files json array>: resets every fixture.
fixture() {
  rm -rf "$STUB_DIR"
  mkdir "$STUB_DIR"
  jq -n --argjson d "$1" --arg b "$2" --arg h "$HEAD" \
    '{state: "OPEN", isDraft: $d, headRefOid: $h, mergeable: "MERGEABLE", body: $b}' > "$STUB_DIR/pr"
  printf '%s' "$3" > "$STUB_DIR/runs"
  printf '%s' "$4" | jq 'map({filename: .})' > "$STUB_DIR/files"
}

pass=0
fail=0
# expect <description> <event pattern> [watcher options...]
expect() {
  local what=$1 want=$2
  shift 2
  local got
  got=$("$script" 7 --repo o/r --interval 0 --timeout 3 "$@" 2>&1 | tail -1)
  if printf '%s' "$got" | grep -Eq "$want"; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "FAIL: $what: want /$want/, got: $got"
  fi
}

DOCS='["docs/sessions/2026-12-18.md", "CHANGELOG.md", "README.md"]'
CODE='["CHANGELOG.md", "src/pkg/mod.py"]'

fixture false 'Session log. @coderabbitai ignore' "[$CI_GREEN, $(cr_check skipped)]" "$DOCS"
expect "ignored docs-only PR" '^CR_IGNORED .*via=body docs_only=1 code_files=0$'

fixture false '@CodeRabbitAI ignore' "[$CI_GREEN]" "$DOCS"
expect "the marker in any case, with no CodeRabbit check yet" '^CR_IGNORED .*via=body docs_only=1'

fixture false '@coderabbitai ignore' "[$CI_GREEN, $(cr_check skipped)]" "$CODE"
expect "an ignored PR with code is not docs only" '^CR_IGNORED .*docs_only=0 code_files=1$'

fixture false 'A code fix.' "[$CI_GREEN, $(cr_check skipped)]" "$DOCS"
expect "a skipped CodeRabbit check on a ready PR" '^CR_IGNORED .*via=skipped'

fixture true '@coderabbitai ignore' "[$CI_GREEN]" "$DOCS"
expect "the marker counts on a draft" '^CR_IGNORED .*via=body'

fixture true 'A draft.' "[$CI_GREEN, $(cr_check skipped)]" "$DOCS"
expect "a draft's skipped check is CodeRabbit skipping drafts" '^CR_NEEDED '

fixture false 'A code fix.' "[$CI_GREEN, $(cr_check success)]" "$CODE"
expect "a ready PR waiting on its review" '^TIMEOUT '

fixture false 'A code fix.' "[$CI_GREEN, $(cr_check skipped)]" "$CODE"
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
jq -n --arg t "$now" '[{user: {login: "coderabbitai[bot]"}, created_at: $t, updated_at: $t,
         body: "Review limit reached. Please wait 30 minutes and 0 seconds."}]' > "$STUB_DIR/comments"
expect "a skipped check under a limit notice is the limit" '^TIMEOUT ' --limit-seen

fixture false '@coderabbitai ignore' "[$CI_GREEN]" "$DOCS"
printf '%s' "[{\"app\": {\"slug\": \"github-actions\"}, \"name\": \"build\", \"status\": \"in_progress\", \"conclusion\": null}]" > "$STUB_DIR/runs"
expect "no event while CI runs" '^TIMEOUT '

fixture false '@coderabbitai ignore' "[{\"app\": {\"slug\": \"github-actions\"}, \"name\": \"build\", \"status\": \"completed\", \"conclusion\": \"failure\"}]" "$DOCS"
expect "a CI failure comes first" '^CI_FAILED '

echo "pr-watch: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
