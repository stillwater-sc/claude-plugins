#!/usr/bin/env bash
# Tests of skills/qa-sweep/gh-sweep.sh against a stub `gh` on PATH.
#
# The stub records every call. A refused command must exit 2 without one; an
# allowed one must reach it with the arguments the script promises. For a
# --jq call the stub applies the real jq program to a fixture, so close's
# conditions (author included) are tested as the script writes them.
#
#   bash plugins/qa-sweep/tests/gh-sweep-test.sh
#
# Needs jq. Works with macOS's bash 3.2.

set -uo pipefail

here=$(cd "$(dirname "$0")" && pwd)
script=$here/../skills/qa-sweep/gh-sweep.sh
command -v jq >/dev/null || { echo "skip: jq not installed"; exit 0; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
log=$tmp/calls

# The stub: GET user prints the login (or fails when STUB_USER_FAIL is set);
# GET repos/*/issues/<n> applies --jq to $STUB_ISSUE (or fails when
# STUB_ISSUE_FAIL is set); anything else prints "ok".
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
jq_prog=
prev=
for a in "$@"; do
  [ "$prev" = "--jq" ] && jq_prog=$a
  prev=$a
done
case "$*" in
  "api --method GET user --jq .login")
    [ -z "${STUB_USER_FAIL:-}" ] || { echo "HTTP 403" >&2; exit 1; }
    printf '%s\n' "$STUB_LOGIN" ;;
  "api --method GET repos/"*"/issues/"[0-9]*" --jq "*)
    [ -z "${STUB_ISSUE_FAIL:-}" ] || { echo "HTTP 404" >&2; exit 1; }
    jq -r "$jq_prog" <<< "$STUB_ISSUE" ;;
  *) echo ok ;;
esac
STUB
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" STUB_LOG=$log STUB_LOGIN=sweeper

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }

# refused <description> <args...>: exits 2, and gh is never called.
refused() {
  local what=$1
  shift
  : > "$log"
  "$script" "$@" < /dev/null > /dev/null 2>&1
  local rc=$?
  if [ "$rc" -eq 2 ] && [ ! -s "$log" ]; then ok; else bad "$what: rc=$rc, calls: $(cat "$log")"; fi
}

# allowed <description> <expected first call> <args...>: exits 0 and calls gh so.
allowed() {
  local what=$1 want=$2
  shift 2
  : > "$log"
  "$script" "$@" < /dev/null > /dev/null 2>&1
  local rc=$?
  local got
  got=$(head -n 1 "$log")
  if [ "$rc" -eq 0 ] && [ "$got" = "$want" ]; then ok; else bad "$what: rc=$rc, first call: $got"; fi
}

# --- owner/repo -------------------------------------------------------------------
for r in ../.. ./x x/. x/.. ../repo owner/.. . x x/y/z "x y/z" ""; do
  refused "file '$r'" file "$r" title
  refused "create-label '$r'" create-label "$r"
  refused "close '$r'" close "$r" 1
done
allowed "file with dots inside names" \
  "api --method POST repos/a.b/c.d/issues -f labels[]=qa-sweep -f title=t -F body=@- --jq .number, .html_url, ([.labels[].name] | index(\"qa-sweep\") != null)" \
  file a.b/c.d t
allowed "create-label" \
  "api --method POST repos/o/r/labels -f name=qa-sweep -f color=5319e7 -f description=Findings of the daily QA sweep --jq .name" \
  create-label o/r
refused "close with a non-numeric issue" close o/r 1a
refused "close with an extra argument" close o/r 1 2
refused "an unknown command" delete o/r

# --- read -------------------------------------------------------------------------
for a in -X --method --method=POST -H --header --header=x:y -F --field --field=a=b \
         --input --input=f --hostname --hostname=h -fX -iH; do
  refused "read with $a" read repos/o/r/issues "$a" x
done
refused "read of a URL endpoint" read https://example.com/repos/o/r/issues
refused "read with a URL argument" read repos/o/r/issues -f q=https://example.com
refused "read of another endpoint" read repos/o/r/pulls
refused "read with a dot segment" read repos/o/r/issues/../../x
refused "read with an encoded dot segment" read repos/o/r/issues/%2e%2e/x
refused "read with no endpoint" read
allowed "read of issues" "api --method GET repos/o/r/issues?state=open --jq .[]" \
  read 'repos/o/r/issues?state=open' --jq '.[]'
allowed "read --paginate of a search" \
  "api --method GET --paginate search/issues -f per_page=100 -f q=repo:o/r is:issue is:open foo in:title,body" \
  read --paginate search/issues -f per_page=100 -f 'q=repo:o/r is:issue is:open foo in:title,body'

# --- close ------------------------------------------------------------------------
issue() {
  # issue <state> <label> <body> <author> [pull_request]
  local pr=null
  [ $# -ge 5 ] && pr='{}'
  jq -n --arg s "$1" --arg l "$2" --arg b "$3" --arg u "$4" --argjson pr "$pr" \
    '{state: $s, labels: [{name: $l}], body: $b, user: {login: $u}, pull_request: $pr}'
}
PATCH="api --method PATCH repos/o/r/issues/7 -f state=closed -f state_reason=completed --jq .state"

# close_case <description> <expect: closed|refused>: runs close o/r 7.
close_case() {
  local what=$1 want=$2
  : > "$log"
  out=$("$script" close o/r 7 2>&1)
  local rc=$?
  if [ "$want" = closed ]; then
    if [ "$rc" -eq 0 ] && grep -qxF "$PATCH" "$log"; then ok; else bad "$what: rc=$rc, $out"; fi
  else
    if [ "$rc" -eq 2 ] && ! grep -q PATCH "$log" && [ -n "$out" ]; then ok
    else bad "$what: rc=$rc, calls: $(cat "$log")"; fi
  fi
}

export STUB_ISSUE
STUB_ISSUE=$(issue open qa-sweep "Swept commit: abc" sweeper)
close_case "the sweep's own open issue" closed
STUB_ISSUE=$(issue open qa-sweep "Swept commit: abc" someone-else)
close_case "an issue another account wrote" refused
STUB_ISSUE=$(issue closed qa-sweep "Swept commit: abc" sweeper)
close_case "a closed issue" refused
STUB_ISSUE=$(issue open bug "Swept commit: abc" sweeper)
close_case "an issue without the label" refused
STUB_ISSUE=$(issue open qa-sweep "Not a sweep" sweeper)
close_case "a body without the prefix" refused
STUB_ISSUE=$(issue open qa-sweep "Swept commit: abc" sweeper pr)
close_case "a pull request" refused
STUB_ISSUE=$(issue open qa-sweep "Swept commit: abc" sweeper)
STUB_USER_FAIL=1 close_case "a token that cannot read its login" refused
STUB_ISSUE_FAIL=1 close_case "a failed issue read" refused
STUB_LOGIN='x" or true or "' close_case "a login that would change the jq program" refused
STUB_LOGIN= close_case "an empty login" refused
STUB_ISSUE=$(issue open qa-sweep "Swept commit: abc" 'claude[bot]')
STUB_LOGIN='claude[bot]' close_case "an app's own issue" closed
STUB_ISSUE=$(issue open qa-sweep "Swept commit: abc" mona-cat_octo)
STUB_LOGIN=mona-cat_octo close_case "an Enterprise Managed User's own issue" closed
STUB_LOGIN='mona\"x' close_case "a login with a backslash" refused

# The failure messages name the issue.
: > "$log"
msg=$(STUB_ISSUE_FAIL=1 "$script" close o/r 7 2>&1)
case $msg in *"cannot read issue 7 of o/r"*) ok ;; *) bad "issue-read message: $msg" ;; esac
msg=$(STUB_USER_FAIL=1 "$script" close o/r 7 2>&1)
case $msg in *"cannot read the caller's login; issue 7 not closed"*) ok ;; *) bad "login message: $msg" ;; esac

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
