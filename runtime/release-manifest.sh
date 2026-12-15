# Used by the operator CLI and the release application process.
helix_version_pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

verify_release_manifest() {
    local directory=$1 key_file=$2 public_key file version archive
    for file in release.json release.json.sig; do
        [[ -s $directory/$file && -f $directory/$file ]] || return 1
        (( $(stat -c '%s' -- "$directory/$file") <= 16384 )) || return 1
    done
    public_key=$(openssl pkey -pubin -in "$key_file" -text_pub -noout 2>/dev/null) || return 1
    [[ $public_key == 'ED25519 Public-Key:'* ]] || return 1
    openssl pkeyutl -verify -rawin -pubin -inkey "$key_file" -in "$directory/release.json" \
        -sigfile "$directory/release.json.sig" >/dev/null 2>&1 || return 1
    version=$(jq -er '.version | select(type == "string")' "$directory/release.json") || return 1
    archive=$(jq -er '.archive | select(type == "string")' "$directory/release.json") || return 1
    [[ $version =~ $helix_version_pattern && $archive == "helix-$version.tar.gz" ]] || return 1
    printf '%s\n' "$version"
}
