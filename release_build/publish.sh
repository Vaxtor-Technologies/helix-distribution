#!/usr/bin/env bash
# Publish a complete draft, or resume a partial draft with identical assets.
set -euo pipefail
umask 077
export LC_ALL=C

die() { printf 'Publication: %s\n' "$*" >&2; exit 1; }
tag=${GITHUB_REF_NAME:?Missing GitHub tag}
repo=${GITHUB_REPOSITORY:?Missing GitHub repository}
version_pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
[[ ${GITHUB_REF_PROTECTED:-} == true && ${GITHUB_REF_TYPE:-} == tag && $tag =~ $version_pattern ]] ||
    die 'A protected version tag is required.'

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
gh api --paginate --slurp "repos/$repo/releases?per_page=100" > "$work/releases.json"
latest=$(
    # GitHub did not import the release records for versions already delivered.
    { printf '%s\n' 'v0.0.3'
      jq -r --arg pattern "$version_pattern" \
          '.[][] | select(.draft == false) | .tag_name | select(test($pattern))' "$work/releases.json"
    } | sort -V | tail -n 1
)
highest=$(printf '%s\n' "$latest" "$tag" | sort -V | tail -n 1)
[[ $highest == "$tag" ]] ||
    die "$tag must be higher than the latest delivered version ($latest)."

files=("$1/helix-$tag.tar.gz" "$1/release.json" "$1/release.json.sig"
    "$1/release-notes.md" "$1/create-roles.sql" "$1/provision-identity.sql" "$1/provision-platform.sql"
    "$1/bootstrap.sh")
for file in "${files[@]}"; do
    [[ -s $file ]] || die "Missing output: ${file##*/}"
done

if [[ $tag == "$latest" ]]; then
    jq -e --arg tag "$tag" \
        'any(.[][]; .tag_name == $tag and (.draft | not) and .prerelease)' "$work/releases.json" >/dev/null ||
        die "$tag is already stable."
    gh release download "$tag" --repo "$repo" --dir "$work/published"
    diff --brief --recursive "$1" "$work/published" ||
        die "The published candidate differs from the tested package."
    printf 'Helix candidate %s is already published with identical assets.\n' "$tag"
    exit 0
fi

draft=$(jq -r --arg tag "$tag" '.[][] | select(.draft and .tag_name == $tag) | .id' "$work/releases.json")
if [[ -z $draft ]]; then
    gh release create "$tag" "${files[@]}" --repo "$repo" --verify-tag --draft \
        --title "Helix $tag" --notes-file "$1/release-notes.md"
else
    [[ $draft =~ ^[0-9]+$ ]] || die "Found more than one draft for $tag."
    jq -e --arg tag "$tag" --rawfile notes "$1/release-notes.md" \
        'any(.[][]; .draft and .tag_name == $tag and .body == $notes)' "$work/releases.json" >/dev/null ||
        die "Draft release notes differ for $tag."
    gh api --paginate --slurp "repos/$repo/releases/$draft/assets?per_page=100" > "$work/assets.json"
    expected=$(printf '%s\n' "${files[@]##*/}" | sort)
    actual=$(jq -r '.[][] | .name' "$work/assets.json" | sort)
    if [[ -n $actual ]]; then
        # A draft with unrelated assets is not owned by this publication.
        [[ -z $(comm -13 <(printf '%s\n' "$expected") <(printf '%s\n' "$actual")) ]] ||
            die "Draft $tag has unexpected assets."
    fi
    missing=()
    for file in "${files[@]}"; do
        name=${file##*/}
        id=$(jq -r --arg name "$name" '.[][] | select(.name == $name) | .id' "$work/assets.json")
        if [[ -n $id ]]; then
            gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$id" > "$work/existing"
            cmp -s -- "$file" "$work/existing" || die "Draft asset differs: $name."
        else
            missing+=("$file")
        fi
    done
    if (( ${#missing[@]} )); then
        gh release upload "$tag" "${missing[@]}" --repo "$repo"
    fi
fi

gh release edit "$tag" --repo "$repo" --draft=false --prerelease --latest=false
printf 'Published Helix candidate %s: https://github.com/%s/releases/tag/%s\n' "$tag" "$repo" "$tag"
