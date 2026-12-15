# Read a bounded HTTPS download. Registry credentials apply only to the initial request.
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
        # Object-store URLs are already authorized; never forward the registry header.
        http=$("${request[@]}" --location --proto-redir '=https' --max-redirs 3 \
            --write-out '%{http_code}' -- "$redirect") || die 'Could not download the redirected release file.'
    fi
    [[ $http == 200 ]] || die "Expected HTTP 200 from the configured release source, got $http."
    (( $(stat -c '%s' -- "$destination") <= max_bytes )) || die 'The downloaded file exceeds its size limit.'
}
