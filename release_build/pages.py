#!/usr/bin/env python3
"""Publish the installer and stable metadata from approved GitHub Releases."""

import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
VERSION = re.compile(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")


def verify_promoted_release(repo, tag):
    release = json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/releases/tags/{tag}"]))
    if release["tag_name"] != tag or release["draft"] or release["prerelease"]:
        raise ValueError(f"{tag} has not been promoted.")
    expected = {"bootstrap.sh", f"helix-{tag}.tar.gz", "release.json", "release.json.sig",
                "create-roles.sql", "provision-identity.sql", "provision-platform.sql"}
    if not expected <= {asset["name"] for asset in release["assets"] if asset["state"] == "uploaded"}:
        raise ValueError(f"{tag} is missing the published Helix assets.")


def reject_channel_regression(channel, version):
    # Initial deployment returns 404. Any other unexpected status fails closed.
    response = subprocess.check_output(
        ["curl", "-q", "--proto", "=https", "--silent", "--show-error", "--max-time", "30",
         "--max-filesize", "16384", "--write-out", "\n%{http_code}", channel], text=True
    )
    body, status = response.rsplit("\n", 1)
    if status == "404":
        return
    if status != "200":
        raise ValueError(f"Cannot check the currently published stable channel (HTTP {status}).")
    previous = json.loads(body)["version"]
    if previous is None:
        return
    if not isinstance(previous, str) or not VERSION.fullmatch(previous):
        raise ValueError("The published stable channel has an invalid version.")
    if tuple(map(int, VERSION.fullmatch(version).groups())) < \
            tuple(map(int, VERSION.fullmatch(previous).groups())):
        raise ValueError(f"Cannot move the stable channel backwards from {previous}.")


def build():
    repo = os.environ["GITHUB_REPOSITORY"]
    pages_url = os.environ["HELIX_PAGES_URL"].rstrip("/")
    if not pages_url.startswith("https://"):
        raise ValueError("GitHub Pages must provide an HTTPS base URL.")
    version = os.environ["HELIX_CERTIFIED_VERSION"]
    if (os.environ.get("GITHUB_REF_PROTECTED") != "true" or os.environ.get("GITHUB_REF_TYPE") != "tag"
            or not VERSION.fullmatch(version) or version != os.environ.get("GITHUB_REF_NAME")):
        raise ValueError("Pages publication requires the certified protected release tag.")
    packages = f"https://github.com/{repo}/releases/download"
    channel = f"{pages_url}/channels/stable.json"
    verify_promoted_release(repo, version)
    reject_channel_regression(channel, version)

    tag_ref = f"refs/tags/{version}"
    # The workflow checks out the default branch. Read only the published
    # files from its tagged history, without executing code from the tag.
    subprocess.run(["git", "merge-base", "--is-ancestor", f"{tag_ref}^{{commit}}", "HEAD"],
                   cwd=ROOT, check=True)
    installer = subprocess.check_output(
        ["git", "show", f"{tag_ref}:release_build/pages/install.sh.in"], cwd=ROOT, encoding="utf-8"
    )
    download = subprocess.check_output(
        ["git", "show", f"{tag_ref}:runtime/download.sh"], cwd=ROOT, encoding="utf-8"
    )
    index = subprocess.check_output(
        ["git", "show", f"{tag_ref}:release_build/pages/index.html"], cwd=ROOT
    )
    installer = installer.replace("@CHANNEL@", shlex.quote(channel)).replace("@PACKAGES@", shlex.quote(packages))
    installer = installer.replace("@DOWNLOAD@", download.rstrip())
    output = Path("public")
    (output / "channels").mkdir(parents=True)
    (output / "install").write_text(installer, newline="\n")
    (output / "channels/stable.json").write_text(json.dumps({"version": version}) + "\n")
    (output / "index.html").write_bytes(index)
    print(f"Pages installer: {pages_url}/install; stable release: {version}")


if __name__ == "__main__":
    os.umask(0o022)
    try:
        build()
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Helix Pages: {error}")
