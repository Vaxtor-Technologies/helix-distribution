#!/usr/bin/env bash
# Run only inside a disposable postgres:18 Docker container with the checkout at /src.
set -euo pipefail
[[ -f /.dockerenv && -f /src/runtime/backup-policy.sh ]] || exit 2
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y --no-install-recommends curl docker-cli jq pgbackrest openssl python3 >/tmp/helix-test-apt.log 2>&1 ||
    { tail -40 /tmp/helix-test-apt.log; exit 1; }
pgbackrest version

install -d -o postgres -g postgres -m 0700 /tmp/helix-primary /tmp/helix-repo /tmp/helix-restore /tmp/helix-restore-latest
install -d -m 0700 /var/lib/helix
install -d -m 0755 /etc/postgresql/18/lab/conf.d /etc/systemd/system
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
openssl genpkey -algorithm ED25519 -out "$work/private.pem"
openssl pkey -in "$work/private.pem" -pubout -out "$work/public.pem"
python3 -B /src/release_build/build_cli.py v0.0.0 --key "$work/public.pem" --output "$work/cli"
bash "$work/cli/bootstrap.sh"
cat > /usr/local/bin/pg_ctlcluster <<'EOF'
#!/bin/bash
set -e
[[ $* == '18 lab restart' ]]
exec runuser -u postgres -- pg_ctl -D /tmp/helix-primary -l /tmp/helix-primary/server.log \
    -o '-c config_file=/etc/postgresql/18/lab/postgresql.conf' -w restart
EOF
printf '#!/bin/sh\nexit 0\n' > /usr/local/bin/systemctl
chmod +x /usr/local/bin/pg_ctlcluster /usr/local/bin/systemctl
runuser -u postgres -- initdb -D /tmp/helix-primary -A trust >/tmp/helix-test-init.log
install -m 0644 /tmp/helix-primary/postgresql.conf /etc/postgresql/18/lab/postgresql.conf
cat >> /etc/postgresql/18/lab/postgresql.conf <<'EOF'
data_directory = '/tmp/helix-primary'
listen_addresses = ''
unix_socket_directories = '/var/run/postgresql'
hba_file = '/tmp/helix-primary/pg_hba.conf'
ident_file = '/tmp/helix-primary/pg_ident.conf'
include_dir 'conf.d'
checkpoint_timeout = '30s'
EOF
runuser -u postgres -- pg_ctl -D /tmp/helix-primary -l /tmp/helix-primary/server.log \
    -o '-c config_file=/etc/postgresql/18/lab/postgresql.conf' -w start ||
    { tail -30 /tmp/helix-primary/server.log; exit 1; }
psql_admin() { runuser -u postgres -- psql -X -w -v ON_ERROR_STOP=1 "$@"; }
psql_admin -d postgres -c 'CREATE DATABASE identity' -c 'CREATE DATABASE platform'
psql_admin -d platform -c 'CREATE TABLE backup_probe (id integer primary key)' -c 'INSERT INTO backup_probe VALUES (1)'
cluster=$(psql_admin -d postgres -Atqc 'SELECT system_identifier FROM pg_control_system()')
(umask 077; jq -n --arg cluster "$cluster" '{phase:"complete",port:"5432",cluster:$cluster}' > /var/lib/helix/postgres-passwords.json)
helix backup defaults | jq '.repository.path="/tmp/helix-repo" | .minFreeGiB=1' > /tmp/helix-policy.json

helix backup configure --file /tmp/helix-policy.json
jq '.repository = {"type":"nas","path":"/tmp/helix-repo","mount":"/tmp","source":"example:/repo","cipherKeyFile":"/tmp/helix-test-key"}' \
    /tmp/helix-policy.json > /tmp/helix-nas.json
(umask 077; printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > /tmp/helix-test-key)
if helix backup configure --file /tmp/helix-nas.json > /tmp/helix-nas.log 2>&1; then exit 1; fi
grep -F 'Mount the configured NAS source' /tmp/helix-nas.log
[[ $(jq -er '.repository.type' /etc/helix-backup/policy.json) == local ]]
helix backup enable
jq -e '.state == "needsBase"' /var/lib/helix/backup-health/status.json
if helix backup create > /tmp/helix-no-base.log 2>&1; then exit 1; fi
grep -F 'No usable base backup found' /tmp/helix-no-base.log
helix backup create --full
psql_admin -d platform -c 'INSERT INTO backup_probe VALUES (2)'
helix backup scheduled
helix backup status | grep 'incr backup:'

marker=$(helix backup restore-point | tee /dev/stderr | sed -n 's/^Verified PostgreSQL restore point: //p')
[[ -n $marker ]]
helix backup points | jq -e --arg name "$marker" 'any(.[]; .name == $name)'
psql_admin -d platform -c 'INSERT INTO backup_probe VALUES (3)'
psql_admin -d postgres -c 'SELECT pg_switch_wal()'
helix backup restore --point "$marker" --target /tmp/helix-restore
[[ -f /tmp/helix-restore/recovery.signal ]]
runuser -u postgres -- pg_ctl -D /tmp/helix-restore -l /tmp/helix-restore/server.log \
    -o '-p 55432 -c listen_addresses=' -w start ||
    { tail -30 /tmp/helix-restore/server.log; exit 1; }
for attempt in {1..20}; do
    if [[ $(psql_admin -p 55432 -d postgres -Atqc 'SELECT pg_get_wal_replay_pause_state()' 2>/dev/null || true) == paused ]]; then break; fi
    sleep 1
done
[[ $(psql_admin -p 55432 -d postgres -Atqc 'SELECT pg_get_wal_replay_pause_state()') == paused ]]
[[ $(psql_admin -p 55432 -d platform -Atqc 'SELECT string_agg(id::text, $$,$$ ORDER BY id) FROM backup_probe') == 1,2 ]]
[[ $(psql_admin -d platform -Atqc 'SELECT string_agg(id::text, $$,$$ ORDER BY id) FROM backup_probe') == 1,2,3 ]]
helix backup restore --latest-backup --target /tmp/helix-restore-latest
grep -F 'recovery_target = '\''immediate'\''' /tmp/helix-restore-latest/postgresql.auto.conf
if helix backup expire > /tmp/helix-pinned.log 2>&1; then exit 1; fi
grep 'expiration is paused' /tmp/helix-pinned.log
helix backup disable
jq -e '.state == "disabled" and .lastBackupAt != null' /var/lib/helix/backup-health/status.json
printf 'PASS: policy, enable, scheduled incremental, verified restore point, isolated restore, pinned retention and disable.\n'
