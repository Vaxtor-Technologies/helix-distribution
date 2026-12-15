#!/usr/bin/env bash
# Publish a protected tag. A retry may reuse identical files, never replace them.
set -euo pipefail
umask 077

die() { printf 'Publication: %s\n' "$*" >&2; exit 1; }
tag=${CI_COMMIT_TAG:?Missing GitLab tag}
version_pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
[[ ${CI_COMMIT_REF_PROTECTED:-} == true && $tag =~ $version_pattern ]] ||
    die 'A protected version tag is required.'
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
printf 'JOB-TOKEN: %s\n' "${CI_JOB_TOKEN:?Missing GitLab job token}" > "$work/headers"
project="${CI_API_V4_URL:?Missing GitLab API}/projects/${CI_PROJECT_ID:?Missing GitLab project}"
package="$project/packages/generic/helix/$tag"
releases="$project/releases"
request=(curl -q --proto '=https' --silent --show-error --connect-timeout 10 --max-time 180)
authenticated=("${request[@]}" --header "@$work/headers")
files=("$1/helix-$tag.tar.gz" "$1/release.json" "$1/release.json.sig"
    "$1/release-notes.md" "$1/create-roles.sql" "$1/provision-identity.sql" "$1/provision-platform.sql"
    "$2/bootstrap.sh" "$2/helix-cli-$tag.tar.gz")
missing=()
links=()

# Releases are ordered by date in GitLab. Read every page and compare version
# numbers instead. The CI resource group keeps the check and upload serialized.
page=1
while :; do
    status=$("${authenticated[@]}" --max-filesize 16777216 --output "$work/releases.json" \
        --write-out '%{http_code}' -- "$releases?per_page=100&page=$page")
    [[ $status == 200 ]] || die "Cannot list published releases (HTTP $status)."
    count=$(jq -er 'if type == "array" and all(.[]; .tag_name | type == "string")
                     then length else error("Invalid release list") end' "$work/releases.json")
    jq -r --arg pattern "$version_pattern" '.[] | .tag_name | select(test($pattern))' \
        "$work/releases.json" >> "$work/versions"
    (( count < 100 )) && break
    page=$((page + 1))
done
latest=$(sort -V "$work/versions" | tail -n 1)
if [[ -n $latest ]]; then
    highest=$(printf '%s\n' "$latest" "$tag" | sort -V | tail -n 1)
    [[ $tag != "$latest" && $highest == "$tag" ]] ||
        die "$tag must be higher than the latest published version ($latest)."
fi

for file in "${files[@]}"; do
    [[ -s $file ]] || die "Missing output: ${file##*/}"
    name=${file##*/}
    url="$package/$name"
    links+=("$name" "$url")
    response=$("${authenticated[@]}" --max-filesize 16777216 --output "$work/existing" \
        --write-out $'%{http_code}\n%{redirect_url}' -- "$url")
    status=${response%%$'\n'*}
    if [[ $status =~ ^(301|302|303|307|308)$ ]]; then
        # Object storage may redirect. Never forward the GitLab job token.
        status=$("${request[@]}" --location --proto-redir '=https' --max-redirs 3 --max-filesize 16777216 \
            --output "$work/existing" --write-out '%{http_code}' -- "${response#*$'\n'}")
    fi
    case "$status" in
        200) cmp -s -- "$file" "$work/existing" || die "Published file differs: $name" ;;
        404) missing+=("$file") ;;
        *) die "Cannot check package file $name (HTTP $status)." ;;
    esac
done

jq -n --arg tag "$tag" --rawfile notes "$1/release-notes.md" \
    '{tag_name:$tag, name:("Helix " + $tag), description:$notes,
      assets:{links:[$ARGS.positional | range(0;length;2) as $i |
        {name:.[$i], url:.[$i+1], link_type:"package"}]}}' \
    --args "${links[@]}" > "$work/release.json"
for file in "${missing[@]}"; do
    code=$("${authenticated[@]}" --output /dev/null --write-out '%{http_code}' \
        --upload-file "$file" -- "$package/${file##*/}")
    [[ $code == 201 ]] || die "Could not publish ${file##*/} (HTTP $code)."
done
code=$("${authenticated[@]}" --output /dev/null --write-out '%{http_code}' \
    --header 'Content-Type: application/json' --data-binary "@$work/release.json" -- "$releases")
[[ $code == 201 ]] || die "Could not create the GitLab Release (HTTP $code)."
printf 'Published Helix %s: %s/-/releases/%s\n' "$tag" "${CI_PROJECT_URL:?Missing GitLab project URL}" "$tag"
