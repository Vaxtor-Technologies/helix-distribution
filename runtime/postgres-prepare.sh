# Provision a fresh local PostgreSQL cluster using verified release scripts.
save_postgres_preparation() {
    local temporary
    temporary=$(mktemp "$state/.postgres-passwords.XXXXXX")
    if ! jq "$@" > "$temporary"; then
        rm -f -- "$temporary"
        die 'Could not save PostgreSQL preparation state.'
    fi
    sync -f "$temporary"
    mv -T -- "$temporary" "$credentials"
    sync -f "$state"
}

prepare_local_postgres() {
    local tool database version cluster marker phase role_count owned_roles database_count owner create_database
    local app_password migrator_password saved_app saved_migrator
    local credentials=$state/postgres-passwords.json port=$postgres_port address=$bind_ip
    local config config_dir cluster_name managed shared_databases
    for tool in psql runuser setsid flock sync ip pg_lsclusters pg_ctlcluster; do
        command -v "$tool" >/dev/null || die "Missing prerequisite: $tool"
    done
    [[ ! -L $state ]] || die 'The state directory cannot be a symbolic link.'
    mkdir -p -- "$state"
    [[ $(stat -c '%u:%a' -- "$state") == 0:700 ]] || die 'The state directory must be root-owned with mode 0700.'
    exec 9>/run/lock/helix-distribution.lock
    flock -xn 9 || die 'Another Helix installation, update or database preparation is in progress.'
    [[ ! -e $state/deployment.json && ! -e $state/configuration/installation.env && ! -e $state/installation.env ]] ||
        die 'PostgreSQL preparation is only for a fresh Helix installation.'

    if [[ -e $credentials || -L $credentials ]]; then
        read_postgres_passwords "$credentials"
        [[ -n $port ]] || port=$(jq -er '.port | strings' "$credentials")
        [[ -n $address ]] || address=$(jq -r '.tls.address // empty' "$credentials")
    elif [[ -z $port ]]; then
        port=$(pg_lsclusters --no-header 18 | awk '$1 == 18 && $4 == "online" && $5 == "postgres" {print $3}')
    fi
    [[ $port =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) ||
        die 'Could not select one online PostgreSQL 18 cluster. Use --postgres-port PORT.'
    [[ -n $address ]] || address=$(detect_interface_address)
    [[ $address =~ ^[0-9.]+$ ]] && ip -j -4 address show scope global |
        jq -e --arg address "$address" 'any(.[] | .addr_info[]; .local == $address)' >/dev/null ||
        die 'Could not select a VM IPv4 address. Use --bind-ip IPV4 with a local interface address.'
    [[ $address != 172.30.110.* ]] || die 'The VM interface conflicts with the Helix Docker subnet.'

    local -a psql_local=(runuser -u postgres -- env -i "PATH=$PATH" LC_ALL=C
        'PGOPTIONS=-c password_encryption=scram-sha-256' psql -X -w -v ON_ERROR_STOP=1
        -h /var/run/postgresql -p "$port" -d postgres)
    if ! version=$("${psql_local[@]}" -Atqc 'SHOW server_version_num'); then
        [[ -f $credentials ]] && recover_postgres_config ||
            die 'Could not connect as postgres on the local PostgreSQL Unix socket.'
        version=$("${psql_local[@]}" -Atqc 'SHOW server_version_num')
    fi
    [[ $version =~ ^18[0-9]{4}$ ]] || die 'Automatic preparation requires PostgreSQL 18.'
    cluster=$("${psql_local[@]}" -Atqc 'SELECT system_identifier FROM pg_control_system()')
    [[ $cluster =~ ^[0-9]+$ ]] || die 'Could not identify the local PostgreSQL cluster.'
    config=$("${psql_local[@]}" -Atqc 'SHOW config_file')
    [[ $config =~ ^/etc/postgresql/18/([a-zA-Z0-9_-]+)/postgresql\.conf$ && -f $config && ! -L $config ]] ||
        die 'Automatic TLS requires an Ubuntu PostgreSQL 18 cluster with a regular postgresql.conf. Use the DBA-managed setup.'
    cluster_name=${BASH_REMATCH[1]}
    config_dir=${config%/*}
    managed=$config_dir/helix
    shared_databases=$("${psql_local[@]}" -Atqc \
        "SELECT count(*) FROM pg_database WHERE NOT datistemplate AND datname NOT IN ('postgres', 'identity', 'platform')")
    [[ $shared_databases == 0 ]] || die 'Automatic TLS requires a dedicated PostgreSQL cluster. Use the DBA-managed setup.'

    # Check that the signed scripts support safe retries before changing the cluster.
    for database in identity platform; do
        create_database="^CREATE DATABASE $database OWNER helix_migrator;"$'\r?$'
        [[ $(grep -Ec "$create_database" "$work/postgres/provision-$database.sql") == 1 ]] ||
            die "The signed $database script does not support automated preparation. Use helix postgres scripts."
    done

    role_count=$("${psql_local[@]}" -Atqc \
        "SELECT count(*) FROM pg_roles WHERE rolname IN ('helix_app', 'helix_migrator', 'helix_admin')")
    database_count=$("${psql_local[@]}" -Atqc \
        "SELECT count(*) FROM pg_database WHERE datname IN ('identity', 'platform')")
    if [[ -e $credentials || -L $credentials ]]; then
        read_postgres_passwords "$credentials"
        marker=$(jq -er --arg cluster "$cluster" --arg port "$port" \
            'select(.cluster == $cluster and .port == $port) | .marker | strings | select(test("\\A[a-f0-9]{32}\\z"))' \
            "$credentials") || die 'The saved PostgreSQL preparation belongs to a different cluster or port, or is invalid.'
        phase=$(jq -er '.phase' "$credentials")
        jq -e --arg version "$selected" '.phase == "complete" or .version == $version' "$credentials" >/dev/null ||
            die 'Retry PostgreSQL preparation with the release that started it.'
        jq -e --arg config "$config" --arg address "$address" \
            '.tls == null or (.tls.config == $config and .tls.address == $address)' "$credentials" >/dev/null ||
            die 'Saved PostgreSQL TLS preparation does not match the cluster configuration or VM address.'
        if [[ -n $postgres_passwords ]]; then
            saved_app=$app_password saved_migrator=$migrator_password
            read_postgres_passwords "$postgres_passwords"
            [[ $app_password == "$saved_app" && $migrator_password == "$saved_migrator" ]] ||
                die 'Preparation already has saved credentials. Retry without --postgres-passwords.'
        fi
    else
        [[ $role_count == 0 && $database_count == 0 ]] ||
            die 'Existing Helix roles or databases were not created by this preparation. Use the existing DBA-managed setup.'
        [[ ! -e $managed && ! -L $managed ]] || die 'An unmanaged PostgreSQL TLS directory already exists.'
        check_local_postgres_config
        if [[ -n $postgres_passwords ]]; then
            read_postgres_passwords "$postgres_passwords"
        else
            app_password=$(openssl rand -hex 24)
            migrator_password=$(openssl rand -hex 24)
        fi
        [[ $app_password != "$migrator_password" ]] || die 'Choose distinct passwords for the two PostgreSQL roles.'
        marker=$(openssl rand -hex 16)
        phase=roles
        printf '%s\n' "$app_password" "$migrator_password" |
            save_postgres_preparation -Rn --arg cluster "$cluster" --arg port "$port" \
                --arg marker "$marker" --arg version "$selected" \
                '[inputs] | {app:.[0], migrator:.[1], $cluster, $port, $marker, $version, phase:"roles"}'
    fi

    if [[ ! -e $managed && ! -L $managed ]]; then
        check_local_postgres_config
    elif [[ ! -d $managed || -L $managed || $(stat -c '%u:%a' -- "$managed") != 0:750 ||
        $(<"$managed/owner") != "$marker"$'\n'"$address" ]]; then
        die 'Existing PostgreSQL TLS files do not match this preparation or VM address.'
    fi

    if [[ $phase == roles && $role_count == 0 && $database_count == 0 ]]; then
        # Commit the roles and their ownership marker together so a retry can identify them.
        {
            cat -- "$work/postgres/create-roles.sql"
            printf '\nCOMMENT ON ROLE %s IS '\''Helix preparation %s'\'';\n' \
                helix_app "$marker" helix_migrator "$marker" helix_admin "$marker"
        } | "${psql_local[@]}" -q --single-transaction -f -
    fi
    owned_roles=$("${psql_local[@]}" -Atqc "SELECT count(*) FROM pg_roles
        WHERE rolname IN ('helix_app', 'helix_migrator', 'helix_admin')
        AND shobj_description(oid, 'pg_authid') = 'Helix preparation $marker'")
    [[ $owned_roles == 3 ]] || die 'The local PostgreSQL roles do not match this Helix preparation.'

    case "$phase" in
        roles)
            [[ $database_count == 0 ]] || die 'Unexpected databases found before Helix provisioning.'
            [[ $app_password != "$migrator_password" ]] || die 'Choose distinct passwords for the two PostgreSQL roles.'
            # psql hashes each password before sending it to the server. Detach from
            # the terminal so both confirmations are read from the protected pipe.
            printf '%s\n' "$app_password" "$app_password" "$migrator_password" "$migrator_password" |
                setsid --wait "${psql_local[@]}" -q --single-transaction \
                    -c '\password helix_app' -c '\password helix_migrator'
            save_postgres_preparation '.phase = "identity"' < "$credentials"
            phase=identity ;;
        identity|platform|complete) ;;
        *) die 'Invalid local PostgreSQL preparation phase.' ;;
    esac

    for database in identity platform; do
        owner=$("${psql_local[@]}" -Atqc \
            "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = '$database'")
        if [[ $phase == "$database" ]]; then
            if [[ -z $owner ]]; then
                "${psql_local[@]}" -q -f - < "$work/postgres/provision-$database.sql"
            else
                [[ $owner == helix_migrator ]] || die "Database $database is not owned by the prepared Helix role."
                # CREATE DATABASE cannot be transactional. If a prior run created it,
                # reapply only the idempotent grants from the verified script.
                create_database="^CREATE DATABASE $database OWNER helix_migrator;"$'\r?$'
                sed -E "/$create_database/d" "$work/postgres/provision-$database.sql" |
                    "${psql_local[@]}" -q -f -
            fi
            if [[ $database == identity ]]; then phase=platform; else phase=complete; fi
            save_postgres_preparation --arg phase "$phase" '.phase = $phase' < "$credentials"
        else
            [[ $owner == helix_migrator ]] || die "The prepared $database database is missing or has an unexpected owner."
        fi
    done
    save_postgres_preparation --arg config "$config" --arg address "$address" \
        --arg host "$postgres_tls_hostname" --arg ca "$managed/ca.crt" \
        '.tls //= {$config, $address, $host, $ca, ready:false}' < "$credentials"
    configure_postgres_tls
    printf 'PostgreSQL databases prepared: identity and platform. TLS verified.\nCredentials file: %s\n' "$credentials"
}
