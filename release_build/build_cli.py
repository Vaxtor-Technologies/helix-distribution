#!/usr/bin/env python3
"""Assemble the Bash administration tool and its trusted Linux bootstrap."""

import argparse
import base64
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import tarfile
import tempfile
from urllib.parse import urlsplit


FILES = (
    "helix", "runtime/apply-release.sh", "runtime/https.sh",
    "runtime/release-manifest.sh", "runtime/download.sh", "runtime/release-source.sh",
    "runtime/operator-setup.sh", "runtime/initial-config.sh", "runtime/postgres-prepare.sh",
    "runtime/postgres-connection.sh", "runtime/postgres-tls.sh", "runtime/postgres-backup.sh",
    "runtime/backup-policy.sh", "runtime/backup-recovery.sh",
)


def https_url(value):
    if not value:
        return ""
    parsed = urlsplit(value)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password
            or parsed.query or parsed.fragment or any(char.isspace() for char in value)):
        raise argparse.ArgumentTypeError("Use an HTTPS URL without user info, query or fragment.")
    return value


def build_cli(args):
    if not re.fullmatch(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)", args.version):
        raise ValueError("Use a CLI version in vMAJOR.MINOR.PATCH form.")
    key = subprocess.check_output(
        ["openssl", "pkey", "-pubin", "-in", str(args.key), "-text_pub", "-noout"], text=True
    )
    if not key.startswith("ED25519 Public-Key:"):
        raise ValueError("Use the trusted Ed25519 release public key.")
    root = Path(__file__).resolve().parents[1]
    files = {path: ((root / path).read_bytes().replace(b"\r\n", b"\n"), 0o755)
             for path in FILES}
    files["release-public.pem"] = (args.key.read_bytes(), 0o644)
    sources = {"cliVersion": args.version, "channel": args.channel_url, "packages": args.packages_url}
    files["release-source.json"] = (json.dumps(sources, sort_keys=True).encode() + b"\n", 0o644)

    target = args.output.resolve()
    if target.exists():
        raise ValueError("The CLI output directory already exists.")
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        staging = Path(tmp) / "output"
        staging.mkdir()
        archive = staging / f"helix-cli-{args.version}.tar.gz"
        with archive.open("wb") as stream, gzip.GzipFile(filename="", mode="wb", fileobj=stream, mtime=0) as compressed, \
                tarfile.open(fileobj=compressed, mode="w") as bundle:
            for name, (content, mode) in sorted(files.items()):
                entry = tarfile.TarInfo(name)
                entry.size = len(content)
                entry.mode = mode
                bundle.addfile(entry, io.BytesIO(content))
        archive_bytes = archive.read_bytes()
        if len(archive_bytes) > 2097152:
            raise ValueError("The CLI archive exceeds the bootstrap size limit.")
        digest = hashlib.sha256(archive_bytes).hexdigest()
        template = (root / "release_build/bootstrap.sh.in").read_text()
        bootstrap = staging / "bootstrap.sh"
        rendered = template.replace("@CLI_SHA256@", shlex.quote(digest))
        bootstrap.write_text(rendered.replace("@CLI_ARCHIVE@", base64.encodebytes(archive_bytes).decode().rstrip("\n")),
                             newline="\n")
        bootstrap.chmod(0o755)
        staging.rename(target)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("--key", required=True, type=Path, help="Trusted release public key")
    parser.add_argument("--output", required=True, type=Path)
    for name in ("channel-url", "packages-url"):
        parser.add_argument(f"--{name}", type=https_url, default="")
    args = parser.parse_args()
    try:
        build_cli(args)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Helix CLI package: {error}\n")


if __name__ == "__main__":
    main()
