#!/usr/bin/env python3
"""Publish the installer and stable metadata from approved GitHub Releases."""

import json
import os
from pathlib import Path
import shlex
import subprocess
import sys

from candidate import VERSION, certify_promotion

ROOT = Path(__file__).resolve().parents[1]


def promoted_release(repo, tag):
    release = json.loads(subprocess.check_output(["gh", "api", f"repos/{repo}/releases/tags/{tag}"]))
    if release["tag_name"] != tag or release["draft"] or release["prerelease"]:
        raise ValueError(f"{tag} has not been promoted.")
    return release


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

    tag_ref = f"refs/tags/{version}"
    # The workflow checks out the default branch. Read only the published
    # files from its tagged history, without executing code from the tag.
    subprocess.run(["git", "merge-base", "--is-ancestor", f"{tag_ref}^{{commit}}", "HEAD"],
                   cwd=ROOT, check=True)
    certify_promotion(repo, version, promoted_release(repo, version), channel)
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
