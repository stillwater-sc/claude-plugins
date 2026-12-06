#!/usr/bin/env bash
# cr-ondemand.sh — start CodeRabbit's usage-billed on-demand review of a PR's head commit, but only
# when CodeRabbit's own estimate is within the budget the user set.
#
# Usage: cr-ondemand.sh <pr> [--repo owner/name] [--max 2.00] [--dry-run]
#
# The user's rule (2026-11-16): a review whose estimated cost is $2.00 or less may be requested
# automatically; above that, wait for the included hourly review.
#
# It reads CodeRabbit's latest "Review limit reached" comment, which offers a "Run on-demand review"
# checkbox for one head commit and says "This review includes N billable files and costs up to $X".
# It ticks that checkbox (an edit of the comment, as the UI does) only when:
#   - the checkbox is for the PR's current head commit (a stale offer prices other files), and
#   - it is not ticked already, and
#   - $X <= --max.
# It prints one line and exits:
#   0  REQUESTED cost=X head=...     the box is ticked: the review is on its way
#   3  OVER_BUDGET cost=X max=M      wait for the included review
#   4  NO_OFFER reason=...           no limit comment, a stale one, no price, or already ticked
#   1  usage or API error
set -u
pr="${1:-}"; shift || true
repo=""; max="2.00"; dry=0
while [ $# -gt 0 ]; do
    case "$1" in
        --repo) repo="$2"; shift 2 ;;
        --max) max="$2"; shift 2 ;;
        --dry-run) dry=1; shift ;;
        *) echo "usage: cr-ondemand.sh <pr> [--repo owner/name] [--max 2.00] [--dry-run]" >&2; exit 1 ;;
    esac
done
[ -n "$pr" ] || { echo "usage: cr-ondemand.sh <pr> [--repo owner/name] [--max 2.00] [--dry-run]" >&2; exit 1; }
[ -n "$repo" ] || repo=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null) || { echo "no repo" >&2; exit 1; }

head=$(gh pr view "$pr" --repo "$repo" --json headRefOid -q .headRefOid 2>/dev/null) || { echo "cannot read PR $pr" >&2; exit 1; }
# The newest CodeRabbit comment that offers the on-demand review.
# Every page: --jq runs once per page, so print each match's id and keep the last.
row=$(gh api --paginate "repos/$repo/issues/$pr/comments?per_page=100" \
      -q '.[] | select(.user.login == "coderabbitai[bot]") | select(.body | test("Run on-demand review")) | .id' 2>/dev/null | tail -1)
[ -n "$row" ] || { echo "NO_OFFER reason=no_limit_comment"; exit 4; }
body=$(gh api "repos/$repo/issues/comments/$row" -q .body 2>/dev/null) || { echo "cannot read comment $row" >&2; exit 1; }

python3 - "$body" "$head" "$max" "$dry" "$repo" "$row" <<'EOF'
import json, re, subprocess, sys
body, head, mx, dry, repo, cid = sys.argv[1], sys.argv[2], float(sys.argv[3]), sys.argv[4] == "1", sys.argv[5], sys.argv[6]
# - [ ] <!-- {"checkboxId":"…","headCommitId":"<sha>"} --> **Run on-demand review**
m = re.search(r'- \[( |x|X)\] <!-- (\{[^}]*"headCommitId"[^}]*\}) --> \*\*Run on-demand review\*\*', body)
if not m:
    print("NO_OFFER reason=no_checkbox"); sys.exit(4)
meta = json.loads(m.group(2))
if meta.get("headCommitId") != head:
    print(f"NO_OFFER reason=stale_offer offer={meta.get('headCommitId', '')[:7]} head={head[:7]}"); sys.exit(4)
if m.group(1) != " ":
    print(f"NO_OFFER reason=already_ticked head={head[:7]}"); sys.exit(4)
c = re.search(r"costs up to \$([0-9]+(?:\.[0-9]+)?)", body)
if not c:
    print("NO_OFFER reason=no_price"); sys.exit(4)
cost = float(c.group(1))
if cost > mx:
    print(f"OVER_BUDGET cost={cost:.2f} max={mx:.2f} head={head[:7]}"); sys.exit(3)
if dry:
    print(f"WOULD_REQUEST cost={cost:.2f} head={head[:7]}"); sys.exit(0)
new = body[:m.start(1)] + "x" + body[m.end(1):]
r = subprocess.run(["gh", "api", "-X", "PATCH", f"repos/{repo}/issues/comments/{cid}", "-f", f"body={new}", "-q", ".id"],
                   capture_output=True, text=True)
if r.returncode != 0:
    print(f"cannot tick the box: {r.stderr.strip()}", file=sys.stderr); sys.exit(1)
print(f"REQUESTED cost={cost:.2f} head={head[:7]}")
EOF
