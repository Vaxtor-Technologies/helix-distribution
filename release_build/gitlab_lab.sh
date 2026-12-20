#!/usr/bin/env bash
# Only GitHub publishes. GitLab receives an artifact to install and test.
set -euo pipefail

api=https://gitlab.vaxtor.com/api/v4/projects/helix-server-core%2Fdistribution-ci
project=https://gitlab.vaxtor.com/helix-server-core/distribution-ci
die() { printf 'Release lab: %s\n' "$*" >&2; exit 1; }
: "${HELIX_GITLAB_API_TOKEN:?Configure the GitLab lab API credential}"

gitlab() {
    local path=$1
    shift
    curl -q --proto '=https' --fail --silent --show-error --max-time 30 --header @- \
        "$@" "$api/$path" <<< "Authorization: Bearer $HELIX_GITLAB_API_TOKEN"
}

find_job() {
    gitlab "pipelines/$pipeline/jobs?per_page=100" |
        jq -ce --arg name "$1" 'map(select(.name == $name)) | if length == 1 then .[0] else error("Expected one " + $name + " job") end'
}

wait_for_job() {
    local id=$1 name=$2 deadline=$((SECONDS + $3)) status
    while ((SECONDS < deadline)); do
        status=$(gitlab "jobs/$id" | jq -er --arg name "$name" --argjson pipeline "$pipeline" \
            'select(.name == $name and .pipeline.id == $pipeline) | .status')
        case "$status" in
            success) return ;;
            created|pending|preparing|running|waiting_for_resource|scheduled) sleep 10 ;;
            *) die "$name ended with status $status: $project/-/jobs/$id" ;;
        esac
    done
    die "Timed out waiting for $name: $project/-/jobs/$id"
}

case "${1:-}" in
    install)
        payload=$(jq -n --arg tag "$GITHUB_REF_NAME" --arg run "$GITHUB_RUN_ID" --arg attempt "$PACKAGE_ATTEMPT" \
            '{inputs: {distribution_tag: $tag, github_run: $run, package_attempt: $attempt}}')
        pipeline=$(gitlab 'pipeline?ref=main' --request POST --header 'Content-Type: application/json' --data "$payload" |
            jq -er 'select(.ref == "main") | .id | select(type == "number")')
        printf 'GitLab lab: %s/-/pipelines/%s\n' "$project" "$pipeline"
        # A failed prerequisite can leave the install job skipped. It is never a pass.
        install=$(find_job install | jq -er .id)
        wait_for_job "$install" install 1500
        printf 'pipeline=%s\n' "$pipeline" >> "$GITHUB_OUTPUT"
        ;;
    verify)
        pipeline=${PIPELINE_ID:?Missing private laboratory pipeline}
        [[ $pipeline =~ ^[1-9][0-9]*$ ]] || die 'Invalid GitLab pipeline ID.'
        verified=$(find_job verify-published)
        job=$(jq -er .id <<< "$verified")
        status=$(jq -er .status <<< "$verified")
        case "$status" in
            manual) gitlab "jobs/$job/play" --request POST >/dev/null ;;
            failed|canceled)
                job=$(gitlab "jobs/$job/retry" --request POST | jq -er .id)
                ;;
        esac
        wait_for_job "$job" verify-published 2400
        install=$(find_job install | jq -er 'select(.status == "success") | .id')
        # Object storage may redirect. Curl does not forward Authorization to another host.
        revision=$(gitlab "jobs/$install/artifacts/release-info/e2e-ref" --location --proto-redir '=https' --max-redirs 3)
        [[ $revision =~ ^[0-9a-f]{40}$ ]] || die 'Missing browser suite revision from GitLab.'
        printf '%s\n' "$revision" > browser-revision
        ;;
    *) die 'Select install or verify.' ;;
esac
