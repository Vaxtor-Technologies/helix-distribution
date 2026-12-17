backup_defaults() {
    cat <<'JSON'
{
  "repository": { "type": "local", "path": "/srv/helix-backups/postgres" },
  "dailyAt": "03:00",
  "fullEveryDays": 28,
  "retainFull": 2,
  "minFreeGiB": 5,
  "warnFreePercent": 15
}
JSON
}

validate_backup_policy() {
    local file=$1
    [[ -f $file && $(stat -c '%s' -- "$file") -le 16384 ]] || die 'Select a backup policy JSON file of at most 16 KiB.'
    jq -sce --argjson defaults "$(backup_defaults)" '
        def integer($min; $max): type == "number" and floor == . and . >= $min and . <= $max;
        def safe_path: type == "string" and test("\\A/(?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+\\z") and
            (split("/") | all(. != "." and . != ".."));
        if length == 1 and (.[0] | type) == "object" then .[0] else error("Expected one JSON object") end |
        if (keys - ($defaults | keys) | length) == 0 then $defaults + . else error("Unknown policy field") end |
        select((.dailyAt | type) == "string" and (.dailyAt | test("\\A(?:[01][0-9]|2[0-3]):[0-5][0-9]\\z")) and
            (.fullEveryDays | integer(1; 365)) and (.retainFull | integer(2; 100)) and
            (.minFreeGiB | integer(1; 1024)) and (.warnFreePercent | integer(1; 95))) |
        .repository as $r |
        select(if $r.type == "local" then
            ($r | keys - ["type", "path", "cipherKeyFile"] | length) == 0 and ($r.path | safe_path)
        elif $r.type == "nas" then
            ($r | keys - ["type", "path", "mount", "source", "cipherKeyFile"] | length) == 0 and
            ($r.path | safe_path) and ($r.mount | safe_path) and ($r.path | startswith($r.mount + "/")) and
            ($r.source | type == "string" and length > 0 and length <= 512 and test("\\A[^\\s]+\\z")) and
            ($r.cipherKeyFile | safe_path)
        elif $r.type == "native" then ($r | keys) == ["type"]
        else false end) |
        select($r.cipherKeyFile == null or ($r.cipherKeyFile | safe_path))
    ' "$file" || die 'Invalid backup policy. See helix backup defaults and the repository setup guide.'
}

backup_write() {
    local file=$1 mode=$2 group=${3:-root} temporary
    temporary=$(mktemp "${file%/*}/.helix.XXXXXX") || return 1
    if cat > "$temporary" && chown "root:$group" "$temporary" && chmod "$mode" "$temporary" &&
        sync -f "$temporary" && mv -T -- "$temporary" "$file"; then
        sync -f "${file%/*}"
    else
        rm -f -- "$temporary"
        return 1
    fi
}

configure_backup() {
    local policy old= changed=true repo path mount source key= key_file
    policy=$(validate_backup_policy "$1") || die 'Backup policy was not changed.'
    if [[ -f $backup_policy_path ]]; then
        old=$(jq -Sc '.repository' "$backup_policy_path")
        if [[ $(jq -Sc '.repository' <<<"$policy") == "$old" ]]; then changed=false; fi
    fi
    if $changed && [[ -e $backup_home/enabled ]]; then
        die 'Disable managed backups before changing repository or encryption settings.'
    fi
    if $changed && [[ -d $backup_home/points && -n $(find "$backup_home/points" -maxdepth 1 -name '*.json' -print -quit) ]]; then
        die 'Release registered restore points before changing the repository.'
    fi
    [[ ! -L $backup_home ]] || die 'The backup configuration directory cannot be a symbolic link.'
    repo=$(jq -er '.repository.type' <<<"$policy")
    key_file=$(jq -r '.repository.cipherKeyFile // empty' <<<"$policy")
    if [[ -n $key_file && ! -e $backup_home/enabled ]]; then
        [[ -f $key_file && ! -L $key_file && $(stat -c '%u:%a:%s' -- "$key_file") =~ ^0:600:([1-9][0-9]{0,2})$ ]] ||
            die 'The repository key must be a root-owned regular file with mode 0600.'
        key=$(<"$key_file")
        [[ $key =~ ^[A-Za-z0-9+/=_-]{32,128}$ ]] || die 'The repository key must be 32-128 base64-compatible characters.'
    fi
    if [[ $repo != native ]]; then
        path=$(jq -er '.repository.path' <<<"$policy")
        [[ -d $path && $(realpath -e -- "$path") == "$path" &&
           $path != "$data_path" && $path != "$data_path/"* && $path != "$state" && $path != "$state/"* ]] ||
            die 'Provide an existing repository directory outside the database and Helix state.'
        if [[ $repo == nas ]]; then
            mount=$(jq -er '.repository.mount' <<<"$policy")
            source=$(jq -er '.repository.source' <<<"$policy")
            [[ $(findmnt -rn -o SOURCE --mountpoint "$mount") == "$source" &&
               $(findmnt -rn -o TARGET --target "$path") == "$mount" ]] ||
                die 'Mount the configured NAS source before applying the policy.'
        fi
        runuser -u postgres -- test -w "$path" || die 'The PostgreSQL account cannot write to the repository.'
    fi
    install -d -o root -g postgres -m 0750 "$backup_home"
    install -d -o root -g postgres -m 0750 "$backup_home/no-includes"
    if [[ $repo != native && ! -e $backup_home/enabled ]]; then
        {
            printf '[global]\nrepo1-path=%s\nrepo1-bundle=y\nrepo1-block=y\nlog-level-console=info\n' "$path"
            if [[ -n $key ]]; then printf 'repo1-cipher-type=aes-256-cbc\nrepo1-cipher-pass=%s\n' "$key"; fi
            printf '\n[helix]\npg1-path=%s\npg1-port=%s\n' "$data_path" "$port"
        } | backup_write "$backup_home/pgbackrest.conf" 0640 postgres || die 'Could not save pgBackRest configuration.'
    fi
    backup_write "$backup_policy_path" 0640 postgres <<<"$policy" || die 'Could not save backup policy.'
    if $changed; then touch -- "$backup_home/needs-base"; fi
    if [[ -e $backup_home/enabled ]]; then write_backup_timers
    else write_backup_observer; fi
    backup_capacity observe
    printf 'Backup policy saved. Run sudo helix backup status to see its current protection.\n'
}

write_backup_timers() {
    local time
    time=$(jq -er '.dailyAt' "$backup_policy_path")
    [[ -x /usr/local/bin/helix ]] || die 'Install the Helix CLI through its bootstrap before enabling timers.'
    printf '[Unit]\nDescription=Helix scheduled PostgreSQL backup\n[Service]\nType=oneshot\nTimeoutStartSec=24h\nExecStart=/usr/local/bin/helix backup scheduled\n' |
        backup_write "$backup_units/helix-backup.service" 0644
    printf '[Unit]\nDescription=Daily Helix PostgreSQL backup\n[Timer]\nOnCalendar=*-*-* %s:00\nPersistent=true\n[Install]\nWantedBy=timers.target\n' "$time" |
        backup_write "$backup_units/helix-backup.timer" 0644
    write_backup_observer
    systemctl enable --now helix-backup.timer 9>&-
    systemctl restart --no-block helix-backup.timer 9>&-
}

write_backup_observer() {
    [[ -x /usr/local/bin/helix ]] || die 'Install the Helix CLI through its bootstrap before enabling timers.'
    printf '[Unit]\nDescription=Measure Helix backup and storage health\n[Service]\nType=oneshot\nTimeoutStartSec=90s\nExecStart=/usr/local/bin/helix backup observe\n' |
        backup_write "$backup_units/helix-backup-observe.service" 0644
    printf '[Unit]\nDescription=Observe Helix backup coverage and storage\n[Timer]\nOnBootSec=1min\nOnUnitActiveSec=5min\n[Install]\nWantedBy=timers.target\n' |
        backup_write "$backup_units/helix-backup-observe.timer" 0644
    systemctl daemon-reload 9>&-
    systemctl enable --now helix-backup-observe.timer 9>&-
}

set_backup_enabled() {
    local action=$1 command="$backup_home/pgbackrest-archive %p" previous= checkpoint
    local config_file
    [[ -f $backup_policy_path ]] || die 'Configure the backup policy before changing protection.'
    [[ $pg_config =~ ^/etc/postgresql/18/([a-zA-Z0-9_-]+)/postgresql\.conf$ ]] ||
        die 'Managed WAL archiving requires the prepared Ubuntu PostgreSQL configuration.'
    checkpoint=${BASH_REMATCH[1]}
    config_file=${pg_config%/*}/conf.d/zz-helix-backup.conf
    [[ -d ${config_file%/*} && ! -L $config_file ]] || die 'The PostgreSQL configuration include directory is unavailable.'
    if [[ -f $config_file ]]; then
        [[ $(head -n 1 -- "$config_file") == '# Managed by Helix backup' ]] || die 'Refusing to replace existing archive configuration.'
        previous=$(<"$config_file")
    fi
    if [[ $action == enable ]]; then
        [[ -x /usr/local/bin/helix ]] || die 'Install Helix through its bootstrap before enabling WAL archiving.'
        [[ $archive_mode == off || ( -n $previous && $archive_command == "$command" ) ]] ||
            die 'PostgreSQL already has unmanaged WAL archiving. Helix will not replace it.'
        backup_repository || die 'The configured backup destination is unavailable.'
        backup_capacity check
        printf '#!/bin/sh\nexec /usr/local/bin/helix backup archive "$@"\n' |
            backup_write "$backup_home/pgbackrest-archive" 0750 postgres
        "${backrest[@]}" --pg1-path="$data_path" --pg1-port="$port" stanza-create
        if [[ $archive_mode != on ]]; then
            printf '# Managed by Helix backup\narchive_mode = on\narchive_command = '\''%s'\''\n' "$command" |
                backup_write "$config_file" 0644
            if ! pg_ctlcluster 18 "$checkpoint" restart 9>&- ||
                [[ $("${psql_local[@]}" -c "SELECT current_setting('archive_mode') || '|' || current_setting('archive_command')") != "on|$command" ]]; then
                if [[ -n $previous ]]; then backup_write "$config_file" 0644 <<<"$previous"
                else rm -f -- "$config_file"; fi
                pg_ctlcluster 18 "$checkpoint" restart 9>&- || die 'PostgreSQL could not restart with the previous configuration.'
                die 'Could not enable managed WAL archiving. The previous configuration was restored.'
            fi
        fi
        "${backrest[@]}" check || die 'WAL archiving is configured, but its check failed. Fix the destination and retry enable, or disable it.'
        write_backup_timers
        touch -- "$backup_home/enabled"
    else
        if [[ -n $previous && $archive_mode != off ]]; then
            [[ $archive_command == "$command" ]] || die 'PostgreSQL is using a different archive command.'
            rm -f -- "$config_file"
            if ! pg_ctlcluster 18 "$checkpoint" restart 9>&- ||
                [[ $("${psql_local[@]}" -c 'SHOW archive_mode') != off ]]; then
                backup_write "$config_file" 0644 <<<"$previous"
                pg_ctlcluster 18 "$checkpoint" restart 9>&- || die 'PostgreSQL could not restart with the previous configuration.'
                die 'Could not disable managed WAL archiving. The previous configuration was restored.'
            fi
            touch -- "$backup_home/needs-base"
        fi
        rm -f -- "$backup_home/enabled"
        if [[ -f $backup_units/helix-backup.timer ]]; then systemctl disable --now helix-backup.timer 9>&-; fi
    fi
    backup_cluster
    backup_capacity observe
}

scheduled_backup() {
    [[ -f $backup_home/enabled ]] || return 0
    local catalog newest interval
    trap 'result=$?; if (( result )); then touch -- "$backup_home/last-failure"; fi' EXIT
    catalog=$(backup_catalog) || die 'Could not read the backup catalog.'
    backup_require_base "$catalog"
    newest=$(jq -er '(.db | last | .id) as $current | [.backup[] | select(
        .type == "full" and .database.id == $current and .error != true) | .timestamp.stop] | max' <<<"$catalog")
    interval=$(jq -er '.fullEveryDays' "$backup_policy_path")
    local type=incr
    if (( $(date +%s) - newest >= interval * 86400 )); then type=full; fi
    backup_create "$type"
    if [[ ! -d $backup_home/points || -z $(find "$backup_home/points" -maxdepth 1 -name '*.json' -print -quit) ]]; then
        expire_backups
    fi
    rm -f -- "$backup_home/last-failure"
    backup_capacity observe
}

backup_filesystem() {
    local block used available inodes
    read -r block used available inodes < <(stat -f -c '%S %b %a %d' -- "$1") || return 1
    (( used > 0 )) || return 1
    jq -cn --argjson bytes "$((block * available))" --argjson free "$((available * 100 / used))" \
        --argjson inodes "$inodes" '{freeBytes:$bytes,freePercent:$free,freeInodes:$inodes}'
}

backup_full_capacity() {
    local path available estimate min
    path=$(jq -r '.repository.path // empty' "$backup_policy_path")
    [[ -n $path ]] || return 0
    available=$(backup_filesystem "$path" | jq -er '.freeBytes') ||
        die 'Could not estimate free space for the full backup.'
    estimate=$("${psql_local[@]}" -c 'SELECT sum(pg_database_size(datname))::bigint FROM pg_database') ||
        die 'Could not estimate the size of the full backup.'
    min=$(jq -er '.minFreeGiB' "$backup_policy_path")
    (( available >= estimate + min * 1073741824 )) ||
        die 'The repository does not have enough free space for an estimated full backup plus the configured reserve.'
}

backup_capacity() {
    local action=$1 database wal repository=null catalog= latest=null coverage=null state_text=disabled path
    local min=5 percent=15 observation latest_archive=null backlog=false
    local snapshot=$state/backup-health/status.json result=0
    database=$(backup_filesystem "$data_path") || die 'Could not measure the PostgreSQL data filesystem.'
    wal=$(backup_filesystem "$data_path/pg_wal") || die 'Could not measure the PostgreSQL WAL filesystem.'
    if [[ -f $backup_policy_path ]]; then
        min=$(jq -er '.minFreeGiB' "$backup_policy_path")
        percent=$(jq -er '.warnFreePercent' "$backup_policy_path")
        if backup_repository; then
            path=$(jq -r '.repository.path // empty' "$backup_policy_path")
            if [[ -n $path ]]; then repository=$(backup_filesystem "$path") || repository=null; fi
            if catalog=$(backup_catalog 2>/dev/null); then
                latest=$(jq -c '[.backup[]? | select(.error != true) | .timestamp.stop] | max' <<<"$catalog")
                coverage=$(jq -c '[.archive[]? | select(.max != null) | .max] | last' <<<"$catalog")
            fi
            if [[ -e $backup_home/enabled ]]; then
                state_text=scheduled
                if [[ -e $backup_home/needs-base || $latest == null ]]; then state_text=needsBase; fi
                if [[ -e $backup_home/last-failure ]]; then state_text=failed; fi
                if [[ $state_text == scheduled && $(( $(date +%s) - latest )) -gt 108000 ]]; then state_text=overdue; fi
            fi
        else
            if [[ -e $backup_home/enabled ]]; then state_text=unavailable; fi
            result=1
        fi
    fi
    observation=$("${psql_local[@]}" -c \
        "SELECT json_build_object('failed', coalesce(last_failed_time > coalesce(last_archived_time, '-infinity'), false),
               'lastSuccess', extract(epoch from last_archived_time)::bigint) FROM pg_stat_archiver" 2>/dev/null) ||
        observation='{"failed":null,"lastSuccess":null}'
    latest_archive=$(jq -c '.lastSuccess' <<<"$observation")
    if [[ $archive_mode == on && -n $(find "$data_path/pg_wal/archive_status" -maxdepth 1 -name '*.ready' -mmin +10 -print -quit) ]]; then
        backlog=true
    fi
    local payload
    payload=$(jq -cn --arg status "$state_text" --argjson database "$database" --argjson wal "$wal" \
        --argjson repository "$repository" --argjson latest "$latest" --argjson coverage "$coverage" \
        --argjson now "$(date +%s)" --argjson archive "$(jq -c '.failed' <<<"$observation")" \
        --argjson backlog "$backlog" --argjson lastArchive "$latest_archive" --argjson min "$min" --argjson pct "$percent" '
        def low: . != null and (.freeBytes < $min * 1073741824 or .freeInodes == 0);
        def warn: . != null and (.freePercent < $pct or low);
        {state:$status,observedAt:$now,lastBackupAt:$latest,lastArchivedWal:$coverage,lastArchivedAt:$lastArchive,
         archiveFailed:($archive == true),archiveBacklog:$backlog,database:$database,wal:$wal,repository:$repository,
         lowSpace:([$database,$wal,$repository] | any(low)),
         spaceWarning:([$database,$wal,$repository] | any(warn))}')
    case "$action" in
        observe)
            install -d -o root -g root -m 0755 "${snapshot%/*}"
            backup_write "$snapshot" 0644 <<<"$payload" ;;
        status|support) jq . <<<"$payload" ;;
        check)
            (( result == 0 )) || die 'The backup repository is unavailable.'
            jq -e '.lowSpace | not' <<<"$payload" >/dev/null ||
                die 'Available database, WAL or repository space is below the configured minimum.' ;;
    esac
}
