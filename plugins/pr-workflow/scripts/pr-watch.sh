#!/usr/bin/env bash
# pr-watch.sh — wait on a GitHub PR until something needs the agent, then exit and say what.
#
# Usage: pr-watch.sh <pr> [--repo owner/name] [--interval 60] [--timeout 10800]
#                    [--limit-seen | --requested | --ondemand] [--expect <sha>]
#                    [--ack <reply-id>[,<reply-id>...]]
#
#   --expect <sha>  the commit just pushed. GitHub can report the PR's previous head for a minute
#                   or more after a push; until the head is <sha>, the watcher reports nothing, so
#                   the old head's CI cannot pass for the new one's. A head that descends from
#                   <sha> (a later push) counts as seen. Then it watches as usual.
#   --ondemand      cr-ondemand.sh has bought a review of the head (REQUESTED). The purchase is a
#                   checkbox, not an "@coderabbitai review" comment, so a refusal of an earlier
#                   request does not refuse it, and the limit is not reported: the watcher waits
#                   for the review. After 30 minutes without one it watches as --requested does.
#
# Run it in the background (Bash run_in_background); its exit is the agent's wake-up, so the
# agent reacts within one interval instead of on a long timer. It never posts anything: no
# review requests, and never CodeRabbit's billed on-demand review (cr-ondemand.sh does that).
#
# It exits as soon as one of these holds, printing one line "EVENT key=value ...":
#   CLOSED        the PR was merged or closed
#   CI_FAILED     a check failed on the head commit (CodeRabbit's, Codacy's and Coveralls'
#                 checks never count: they do not block a merge)
#   CR_FINDINGS   CodeRabbit reviewed the head commit and posted actionable comments that are
#                 still open (open=N). A valid finding is closed by its fix: the push moves the
#                 head. An invalid one is closed, with no new commit, by an explicit rejection
#                 from anyone but CodeRabbit: inline, a reply on its thread that starts with
#                 "**Rejected**"; outside the diff, a PR comment after the review that starts
#                 with "**Outside the diff**", one line per finding:
#                   - `path:LINE`: **Rejected**: why
#   CR_REPLIED    every finding is answered, but CodeRabbit replied on a thread after the last
#                 answer (replies=<ids>). Read each reply: if it brings new evidence, assess the
#                 finding again; if it only acknowledges, watch again with --ack <ids>.
#   CR_LIMIT      CodeRabbit hit its included-review limit; wait_min= is the minutes left (its
#                 "wait N minutes / N seconds", plus a minute). refused=1: it refused the last
#                 "@coderabbitai review" as rate limited, which ends a --requested watch too
#                 (but not an --ondemand one, in its first 30 minutes).
#                 cost= is CodeRabbit's price for the usage-billed on-demand review of the head
#                 ("-": none offered); cr-ondemand.sh (beside this script) requests it within budget.
#                 With --limit-seen the watcher does not exit on it again, but keeps watching
#                 (CI, a review) until the wait has passed:
#   CR_AVAILABLE  the limit's wait has passed and the head commit is still unreviewed: request
#                 the included review ("@coderabbitai review") once, then watch with --requested,
#                 which waits for that review instead of reporting CR_AVAILABLE again
#   READY_CHANGED the PR moved between draft and ready (e.g. the user promoted it)
#   SETTLED       CI is green and CodeRabbit has reviewed the head commit, with no actionable
#                 comments or with every one answered (answered=N counts them)
#   CR_IGNORED    CI is green and CodeRabbit will not review the PR: its body carries
#                 "@coderabbitai ignore" (via=body), or, on a ready PR with no limit notice,
#                 CodeRabbit's check on the head was skipped (via=skipped). docs_only=1 when every
#                 changed file is documentation (under docs/, or .md, .rst, .txt, .adoc), with
#                 code_files= the count of the rest. Only a docs-only PR may merge on it.
#   CR_NEEDED     CI is green, CodeRabbit has not reviewed the head, and the PR is a draft
#                 (CodeRabbit does not auto-review drafts unless .coderabbit.yaml says so)
#   CONFLICT      the PR conflicts with its base: GitHub runs no pull_request CI on it, so
#                 bring the base in with a merge (never a force-push) and push
#   NO_CI         no CI check run on the head commit for 10 minutes (and no conflict): a
#                 workflow that did not trigger. A status alone (snyk) is not CI.
#   TIMEOUT       nothing settled within --timeout
# Exit status is 0 for every event except TIMEOUT (2) and usage errors (1).
set -u

# CodeRabbit's GitHub App account. Matched exactly: a user whose login merely contains
# "coderabbit" could otherwise post text that passes for a review.
BOT='coderabbitai[bot]'

pr="${1:-}"; shift || true
repo=""; interval=60; timeout=10800; limit_seen=0; requested=0; ondemand=0; expect=""; ack=""
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) repo="$2"; shift 2 ;;
        --interval) interval="$2"; shift 2 ;;
        --timeout) timeout="$2"; shift 2 ;;
        --limit-seen) limit_seen=1; shift ;;
        --requested) requested=1; limit_seen=1; shift ;;
        --ondemand) ondemand=1; requested=1; limit_seen=1; shift ;;
        --expect) expect="$2"; shift 2 ;;
        --ack) ack="$ack,$2"; shift 2 ;;
        *) echo "pr-watch: unknown option $1" >&2; exit 1 ;;
    esac
done
if ! printf '%s' "$pr" | grep -Eq '^[0-9]+$'; then
    echo "usage: pr-watch.sh <pr> [--repo owner/name] [--interval 60] [--timeout 10800]" >&2
    exit 1
fi
[ -n "$repo" ] || repo=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)
[ -n "$repo" ] || { echo "pr-watch: not in a GitHub repository (pass --repo)" >&2; exit 1; }
if [ -n "$expect" ] && ! printf '%s' "$expect" | grep -Eq '^[0-9a-f]{7,40}$'; then
    echo "pr-watch: --expect takes a commit sha (7 to 40 hex digits)" >&2; exit 1
fi

start=$(date +%s)
first_draft=""
# A CodeRabbit review body's findings, on stdin: prints "<all> <outside the diff>".
#   The format since 2026-12: under "## Actionable comments", one <summary> per kind, a badge and its count:
#     <summary><sub><picture>... alt="Minor" ... /></picture></sub> 2</summary>
#     <summary><sub><picture>... alt="Outside diff" ... /></picture></sub> 1</summary>
#   Before: "Actionable comments posted: N" (or "posted (N)") and "Outside diff range comments (N)".
# Only the Actionable section counts, so nitpicks (a section of their own) never do. A finding outside the
# diff has no inline comment, so this count is its only trace (#750: one passed as SETTLED before this).
count_findings() {
    python3 -c '
import re, sys
body = sys.stdin.read()
total = outside = 0
m = re.search(r"^#+ *Actionable comments\b(.*?)(?=^#+ |\Z)", body, re.S | re.M)
if m:
    for kind, n in re.findall(r"alt=\"([^\"]+)\"[^<]*/>\s*(?:</picture>)?\s*(?:</sub>)?\s*(\d+)\s*</summary>", m.group(1)):
        total += int(n)
        outside += int(n) if kind.lower().startswith("outside diff") else 0
for n in re.findall(r"Actionable comments posted:? *\(?(\d+)", body):
    total += int(n)
for n in re.findall(r"Outside diff range comments \((\d+)\)", body):
    total += int(n)
    outside += int(n)
print(total, outside)
'
}

while :; do
    # Checked first, so the retry paths below (a failed API read) also end at the deadline.
    if [ $(( $(date +%s) - start )) -ge "$timeout" ]; then
        echo "TIMEOUT head=${short:--} ci=${ci:-unknown} cr=${cr:-unknown}${expect:+ expect=${expect:0:7}}"; exit 2
    fi
    info=$(gh pr view "$pr" --repo "$repo" --json state,isDraft,headRefOid,mergeable \
           -q '"\(.state) \(.isDraft) \(.headRefOid) \(.mergeable)"' 2>/dev/null) || {
        sleep "$interval"; continue; }
    read -r state draft head mergeable <<<"$info"
    short=${head:0:7}
    if [ "$state" != "OPEN" ]; then echo "CLOSED state=$state head=$short"; exit 0; fi
    # After a push, GitHub can serve the previous head for a while (2026-12-09: a watcher started
    # right after a push reported the old head's CI_FAILED). Wait until the pushed commit shows.
    # A later push can land before the expected commit is seen: a head that descends from it
    # ("ahead" of it) counts too. One it descends from ("behind") is the stale head; "diverged",
    # or a failed lookup (GitHub may not know the pushed commit yet), cannot tell: wait.
    if [ -n "$expect" ]; then
        case "$head" in
            "$expect"*) expect="" ;;            # seen: a later head move is an ordinary one
            *)
                rel=$(gh api "repos/$repo/compare/$expect...$head" -q .status 2>/dev/null)
                if [ "$rel" = "ahead" ]; then expect=""; else sleep "$interval"; continue; fi
                ;;
        esac
    fi
    [ -n "$first_draft" ] || first_draft="$draft"
    if [ "$draft" != "$first_draft" ]; then echo "READY_CHANGED draft=$draft head=$short"; exit 0; fi
    # A conflicting PR gets no pull_request CI at all (2026-11-16: #446 sat an hour with none, and
    # the watcher called it settled on a snyk status alone).
    if [ "$mergeable" = "CONFLICTING" ]; then echo "CONFLICT head=$short"; exit 0; fi

    # CI: every check run and commit status but CodeRabbit's, on the head commit, across every
    # page. (Through the API: some gh versions have no --json on `gh pr checks`.) --jq runs once
    # per page, so each prints one line per item and the lines are classified together. A failed
    # query is pending, never a pass.
    # A check run from GitHub Actions must be among them: another app's check run alone is not CI.
    if run_lines=$(gh api --paginate "repos/$repo/commits/$head/check-runs?per_page=100" \
                   -q '.check_runs[] | select(.name | test("CodeRabbit|Codacy|coveralls") | not)
                       | "\(.app.slug) \(.status) \(.conclusion)"' 2>/dev/null); then
        runs=$(printf '%s\n' "$run_lines" | awk 'NF == 0 { next }
            { n++ } $1 == "github-actions" { actions++ }
            $2 == "completed" && $3 !~ /^(success|skipped|neutral)$/ { fail = 1 }   # stale, failure, ...
            $2 != "completed" { pending = 1 }
            END { if (fail) print "fail"; else if (!n || !actions) print "none";
                  else if (pending) print "pending"; else print "pass" }')
    else
        runs=pending
    fi
    if stat_lines=$(gh api --paginate "repos/$repo/commits/$head/statuses?per_page=100" \
                    -q '.[] | select(.context | test("CodeRabbit|Codacy|coveralls") | not) | "\(.context)\t\(.state)"' 2>/dev/null); then
        # The statuses endpoint lists every update, newest first: keep each context's latest.
        stats=$(printf '%s\n' "$stat_lines" | awk -F'\t' 'NF < 2 || seen[$1]++ { next }
            { n++ } $2 == "failure" || $2 == "error" { fail = 1 } $2 == "pending" { pending = 1 }
            END { if (fail) print "fail"; else if (!n) print "none";
                  else if (pending) print "pending"; else print "pass" }')
    else
        stats=pending
    fi
    # Green only when both sources said so: an empty or failed query is not a pass (on 2026-11-16
    # one fell through to `pass` while a Windows job was still running).
    case "$runs/$stats" in
        fail/*|*/fail) ci=fail ;;
        pass/pass|pass/none) ci=pass ;;
        none/*) ci=none ;;                  # no check run on the head: a status alone is not CI
        *) ci=pending ;;
    esac
    if [ "$ci" = "fail" ]; then
        failed=$( { gh api --paginate "repos/$repo/commits/$head/check-runs?per_page=100" \
                      -q '.check_runs[] | select(.status == "completed" and (.conclusion | IN("success", "skipped", "neutral") | not)) | .name'
                    gh api "repos/$repo/commits/$head/status" \
                      -q '.statuses[] | select(.state == "failure" or .state == "error") | .context'; } 2>/dev/null | paste -sd,)
        echo "CI_FAILED head=$short checks=${failed// /_}"; exit 0
    fi

    # CodeRabbit: has a review covered the head commit, and did it find anything?
    # A review of the head: one with a body. CodeRabbit's replies on a thread are review objects
    # too, with an empty body, and they cover nothing.
    # --jq runs once per page, so each query prints one line per item. A failed query means
    # the findings are unknown: wait and look again rather than call the PR clean.
    head_reviews=$(gh api "repos/$repo/pulls/$pr/reviews?per_page=100" --paginate \
               -q ".[] | select(.user.login == \"$BOT\") | select(.commit_id == \"$head\") | select((.body // \"\") != \"\") | {submitted_at, body} | @json" 2>/dev/null) \
        || { sleep "$interval"; continue; }
    reviewed=$(printf '%s' "$head_reviews" | grep -c . || true)
    covered=$(gh api "repos/$repo/issues/$pr/comments?per_page=100" --paginate \
              -q ".[] | select(.user.login == \"$BOT\") | .body" 2>/dev/null \
              | grep -o '"coveredCommitId":"[0-9a-f]*"' | tail -1 | grep -o '[0-9a-f]\{40\}')
    cr="none"; answered=0
    # An incremental review with nothing new posts no review object, only the summary's
    # coveredCommitId. The summary can be updated a moment before the review is posted, so
    # coverage without a review counts only when the next poll still finds no review.
    if [ "${reviewed:-0}" -eq 0 ] && [ "$covered" = "$head" ] && [ "${covered_once:-}" != "$head" ]; then
        covered_once=$head; sleep "$interval"; continue
    fi
    if [ "${reviewed:-0}" -gt 0 ] || [ "$covered" = "$head" ]; then
        # The latest head review's findings, by count_findings (above): "<all> <outside the diff>".
        latest=$(printf '%s\n' "$head_reviews" | grep . | tail -1)
        read -r actionable outside < <(printf '%s' "$latest" \
                     | python3 -c 'import json, sys; l = sys.stdin.read().strip(); print(json.loads(l)["body"] if l else "")' \
                     | count_findings)
        reviewed_at=$(printf '%s' "$latest" \
                     | python3 -c 'import json, sys; l = sys.stdin.read().strip(); print(json.loads(l)["submitted_at"] if l else "")')
        # Inline findings: CodeRabbit's top-level comments on the head commit. A valid finding is
        # answered only by its fix, a push, which moves the head and so leaves this set. On the
        # head, a finding is answered only by an explicit rejection: a reply from anyone but
        # CodeRabbit that starts with "**Rejected**". "Will fix" answers nothing.
        threads=$(gh api "repos/$repo/pulls/$pr/comments?per_page=100" --paginate \
                  -q '.[] | "\(.id) \(.in_reply_to_id // "-") \(.user.login) \(.original_commit_id) \(.body | startswith("**Rejected**"))"' 2>/dev/null) \
            || { sleep "$interval"; continue; }
        # A thread is contested when CodeRabbit replied after the last answer on it, unless that
        # reply was acknowledged with --ack. Every thread counts, on any commit: a rejection made
        # before a push can still be challenged after it. Comment ids grow with time.
        read -r roots open_inline contested < <(printf '%s\n' "$threads" | awk -v bot="$BOT" -v head="$head" -v ack="$ack" '
            BEGIN { k = split(ack, a, ","); for (i = 1; i <= k; i++) if (a[i] != "") acked[a[i]] = 1 }
            NF < 5 { next }
            $2 == "-" && $3 == bot { anyroot[$1] = 1 }
            $2 == "-" && $3 == bot && $4 == head { root[$1] = 1; n++ }
            $2 != "-" && $3 != bot && $1 + 0 > answer[$2] + 0 { answer[$2] = $1 }
            $2 != "-" && $3 != bot && $5 == "true" { rejected[$2] = 1 }
            $2 != "-" && $3 == bot && $1 + 0 > crlast[$2] + 0 { crlast[$2] = $1 }
            END {
                for (r in root) if (!(r in rejected)) open++
                c = ""
                for (r in anyroot)
                    if ((r in answer) && (r in crlast) && crlast[r] + 0 > answer[r] + 0 && !(crlast[r] in acked))
                        c = c (c == "" ? "" : ",") crlast[r]
                print n + 0, open + 0, (c == "" ? "-" : c)
            }')
        # Findings the body counts in the diff but with no inline comment to reply on: unanswerable
        # here, so they stay open (a format change, or comments not posted yet).
        unseen=$(( ${actionable:-0} - ${outside:-0} - ${roots:-0} ))
        [ "$unseen" -gt 0 ] || unseen=0
        # Findings outside the diff: answered by PR comments from anyone but CodeRabbit, after the
        # review, that start with "**Outside the diff**" and give one line per finding:
        #   - `path/to/file.ext:LINE` (or LINE-LINE): **Rejected**: why
        # An answer counts once per distinct file:line, and only when the review names that file.
        # Any other comment (a description update, a "@coderabbitai" command) answers nothing.
        open_outside=${outside:-0}
        if [ "$open_outside" -gt 0 ] && [ -n "$reviewed_at" ]; then
            outside_answers=$(gh api "repos/$repo/issues/$pr/comments?per_page=100" --paginate \
                      -q ".[] | select(.user.login != \"$BOT\") | select(.created_at > \"$reviewed_at\") | select(.body | startswith(\"**Outside the diff**\")) | .body | @json" 2>/dev/null) \
                || { sleep "$interval"; continue; }
            matched=$(printf '%s\n' "$outside_answers" | LATEST="$latest" python3 -c '
import json, os, re, sys
body = json.loads(os.environ["LATEST"])["body"] if os.environ.get("LATEST") else ""
keys = set()
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    for m in re.finditer(r"^- `([^`:]+):(\d+(?:-\d+)?)`", json.loads(line), re.M):
        if m.group(1) in body:
            keys.add(m.groups())
print(len(keys))
')
            open_outside=$(( open_outside - ${matched:-0} ))
            [ "$open_outside" -gt 0 ] || open_outside=0
        fi
        open=$(( ${open_inline:-0} + unseen + open_outside ))
        if [ "$open" -gt 0 ]; then
            echo "CR_FINDINGS head=$short actionable=${actionable:-0} open=$open outside=${outside:-0} ci=$ci"; exit 0
        fi
        if [ "${contested:--}" != "-" ]; then
            echo "CR_REPLIED head=$short replies=$contested ci=$ci"; exit 0
        fi
        answered=$(( ${roots:-0} + ${outside:-0} ))
        cr="clean"
    else
        # CodeRabbit's limit: its "Review limit reached" comment (edited in place) says how long to
        # wait, in minutes and/or seconds, from when it was last updated. A request it refused
        # ("Review rate limited") is a limit too, even with --requested.
        # One pass over the PR's comments (python3: no jq here). Prints three fields:
        #   the limit comment's update time (epoch, 0: none), its wait in seconds, whether
        #   CodeRabbit refused a review request made after the last one, and the on-demand
        #   review's price ("costs up to $X"; "-" when none is offered).
        read -r limit_at wait_s refused cost < <(gh api "repos/$repo/issues/$pr/comments" --paginate 2>/dev/null | HEAD="$head" python3 -c '
import json, os, re, sys
from datetime import datetime, timezone
HEAD = os.environ.get("HEAD", "-")
text = sys.stdin.read()
comments = []
dec = json.JSONDecoder()
i = 0
while i < len(text):                       # --paginate concatenates one JSON array per page
    while i < len(text) and text[i].isspace(): i += 1
    if i >= len(text): break
    page, i = dec.raw_decode(text, i)
    comments += page
def t(c, k): return datetime.strptime(c[k], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp()
cr = [c for c in comments if c["user"]["login"] == "coderabbitai[bot]"]
limits = sorted((c for c in cr if "Review limit reached" in c["body"]), key=lambda c: t(c, "updated_at"))
at, wait, cost = 0, 0, "-"
if limits:
    c = limits[-1]
    at = int(t(c, "updated_at"))
    # The price is per head commit: take it from the comment whose on-demand offer is for this
    # head (several limit comments can exist, each for an earlier head); none: "-".
    cost = "-"
    for o in reversed(limits):
        if HEAD in o["body"]:
            p = re.search(r"costs up to \$([0-9]+(?:\.[0-9]+)?)", o["body"])
            cost = p.group(1) if p else "-"
            break
    m = re.search(r"wait (?:(\d+) minutes?)?(?: and )?(?:(\d+) seconds?)?", c["body"])
    wait = (int(m.group(1) or 0) * 60 + int(m.group(2) or 0)) if m else 0
    wait = wait or 3600
asks = [t(c, "created_at") for c in comments if c["body"].strip().startswith("@coderabbitai review")]
last_ask = max(asks) if asks else 0
# A refusal answers a request: with no "@coderabbitai review" on the PR (a review bought through the
# on-demand box, cr-ondemand.sh), there is nothing to refuse, and the text of an old comment is not one.
# (No apostrophes in this block: it is a single-quoted bash argument.)
refused = bool(asks) and any(t(c, "created_at") > last_ask and re.search(r"rate limited", c["body"], re.I) and not re.search(r"Already reviewed", c["body"]) for c in cr)
print(at, wait, int(refused), cost)
' 2>/dev/null || echo "0 0 0 -")
        if [ "${limit_at:-0}" -gt 0 ]; then
            left_s=$(( limit_at + wait_s + 60 - $(date +%s) ))       # a minute's margin
            left=$(( (left_s + 59) / 60 ))
            # A bought review (--ondemand) is no "@coderabbitai review": an earlier request's
            # refusal does not refuse it, and the limit does not delay it (2026-12-09: twice the
            # watch ended at once on a refusal from before the purchase). After 30 minutes with
            # no review, the purchase is taken to have failed: watch as --requested does.
            if [ "$ondemand" = "1" ] && [ $(( $(date +%s) - start )) -lt 1800 ]; then
                :
            elif [ "$requested" = "1" ] && [ "${refused:-0}" -gt 0 ]; then
                echo "CR_LIMIT head=$short wait_min=$(( left > 0 ? left : 1 )) ci=$ci refused=1 cost=${cost:--}"; exit 0
            fi
            if [ "$left_s" -gt 0 ]; then
                if [ "$limit_seen" != "1" ]; then echo "CR_LIMIT head=$short wait_min=$left ci=$ci cost=${cost:--}"; exit 0; fi
            elif [ "$requested" != "1" ]; then
                echo "CR_AVAILABLE head=$short ci=$ci"; exit 0
            fi
        fi
    fi

    if [ "$ci" = "none" ]; then
        [ "${none_head:-}" = "$head" ] || { none_head=$head; none_since=$(date +%s); }
        if [ $(( $(date +%s) - none_since )) -ge 600 ]; then echo "NO_CI head=$short mergeable=$mergeable"; exit 0; fi
    fi
    if [ "$ci" = "pass" ]; then
        if [ "$cr" = "clean" ]; then echo "SETTLED head=$short ci=$ci answered=${answered:-0}"; exit 0; fi
        # A PR CodeRabbit will not review never settles: without this it waited out --timeout
        # (2026-12-18: branes-ai/embodied-ai-schemas#185, docs only, silent after CI passed).
        # The body's "@coderabbitai ignore" says so; so does CodeRabbit's check on the head
        # concluding "skipped", but only on a ready PR with no limit notice, as CodeRabbit also
        # skips drafts and may mark a rate-limited head the same way.
        ignored=""
        if body=$(gh pr view "$pr" --repo "$repo" --json body -q .body 2>/dev/null); then
            if printf '%s' "$body" | grep -qi '@coderabbitai ignore'; then ignored=body; fi
        else
            sleep "$interval"; continue
        fi
        if [ -z "$ignored" ] && [ "$draft" != "true" ] && [ "${limit_at:-0}" -eq 0 ]; then
            skipped=$(gh api --paginate "repos/$repo/commits/$head/check-runs?per_page=100" \
                      -q '.check_runs[] | select(.app.slug == "coderabbitai") | .conclusion' 2>/dev/null | tail -1)
            if [ "$skipped" = "skipped" ]; then ignored=skipped; fi
        fi
        if [ -n "$ignored" ]; then
            # Docs only: every changed file under docs/ or a text format. A failed read is unknown,
            # never docs only.
            if files=$(gh api --paginate "repos/$repo/pulls/$pr/files?per_page=100" -q '.[].filename' 2>/dev/null) \
               && [ -n "$files" ]; then
                code=$(printf '%s\n' "$files" | grep . | grep -Evc '^docs/|\.(md|rst|txt|adoc)$' || true)
            else
                sleep "$interval"; continue
            fi
            docs_only=0; [ "${code:-1}" -eq 0 ] && docs_only=1
            echo "CR_IGNORED head=$short ci=$ci via=$ignored docs_only=$docs_only code_files=${code:-?}"; exit 0
        fi
        if [ "$draft" = "true" ]; then echo "CR_NEEDED head=$short ci=$ci draft=true"; exit 0; fi
    fi
    sleep "$interval"
done
