backup_home=/etc/helix-backup
backup_policy_path=$backup_home/policy.json
backup_units=/etc/systemd/system

backup_lock() {
    exec 9>/run/lock/helix-distribution.lock
    flock -xn 9 || die 'Another Helix installation, update or backup is in progress.'
}

backup_cluster() {
    local credentials=$state/postgres-passwords.json cluster details
    [[ -d $state && ! -L $state && $(stat -c '%u:%a' -- "$state") == 0:700 &&
        -f $credentials && ! -L $credentials && $(stat -c '%u:%a' -- "$credentials") == 0:600 ]] ||
        die 'Backups require protected local preparation state from helix postgres prepare.'
    port=$(jq -er 'select(.phase == "complete") | .port | strings | select(test("\\A[1-9][0-9]{0,4}\\z"))' \
        "$credentials") || die 'Local PostgreSQL preparation is incomplete or invalid.'
    (( port <= 65535 )) || die 'Invalid prepared PostgreSQL port.'
    cluster=$(jq -er '.cluster | strings | select(test("\\A[0-9]+\\z"))' "$credentials") ||
        die 'Invalid prepared PostgreSQL cluster identifier.'

    psql_local=(runuser -u postgres -- env -i "PATH=$PATH" LC_ALL=C
        psql -X -w -v ON_ERROR_STOP=1 -h /var/run/postgresql -p "$port" -d postgres -Atq)
    details=$("${psql_local[@]}" -v "cluster=$cluster" <<'SQL'
SELECT json_build_object('path', current_setting('data_directory'),
                         'config', current_setting('config_file'),
                         'archive', current_setting('archive_mode'),
                         'command', current_setting('archive_command'))
FROM pg_control_system()
WHERE system_identifier::text = :'cluster'
  AND current_setting('server_version_num')::integer / 10000 = 18
  AND NOT pg_is_in_recovery()
  AND (SELECT count(*) FROM pg_database WHERE datname IN ('identity', 'platform')) = 2
  AND NOT EXISTS (SELECT FROM pg_tablespace WHERE spcname NOT IN ('pg_default', 'pg_global'))
  AND NOT EXISTS (
    SELECT FROM pg_database WHERE NOT datistemplate AND datname NOT IN ('postgres', 'identity', 'platform')
  );
SQL
    ) || die 'Could not verify the prepared local PostgreSQL cluster.'
    data_path=$(jq -er '.path | select(startswith("/") and (contains("\n") | not))' <<<"$details") ||
        die 'The prepared PostgreSQL primary must be dedicated to Helix and use only its default tablespaces.'
    pg_config=$(jq -er '.config' <<<"$details")
    archive_mode=$(jq -er '.archive' <<<"$details")
    archive_command=$(jq -er '.command' <<<"$details")
}

backup_repository() {
    local mode= os_user=()
    if [[ -f $backup_policy_path ]]; then
        mode=$(jq -er '.repository.type' "$backup_policy_path") || return 1
        if [[ $mode == nas ]]; then
            local path mount source
            path=$(jq -er '.repository.path' "$backup_policy_path") || return 1
            mount=$(jq -er '.repository.mount' "$backup_policy_path") || return 1
            source=$(jq -er '.repository.source' "$backup_policy_path") || return 1
            [[ $(findmnt -rn -o SOURCE --mountpoint "$mount") == "$source" &&
               $(findmnt -rn -o TARGET --target "$path") == "$mount" ]] || return 1
        fi
    fi
    if (( EUID == 0 )); then os_user=(runuser -u postgres --); fi
    backrest=("${os_user[@]}" env -i "PATH=$PATH" LC_ALL=C pgbackrest --stanza=helix)
    if [[ $mode == local || $mode == nas ]]; then
        backrest+=(--config="$backup_home/pgbackrest.conf" --config-include-path="$backup_home/no-includes")
    fi
}

backup_catalog() {
    "${backrest[@]}" --repo=1 --output=json info | jq -ce 'map(select(.name == "helix")) | first // empty'
}

backup_require_base() {
    [[ ! -e $backup_home/needs-base ]] &&
        jq -e 'select(.status.code == 0) | (.db | last | .id) as $current |
            $current != null and any(.backup[]?; .type == "full" and
                .database.id == $current and .error != true)' <<<"$1" >/dev/null ||
        die 'No usable base backup found. Check helix backup status before using helix backup create --full.'
}

backup_create() {
    local type=$1 catalog options=(--no-expire-auto)
    [[ $archive_mode == on ]] || die 'Enable WAL archiving before creating a PostgreSQL backup.'
    if [[ $type == incr ]]; then
        catalog=$(backup_catalog) || die 'Could not read the backup catalog.'
        backup_require_base "$catalog"
    fi
    if [[ -f $backup_policy_path ]]; then
        backup_capacity check
        if [[ $type == full ]]; then backup_full_capacity; fi
        options+=(--repo1-retention-full="$(jq -er '.retainFull' "$backup_policy_path")")
    fi
    "${backrest[@]}" --repo=1 --pg1-path="$data_path" --pg1-port="$port" --pg1-socket-path=/var/run/postgresql \
        --type="$type" --archive-check --online --repo1-block --repo1-bundle "${options[@]}" backup ||
        die 'PostgreSQL backup failed. Check the pgBackRest log and repository.'
    if [[ $type == full ]]; then rm -f -- "$backup_home/needs-base"; fi
    # Keep recovery-point archives by default until the operator explicitly expires them.
    if [[ -f $backup_policy_path ]]; then backup_capacity observe; fi
}

postgres_backup() {
    local action=${1:-} port data_path pg_config archive_mode archive_command tool type=incr
    local -a psql_local backrest
    if (( $# )); then shift; fi
    if [[ $action == defaults && $# == 0 ]]; then backup_defaults; return; fi
    if [[ $action == archive && $# == 1 ]]; then
        [[ $(id -un) == postgres && $1 =~ ^pg_wal/([0-9A-F]{24}(\.[0-9A-F]{8}\.backup|\.partial)?|[0-9A-F]{8}\.history)$ ]] ||
            die 'Only PostgreSQL can archive a WAL segment.'
        backup_repository || die 'The configured backup destination is unavailable.'
        exec "${backrest[@]}" archive-push "$1"
    fi
    (( EUID == 0 )) || die 'Run helix backup as root on the installation host.'
    case "$action" in
        configure) [[ $# == 2 && $1 == --file ]] || die 'Use helix backup configure --file FILE.' ;;
        create)
            if [[ $# == 1 && $1 == --full ]]; then type=full
            elif (( $# )); then die 'Use helix backup create [--full].'; fi ;;
        forget-point) [[ $# == 1 && $1 =~ ^helix_[0-9]{8}T[0-9]{6}Z_[0-9a-f]{12}$ ]] ||
            die 'Use helix backup forget-point NAME.' ;;
        restore)
            if [[ $# == 3 && $1 == --latest-backup && $2 == --target ]]; then
                set -- --latest-backup '' "$2" "$3"
            fi
            [[ $# == 4 && ( $1 == --point || $1 == --time || $1 == --latest-backup ) && $3 == --target ]] ||
                die 'Use helix backup restore with --point NAME, --time UTC or --latest-backup and --target DIRECTORY.' ;;
        status|list|points|support|enable|disable|check|observe|scheduled|verify|expire|restore-point)
            (( $# == 0 )) || die "Use helix backup $action without options." ;;
        *) die 'See helix backup --help for backup commands.' ;;
    esac
    for tool in jq psql runuser flock; do
        command -v "$tool" >/dev/null || die "Missing prerequisite: $tool"
    done
    case "$action" in
        check|observe|support|points) ;;
        *) command -v pgbackrest >/dev/null || die 'Missing prerequisite: pgbackrest' ;;
    esac
    case "$action" in
        status|list|points|support|check|observe) ;;
        *) backup_lock ;;
    esac
    case "$action" in
        status)
            backup_cluster
            backup_capacity status
            if backup_repository; then
                "${backrest[@]}" --repo=1 info || die 'Could not read the Helix pgBackRest repository.'
            else
                die 'The configured backup destination is unavailable.'
            fi ;;
        configure) backup_cluster; configure_backup "$2" ;;
        enable|disable) backup_cluster; set_backup_enabled "$action" ;;
        check|observe|support) backup_cluster; backup_capacity "$action" ;;
        points)
            local -a receipts=()
            local receipt
            for receipt in "$backup_home"/points/*.json; do
                if [[ -f $receipt ]]; then receipts+=("$receipt"); fi
            done
            if (( ${#receipts[@]} )); then jq -s . "${receipts[@]}"; else printf '[]\n'; fi ;;
        forget-point)
            [[ -f $backup_home/points/$1.json ]] || die 'The restore point is not registered on this host.'
            rm -- "$backup_home/points/$1.json" ;;
        *)
            backup_repository || die 'The configured backup destination is unavailable.'
            case "$action" in
                create) backup_cluster; backup_create "$type" ;;
                scheduled) backup_cluster; scheduled_backup ;;
                list) "${backrest[@]}" --repo=1 info ;;
                verify) "${backrest[@]}" verify ;;
                expire) expire_backups ;;
                restore-point) backup_cluster; create_restore_point ;;
                restore) restore_postgres_backup "$1" "$2" "$4" ;;
            esac ;;
    esac
}
