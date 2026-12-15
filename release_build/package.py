#!/usr/bin/env python3
"""Write the release archive and the Ed25519-signed manifest."""

import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile

from compose import DISTRIBUTION, PAYLOAD_FILES


VERSION = re.compile(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
MAX_FILE = 4 * 1024 * 1024
POSTGRES_FILES = ("create-roles.sql", "provision-identity.sql", "provision-platform.sql")


def read_payload(directory):
    files = {}
    for name in PAYLOAD_FILES:
        path = directory / name
        if not path.is_file() or path.resolve() != path:
            raise ValueError(f"Expected a regular payload file without symbolic links: {name}")
        with path.open("rb") as stream:
            files[name] = stream.read(MAX_FILE + 1)
    return files


def write_package(version, files, key, notes, bootstrap, output):
    if any(not data or len(data) > MAX_FILE for data in files.values()):
        raise ValueError("An input file is empty or exceeds the package size limit.")
    public_key = subprocess.check_output(
        ["openssl", "pkey", "-in", str(key), "-text_pub", "-noout"], text=True
    )
    if not public_key.startswith("ED25519 Public-Key:"):
        raise ValueError("An Ed25519 release key is required.")

    postgres = {name: (DISTRIBUTION / "postgres" / name).read_bytes() for name in POSTGRES_FILES}
    if any(not data or len(data) > 65536 for data in postgres.values()):
        raise ValueError("A PostgreSQL script is empty or exceeds 64 KiB.")

    with bootstrap.open("rb") as stream:
        bootstrap_bytes = stream.read(MAX_FILE + 1)
    if not bootstrap_bytes or len(bootstrap_bytes) > MAX_FILE:
        raise ValueError("The CLI bootstrap is empty or exceeds the installer size limit.")

    target = output.resolve()
    with tempfile.TemporaryDirectory(dir=target.parent) as scratch:
        staging = Path(scratch) / target.name
        staging.mkdir()
        archive = staging / f"helix-{version}.tar.gz"
        # A retry for the same tag must reproduce the published bytes.
        with archive.open("wb") as stream, gzip.GzipFile(filename="", mode="wb", fileobj=stream, mtime=0) as compressed, \
                tarfile.open(fileobj=compressed, mode="w") as bundle:
            for name, data in sorted(files.items()):
                entry = tarfile.TarInfo(name)
                entry.size = len(data)
                entry.mode = 0o644
                bundle.addfile(entry, io.BytesIO(data))
        if archive.stat().st_size > 16 * 1024 * 1024:
            raise ValueError("The release archive exceeds the installer size limit.")
        with archive.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()

        manifest = staging / "release.json"
        manifest.write_text(json.dumps({
            "version": version, "archive": archive.name, "sha256": digest,
            "bootstrap": {"sha256": hashlib.sha256(bootstrap_bytes).hexdigest()},
            "files": {name: hashlib.sha256(data).hexdigest() for name, data in files.items()},
            # Provisioning inputs are signed separately from the application inventory.
            "postgres": {name: hashlib.sha256(data).hexdigest() for name, data in postgres.items()},
        }, sort_keys=True) + "\n")
        (staging / "bootstrap.sh").write_bytes(bootstrap_bytes)
        for name, data in postgres.items():
            (staging / name).write_bytes(data)
        (staging / "release-notes.md").write_bytes(notes.read_bytes())
        subprocess.run(["openssl", "pkeyutl", "-sign", "-rawin", "-inkey", str(key),
                        "-in", str(manifest), "-out", str(staging / "release.json.sig")], check=True)
        if target.exists():
            raise ValueError("The output directory already exists.")
        staging.rename(target)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    for name in ("payload", "key", "notes", "bootstrap", "output"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    args = parser.parse_args()
    try:
        if not VERSION.fullmatch(args.version):
            raise ValueError("Use a version in vMAJOR.MINOR.PATCH form.")
        files = read_payload(args.payload.resolve())
        write_package(args.version, files, args.key, args.notes, args.bootstrap, args.output)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Helix package: {error}\n")


if __name__ == "__main__":
    main()
