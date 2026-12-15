# Resolve release metadata and treat downloaded files as data.
resolve_release() {
    local source=$tool_dir/release-source.json channel_url package_base
    if [[ -n $package ]]; then
        [[ -d $package ]] || die 'Select the directory containing the archive and signed manifest.'
        selected=$(verify_release_manifest "$package" "$trusted_key") || die 'Invalid local release signature or metadata.'
        [[ -z $requested || $requested == "$selected" ]] || die 'The local package is not the selected version.'
        return
    fi
    channel_url=$(jq -er '.channel' "$source")
    package_base=$(jq -er '.packages' "$source")
    [[ $package_base == https://* ]] || die 'This tool has no online package source. Use --package.'
    if [[ -z $requested ]]; then
        [[ $channel_url == https://* ]] || die 'No stable channel configured. Select a version or use --package.'
        download_https "$channel_url" "$work/stable.json" 16384 ''
        requested=$(jq -er '.version | if . == null then "" else strings end' "$work/stable.json") ||
            die 'The stable channel returned invalid metadata.'
        [[ -n $requested ]] || die 'No stable release is announced. Select a published release with --version.'
    fi
    [[ $requested =~ $helix_version_pattern ]] || die 'Use a release version in vMAJOR.MINOR.PATCH form.'
    package=$work/release
    mkdir -- "$package"
    package_url=${package_base%/}/$requested
    download_https "$package_url/release.json" "$package/release.json" 16384 "$package_headers"
    download_https "$package_url/release.json.sig" "$package/release.json.sig" 16384 "$package_headers"
    selected=$(verify_release_manifest "$package" "$trusted_key") || die 'Invalid downloaded release signature or metadata.'
    [[ $selected == "$requested" ]] || die 'The signed release does not match the requested version.'
    if [[ $operation != postgres && $operation != self-update ]] && ! $check_only; then
        download_https "$package_url/helix-$selected.tar.gz" "$package/helix-$selected.tar.gz" 16777216 "$package_headers"
        pull=true
    fi
}

self_update() {
    local installed expected actual
    installed=$(jq -er '.cliVersion | strings' "$tool_dir/release-source.json")
    [[ $installed =~ $helix_version_pattern ]] || die 'The current CLI version is invalid.'
    printf 'Installed CLI: %s\nStable CLI: %s (signature verified)\n' "$installed" "$selected"
    if [[ $selected == "$installed" ]]; then
        printf 'The Helix CLI is already up to date.\n'
        return
    fi
    [[ $(printf '%s\n' "$installed" "$selected" | sort -V | head -n 1) == "$installed" ]] ||
        die 'The stable CLI is older than the installed version. No changes were made.'
    expected=$(jq -er '.bootstrap.sha256 | strings | select(test("\\A[a-f0-9]{64}\\z"))' "$package/release.json") ||
        die 'The selected release has no signed bootstrap digest. Install it manually from GitHub Releases.'
    if $check_only; then
        printf 'A newer Helix CLI is available. Run sudo helix self-update to install it.\n'
        return
    fi
    download_https "$package_url/bootstrap.sh" "$work/bootstrap.sh" 4194304 ''
    actual=$(sha256sum < "$work/bootstrap.sh")
    [[ ${actual%% *} == "$expected" ]] || die 'The CLI bootstrap does not match the signed digest.'
    bash -- "$work/bootstrap.sh" --upgrade-from "$tool_dir/helix"
}

postgres_scripts=(create-roles.sql provision-identity.sql provision-platform.sql)

verify_postgres_scripts() {
    local file expected actual
    mkdir -- "$work/postgres"
    for file in "${postgres_scripts[@]}"; do
        expected=$(jq -er --arg name "$file" '.postgres[$name] | strings | select(test("\\A[a-f0-9]{64}\\z"))' \
            "$package/release.json") || die "Release $selected does not list a signed PostgreSQL script: $file."
        if [[ -n ${package_url:-} ]]; then
            download_https "$package_url/$file" "$work/postgres/$file" 65536 "$package_headers"
        else
            [[ -f $package/$file ]] || die "Missing local PostgreSQL script: $file."
            head -c 65537 -- "$package/$file" > "$work/postgres/$file"
        fi
        [[ -s $work/postgres/$file && $(stat -c '%s' -- "$work/postgres/$file") -le 65536 ]] ||
            die "Invalid PostgreSQL script size: $file."
        actual=$(sha256sum < "$work/postgres/$file")
        [[ ${actual%% *} == "$expected" ]] || die "PostgreSQL script does not match the signed digest: $file."
    done
}

export_postgres_scripts() {
    local file destination=$PWD/helix-postgres-$selected
    [[ ! -e $destination && ! -L $destination ]] || die "Output already exists: $destination"
    mkdir -m 0755 -- "$destination" || die "Cannot create script output: $destination"
    for file in "${postgres_scripts[@]}"; do
        install -m 0644 -- "$work/postgres/$file" "$destination/$file"
    done
    printf 'Verified PostgreSQL scripts for %s: %s\n' "$selected" "$destination"
}
