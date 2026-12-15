# Collect the initial installation inputs in a protected temporary directory.
ask() {
    local field=$1 prompt=$2 default=${3:-} value
    [[ -z ${!field} ]] || return 0
    if $non_interactive || [[ ! -t 0 ]]; then
        if [[ -n $default ]]; then printf -v "$field" '%s' "$default"; return; fi
        die "Set $field explicitly for a non-interactive installation."
    fi
    printf '%s%s: ' "$prompt" "${default:+ [$default]}" >&2
    IFS= read -r value || die "Could not read $field."
    value=${value:-$default}
    [[ -n $value ]] || die "$field is required."
    printf -v "$field" '%s' "$value"
}

detect_interface_address() {
    command -v ip >/dev/null || return 0
    local addresses
    addresses=$(ip -j -4 address show scope global | jq -r '
        [.[] | select(.ifname | test("^(docker|br-|veth)") | not)
        | .addr_info[] | .local] | unique | if length == 1 then .[0] else empty end
    ') || return 0
    printf '%s' "$addresses"
}

read_postgres_passwords() {
    local file=$1
    [[ -f $file && ! -L $file && $(stat -c '%u:%a' -- "$file") == 0:600 ]] ||
        die 'The PostgreSQL passwords file must be root-owned with mode 0600.'
    app_password=$(jq -er '.app | select(type == "string" and test("\\A[A-Za-z0-9_-]{16,}\\z"))' "$file") ||
        die 'Invalid app password in the credentials file.'
    migrator_password=$(jq -er '.migrator | select(type == "string" and test("\\A[A-Za-z0-9_-]{16,}\\z"))' "$file") ||
        die 'Invalid migrator password in the credentials file.'
}

prepare_setup() {
    local default_port=5432 app_password migrator_password
    if [[ -z $postgres_passwords && ( -e $state/postgres-passwords.json || -L $state/postgres-passwords.json ) ]]; then
        postgres_passwords=$state/postgres-passwords.json
        read_postgres_passwords "$postgres_passwords"
        default_port=$(jq -er 'select(.phase == "complete") | .port | strings' "$postgres_passwords") ||
            die 'Local PostgreSQL preparation is not complete. Retry helix postgres prepare.'
    elif [[ -n $postgres_passwords ]]; then
        read_postgres_passwords "$postgres_passwords"
    fi
    setup=$work/setup
    mkdir -- "$setup"
    ask hostname 'Helix hostname (without https://)'
    ask bind_ip 'IPv4 address of the host interface' "$(detect_interface_address)"
    ask tls_mode 'HTTPS mode: private or public' private
    ask postgres_host 'Hostname in the local PostgreSQL certificate'
    ask postgres_port 'Local PostgreSQL port' "$default_port"
    ask postgres_ca 'Path to the local PostgreSQL CA certificate'
    [[ -s $postgres_ca && -f $postgres_ca ]] || die 'The local PostgreSQL CA certificate is missing.'
    install -m 0600 -- "$postgres_ca" "$setup/postgres-ca.crt"
    if [[ -n $postgres_passwords ]]; then
        printf '%s\n' "$app_password" > "$setup/postgres-app.password"
        printf '%s\n' "$migrator_password" > "$setup/postgres-migrator.password"
    else
        if $non_interactive || [[ ! -t 0 ]]; then die 'Set --postgres-passwords for a non-interactive installation.'; fi
        local role password
        for role in app migrator; do
            printf 'Password for helix_%s: ' "$role" >&2
            IFS= read -rs password || die 'Could not read the PostgreSQL password.'
            printf '\n' >&2
            printf '%s\n' "$password" > "$setup/postgres-$role.password"
        done
    fi
    jq -n --arg origin "https://$hostname" --arg address "$bind_ip" --arg tls "$tls_mode" \
        --arg host "$postgres_host" --arg port "$postgres_port" \
        '{origin:$origin,address:$address,tls:$tls,postgresHost:$host,postgresPort:$port}' > "$setup/setup.json"
}
