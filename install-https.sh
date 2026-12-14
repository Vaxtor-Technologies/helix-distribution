#!/usr/bin/env bash
set -euo pipefail
umask 077

usage() {
    printf 'Usage: sudo bash %s {init HOST BIND_IPV4 NETWORK [private|public]|up|ca}\n' "$0" >&2
    exit 2
}

[[ ${EUID} == 0 ]] || { echo 'Run this tool as root on the Docker host.' >&2; exit 1; }
action=${1:-}
release=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
state=${HELIX_CADDY_STATE_DIR:-/var/lib/helix/caddy}
[[ $state == /* && $state != / && ! -L "$state" ]] || usage

if [[ $action == init ]]; then
    (( $# == 4 || $# == 5 )) || usage
    host=$2
    bind_address=$3
    network=$4
    mode=${5:-private}
    label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
    [[ ${#host} -le 253 && $host =~ ^$label(\.$label)+$ ]] || usage
    [[ $bind_address =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || usage
    IFS=. read -r -a octets <<< "$bind_address"
    for octet in "${octets[@]}"; do (( 10#$octet <= 255 )) || usage; done
    [[ $network =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ && $mode =~ ^(private|public)$ ]] || usage
    install -d -m 0700 -- "$state"
else
    (( $# == 1 )) || usage
    [[ $action == up || $action == ca ]] || usage
    [[ -d $state ]] || { echo 'HTTPS state is missing. Restore the installation backup.' >&2; exit 1; }
fi

exec 9>"$state/.lock"
flock -x 9
settings=$state/https.env
data=$state/data
if [[ $action == init ]]; then
    settings_tmp=$(mktemp "$state/.https.env.XXXXXX")
    printf 'HELIX_CADDY_HOST=%s\nHELIX_CADDY_BIND_ADDRESS=%s\nHELIX_CADDY_NETWORK=%s\nHELIX_CADDY_TLS_MODE=%s\n' \
        "$host" "$bind_address" "$network" "$mode" > "$settings_tmp"
    if [[ -e $settings ]]; then
        if ! cmp -s -- "$settings" "$settings_tmp"; then
            rm -- "$settings_tmp"
            echo 'HTTPS already has different settings. Use up with the existing installation.' >&2
            exit 1
        fi
        rm -- "$settings_tmp"
    else
        if [[ -e $data || -L $data ]]; then
            rm -- "$settings_tmp"
            echo 'Unconfigured HTTPS data already exists. Restore its matching settings.' >&2
            exit 1
        fi
        install -d -m 0700 -- "$data"
        touch "$data/.helix-caddy-data"
        mv -T -- "$settings_tmp" "$settings"
    fi
fi

[[ -s $settings && -f $data/.helix-caddy-data && ! -L $data ]] || {
    echo 'HTTPS state is incomplete. Restore the installation backup.' >&2
    exit 1
}

if [[ $action == ca ]]; then
    cat -- "$state/public/helix-root-ca.crt"
    exit
fi

unset HELIX_CADDY_HOST HELIX_CADDY_BIND_ADDRESS HELIX_CADDY_NETWORK HELIX_CADDY_TLS_MODE
export HELIX_CADDY_DATA_DIR=$data
if [[ -f $data/.helix-ca-initialized ]]; then
    for file in root.crt root.key intermediate.crt intermediate.key; do
        [[ -s $data/caddy/pki/authorities/local/$file ]] || {
            echo 'Caddy CA state is incomplete. Restore its backup.' >&2
            exit 1
        }
    done
fi
compose=(docker compose --project-name helix-https --env-file "$settings" -f "$release/compose.caddy.yaml")
"${compose[@]}" config --quiet
"${compose[@]}" up -d --pull never

install -d -m 0755 -- "$state/public"
if grep -qx 'HELIX_CADDY_TLS_MODE=private' "$settings"; then
    ready=false
    for ((attempt = 0; attempt < 30; attempt++)); do
        if [[ -f $data/.helix-ca-initialized ]]; then
            ready=true
            break
        fi
        sleep 1
    done
    if ! $ready || [[ ! -s $data/caddy/pki/authorities/local/root.crt ]]; then
        echo 'Caddy did not initialize its CA. Inspect docker logs helix-https-caddy-1.' >&2
        exit 1
    fi
    public_tmp=$(mktemp "$state/public/.root.XXXXXX")
    install -m 0644 -- "$data/caddy/pki/authorities/local/root.crt" "$public_tmp"
    ca_hash=$(openssl x509 -in "$public_tmp" -noout -subject_hash)
    mv -T -- "$public_tmp" "$state/public/helix-root-ca.crt"
    ln -sfn -- helix-root-ca.crt "$state/public/$ca_hash.0"
    host=$(sed -n 's/^HELIX_CADDY_HOST=//p' "$settings")
    bind_address=$(sed -n 's/^HELIX_CADDY_BIND_ADDRESS=//p' "$settings")
    [[ $bind_address != 0.0.0.0 ]] || bind_address=127.0.0.1
    curl --silent --show-error --fail --noproxy '*' --connect-timeout 2 --max-time 5 \
        --retry 5 --retry-all-errors --retry-max-time 15 \
        --resolve "$host:443:$bind_address" --cacert "$state/public/helix-root-ca.crt" \
        "https://$host/proxy-health"
    printf '\n'
fi
