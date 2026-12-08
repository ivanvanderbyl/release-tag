#!/usr/bin/env bash
# Tags a merged pull request with the next patch version, or previews that tag
# while the pull request is open. action.yml runs it; test.sh runs it with a
# fake gh. It only uses the GitHub API, so the repository need not be checked out.
set -euo pipefail

# highest_version MAJOR prints the highest MAJOR.minor.patch among the tag names
# on stdin, or nothing when there is none. Only tags of the exact form
# vMAJOR.minor.patch count, so v1.0.0-rc1 and v1 are ignored.
highest_version() {
	grep -E "^v$1\.[0-9]+\.[0-9]+$" | sed 's/^v//' | sort -t. -k2,2n -k3,3n | tail -n 1 || true
}

# next_version MAJOR prints the version after the highest one among the tag
# names on stdin: the same minor, and the patch number plus one. The first
# version of a major line is MAJOR.0.0, or 0.1.0 for major 0.
next_version() {
	local major=$1 highest minor patch
	highest=$(highest_version "$major")
	if [ -z "$highest" ]; then
		if [ "$major" = 0 ]; then echo "0.1.0"; else echo "$major.0.0"; fi
		return
	fi
	IFS=. read -r _ minor patch <<<"$highest"
	# 10# reads a number such as 08 as decimal, not octal.
	echo "$major.$((10#$minor)).$((10#$patch + 1))"
}

fail() {
	echo "::error::$*"
	exit 1
}

# version_tags REPO MAJOR prints one line for each tag that starts with vMAJOR.:
# the tag name, a tab, and the commit the tag points at.
version_tags() {
	gh api "repos/$1/git/matching-refs/tags/v$2." --paginate \
		--jq '.[] | [(.ref | sub("^refs/tags/"; "")), .object.sha] | @tsv'
}

main() {
	local repo=${GITHUB_REPOSITORY:?} summary=${GITHUB_STEP_SUMMARY:-/dev/null} output=${GITHUB_OUTPUT:-/dev/null}

	[ -n "${PR_NUMBER:-}" ] || fail "release-tag only runs on pull_request and pull_request_target events"
	[[ "${INPUT_MAJOR:-}" =~ ^[0-9]+$ ]] || fail "the major input must be a whole number, got '${INPUT_MAJOR:-}'"

	# A branch named vN is the maintenance branch of major version N.
	local major=$((10#$INPUT_MAJOR))
	if [[ "${BASE_REF:-}" =~ ^v([0-9]+)$ ]]; then
		major=$((10#${BASH_REMATCH[1]}))
	fi

	if [ "${PR_MERGED:-}" != true ]; then
		if [ "${PR_STATE:-}" = open ]; then
			local next
			next="v$(version_tags "$repo" "$major" | cut -f1 | next_version "$major")"
			echo "If merged, this pull request will be tagged $next."
			printf '### Release tag preview\n\nIf merged, this pull request will be tagged `%s`.\n' "$next" >>"$summary"
		else
			echo "Pull request #$PR_NUMBER was closed without being merged; nothing to tag."
		fi
		return
	fi

	[ -n "${MERGE_SHA:-}" ] || fail "the event has no merge commit for pull request #$PR_NUMBER"

	local refs tags version previous tag error
	for _ in 1 2 3 4 5; do
		refs=$(version_tags "$repo" "$major")
		tags=$(cut -f1 <<<"$refs")

		# When the job runs again, the merge commit already has its tag: use
		# it instead of creating the next one.
		version=$(awk -F'\t' -v sha="$MERGE_SHA" '$2 == sha { print $1 }' <<<"$refs" | highest_version "$major")
		if [ -n "$version" ]; then
			tag="v$version"
			previous=$({ grep -vxF "$tag" <<<"$tags" || true; } | highest_version "$major")
			echo "Merge commit $MERGE_SHA is already tagged $tag."
			break
		fi

		previous=$(highest_version "$major" <<<"$tags")
		version=$(next_version "$major" <<<"$tags")
		tag="v$version"
		echo "Tagging merge commit $MERGE_SHA as $tag."
		if error=$(gh api "repos/$repo/git/refs" -f "ref=refs/tags/$tag" -f "sha=$MERGE_SHA" --silent 2>&1); then
			break
		fi
		# A pull request merged at the same moment can take the tag first.
		# Then read the tags again and try the one after it.
		[[ "$error" == *"already exists"* ]] || fail "could not create tag $tag: ${error//$'\n'/ }"
		echo "Tag $tag was created by another run."
		version=
	done
	[ -n "$version" ] || fail "could not create a tag: every tag that was tried was created by another run first"
	printf 'tag=%s\nversion=%s\n' "$tag" "$version" >>"$output"
	printf '### Release tag\n\nPull request #%s is tagged `%s`.\n' "$PR_NUMBER" "$tag" >>"$summary"

	[ "${INPUT_RELEASE:-true}" = true ] || return 0
	if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
		echo "Release $tag already exists."
		return
	fi
	local args=(--repo "$repo" --verify-tag --title "$tag" --generate-notes)
	if [ -n "$previous" ]; then
		args+=(--notes-start-tag "v$previous")
	fi
	# A release from a maintenance branch must not take the Latest badge from
	# the newest major version.
	if [[ "${BASE_REF:-}" =~ ^v[0-9]+$ ]]; then
		args+=(--latest=false)
	else
		args+=(--latest)
	fi
	gh release create "$tag" "${args[@]}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
	main "$@"
fi
