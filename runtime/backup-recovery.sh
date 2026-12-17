create_restore_point() {
    local catalog base stop archive_id marker segment segment_size temp target file directory prefix listing missing
    [[ $archive_mode == on ]] || die 'A restore point requires continuous WAL archiving.'
    catalog=$(backup_catalog) || die 'Could not read the backup catalog.'
    backup_require_base "$catalog"
    if [[ -f $backup_policy_path ]]; then backup_capacity check; fi
    # Use a backup that was complete before the marker, from the current stanza history.
    base=$(jq -ce '(.db | last | .id) as $current |
        [.backup[] | select(.database.id == $current and .error != true and .archive.stop != null)] |
        max_by(.timestamp.stop)' <<<"$catalog") || die 'No backup with an archived stop segment was found.'
    stop=$(jq -er '.archive.stop' <<<"$base")
    archive_id=$(jq -er '(.db | last | .id) as $current |
        [.archive[] | select(.database.id == $current)] | last | .id' <<<"$catalog")
    [[ $stop =~ ^[0-9A-F]{24}$ && $archive_id =~ ^18-[0-9]+$ ]] || die 'Invalid pgBackRest WAL archive catalog.'
    marker="helix_$(date -u +%Y%m%dT%H%M%SZ)_$(openssl rand -hex 6)"
    segment=$("${psql_local[@]}" -v "marker=$marker" <<'SQL'
SELECT pg_walfile_name(pg_create_restore_point(:'marker'));
SELECT pg_switch_wal() \g /dev/null
SQL
    ) || die 'Could not create or archive the PostgreSQL restore point.'
    [[ $segment =~ ^[0-9A-F]{24}$ && ${segment:0:8} == "${stop:0:8}" ]] ||
        die 'The latest backup and the restore point are on different timelines. Create an explicit new base first.'
    segment_size=$("${psql_local[@]}" -c "SELECT pg_size_bytes(current_setting('wal_segment_size'))")
    [[ $segment_size =~ ^[0-9]+$ ]] && (( segment_size > 0 && 4294967296 % segment_size == 0 )) ||
        die 'Invalid PostgreSQL WAL segment size.'
    temp=$(mktemp -d)
    chown postgres:postgres "$temp"
    if ! "${backrest[@]}" --log-level-console=warn --archive-async=n archive-get "$segment" "$temp/wal" ||
        [[ ! -s $temp/wal ]]; then
        # A forced switch starts archiving asynchronously; check waits for an archived WAL segment.
        if ! "${backrest[@]}" check ||
            ! "${backrest[@]}" --archive-async=n archive-get "$segment" "$temp/wal" ||
            [[ ! -s $temp/wal ]]; then
            rm -f -- "$temp/wal"
            rmdir -- "$temp"
            die 'The WAL segment containing the restore point is not recoverable from the repository.'
        fi
    fi
    rm -f -- "$temp/wal"
    rmdir -- "$temp"

    local log=$((16#${stop:8:8})) index=$((16#${stop:16:8})) per_log=$((4294967296 / segment_size))
    local end_log=$((16#${segment:8:8})) end_index=$((16#${segment:16:8}))
    [[ $stop < $segment || $stop == "$segment" ]] || die 'The backup ended after the restore point.'
    # List the repository once per WAL directory; do not download all intervening segments.
    while (( log <= end_log )); do
        printf -v prefix '%s%08X' "${segment:0:8}" "$log"
        directory="archive/helix/$archive_id/$prefix"
        listing=$("${backrest[@]}" --output=json repo-ls "$directory") ||
            die 'Could not verify the WAL archive directory for the restore point.'
        target=$((per_log - 1))
        if (( log == end_log )); then target=$end_index; fi
        missing=$(jq -er --arg prefix "$prefix" --argjson count "$((target - index + 1))" \
            --argjson from "$index" --argjson to "$target" '
            def hex: explode | reduce .[] as $c (0; . * 16 + (if $c <= 57 then $c - 48 else $c - 55 end));
            [keys[] | select(test("^" + $prefix + "[0-9A-F]{8}-[0-9a-f]{40}(\\.[a-z0-9]+)?$")) |
                .[16:24] | hex | select(. >= $from and . <= $to)] |
            $count - (unique | length)' <<<"$listing") || die 'Could not validate archived WAL segment names.'
        (( missing == 0 )) || die 'The WAL chain has a gap. The restore point was not registered.'
        index=0
        log=$((log + 1))
    done
    install -d -m 0700 "$backup_home/points"
    file=$backup_home/points/$marker.json
    jq -cn --arg name "$marker" --arg wal "$segment" --arg backup "$(jq -er '.label' <<<"$base")" \
        --argjson created "$(date +%s)" '{name:$name,wal:$wal,backup:$backup,createdAt:$created}' |
        backup_write "$file" 0600 || die 'Could not register the verified restore point.'
    printf 'Verified PostgreSQL restore point: %s\n' "$marker"
}

restore_postgres_backup() {
    local mode=$1 value=$2 target=$3 catalog backup_size filesystem receipt
    local -a options
    case "$mode" in
        --point)
            [[ $value =~ ^helix_[0-9]{8}T[0-9]{6}Z_[0-9a-f]{12}$ ]] || die 'Select a Helix restore point by its full name.'
            options=(--type=name --target="$value")
            receipt=$backup_home/points/$value.json
            if [[ -f $receipt ]]; then options+=(--set="$(jq -er '.backup' "$receipt")"); fi ;;
        --time)
            [[ $value =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] &&
                value=$(date -u -d "$value" '+%Y-%m-%d %H:%M:%S+00') ||
                die 'Use a UTC target time such as 2026-12-15T17:00:00Z.'
            options=(--type=time --target="$value") ;;
        --latest-backup)
            options=(--type=immediate)
            value='the last successful backup' ;;
    esac
    [[ $target == /* && $target != / && -d $target && ! -L $target && $(realpath -e -- "$target") == "$target" &&
        $(stat -c '%U:%a' -- "$target") == postgres:700 &&
        -z $(find "$target" -mindepth 1 -maxdepth 1 -print -quit) ]] ||
        die 'Use an existing, empty, absolute restore directory owned by postgres with mode 0700.'
    catalog=$(backup_catalog) || die 'Could not read the backup catalog.'
    backup_size=$(jq -er '[.backup[]? | select(.error != true) | .info.size] | max' <<<"$catalog") ||
        die 'Could not estimate space needed to restore the cluster.'
    filesystem=$(backup_filesystem "$target") || die 'Could not measure the restore destination filesystem.'
    jq -e --argjson bytes "$backup_size" '.freeBytes > $bytes and .freeInodes > 0' <<<"$filesystem" >/dev/null ||
        die 'The restore destination does not have enough free space for the estimated cluster size.'
    if [[ $mode == --latest-backup ]]; then
        options+=(--set="$(jq -er '[.backup[]? | select(.error != true)] | max_by(.timestamp.stop) | .label' <<<"$catalog")")
    fi
    [[ ! -e $target.tablespaces && ! -L $target.tablespaces ]] ||
        die 'The isolated tablespace destination already exists.'
    "${backrest[@]}" --pg1-path="$target" --tablespace-map-all="$target.tablespaces" --archive-mode=off \
        --target-action=pause "${options[@]}" restore || die 'Could not stage PostgreSQL recovery.'
    printf 'Restore files staged. Start the isolated cluster and confirm it reaches %s before promotion.\n' "$value"
}

expire_backups() {
    if [[ -d $backup_home/points && -n $(find "$backup_home/points" -maxdepth 1 -name '*.json' -print -quit) ]]; then
        die 'Backup expiration is paused while Helix restore points are retained.'
    fi
    [[ -f $backup_policy_path ]] || die 'Configure a retention policy before expiring backups.'
    "${backrest[@]}" --repo1-retention-full="$(jq -er '.retainFull' "$backup_policy_path")" expire ||
        die 'Could not apply the backup retention policy.'
}
