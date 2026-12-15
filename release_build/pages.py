#!/usr/bin/env python3
"""Publish the installer and stable metadata from protected promotion tags."""

import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
PROMOTION = re.compile(r"refs/tags/stable-(v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*))")


def stable_version():
    # Read the current remote refs, not this pipeline's snapshot. Promotion tags
    # are kept permanently so an older job cannot move the channel backwards.
    refs = subprocess.check_output(
        ["git", "ls-remote", "--tags", "--refs", "origin", "refs/tags/stable-v*"], text=True
    )
    versions = (PROMOTION.fullmatch(line.split("\t", 1)[1]) for line in refs.splitlines())
    latest = max((version for version in versions if version),
                 key=lambda version: tuple(int(part) for part in version.groups()[1:]), default=None)
    return latest[1] if latest else None


def verify_release(project, packages, version, headers):
    subprocess.run(["git", "fetch", "--no-tags", "origin", f"refs/tags/{version}"], check=True)
    commit = subprocess.check_output(["git", "rev-parse", "FETCH_HEAD^{commit}"], text=True).strip()
    release = json.loads(subprocess.check_output(
        ["curl", "-q", "--proto", "=https", "--fail", "--silent", "--show-error",
         "--connect-timeout", "10", "--max-time", "30", "--max-filesize", "1048576",
         "--header", f"@{headers}", f"{project}/releases/{version}"]
    ))
    expected = f"{packages}/{version}/bootstrap.sh"
    if (release.get("tag_name") != version or release.get("commit", {}).get("id") != commit
            or not any(link.get("name") == "bootstrap.sh" and link.get("url") == expected
                       for link in release.get("assets", {}).get("links", []))):
        raise ValueError(f"{version} is not a published Helix Release for that tag.")


def build():
    pages_url = os.environ["CI_PAGES_URL"].rstrip("/")
    project = f'{os.environ["CI_API_V4_URL"]}/projects/{os.environ["CI_PROJECT_ID"]}'
    if not pages_url.startswith("https://") or not project.startswith("https://"):
        raise ValueError("Both GitLab Pages and the GitLab API must use HTTPS.")
    if os.environ.get("CI_COMMIT_REF_PROTECTED") != "true":
        raise ValueError("Pages publication requires a protected ref.")
    packages = f"{project}/packages/generic/helix"
    version = stable_version()
    if version:
        with tempfile.TemporaryDirectory() as work:
            headers = Path(work) / "headers"
            headers.write_text(f'JOB-TOKEN: {os.environ["CI_JOB_TOKEN"]}\n')
            headers.chmod(0o600)
            verify_release(project, packages, version, headers)

    channel = f"{pages_url}/channels/stable.json"
    installer = (ROOT / "release_build/pages/install.sh.in").read_text()
    installer = installer.replace("@CHANNEL@", shlex.quote(channel)).replace("@PACKAGES@", shlex.quote(packages))
    installer = installer.replace("@DOWNLOAD@", (ROOT / "runtime/download.sh").read_text().rstrip())
    output = Path("public")
    (output / "channels").mkdir(parents=True)
    (output / "install").write_text(installer, newline="\n")
    (output / "channels/stable.json").write_text(json.dumps({"version": version}) + "\n")
    shutil.copyfile(ROOT / "release_build/pages/index.html", output / "index.html")
    print(f"Pages installer: {pages_url}/install; stable release: {version or 'none'}")


if __name__ == "__main__":
    os.umask(0o022)
    try:
        build()
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Helix Pages: {error}")
