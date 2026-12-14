#!/usr/bin/env bash
# Verify and apply an internal Helix release on the Linux installation host.
set -euo pipefail
umask 077
export LC_ALL=C

die() { printf 'Helix: %s\n' "$*" >&2; exit 1; }
tool_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source "$tool_dir/lib/release-manifest.sh"
usage() {
    printf 'Usage: sudo bash %s --package DIR --key PUBLIC_PEM [--state DIR] [--pull] [--expect-version VERSION]\n' "$0"
}

package= key= state=/var/lib/helix pull=false expected_version= setup= operation=
while (( $# )); do
    case "$1" in
        --package) (( $# >= 2 )) || die 'Missing package directory.'; package=$2; shift ;;
        --key) (( $# >= 2 )) || die 'Missing public key.'; key=$2; shift ;;
        --state) (( $# >= 2 )) || die 'Missing state directory.'; state=$2; shift ;;
        --expect-version) (( $# >= 2 )) || die 'Missing expected version.'; expected_version=$2; shift ;;
        --setup) (( $# >= 2 )) || die 'Missing protected setup directory.'; setup=$2; shift ;;
        --operation) (( $# >= 2 )) || die 'Missing operation.'; operation=$2; shift ;;
        --pull) pull=true ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; die "Unknown argument: $1" ;;
    esac
    shift
done
[[ -d $package && -f $key ]] || { usage >&2; die 'A package and trusted public key are required.'; }
(( EUID == 0 )) || die 'Run this tool as root on the Linux installation host.'
for tool in jq openssl tar gzip sha256sum sort cmp flock docker curl stat sync; do
    command -v "$tool" >/dev/null || die "Missing prerequisite: $tool"
done
[[ -n $state && ! -L $state ]] || die 'Select a dedicated state directory.'
state=$(realpath -m -- "$state")
[[ $state != / ]] || die 'Select a dedicated state directory.'
mkdir -p -- "$state/releases"
[[ $(stat -c '%u:%a' -- "$state") == 0:700 ]] || die 'The state directory must be root-owned with mode 0700.'

# The Compose project names are reserved across state directories on this host.
exec 9>/run/lock/helix-distribution.lock
flock -xn 9 || die 'Another Helix installation or update is in progress.'
scratch=$(mktemp -d "$state/releases/.verify.XXXXXX")
trap 'rm -r -- "$scratch"' EXIT

version_pattern=$helix_version_pattern
image_pattern='^[a-z0-9][a-z0-9./:_-]*@sha256:[a-f0-9]{64}$'
clean=(env -i "PATH=$PATH" "HOME=${HOME:-/root}" DOCKER_HOST=unix:///var/run/docker.sock)
if [[ -n ${DOCKER_CONFIG:-} ]]; then clean+=("DOCKER_CONFIG=$DOCKER_CONFIG"); fi
digest() {
    local result
    result=$(sha256sum < "$1") || return
    printf '%s\n' "${result%% *}"
}

verify_files() {
    local directory=$1 entry file expected actual entries
    entries=$(jq -er '.files | to_entries[] | [.key, .value] | @tsv' "$directory/release.json") || return 1
    while IFS=$'\t' read -r file expected; do
        entry=$directory/$file
        [[ -s $entry && -f $entry && ! -L $entry ]] || return 1
        actual=$(digest "$entry") || return 1
        [[ $actual == "$expected" ]] || return 1
    done <<< "$entries"
}

verify_bundle() {
    local source size name actual archive manifest=$scratch/runtime/release.json
    mkdir -- "$scratch/runtime"
    for name in release.json release.json.sig; do
        source=$package/$name
        [[ -f $source ]] || die "Missing package file: $name"
        head -c 16385 -- "$source" > "$scratch/runtime/$name"
        size=$(stat -c '%s' -- "$scratch/runtime/$name")
        (( size > 0 && size <= 16384 )) || die "Invalid package file size: $name"
    done
    version=$(verify_release_manifest "$scratch/runtime" "$key") || die 'Invalid release signature or metadata.'
    [[ -z $expected_version || $expected_version == "$version" ]] || die 'The package is not the selected version.'
    jq -e --arg version "$version_pattern" '
        (.version | type == "string" and test($version)) and
        (.archive == ("helix-" + .version + ".tar.gz")) and
        (.sha256 | type == "string" and test("\\A[a-f0-9]{64}\\z")) and
        (.files | type == "object" and (length > 0 and length <= 64) and
          has("docker-compose.yaml") and has("images.json") and has("compose.caddy.yaml") and has("install-https.sh") and
          all(to_entries[];
            (.key | test("\\A[a-zA-Z0-9_-][a-zA-Z0-9_.-]*(/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*)*\\z") and
                    . != "release.json" and . != "release.json.sig") and
            (.value | type == "string" and test("\\A[a-f0-9]{64}\\z"))))
    ' "$manifest" >/dev/null || die 'Invalid signed release manifest.'
    archive=$(jq -r '.archive' "$manifest")
    expected_archive=$(jq -r '.sha256' "$manifest")
    [[ $version =~ $version_pattern && $archive == "helix-$version.tar.gz" && -f $package/$archive ]] ||
        die 'Invalid release version or missing archive.'
    head -c 16777217 -- "$package/$archive" > "$scratch/archive.tar.gz"
    actual=$(digest "$scratch/archive.tar.gz")
    [[ $actual == "$expected_archive" ]] && (( $(stat -c '%s' -- "$scratch/archive.tar.gz") <= 16777216 )) ||
        die 'The archive does not match the signed digest or exceeds the size limit.'

    # Check types and the exact inventory before streaming each member to its
    # own path. Never let tar create archive-controlled links or directories.
    gzip -dc -- "$scratch/archive.tar.gz" | head -c 100663297 > "$scratch/archive.tar" ||
        die 'Invalid or oversized uncompressed archive.'
    (( $(stat -c '%s' -- "$scratch/archive.tar") <= 100663296 )) || die 'Oversized uncompressed archive.'
    tar -tvf "$scratch/archive.tar" --numeric-owner --quoting-style=escape |
        awk 'substr($1, 1, 1) != "-" || $3 < 1 || $3 > 4194304 { exit 1 }' ||
        die 'The archive must contain only regular files within the size limit.'
    tar -tf "$scratch/archive.tar" --quoting-style=escape | sort > "$scratch/archive-files"
    jq -r '.files | keys[]' "$manifest" | sort > "$scratch/signed-files"
    cmp -s -- "$scratch/archive-files" "$scratch/signed-files" || die 'Unexpected, missing or duplicate archive entries.'
    while IFS= read -r name; do
        mkdir -p -- "$(dirname -- "$scratch/runtime/$name")"
        tar -xOf "$scratch/archive.tar" -- "$name" > "$scratch/runtime/$name"
        chmod 644 -- "$scratch/runtime/$name"
    done < "$scratch/signed-files"
    verify_files "$scratch/runtime" || die 'A release file does not match its signed digest.'
}

status_write() {
    jq -n --arg active "$1" --arg pending "$2" --arg phase "$3" --arg settings "$settings_hash" \
        '{active: (if $active == "" then null else $active end),
          pending: (if $pending == "" then null else $pending end),
          phase: $phase, settings: $settings}' > "$scratch/deployment.json"
    sync -d "$scratch/deployment.json"
    mv -T -- "$scratch/deployment.json" "$ledger"
    sync -f "$state"
}

assert_unused_projects() {
    local project resources kind
    for project in helix-core helix-https; do
        resources=$("${clean[@]}" docker container ls --all --quiet \
            --filter "label=com.docker.compose.project=$project") || die 'Cannot inspect local Docker containers.'
        [[ -z $resources ]] || die "Docker already has containers for $project. Use a clean test host."
    done
    for kind in network volume; do
        resources=$("${clean[@]}" docker "$kind" ls --quiet \
            --filter 'label=com.docker.compose.project=helix-core') || die "Cannot inspect local Docker $kind resources."
        [[ -z $resources ]] || die "Docker already has $kind resources for helix-core. Use a clean test host."
    done
}

compose_app() {
    local release=$1 assignments
    shift
    local -a image_env public_env=()
    assignments=$(jq -er --arg pattern "$image_pattern" '
        select(type == "object" and length > 0 and
            all(to_entries[]; (.key | test("\\A[a-z0-9-]+\\z")) and
                (.value | type == "string" and test($pattern))))
        | to_entries[]
        | "HELIX_RELEASE_IMAGE_\(.key | ascii_upcase | gsub("-"; "_"))=\(.value)"
    ' "$release/images.json") || return 1
    mapfile -t image_env <<< "$assignments"
    if [[ -n $host ]]; then public_env=("HELIX_PUBLIC_HOST=$host"); fi
    "${clean[@]}" "${install_env[@]}" "${image_env[@]}" "${public_env[@]}" \
        "HELIX_NATS_INVENTORY_PATH=$release/nats/inventory.json" docker compose \
        --project-name helix-core --env-file "$settings" -f "$release/docker-compose.yaml" "$@"
}

load_configuration() {
    local config key value octet
    local -a octets
    config=$(compose_app "$candidate" config --environment 2>/dev/null) || die 'Cannot resolve the installation settings.'
    while IFS='=' read -r key value; do
        case "$key" in
            HELIX_PUBLIC_BASE_URL) origin=$value ;;
            HELIX_BIND_ADDRESS) bind=$value ;;
            HELIX_CADDY_TLS_MODE) mode=$value ;;
        esac
    done <<< "$config"
    local label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
    [[ $origin =~ ^https://$label(\.$label)+$ ]] || die 'Set an HTTPS origin with a stable hostname and no port or path.'
    host=${origin#https://}
    (( ${#host} <= 253 )) || die 'The HTTPS hostname is too long.'
    [[ $bind =~ ^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$ ]] || die 'Set the host interface IPv4 address.'
    IFS=. read -r -a octets <<< "$bind"
    for octet in "${octets[@]}"; do (( octet <= 255 )) || die 'Invalid IPv4 address.'; done
    (( octets[0] != 0 && octets[0] != 127 && octets[0] < 224 )) ||
        die 'Use a host interface address reachable from the Docker network.'
    [[ $mode == private || $mode == public ]] || die 'HELIX_CADDY_TLS_MODE must be private or public.'
}

preflight() {
    local release=$1 fetch=$2 images proxy_images image input
    compose_app "$release" config --format json 2>/dev/null |
        jq -e --slurpfile images "$release/images.json" '.services | map_values(.image) == $images[0]' >/dev/null ||
        die 'Resolved Compose images do not match the signed inventory.'
    proxy_images=$("${clean[@]}" "${install_env[@]}" "HELIX_CADDY_HOST=$host" "HELIX_CADDY_BIND_ADDRESS=$bind" \
        "HELIX_CADDY_TLS_MODE=$mode" HELIX_CADDY_NETWORK=helix-core_helix "HELIX_CADDY_DATA_DIR=$state/caddy/data" \
        docker compose --project-name helix-https -f "$release/compose.caddy.yaml" config --images 2>/dev/null) ||
        die 'Cannot resolve the proxy images.'
    images=$(jq -er '.[]' "$release/images.json")
    while IFS= read -r image; do
        [[ $image =~ $image_pattern ]] || die 'All images must be pinned by digest.'
        if [[ $fetch == true ]]; then "${clean[@]}" docker pull "$image" || die "Cannot pull $image"; fi
        "${clean[@]}" docker image inspect "$image" >/dev/null 2>&1 || die "Missing local image: $image"
    done < <(printf '%s\n' "$images" "$proxy_images" | sort -u)
    for input in postgres/ca.crt auth/signing-cert.pem auth/signing-key.pem \
        auth/seed-data/applications.json auth/seed-data/migrations/manifest.json; do
        [[ -s $configuration/$input && -f $configuration/$input ]] || die "Missing installation input: $input"
    done
}

verify_https() {
    local body path
    local -a request=(curl --silent --fail --noproxy '*' --connect-timeout 3 --max-time 8
        --retry 5 --retry-all-errors --retry-max-time 20 --resolve "$host:443:$bind")
    if [[ $mode == private ]]; then request+=(--cacert "$state/caddy/public/helix-root-ca.crt"); fi
    body=$("${request[@]}" "$origin/proxy-health") && [[ $body == 'proxy running' ]] || return 1
    "${request[@]}" "$origin/" >/dev/null || return 1
    body=$("${request[@]}" "$origin/admin/") && [[ $body == *'<base href="/admin/">'* ]] || return 1
    for path in /assets/config/environment.json /admin/assets/config/environment.json; do
        "${request[@]}" "$origin$path" |
            jq -e --arg origin "$origin" '.authUrl == ($origin + "/identity") and .apiUrl == ($origin + "/platform")' \
                >/dev/null || return 1
    done
    "${request[@]}" "$origin/platform/health" >/dev/null || return 1
    "${request[@]}" "$origin/identity/.well-known/openid-configuration" |
        jq -e --arg issuer "$origin/identity" '.issuer == $issuer' >/dev/null
}

replace_web() {
    local release=$1
    if (( ${#changed[@]} )); then
        compose_app "$release" up -d --no-deps --wait --wait-timeout 90 --pull never "${changed[@]}" 2>/dev/null ||
            return 1
    fi
    verify_https
}

verify_bundle
candidate=$state/releases/$version
if [[ -e $candidate ]]; then
    installed_digest=$(jq -er '.sha256' "$candidate/release.json") || die 'The staged release metadata is invalid.'
    [[ $installed_digest == "$expected_archive" ]] || die 'This version already has a different signed archive.'
    cmp -s "$scratch/runtime/release.json" "$candidate/release.json" && verify_files "$candidate" ||
        die 'The staged release does not match the verified package.'
else
    mv -T -- "$scratch/runtime" "$candidate"
fi

ledger=$state/deployment.json
active= pending=
if [[ -f $ledger ]]; then
    active=$(jq -r '.active // ""' "$ledger")
    pending=$(jq -r '.pending // ""' "$ledger")
    [[ -z $active || $active =~ $version_pattern ]] || die 'Invalid active release.'
    [[ -z $pending || $pending == "$version" ]] || die 'Retry the pending release before applying another version.'
else
    assert_unused_projects
fi
case "$operation" in
    install) [[ -z $active ]] || die 'Helix is installed. Use helix update.' ;;
    update) [[ -n $active ]] || die 'Helix has no active release. Use helix install.' ;;
    '') ;;
    *) die 'Invalid operation.' ;;
esac

configuration=$state
if [[ -d $state/configuration || -n $setup ]]; then
    configuration=$state/configuration
fi
if [[ ! -d $configuration && -n $setup ]]; then
    [[ ! -f $ledger && ! -e $state/installation.env ]] || die 'Existing installation configuration cannot be regenerated.'
    source "$tool_dir/lib/initial-config.sh"
    initialize_configuration "$setup" "$candidate" "$configuration"
fi
settings=$configuration/installation.env
[[ -f $settings && ! -L $settings && $(stat -c '%u:%a' -- "$settings") == 0:600 ]] ||
    die 'installation.env must be a root-owned regular file with mode 0600.'
settings_hash=$(digest "$settings")
if [[ -f $ledger ]]; then
    [[ $(jq -er '.settings' "$ledger") == "$settings_hash" ]] || die 'The installation settings changed; applying releases is blocked.'
fi
install_env=(
    "HELIX_CADDY_STATE_DIR=$state/caddy" "HELIX_POSTGRES_CA_PATH=$configuration/postgres/ca.crt"
    "HELIX_AUTH_SIGNING_CERT_PATH=$configuration/auth/signing-cert.pem" "HELIX_AUTH_SIGNING_KEY_PATH=$configuration/auth/signing-key.pem"
    "HELIX_AUTH_SEED_DATA_PATH=$configuration/auth/seed-data"
)
origin= host= bind= mode=private
load_configuration
if [[ $active == "$version" ]]; then
    verify_https || die 'The active release failed the HTTPS checks.'
    printf 'Active Helix release: %s\n' "$version"
    exit 0
fi

changed=()
if [[ -n $active ]]; then
    oldest=$(printf '%s\n' "$active" "$version" | sort -V | sed -n '1p')
    [[ $oldest == "$active" ]] || die 'An older release cannot replace the active version.'
    previous=$state/releases/$active
    verify_files "$previous" || die 'The active release files have changed.'
    jq -e --slurpfile previous "$previous/release.json" '
        (.files | del(."images.json")) == ($previous[0].files | del(."images.json"))
    ' "$candidate/release.json" >/dev/null || die 'Only web image changes are allowed in this phase.'
    updates=$(jq -er --slurpfile previous "$previous/images.json" '
        if del(."web-ui", ."web-ui-admin") == ($previous[0] | del(."web-ui", ."web-ui-admin"))
        then [to_entries[] | select(.value != $previous[0][.key]) | .key] | join("\n")
        else error("Non-web image changes are blocked")
        end
    ' "$candidate/images.json") || die 'Only web image changes are allowed in this phase.'
    if [[ -n $updates ]]; then mapfile -t changed <<< "$updates"; fi
    preflight "$previous" false
fi

preflight "$candidate" "$pull"
if [[ -z $active ]]; then
    status_write "$active" "$version" preparing-network
    compose_app "$candidate" up --no-start --no-deps --pull never nats 2>/dev/null ||
        die 'Cannot prepare the Compose network for HTTPS.'
    status_write "$active" "$version" starting-https
    "${clean[@]}" "${install_env[@]}" bash "$candidate/install-https.sh" \
        init "$host" "$bind" helix-core_helix "$mode" || die 'Cannot start HTTPS.'
    status_write "$active" "$version" starting-services
    compose_app "$candidate" up -d --wait --wait-timeout 180 --pull never 2>/dev/null ||
        die 'The application stack did not start or become healthy.'
    status_write "$active" "$version" verifying-installation
    verify_https || die 'The new installation failed the HTTPS checks.'
else
    status_write "$active" "$version" updating-web
    if ! replace_web "$candidate"; then
        status_write "$active" "$version" restoring-web
        replace_web "$previous" ||
            die 'The update failed and the previous release could not be verified. Retry the pending release.'
        status_write "$active" '' rollback-complete
        die 'The web update failed; the prior images were restored.'
    fi
fi
status_write "$version" '' confirmed
printf 'Active Helix release: %s\n' "$version"
