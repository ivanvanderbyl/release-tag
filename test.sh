#!/usr/bin/env bash
# Tests release-tag.sh with a fake gh that serves a list of tags and records
# every call. Run: bash test.sh
set -uo pipefail
cd "$(dirname "$0")" || exit 1

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
# $GH_REFS is a file of "tag<TAB>sha" lines. RELEASE_EXISTS=1 makes `gh release
# view` succeed. $GH_CONFLICTS is a file holding how many tag creations another
# run wins first. CREATE_DENIED=1 refuses to create tags, as a read-only token does.
echo "$*" >>"$GH_LOG"
case "$1 $2" in
"api repos/o/r/git/matching-refs/tags/v"*)
	prefix=${2#repos/o/r/git/matching-refs/tags/}
	while IFS= read -r line; do
		case "$line" in "$prefix"*) echo "$line" ;; esac
	done <"$GH_REFS"
	;;
"api repos/o/r/git/refs")
	tag=${4#ref=refs/tags/}
	sha=${6#sha=}
	if [ "${CREATE_DENIED:-0}" = 1 ]; then
		echo "gh: Resource not accessible by integration (HTTP 403)" >&2
		exit 1
	fi
	conflicts=$(cat "$GH_CONFLICTS")
	if [ "$conflicts" -gt 0 ]; then
		echo $((conflicts - 1)) >"$GH_CONFLICTS"
		printf '%s\tother\n' "$tag" >>"$GH_REFS"
		echo "gh: Reference already exists (HTTP 422)" >&2
		exit 1
	fi
	printf '%s\t%s\n' "$tag" "$sha" >>"$GH_REFS"
	;;
"release view") [ "${RELEASE_EXISTS:-0}" = 1 ] ;;
"release create") echo "https://github.com/o/r/releases/tag/$3" ;;
*) echo "fake gh: unexpected call: $*" >&2; exit 1 ;;
esac
FAKE
chmod +x "$work/bin/gh"

failures=0
check() { # check NAME WANT GOT
	if [ "$2" = "$3" ]; then
		echo "ok    $1"
	else
		echo "FAIL  $1"
		echo "        want: $2"
		echo "        got:  $3"
		failures=$((failures + 1))
	fi
}

# run sets up one pull request event, given as VAR=value arguments, and runs the
# script. REFS=... sets the tags the repository has; CONFLICTS=n makes another
# run win the next n tag creations.
run() {
	: >"$work/log"; : >"$work/out"; : >"$work/summary"; : >"$work/refs"; echo 0 >"$work/conflicts"
	local arg
	for arg in "$@"; do
		case "$arg" in
		REFS=?*) printf '%s\n' "${arg#REFS=}" >"$work/refs" ;;
		CONFLICTS=*) echo "${arg#CONFLICTS=}" >"$work/conflicts" ;;
		esac
	done
	env -i PATH="$work/bin:$PATH" GH_LOG="$work/log" GH_REFS="$work/refs" GH_CONFLICTS="$work/conflicts" GITHUB_REPOSITORY=o/r \
		GITHUB_OUTPUT="$work/out" GITHUB_STEP_SUMMARY="$work/summary" \
		INPUT_MAJOR=0 INPUT_RELEASE=true PR_NUMBER=7 PR_STATE=closed PR_MERGED=true \
		BASE_REF=main MERGE_SHA=abc "$@" bash ./release-tag.sh >"$work/stdout" 2>&1
	status=$?
}
writes() { grep -cvE '^api repos/o/r/git/matching-refs/|^release view ' "$work/log"; }
tab=$'\t'

# --- next_version -------------------------------------------------------------
source ./release-tag.sh
check "no tags, major 0 starts at 0.1.0" "0.1.0" "$(next_version 0 <<<"")"
check "no tags, major 2 starts at 2.0.0" "2.0.0" "$(next_version 2 <<<"")"
check "patch is incremented" "0.1.1" "$(next_version 0 <<<"v0.1.0")"
check "versions compare as numbers, not text" "0.1.11" "$(next_version 0 <<<$'v0.1.9\nv0.1.10\nv0.1.2')"
check "the highest minor wins over a higher patch" "0.10.1" "$(next_version 0 <<<$'v0.9.7\nv0.10.0')"
check "other major versions are ignored" "0.2.4" "$(next_version 0 <<<$'v0.2.3\nv1.5.0\nv10.0.0')"
check "major 1 does not match v10 or v11" "1.0.1" "$(next_version 1 <<<$'v1.0.0\nv10.4.0\nv11.0.0')"
check "tags with a suffix or another shape are ignored" "0.1.1" "$(next_version 0 <<<$'v0.1.0\nv0.1.5-rc1\nv0\nv0.2\nnightly\nxv0.9.9')"
check "a patch of 08 is not read as octal" "0.1.9" "$(next_version 0 <<<"v0.1.08")"
set +e

# --- open pull request: preview only --------------------------------------------
run PR_STATE=open PR_MERGED=false REFS="v0.1.0${tab}aaa"
check "open: succeeds" 0 "$status"
check "open: no tag or release is created" 0 "$(writes)"
check "open: the summary names the next tag" 'If merged, this pull request will be tagged `v0.1.1`.' "$(tail -n 1 "$work/summary")"
check "open: no tag output, so a later step cannot release it" "" "$(cat "$work/out")"

run PR_STATE=closed PR_MERGED=false REFS="v0.1.0${tab}aaa"
check "closed without merging: succeeds" 0 "$status"
check "closed without merging: nothing is created" 0 "$(writes)"

# --- merged pull request --------------------------------------------------------
run REFS="v0.1.0${tab}aaa"$'\n'"v0.1.1${tab}bbb"
check "merged: succeeds" 0 "$status"
check "merged: the merge commit is tagged with the next version" \
	"api repos/o/r/git/refs -f ref=refs/tags/v0.1.2 -f sha=abc --silent" "$(grep '^api repos/o/r/git/refs' "$work/log")"
check "merged: the release notes start at the previous tag" \
	"release create v0.1.2 --repo o/r --verify-tag --title v0.1.2 --generate-notes --notes-start-tag v0.1.1 --latest" "$(grep '^release create' "$work/log")"
check "merged: outputs" "tag=v0.1.2 version=0.1.2" "$(tr '\n' ' ' <"$work/out" | sed 's/ $//')"

run REFS=""
check "merged, first release: succeeds" 0 "$status"
check "merged, first release: v0.1.0 with no start tag" \
	"release create v0.1.0 --repo o/r --verify-tag --title v0.1.0 --generate-notes --latest" "$(grep '^release create' "$work/log")"

run INPUT_RELEASE=false REFS="v0.1.0${tab}aaa"
check "release off: the tag is created" 1 "$(grep -c '^api repos/o/r/git/refs' "$work/log")"
check "release off: no release call at all" 0 "$(grep -c '^release' "$work/log")"

run BASE_REF=v1 INPUT_MAJOR=3 REFS="v1.4.2${tab}aaa"$'\n'"v3.0.0${tab}bbb"
check "maintenance branch v1: tagged in the v1 line" 1 "$(grep -c 'ref=refs/tags/v1.4.3 ' "$work/log")"
check "maintenance branch v1: the release is not marked latest" \
	"release create v1.4.3 --repo o/r --verify-tag --title v1.4.3 --generate-notes --notes-start-tag v1.4.2 --latest=false" "$(grep '^release create' "$work/log")"

run INPUT_MAJOR=3 REFS="v1.4.2${tab}aaa"$'\n'"v3.0.0${tab}bbb"
check "major input: main is tagged in the v3 line" 1 "$(grep -c 'ref=refs/tags/v3.0.1 ' "$work/log")"

# --- running the job again ------------------------------------------------------
run REFS="v0.1.0${tab}aaa"$'\n'"v0.1.1${tab}abc" RELEASE_EXISTS=1
check "run again: succeeds" 0 "$status"
check "run again: no second tag and no second release" 0 "$(writes)"
check "run again: outputs the existing tag" "tag=v0.1.1 version=0.1.1" "$(tr '\n' ' ' <"$work/out" | sed 's/ $//')"

run REFS="v0.1.0${tab}aaa"$'\n'"v0.1.1${tab}abc"
check "run again after the release failed: the release is created for the existing tag" \
	"release create v0.1.1 --repo o/r --verify-tag --title v0.1.1 --generate-notes --notes-start-tag v0.1.0 --latest" "$(grep -E '^api repos/o/r/git/refs|^release create' "$work/log")"

run REFS="v0.1.0${tab}abc"
check "run again, the only tag: succeeds" 0 "$status"
check "run again, the only tag: release notes have no start tag" \
	"release create v0.1.0 --repo o/r --verify-tag --title v0.1.0 --generate-notes --latest" "$(grep -E '^api repos/o/r/git/refs|^release create' "$work/log")"

# --- pull requests merged at the same moment --------------------------------------
run REFS="v0.1.0${tab}aaa"$'\n'"v0.1.1${tab}bbb" CONFLICTS=1
check "tag taken by another run: succeeds" 0 "$status"
check "tag taken by another run: the next tag is tried" \
	"ref=refs/tags/v0.1.2 ref=refs/tags/v0.1.3" "$(grep '^api repos/o/r/git/refs' "$work/log" | grep -o 'ref=[^ ]*' | tr '\n' ' ' | sed 's/ $//')"
check "tag taken by another run: outputs the tag this run created" "tag=v0.1.3 version=0.1.3" "$(tr '\n' ' ' <"$work/out" | sed 's/ $//')"
check "tag taken by another run: release notes start at the other run's tag" \
	"release create v0.1.3 --repo o/r --verify-tag --title v0.1.3 --generate-notes --notes-start-tag v0.1.2 --latest" "$(grep '^release create' "$work/log")"

run REFS="v0.1.0${tab}aaa" CONFLICTS=99
check "tag always taken: fails" 1 "$status"
check "tag always taken: gives up after 5 tries" 5 "$(grep -c '^api repos/o/r/git/refs' "$work/log")"
check "tag always taken: no release and no output" "0 " "$(grep -c '^release create' "$work/log") $(cat "$work/out")"

run REFS="v0.1.0${tab}aaa" CREATE_DENIED=1
check "read-only token: fails" 1 "$status"
check "read-only token: does not try again" 1 "$(grep -c '^api repos/o/r/git/refs' "$work/log")"
check "read-only token: the error says why" 1 "$(grep -c '::error::could not create tag v0.1.1: gh: Resource not accessible by integration' "$work/stdout")"
check "read-only token: no release" 0 "$(grep -c '^release create' "$work/log")"

# --- misuse ---------------------------------------------------------------------
run PR_NUMBER=
check "not a pull request event: fails" 1 "$status"
check "not a pull request event: nothing is called" 0 "$(wc -l <"$work/log" | tr -d ' ')"
run INPUT_MAJOR=v1
check "major that is not a number: fails" 1 "$status"

echo
if [ "$failures" -gt 0 ]; then
	echo "$failures failed"
	exit 1
fi
echo "all passed"
