# Called with the installation lock held. Caddy creates the shared Compose
# network and provides the private CA before the application mounts its trust directory.
start_https() {
    local release=$1 data=$state/caddy/data public=$state/caddy/public
    local authority=$state/caddy/data/caddy/pki/authorities/local
    local attempt cert ca_hash
    [[ ! -L $state/caddy && ! -L $data && ! -L $public ]] || die 'Invalid HTTPS state path.'
    install -d -m 0700 -- "$state/caddy" "$data"
    install -d -m 0755 -- "$public"
    if [[ ! -f $data/.helix-caddy-data ]]; then
        [[ -z $(find "$data" -mindepth 1 -maxdepth 1 -print -quit) ]] ||
            die 'Uninitialized HTTPS data already exists. Restore its matching installation state.'
        touch -- "$data/.helix-caddy-data"
    fi

    compose_app "$release" up -d --no-deps --pull never caddy || die 'Cannot start HTTPS.'
    if [[ $mode == private ]]; then
        for ((attempt = 0; attempt < 30; attempt++)); do
            [[ -f $data/.helix-ca-initialized && -s $authority/root.crt ]] && break
            sleep 1
        done
        [[ -f $data/.helix-ca-initialized && -s $authority/root.crt ]] ||
            die 'Caddy did not initialize its CA. Check the helix-core-caddy-1 logs.'
        cert=$(mktemp "$public/.root.XXXXXX")
        install -m 0644 -- "$authority/root.crt" "$cert"
        ca_hash=$(openssl x509 -in "$cert" -noout -subject_hash)
        mv -T -- "$cert" "$public/helix-root-ca.crt"
        ln -sfn -- helix-root-ca.crt "$public/$ca_hash.0"
        curl -q --silent --fail --noproxy '*' --connect-timeout 2 --max-time 5 \
            --retry 5 --retry-all-errors --retry-max-time 15 \
            --resolve "$host:443:$bind" --cacert "$public/helix-root-ca.crt" \
            "$origin/proxy-health" >/dev/null || die 'The private HTTPS entry point did not become ready.'
    fi
}
