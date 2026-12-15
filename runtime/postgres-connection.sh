# Validate the same TLS connections during host preparation and installation.
check_initial_databases() (
    local directory=$1 ca=$2 address=$3 hostname=$4 port=$5 app_password=$6 migrator_password=$7
    local pgpass database role empty
    pgpass=$(mktemp "$directory/postgres.pgpass.XXXXXX") || die 'Could not create a PostgreSQL credentials file.'
    trap 'rm -f -- "$pgpass"' EXIT
    {
        printf '%s:%s:*:helix_app:%s\n' "$hostname" "$port" "$app_password"
        printf '%s:%s:*:helix_migrator:%s\n' "$hostname" "$port" "$migrator_password"
    } > "$pgpass" || die 'Could not write PostgreSQL connection credentials.'
    for database in identity platform; do
        for role in helix_app helix_migrator; do
            empty=$(env -i "PATH=$PATH" "PGPASSFILE=$pgpass" "PGHOST=$hostname" "PGHOSTADDR=$address" \
                "PGPORT=$port" PGSSLMODE=verify-full "PGSSLROOTCERT=$ca" PGCONNECT_TIMEOUT=5 \
                psql -X -w -A -t -v ON_ERROR_STOP=1 -d "$database" -U "$role" \
                -c "SELECT NOT EXISTS (
                    SELECT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
                    WHERE c.relkind IN ('r','p','m','v','S','f') AND n.nspname !~ '^pg_' AND n.nspname <> 'information_schema'
                );") || die "Could not verify local PostgreSQL access for $role to $database."
            [[ $empty == t ]] || die "Initial installation requires a fresh $database database."
        done
    done
)
