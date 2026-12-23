#!/bin/bash
# publish-release.sh TAG NOTES FILE...
#
# Publishes FILES as the GitHub release for TAG, with NOTES (a file) as its
# text. The release is a hidden draft until every file is on GitHub with the
# size and SHA-256 it has here, and only then made public: an upload that
# fails can't leave a public release without its ISO (v1.0.0-rc3's first
# attempt did: GitHub's upload server answered with an error page). A failed
# upload is tried again. A final tag (v1.0.0, no suffix) stays a draft: it is
# published by hand.
#
# TARGET (optional): the commit a new tag is created on. Leave it empty when
# the tag exists (docs/releases/README.md says why).
# FINISH=true: a release for TAG that an earlier attempt left behind is
# completed; without it an existing release is refused. A public file is
# never replaced: if one differs from the file here, nothing is uploaded.
#
# Needs gh with GH_TOKEN, and GITHUB_REPOSITORY.
set -euo pipefail

tag=${1:?usage: publish-release.sh TAG NOTES FILE...}
notes=${2:?usage: publish-release.sh TAG NOTES FILE...}
shift 2
[ $# -gt 0 ] || { echo "::error::no files to publish" >&2; exit 1; }
repo=${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}
target=${TARGET:-}
finish=${FINISH:-false}
attempts=5
wait=${RETRY_WAIT:-30}

die() { echo "::error::$*" >&2; exit 1; }

[ -f "$notes" ] || die "no release notes at $notes"
declare -A size sum
for file in "$@"; do
    [ -f "$file" ] || die "$file does not exist"
    name=$(basename "$file")
    [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || die "'$name' is not a plain file name"
    size[$name]=$(stat -c %s "$file")
    sum[$name]=sha256:$(sha256sum "$file" | cut -d' ' -f1)
done

case "$tag" in *-*) prerelease=true ;; *) prerelease=false ;; esac

found=$(gh api --paginate "repos/$repo/releases?per_page=100" \
    --jq ".[] | select(.tag_name == \"$tag\") | \"\(.id) \(.draft)\"")
if [ -z "$found" ]; then
    id=$(jq -n --arg tag "$tag" --arg target "$target" --rawfile body "$notes" --argjson pre "$prerelease" \
        '{tag_name: $tag, name: "PRIMERS OS \($tag)", body: $body, draft: true, prerelease: $pre}
         + (if $target == "" then {} else {target_commitish: $target} end)' \
        | gh api -X POST "repos/$repo/releases" --input - --jq .id)
    draft=true
    echo "Created a draft release for $tag ($id)"
else
    [ "$finish" = true ] || die "a release for $tag already exists ($found); it is not replaced"
    [ "$(wc -l <<< "$found")" -eq 1 ] || die "more than one release for $tag: $found"
    read -r id draft <<< "$found"
    echo "Completing the release for $tag ($id, draft: $draft)"
fi

# One line per file on the release, unfinished uploads included
assets() {
    gh api --paginate "repos/$repo/releases/$id/assets?per_page=100" \
        --jq '.[] | "\(.id) \(.name) \(.state) \(.size) \(.digest)"'
}

# check NAME: "ok" when the file on the release is the one here, "missing"
# when there is none, "unknown" when GitHub hasn't given its SHA-256 yet, else
# the ID of what is there and whether its upload finished
check() {
    local list aid name state bytes digest
    list=$(assets) || return 1
    while read -r aid name state bytes digest; do
        [ "$name" = "$1" ] || continue
        if [ "$state" = uploaded ] && [ "$bytes" = "${size[$1]}" ] && [ "$digest" = "${sum[$1]}" ]; then
            echo ok
        elif [ "$state" = uploaded ] && [ "$bytes" = "${size[$1]}" ] && [ "$digest" = null ]; then
            echo unknown
        else
            echo "$aid $state"
        fi
        return 0
    done <<< "$list"
    echo missing
}

# Before anything is uploaded: a public file that differs stops everything
if [ "$draft" = false ]; then
    for file in "$@"; do
        now=$(check "$(basename "$file")")
        case "$now" in
            *" uploaded") die "$(basename "$file") is already public on $tag and is not this file; it is not replaced" ;;
        esac
    done
fi

upload() {
    local file=$1 name now try
    name=$(basename "$file")
    for try in $(seq "$attempts"); do
        [ "$try" -eq 1 ] || sleep "$((wait * (try - 1)))"
        now=$(check "$name") || { echo "Attempt $try: the release's files can't be listed"; continue; }
        case "$now" in
            ok) echo "$name is on the release"; return 0 ;;
            missing) ;;
            unknown) echo "GitHub hasn't given $name's SHA-256 yet"; continue ;;
            *)  # What a failed upload left, or (on a draft) an older file
                if [ "$draft" = false ] && [[ "$now" == *" uploaded" ]]; then
                    die "$name on the public release is not this file; it is not replaced"
                fi
                gh api -X DELETE "repos/$repo/releases/assets/${now%% *}" || continue ;;
        esac
        echo "Uploading $name (${size[$name]} bytes), attempt $try of $attempts"
        timeout 900 gh api -X POST "https://uploads.github.com/repos/$repo/releases/$id/assets?name=$name" \
            -H "Content-Type: application/octet-stream" --input "$file" --silent > /dev/null 2> "$err" \
            || echo "The upload failed: $(head -c 300 "$err" | tr '\n' ' ')"
        # The list decides, not the answer: an upload can finish and still
        # answer with an error, or the other way round
        [ "$(check "$name")" != ok ] || { echo "$name is on the release"; return 0; }
    done
    return 1
}

err=$(mktemp)
trap 'rm -f "$err"' EXIT
for file in "$@"; do
    upload "$file" || die "$(basename "$file") could not be uploaded; run the workflow again with reuse_run_id to complete $tag"
done

if [ "$draft" = false ]; then
    echo "$tag is complete"
elif [ "$prerelease" = false ]; then
    echo "$tag is complete, and stays a draft: a final release is published by hand"
else
    jq -n --arg tag "$tag" --arg target "$target" --rawfile body "$notes" \
        '{tag_name: $tag, name: "PRIMERS OS \($tag)", body: $body, draft: false, prerelease: true}
         + (if $target == "" then {} else {target_commitish: $target} end)' \
        | gh api -X PATCH "repos/$repo/releases/$id" --input - --silent
    echo "$tag is public"
fi
