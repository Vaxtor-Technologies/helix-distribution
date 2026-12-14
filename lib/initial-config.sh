# Called by install-release.sh after verifying the package and locking the host.
initialize_configuration() {
    local inputs=$1 release=$2 destination=$3
    local staged=$scratch/configuration templates=$release/auth/bootstrap
    local origin address mode postgres_host postgres_port app_password migrator_password
    local web_client admin_client admin_password grafana_password nats_password docs_password name
    [[ -d $inputs && $(stat -c '%u:%a' -- "$inputs") == 0:700 ]] || die 'The setup directory must be protected.'
    origin=$(jq -er '.origin' "$inputs/setup.json")
    address=$(jq -er '.address' "$inputs/setup.json")
    mode=$(jq -er '.tls' "$inputs/setup.json")
    postgres_host=$(jq -er '.postgresHost' "$inputs/setup.json")
    postgres_port=$(jq -er '.postgresPort' "$inputs/setup.json")
    app_password=$(<"$inputs/postgres-app.password")
    migrator_password=$(<"$inputs/postgres-migrator.password")
    local label='[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?'
    [[ $origin =~ ^https://$label(\.$label)+$ && $postgres_host =~ ^$label(\.$label)*$ &&
       $address =~ ^[0-9.]+$ && $mode =~ ^(private|public)$ && $postgres_port =~ ^[1-9][0-9]{0,4}$ ]] ||
        die 'Invalid installation settings.'
    (( postgres_port <= 65535 )) || die 'Invalid PostgreSQL port.'
    # This pilot accepts URL-safe passwords so the same values also work in
    # Compose dotenv and Npgsql connection strings without escaping changes.
    [[ $app_password =~ ^[a-zA-Z0-9_-]{16,}$ && $migrator_password =~ ^[a-zA-Z0-9_-]{16,}$ ]] ||
        die 'Use PostgreSQL passwords of at least 16 characters containing only letters, digits, _ or -.'
    [[ -s $inputs/postgres-ca.crt ]] || die 'The local PostgreSQL CA is required.'
    openssl x509 -in "$inputs/postgres-ca.crt" -noout >/dev/null 2>&1 ||
        die 'The PostgreSQL CA must begin with a PEM certificate.'
    command -v ip >/dev/null && command -v psql >/dev/null ||
        die 'Install iproute2 and the PostgreSQL client tools before the first installation.'
    ip -j -4 address show scope global | jq -e --arg address "$address" '
        any(.[] | .addr_info[]; .local == $address)
    ' >/dev/null || die 'The bind address must belong to this Linux host.'
    check_initial_databases "$inputs/postgres-ca.crt" "$address" "$postgres_host" "$postgres_port" \
        "$app_password" "$migrator_password"

    read -r web_client < /proc/sys/kernel/random/uuid
    read -r admin_client < /proc/sys/kernel/random/uuid
    admin_password=$(openssl rand -hex 24)
    admin_password="H!1$admin_password"
    grafana_password=$(openssl rand -hex 24)
    nats_password=$(openssl rand -hex 24)
    docs_password=$(openssl rand -hex 24)
    mkdir -p -- "$staged/auth/seed-data/migrations" "$staged/postgres"
    install -m 0644 -- "$inputs/postgres-ca.crt" "$staged/postgres/ca.crt"
    for name in roles.json tenants.json users.json; do
        install -m 0644 -- "$templates/$name" "$staged/auth/seed-data/$name"
    done
    jq -e --arg web "$web_client" --arg admin "$admin_client" --arg origin "$origin" '
        .items |= (map(select(.displayName == "Helix Web UI" or .displayName == "Helix Admin Web UI"))
            | if length != 2 then error("Expected both Helix browser clients") else . end
            | map(if .displayName == "Helix Web UI"
                then .id = $web | .clientId = $web | .redirectUris = [$origin] | .postLogoutRedirectUris = [$origin]
                else .id = $admin | .clientId = $admin | .redirectUris = [($origin + "/admin/")]
                    | .postLogoutRedirectUris = [($origin + "/admin/")] end))
    ' "$templates/applications.json" > "$staged/auth/seed-data/applications.json"
    jq --arg web "$web_client" '.items |= map(.clientId = $web)' "$templates/bootstrap.json" \
        > "$staged/auth/seed-data/bootstrap.json"
    jq '{baseline, files: []}' "$templates/migration-manifest.json" \
        > "$staged/auth/seed-data/migrations/manifest.json"
    chmod -R a+rX -- "$staged/auth/seed-data"

    if ! openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 3650 \
        -subj '/CN=Helix Auth signing' -addext 'keyUsage=critical,digitalSignature,keyEncipherment' \
        -keyout "$staged/auth/signing-key.pem" -out "$staged/auth/signing-cert.pem" 2>/dev/null; then
        die 'Could not generate the Auth signing material.'
    fi
    chmod 0644 -- "$staged/auth/signing-cert.pem"
    # The published Auth container runs as the standard .NET app UID.
    chown 1654:0 -- "$staged/auth/signing-key.pem"
    chmod 0400 -- "$staged/auth/signing-key.pem"

    {
        printf 'HELIX_PUBLIC_BASE_URL=%s\nHELIX_BIND_ADDRESS=%s\nHELIX_CADDY_TLS_MODE=%s\n' "$origin" "$address" "$mode"
        printf 'POSTGRES_HOST=%s\nPOSTGRES_PORT=%s\n' "$postgres_host" "$postgres_port"
        printf 'POSTGRES_APP_PASSWORD=%s\nPOSTGRES_MIGRATOR_PASSWORD=%s\n' "$app_password" "$migrator_password"
        printf 'HELIX_WEB_UI_CLIENT_ID=%s\nHELIX_WEB_UI_ADMIN_CLIENT_ID=%s\n' "$web_client" "$admin_client"
        printf "HELIX_AUTH_ADMIN_PASSWORD='%s'\n" "$admin_password"
        printf 'NATS_PASSWORD=%s\nGRAFANA_ADMIN_PASSWORD=%s\nHELIX_INTERNAL_DOCS_PASSWORD=%s\n' \
            "$nats_password" "$grafana_password" "$docs_password"
    } > "$staged/installation.env"
    printf 'Helix admin: admin@vaxtor.com\nHelix initial password: %s\nGrafana admin: admin\nGrafana initial password: %s\n' \
        "$admin_password" "$grafana_password" > "$staged/initial-credentials.txt"
    chmod 0600 -- "$staged/installation.env" "$staged/initial-credentials.txt"
    mv -T -- "$staged" "$destination"
    sync -f "$state"
}

check_initial_databases() {
    local ca=$1 address=$2 hostname=$3 port=$4 app_password=$5 migrator_password=$6
    local credentials=$scratch/postgres.pgpass database role empty
    {
        printf '%s:%s:*:helix_app:%s\n' "$hostname" "$port" "$app_password"
        printf '%s:%s:*:helix_migrator:%s\n' "$hostname" "$port" "$migrator_password"
    } > "$credentials"
    chmod 0600 -- "$credentials"
    for database in identity platform; do
        for role in helix_app helix_migrator; do
            empty=$(env -i "PATH=$PATH" "PGPASSFILE=$credentials" "PGHOST=$hostname" "PGHOSTADDR=$address" \
                "PGPORT=$port" PGSSLMODE=verify-full "PGSSLROOTCERT=$ca" PGCONNECT_TIMEOUT=5 \
                psql -X -w -A -t -v ON_ERROR_STOP=1 -d "$database" -U "$role" \
                -c "SELECT NOT EXISTS (
                    SELECT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                    WHERE c.relkind IN ('r','p','m','v','S','f') AND n.nspname !~ '^pg_' AND n.nspname <> 'information_schema'
                );") || die "Could not verify local PostgreSQL access for $role to $database."
            [[ $empty == t ]] || die "Initial installation requires a fresh $database database."
        done
    done
    rm -- "$credentials"
}
