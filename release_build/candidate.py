#!/usr/bin/env python3
"""Bind release acceptance to the tagged commit and exact distributed files."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


VERSION = re.compile(r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
COMMIT = re.compile(r"[0-9a-f]{40}")
DIGEST = re.compile(r"[0-9a-f]{64}")


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def assets(tag):
    return {"bootstrap.sh", f"helix-{tag}.tar.gz", "release.json", "release.json.sig",
            "release-notes.md", "create-roles.sql", "provision-identity.sql", "provision-platform.sql"}


def revision(tag):
    return command("git", "rev-parse", "--verify", f"refs/tags/{tag}^{{commit}}")


def check_tag():
    tag = os.environ["GITHUB_REF_NAME"]
    if (os.environ.get("GITHUB_REF_PROTECTED") != "true" or os.environ.get("GITHUB_REF_TYPE") != "tag"
            or not VERSION.fullmatch(tag) or revision(tag) != command("git", "rev-parse", "HEAD")):
        raise ValueError("Build requires the checked-out, protected Helix version tag.")
    return tag


def check_tag_rules(repo):
    base = f"repos/{repo}/rulesets"
    rulesets = json.loads(command("gh", "api", "--paginate", "--slurp", f"{base}?targets=tag"))
    creation, immutable = False, False
    for page in rulesets:
        for item in page:
            if item["target"] != "tag" or item["enforcement"] != "active":
                continue
            rule = json.loads(command("gh", "api", f"{base}/{item['id']}"))
            refs = rule["conditions"]["ref_name"]
            if "refs/tags/v*" not in refs["include"] or refs["exclude"]:
                continue
            types = {entry["type"] for entry in rule["rules"]}
            creation |= "creation" in types
            immutable |= {"update", "deletion"} <= types and not rule.get("bypass_actors")
    if not creation or not immutable:
        raise ValueError("Require protected creation and immutable v* tags on GitHub.")


def stable_version(channel):
    stable = json.loads(command("curl", "-q", "--proto", "=https", "--fail", "--silent",
                                "--show-error", "--max-time", "30", "--max-filesize", "16384",
                                f"{channel}?check={time.time_ns()}"))["version"]
    if not isinstance(stable, str) or not VERSION.fullmatch(stable):
        raise ValueError("The published stable channel has an invalid version.")
    return stable


def earlier(previous, tag):
    return tuple(map(int, VERSION.fullmatch(previous).groups())) < tuple(map(int, VERSION.fullmatch(tag).groups()))


def hashes(directory, tag):
    if {file.name for file in directory.iterdir()} != assets(tag):
        raise ValueError("The package does not contain exactly the expected release files.")
    result = {}
    for file in sorted(directory.iterdir()):
        if not file.is_file() or file.is_symlink() or file.stat().st_size == 0:
            raise ValueError(f"Invalid release asset: {file.name}")
        with file.open("rb") as stream:
            result[file.name] = hashlib.file_digest(stream, "sha256").hexdigest()
    return result


def record(directory, channel):
    tag = check_tag()
    previous = stable_version(channel)
    if not earlier(previous, tag):
        raise ValueError(f"The candidate must be newer than stable ({previous}).")
    manifest = json.loads((directory / "application" / "release.json").read_text(encoding="utf-8"))
    if manifest["version"] != tag:
        raise ValueError("The package version does not match the tag.")
    result = {
        "tag": tag, "commit": revision(tag), "run": int(os.environ["GITHUB_RUN_ID"]),
        "package_attempt": int(os.environ["GITHUB_RUN_ATTEMPT"]), "previous": previous,
        "assets": hashes(directory / "application", tag),
    }
    (directory / "release-info.json").write_text(json.dumps(result, sort_keys=True) + "\n", encoding="utf-8")


def verify(directory):
    info = json.loads((directory / "release-info.json").read_text(encoding="utf-8"))
    tag = check_tag()
    if (info["tag"] != tag or info["commit"] != revision(tag)
            or info["run"] != int(os.environ["GITHUB_RUN_ID"])
            or info["package_attempt"] != int(os.environ["PACKAGE_ATTEMPT"])
            or info["assets"] != hashes(directory / "application", tag)):
        raise ValueError("The release artifact does not match the recorded candidate.")


def certify_promotion(repo, tag, release, channel):
    commit = revision(tag)
    current = stable_version(channel)
    published = {entry["name"]: entry["digest"] for entry in release["assets"] if entry["state"] == "uploaded"}
    if len(release["assets"]) != len(assets(tag)) or set(published) != assets(tag):
        raise ValueError("The published release asset list does not match the candidate.")
    pages = json.loads(command(
        "gh", "api", "--paginate", "--slurp",
        f"repos/{repo}/actions/workflows/release.yml/runs?event=push&status=success&head_sha={commit}&per_page=100",
    ))
    for page in pages:
        for run in page["workflow_runs"]:
            if (run["event"] != "push" or run["conclusion"] != "success"
                    or run["head_sha"] != commit or run["head_branch"] != tag):
                continue
            run_id, attempt = run["id"], run["run_attempt"]
            with tempfile.TemporaryDirectory() as directory:
                try:
                    command("gh", "run", "download", str(run_id), "--repo", repo,
                            "--name", f"release-certification-{attempt}", "--dir", directory)
                    proof = json.loads((Path(directory) / "release-certification.json").read_text(encoding="utf-8"))
                except (OSError, ValueError, subprocess.CalledProcessError):
                    continue
            if matches_certification(proof, tag, commit, run_id, published, current):
                print(f"Verified GitLab acceptance for {tag} from GitHub Actions run {run_id}.")
                return
    raise ValueError("No matching successful GitLab acceptance for these assets and the current stable baseline.")


def matches_certification(proof, tag, commit, run_id, published, current):
    if not isinstance(proof, dict):
        return False
    previous = proof.get("previous")
    signed_assets = proof.get("assets")
    e2e_revision = proof.get("e2e_revision")
    return (
        proof.get("tag") == tag and proof.get("commit") == commit and proof.get("run") == run_id
        and type(proof.get("gitlab_pipeline")) is int and proof["gitlab_pipeline"] > 0
        and isinstance(e2e_revision, str) and COMMIT.fullmatch(e2e_revision) is not None
        and isinstance(previous, str) and VERSION.fullmatch(previous) is not None
        and earlier(previous, tag) and current in (previous, tag)
        and isinstance(signed_assets, dict) and set(signed_assets) == assets(tag)
        and all(isinstance(digest, str) and DIGEST.fullmatch(digest) for digest in signed_assets.values())
        and published == {name: f"sha256:{digest}" for name, digest in signed_assets.items()}
    )


def restore_prerelease(repo, tag, release_id, edited_at, channel):
    if not VERSION.fullmatch(tag) or not re.fullmatch(r"[1-9][0-9]*", release_id) or not edited_at:
        raise ValueError("The rejected promotion has incomplete release identity.")
    endpoint = f"repos/{repo}/releases/{release_id}"
    release = json.loads(command("gh", "api", endpoint))
    if release["id"] != int(release_id) or release["tag_name"] != tag:
        raise ValueError("The rejected promotion does not match the current release.")
    if release["prerelease"]:
        print(f"{tag} is already a prerelease.")
        return
    if release["draft"] or release["updated_at"] != edited_at:
        raise ValueError("The release changed since the rejected promotion. Review its current state.")

    current = stable_version(channel)
    if not earlier(current, tag):
        raise ValueError(f"{tag} is not newer than the live stable version ({current}). "
                         "The release was left as it is.")

    command("gh", "api", "--method", "PATCH", endpoint,
            "-F", "prerelease=true", "-f", "make_latest=false", "--silent")
    print(f"Restored {tag} as a prerelease. The stable channel still announces {current}.")


if __name__ == "__main__":
    try:
        match sys.argv[1:]:
            case ["check-tag"]:
                check_tag()
                check_tag_rules(os.environ["GITHUB_REPOSITORY"])
            case ["record", directory, channel]:
                record(Path(directory), channel)
            case ["verify", directory]:
                verify(Path(directory))
            case ["restore-prerelease"]:
                pages_url = os.environ["HELIX_PAGES_URL"].rstrip("/")
                if (os.environ.get("GITHUB_REF_PROTECTED") != "true" or os.environ.get("GITHUB_REF_TYPE") != "tag"
                        or not pages_url.startswith("https://")):
                    raise ValueError("Restoring a prerelease requires a protected tag and an HTTPS Pages URL.")
                restore_prerelease(os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_REF_NAME"],
                                   os.environ["RELEASE_ID"], os.environ["RELEASE_EDITED_AT"],
                                   f"{pages_url}/channels/stable.json")
            case _:
                sys.exit("Usage: candidate.py check-tag | record DIRECTORY CHANNEL | verify DIRECTORY | restore-prerelease")
    except (OSError, KeyError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Helix release: {error}")
