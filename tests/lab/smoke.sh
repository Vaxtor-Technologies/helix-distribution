#!/usr/bin/env bash
set -euo pipefail
umask 077

die() { printf 'Helix lab: %s\n' "$*" >&2; exit 1; }
mode=$1
case "$mode" in
    LAB) [[ $# == 1 ]] || die 'LAB takes no arguments.' ;;
    A1) [[ $# == 1 || $# == 2 ]] || die 'A1 takes an optional package directory.' ;;
    Z2) [[ $# == 4 ]] || die 'Z2 requires PACKAGE_DIR PAGES_URL PACKAGE_BASE_URL or PACKAGE_DIR --private REPO.' ;;
    *) die 'Unknown lab mode.' ;;
esac

started=$SECONDS
work=$(mktemp -d)
lab=
cleanup() {
    local result=$?
    trap - EXIT
    if [[ -n $lab ]]; then
        if (( result )); then
            docker exec "$lab" systemctl --no-pager --failed || true
            docker exec "$lab" docker ps -a \
                --format '{{.Names}} {{.Status}}' || true
        fi
        docker rm -fv "$lab" >/dev/null || result=1
    fi
    rm -rf -- "$work"
    printf 'Helix lab %s: %ss (exit %s).\n' "$mode" "$((SECONDS - started))" "$result"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

fetch() {
    curl -q --proto '=https' --proto-redir '=https' --fail --silent --show-error --location \
        --connect-timeout 10 --max-time 60 --max-filesize 16777216 "$1" -o "$2"
}

if [[ $mode == A1 && $# == 1 ]]; then
    openssl genpkey -algorithm ED25519 -out "$work/private.pem"
    openssl pkey -in "$work/private.pem" -pubout -out "$work/public.pem"
    bash release_build/build_release.sh v0.0.0 "$work/private.pem" "$work/public.pem" "$work/package"
    package=$work/package
elif [[ $mode != LAB ]]; then
    package=$(realpath -e -- "$2")
fi

if [[ $mode != LAB ]]; then
    version=$(jq -er '.version | select(test("\\Av(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\z"))' "$package/release.json")
    if tar -xOf "$package/helix-$version.tar.gz" images.json |
        jq -e 'any(.[]; startswith("gitlab.vaxtor.com:5050/"))' >/dev/null; then
        : "${HELIX_REGISTRY_USER:?Set HELIX_REGISTRY_USER for the private GitLab images}"
        : "${HELIX_REGISTRY_PASSWORD:?Set HELIX_REGISTRY_PASSWORD for the private GitLab images}"
    fi
fi
online=false
if [[ $mode == Z2 && $3 == --private ]]; then
    mkdir -- "$work/downloaded"
    gh release download "$version" --repo "$4" --dir "$work/downloaded"
    for file in bootstrap.sh release.json release.json.sig "helix-$version.tar.gz" \
        create-roles.sql provision-identity.sql provision-platform.sql; do
        cmp -- "$work/downloaded/$file" "$package/$file" || die "Published asset differs: $file"
    done
    package=$work/downloaded
elif [[ $mode == Z2 ]]; then
    online=true
    pages=${3%/}
    packages=${4%/}
    for file in bootstrap.sh release.json release.json.sig "helix-$version.tar.gz" \
        create-roles.sql provision-identity.sql provision-platform.sql; do
        fetch "$packages/$version/$file" "$work/download"
        cmp -- "$work/download" "$package/$file" || die "Published asset differs: $file"
    done
    fetch "$pages/install" "$work/install"
fi

docker build --quiet --tag helix-distribution-lab:local tests/lab
# Anonymous volumes give the inner overlay driver a filesystem outside the outer writable layer.
lab=$(docker run --detach --privileged --cgroupns=private \
    --volume /var/lib/docker --volume /var/lib/containerd \
    --tmpfs /run --tmpfs /run/lock --publish 127.0.0.1::443 helix-distribution-lab:local)
inside() { docker exec "$lab" "$@"; }
lab_is_ready() {
    [[ $(inside cat /proc/1/comm) == systemd ]] &&
        inside systemctl is-active --quiet docker.service postgresql@18-main.service &&
        inside docker info --format '{{.ServerVersion}}' >/dev/null &&
        inside pg_isready --quiet
}
for ((waited=0; waited<60; waited++)); do
    if lab_is_ready 2>/dev/null; then break; fi
    sleep 1
done
lab_is_ready || die 'systemd, the inner Docker daemon or PostgreSQL did not start.'
[[ $(inside docker info --format '{{.ID}}') != "$(docker info --format '{{.ID}}')" ]] ||
    die 'The laboratory does not have a separate Docker daemon.'
[[ -z $(inside docker image ls -q) ]] || die 'The inner daemon is not clean.'
printf 'PASS LAB-001 smoke: systemd, independent Docker daemon and PostgreSQL are active.\n'
[[ $mode != LAB ]] || exit 0

if [[ -n ${HELIX_REGISTRY_USER:-} || -n ${HELIX_REGISTRY_PASSWORD:-} ]]; then
    : "${HELIX_REGISTRY_USER:?Set HELIX_REGISTRY_USER and HELIX_REGISTRY_PASSWORD together}"
    : "${HELIX_REGISTRY_PASSWORD:?Set HELIX_REGISTRY_USER and HELIX_REGISTRY_PASSWORD together}"
    printf '%s\n' "$HELIX_REGISTRY_PASSWORD" | docker exec -i "$lab" \
        docker login gitlab.vaxtor.com:5050 --username "$HELIX_REGISTRY_USER" --password-stdin
    unset HELIX_REGISTRY_PASSWORD
fi

address=$(inside ip -j -4 addr show dev eth0 | jq -er '.[0].addr_info[] | select(.scope == "global") | .local')
hostname=helix-lab.example.test
if ! $online; then
    docker cp "$package" "$lab:/package"
    inside bash /package/bootstrap.sh
    source_flags=(--package /package)
    pull_flags=(--pull)
else
    docker cp "$work/install" "$lab:/tmp/helix-install"
    inside bash /tmp/helix-install --version "$version"
    source_flags=(--version "$version")
    pull_flags=()
fi
[[ $(inside helix version) == *"$version"* ]] || die 'Unexpected installed CLI version.'
inside helix postgres prepare "${source_flags[@]}" --bind-ip "$address"
inside helix install "${source_flags[@]}" "${pull_flags[@]}" \
    --non-interactive --hostname "$hostname" --bind-ip "$address" --tls private
inside helix status
# shellcheck disable=SC2016 # jq expands its own variable.
inside jq -e --arg version "$version" \
    '.active == $version and .pending == null and .phase == "confirmed"' /var/lib/helix/deployment.json >/dev/null
inside cat "/var/lib/helix/releases/$version/release.json" | cmp -- "$package/release.json" -

inside helix ca > "$work/ca.pem"
binding=$(docker port "$lab" 443/tcp)
curl_local() {
    curl -q --fail --silent --show-error --noproxy '*' --max-time 15 \
        --cacert "$work/ca.pem" --connect-to "$hostname:443:$binding" "$@"
}
origin=https://$hostname
[[ $(curl_local "$origin/proxy-health") == 'proxy running' ]]
curl_local "$origin/admin/" -o "$work/admin.html"
grep -q '<base href="/admin/">' "$work/admin.html"
curl_local "$origin/platform/health" -o /dev/null
curl_local "$origin/identity/.well-known/openid-configuration" |
    jq -e --arg issuer "$origin/identity" '.issuer == $issuer' >/dev/null
printf 'PASS %s: installed %s with Helix and verified HTTPS from the runner.\n' "$mode" "$version"

verify_sign_in() {
    local token status login="$origin/identity/Identity/Account/Login"
    curl_local --cookie-jar "$work/cookies" "$login" -o "$work/login.html"
    token=$(python3 - "$work/login.html" <<'PY'
from html.parser import HTMLParser
from pathlib import Path
import sys

class LoginForm(HTMLParser):
    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if tag == "input" and fields.get("name") == "__RequestVerificationToken":
            print(fields["value"])

LoginForm().feed(Path(sys.argv[1]).read_text())
PY
)
    [[ -n $token ]] || die 'The sign-in form did not return a verification token.'
    inside sed -n 's/^Helix initial password: //p' \
        /var/lib/helix/configuration/initial-credentials.txt | tr -d '\r\n' > "$work/password"
    [[ -s $work/password ]] || die 'Missing generated administrator password.'
    status=$(curl_local --cookie "$work/cookies" --dump-header "$work/sign-in.headers" \
        --data-urlencode 'Input.Email=admin@vaxtor.com' --data-urlencode "Input.Password@$work/password" \
        --data-urlencode "__RequestVerificationToken=$token" \
        --output /dev/null --write-out '%{http_code}' "$login?returnUrl=%2Fadmin%2F")
    [[ $status == 302 ]] || die 'Administrator sign-in did not redirect.'
    tr -d '\r' < "$work/sign-in.headers" | grep -ix 'location: /admin/' >/dev/null ||
        die 'Administrator sign-in did not return to the requested page.'
    printf 'PASS %s: the initial administrator can sign in.\n' "$mode"
}
verify_sign_in
