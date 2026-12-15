# TLS configuration for a dedicated Ubuntu PostgreSQL cluster.
postgres_tls_hostname=postgres.helix.internal
postgres_tls_include="include = 'helix/postgresql.conf' # Managed by Helix"

check_local_postgres_config() {
    local settings hba_rules
    settings=$("${psql_local[@]}" -Atqc \
        "SELECT concat_ws('|', current_setting('listen_addresses'), current_setting('ssl'),
           current_setting('ssl_cert_file'), current_setting('hba_file'))")
    [[ $settings == "localhost|on|/etc/ssl/certs/ssl-cert-snakeoil.pem|$config_dir/pg_hba.conf" ||
        $settings == "localhost|off|"*"|$config_dir/pg_hba.conf" ]] ||
        die 'PostgreSQL already has custom listener, TLS or client authentication settings. Use the DBA-managed setup.'
    hba_rules=$("${psql_local[@]}" -Atqc "SELECT count(*) FROM pg_hba_file_rules WHERE error IS NOT NULL OR (
        type <> 'local' AND NOT COALESCE(
            (address = '127.0.0.1' AND netmask = '255.255.255.255') OR
            (address = '::1' AND netmask = 'ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff'), false))")
    [[ $hba_rules == 0 ]] ||
        die 'PostgreSQL has custom network authentication rules. Use the DBA-managed setup.'
}

write_postgres_tls_files() (
    local staged
    staged=$(mktemp -d "$config_dir/.helix-tls.XXXXXX")
    trap 'rm -rf -- "$staged"' EXIT
    openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 3650 \
        -subj '/CN=Helix Local PostgreSQL CA' \
        -addext 'basicConstraints=critical,CA:TRUE,pathlen:0' \
        -addext 'keyUsage=critical,keyCertSign,cRLSign' \
        -keyout "$staged/ca.key" -out "$staged/ca.crt" >/dev/null 2>&1 ||
        die 'Could not generate the PostgreSQL CA.'
    openssl req -new -newkey rsa:3072 -sha256 -nodes -subj "/CN=$postgres_tls_hostname" \
        -keyout "$staged/server.key" -out "$staged/server.csr" >/dev/null 2>&1 ||
        die 'Could not generate the PostgreSQL server key.'
    printf 'basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=DNS:%s\n' \
        "$postgres_tls_hostname" > "$staged/server.ext"
    openssl x509 -req -in "$staged/server.csr" -CA "$staged/ca.crt" -CAkey "$staged/ca.key" \
        -CAcreateserial -days 825 -sha256 -extfile "$staged/server.ext" -out "$staged/server.crt" >/dev/null 2>&1 ||
        die 'Could not sign the PostgreSQL server certificate.'
    rm -- "$staged/server.csr" "$staged/server.ext" "$staged/ca.srl"
    cat > "$staged/postgresql.conf" <<EOF
listen_addresses = 'localhost,$address'
ssl = on
ssl_cert_file = '$managed/server.crt'
ssl_key_file = '$managed/server.key'
hba_file = '$managed/pg_hba.conf'
EOF
    cat > "$staged/pg_hba.conf" <<EOF
hostssl identity,platform helix_app,helix_migrator $address/32 scram-sha-256
hostssl identity,platform helix_app,helix_migrator 172.30.110.0/24 scram-sha-256
include "$config_dir/pg_hba.conf"
EOF
    printf '%s\n%s\n' "$marker" "$address" > "$staged/owner"
    chgrp postgres -- "$staged" "$staged/postgresql.conf" "$staged/pg_hba.conf" "$staged/server.crt" "$staged/server.key"
    chmod 0750 -- "$staged"
    chmod 0640 -- "$staged/postgresql.conf" "$staged/pg_hba.conf" "$staged/server.crt" "$staged/server.key"
    mv -T -- "$staged" "$managed"
    sync -f "$config_dir"
)

replace_postgres_config() {
    local source=$1 temporary
    temporary=$(mktemp "$config_dir/.helix-config.XXXXXX") || return
    if ! cp --preserve=mode,ownership -- "$source" "$temporary" ||
        ! sync -f "$temporary" || ! mv -Tf -- "$temporary" "$config"; then
        rm -f -- "$temporary"
        return 1
    fi
    sync -f "$config_dir"
}

restore_postgres_config() {
    if ! cmp -s -- "$config" "$managed/config.before"; then
        cmp -s -- "$config" "$managed/config.after" ||
            die 'PostgreSQL configuration changed during preparation. Helix did not overwrite it.'
        replace_postgres_config "$managed/config.before" ||
            die "Could not restore the PostgreSQL configuration from $managed/config.before."
    fi
    pg_ctlcluster 18 "$cluster_name" restart 9>&- ||
        die 'The original PostgreSQL configuration was restored, but the cluster did not restart.'
    rm -- "$managed/config.before" "$managed/config.after"
}

recover_postgres_config() {
    local config config_dir managed cluster_name owner
    config=$(jq -er --arg port "$port" \
        'select(.port == $port and .tls.ready == false) | .tls.config | strings' "$credentials") || return 1
    [[ $config =~ ^/etc/postgresql/18/([a-zA-Z0-9_-]+)/postgresql\.conf$ ]] || return 1
    cluster_name=${BASH_REMATCH[1]}
    config_dir=${config%/*}
    managed=$config_dir/helix
    owner=$(jq -er '.marker + "\n" + .tls.address' "$credentials") || return 1
    [[ -f $managed/config.before && -f $managed/config.after && ! -L $managed &&
        $(stat -c '%u:%a' -- "$managed") == 0:750 && $(<"$managed/owner") == "$owner" ]] || return 1
    restore_postgres_config
}

postgres_tls_active() {
    local active
    active=$("${psql_local[@]}" -Atqc \
        "SELECT concat_ws('|', current_setting('listen_addresses'), current_setting('ssl'),
            current_setting('ssl_cert_file'), current_setting('ssl_key_file'), current_setting('hba_file'))") ||
        return 1
    [[ $active == "localhost,$address|on|$managed/server.crt|$managed/server.key|$managed/pg_hba.conf" ]]
}

configure_postgres_tls() {
    if [[ ! -e $managed && ! -L $managed ]]; then
        write_postgres_tls_files
    fi
    [[ -d $managed && ! -L $managed && $(stat -c '%u:%a' -- "$managed") == 0:750 &&
        $(<"$managed/owner") == "$marker"$'\n'"$address" ]] ||
        die 'Existing PostgreSQL TLS files do not match this preparation or VM address.'

    if ! postgres_tls_active; then
        # Keep a durable snapshot until the server has restarted and its TLS has been verified.
        if ! grep -Fxq "$postgres_tls_include" "$config"; then
            cp --preserve=mode,ownership -- "$config" "$managed/config.before"
            cp --preserve=mode,ownership -- "$config" "$managed/config.after"
            printf '\n%s\n' "$postgres_tls_include" >> "$managed/config.after"
            sync -f "$managed"
            replace_postgres_config "$managed/config.after" || die 'Could not configure PostgreSQL TLS.'
        fi
        [[ -f $managed/config.before && -f $managed/config.after ]] ||
            die 'The managed PostgreSQL configuration is present but is not active. Review the cluster settings.'
        # Do not let the restarted postmaster inherit the Helix operation lock.
        if ! pg_ctlcluster 18 "$cluster_name" restart 9>&-; then
            restore_postgres_config
            die 'PostgreSQL did not start with the Helix TLS settings. The previous configuration was restored.'
        fi
    fi
    if ! postgres_tls_active ||
        ! check_initial_databases "$work" "$managed/ca.crt" "$address" "$postgres_tls_hostname" "$port" \
            "$app_password" "$migrator_password"; then
        if [[ -f $managed/config.before && -f $managed/config.after ]]; then
            restore_postgres_config
            die 'PostgreSQL TLS verification failed. The previous configuration was restored.'
        fi
        die 'PostgreSQL TLS verification failed.'
    fi
    save_postgres_preparation '.tls.ready = true' < "$credentials"
    rm -f -- "$managed/config.before" "$managed/config.after"
}
