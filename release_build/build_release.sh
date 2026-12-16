#!/usr/bin/env bash
# Assemble the same signed layout for local tests and publication.
set -euo pipefail
umask 077

version=$1
private_key=$2
public_key=$3
output=$4
shift 4
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

python3 -B release_build/build_cli.py "$version" --key "$public_key" --output "$work/cli" "$@"
python3 -B release_build/compose.py --images images.json --output "$work/payload"
python3 -B release_build/verify_compose.py "$work/payload"
python3 -B release_build/package.py "$version" --payload "$work/payload" \
    --key "$private_key" --notes release-notes.md --bootstrap "$work/cli/bootstrap.sh" --output "$output"
openssl pkeyutl -verify -rawin -pubin -inkey "$public_key" \
    -in "$output/release.json" -sigfile "$output/release.json.sig"
