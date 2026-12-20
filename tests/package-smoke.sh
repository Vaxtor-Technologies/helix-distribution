#!/usr/bin/env bash
set -euo pipefail
umask 077

for script in helix runtime/*.sh release_build/*.sh release_build/bootstrap.sh.in \
    release_build/pages/install.sh.in tests/*.sh tests/run; do
    bash -n "$script"
done

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
openssl genpkey -algorithm ED25519 -out "$work/private.pem"
openssl pkey -in "$work/private.pem" -pubout -out "$work/public.pem"
bash release_build/build_release.sh v0.0.0 "$work/private.pem" "$work/public.pem" "$work/package"

package=$work/package
archive=$package/helix-v0.0.0.tar.gz
mkdir -- "$work/extracted"
tar -xzf "$archive" -C "$work/extracted"
cmp -- <(jq -S . images.json) <(jq -S . "$work/extracted/images.json")
files=(bootstrap.sh create-roles.sql provision-identity.sql provision-platform.sql)
for file in "${files[@]}"; do
    expected=$(jq -er --arg file "$file" \
        'if $file == "bootstrap.sh" then .bootstrap.sha256 else .postgres[$file] end' "$package/release.json")
    printf '%s  %s\n' "$expected" "$package/$file" | sha256sum --check --status
done
printf '%s  %s\n' "$(jq -er '.sha256' "$package/release.json")" "$archive" | sha256sum --check --status
mkdir -- "$work/cli"
sed -n "/<<'HELIX_CLI_ARCHIVE'$/,/^HELIX_CLI_ARCHIVE$/p" "$package/bootstrap.sh" |
    sed '1d;$d' | base64 --decode | tar -xz -C "$work/cli"
bash "$work/cli/helix" backup defaults | jq -e \
    '.dailyAt == "03:00" and .fullEveryDays == 28 and .retainFull == 2' >/dev/null
test -s "$work/cli/runtime/backup-recovery.sh"
python3 -B tests/pr-evidence-test.py
python3 -B tests/candidate-test.py
printf 'PASS: syntax, signed distribution inventory and packaged backup CLI.\n'
