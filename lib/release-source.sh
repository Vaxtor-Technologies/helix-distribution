# Resolve release metadata and packages without executing or sourcing downloads.
download_https() {
    local url=$1 destination=$2 max_bytes=$3 headers_file=$4 response http redirect
    local -a headers=()
    local -a request=(curl -q --proto '=https' --silent --show-error --fail --connect-timeout 10
        --max-time 180 --max-filesize "$max_bytes" --output "$destination")
    [[ $url == https://* ]] || die 'The release source must use HTTPS.'
    if [[ -n $headers_file ]]; then
        [[ -f $headers_file && ! -L $headers_file && $(stat -c '%u:%a' -- "$headers_file") == 0:600 ]] ||
            die 'The package headers file must be root-owned with mode 0600.'
        headers=(--header "@$headers_file")
    fi
    response=$("${request[@]}" "${headers[@]}" --write-out $'%{http_code}\n%{redirect_url}' -- "$url") ||
        die 'Could not download from the configured release source.'
    http=${response%%$'\n'*}
    if [[ $http =~ ^(301|302|303|307|308)$ ]]; then
        redirect=${response#*$'\n'}
        [[ $redirect == https://* ]] || die 'The release source redirected outside HTTPS.'
        # A GitLab object-store link is already authorized. Do not send the
        # GitLab credentials to the redirect or any of its destinations.
        http=$("${request[@]}" --location --proto-redir '=https' --max-redirs 3 \
            --write-out '%{http_code}' -- "$redirect") || die 'Could not download the redirected release file.'
    fi
    [[ $http == 200 ]] || die "Expected HTTP 200 from the configured release source, got $http."
    (( $(stat -c '%s' -- "$destination") <= max_bytes )) || die 'The downloaded file exceeds its size limit.'
}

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
        requested=$(jq -er '.version | select(type == "string")' "$work/stable.json") ||
            die 'The stable channel returned invalid metadata.'
    fi
    [[ $requested =~ $helix_version_pattern ]] || die 'Use a release version in vMAJOR.MINOR.PATCH form.'
    package=$work/release
    mkdir -- "$package"
    local url=${package_base%/}/$requested
    download_https "$url/release.json" "$package/release.json" 16384 "$package_headers"
    download_https "$url/release.json.sig" "$package/release.json.sig" 16384 "$package_headers"
    selected=$(verify_release_manifest "$package" "$trusted_key") || die 'Invalid downloaded release signature or metadata.'
    [[ $selected == "$requested" ]] || die 'The signed release does not match the requested version.'
    if ! $check_only; then
        download_https "$url/helix-$selected.tar.gz" "$package/helix-$selected.tar.gz" 16777216 "$package_headers"
        pull=true
    fi
}
