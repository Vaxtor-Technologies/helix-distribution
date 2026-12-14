#!/usr/bin/env python3
"""Resolve the GitLab development images into the distribution digest inventory."""

import argparse
import json
from pathlib import Path
import re
import subprocess

from compose import DIGEST, DISTRIBUTION, IMAGE_LINE


REGISTRY = "gitlab.vaxtor.com:5050/helix-server-core"
SOLUTION = f"{REGISTRY}/helix-core-solution"
PLATFORM_ROLES = {
    "platform-api": "api",
    "platform-ingestion-api": "ingestion-api",
    "platform-db-seeder": "database-seeder",
    "platform-outbox-worker": "outbox-worker",
}
TAG = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}")
DIGEST_VALUE = re.compile(r"sha256:[a-f0-9]{64}")


def platform_images(receipts):
    images = {}
    commits = set()
    for service, role in PLATFORM_ROLES.items():
        receipt = json.loads((receipts / f"{role}.json").read_text())
        image = receipt["image"]
        commit = receipt["commit"]
        if (not DIGEST.fullmatch(image)
                or not image.startswith(f"{REGISTRY}/platform/helix-platform-{role}@")
                or not re.fullmatch(r"[a-f0-9]{40}", commit)):
            raise ValueError(f"{role}.json must identify a GitLab Platform image and its commit.")
        images[service] = image
        commits.add(commit)
    if len(commits) != 1:
        raise ValueError("Select the four Platform receipts from the same pipeline.")
    return images


def resolve_reference(reference):
    digest = subprocess.check_output(
        ["docker", "buildx", "imagetools", "inspect", "--format", "{{.Manifest.Digest}}", reference],
        text=True,
    ).strip()
    if not DIGEST_VALUE.fullmatch(digest):
        raise ValueError(f"Could not resolve a SHA-256 manifest digest for {reference}.")
    if "@" in reference:
        if not reference.endswith("@" + digest):
            raise ValueError(f"Registry digest does not match the receipt for {reference}.")
        return reference
    last_component = reference.rsplit("/", 1)[-1]
    repository = reference.rsplit(":", 1)[0] if ":" in last_component else reference
    return f"{repository}@{digest}"


def make_inventory(tag, receipts, frontends):
    if not TAG.fullmatch(tag) or tag.lower() == "latest":
        raise ValueError("Select an explicit GitLab solution build tag, other than latest.")
    overrides = platform_images(receipts) if receipts else {}
    overrides.update(frontends)
    layout = (DISTRIBUTION / "docker-compose.yaml").read_text(encoding="utf-8")
    references = {}
    resolved = {}
    for match in IMAGE_LINE.finditer(layout):
        service = match[1]
        _, _, image_value = match[0].rpartition("    image:")
        image_value = image_value.strip()
        if image_value.startswith("${"):
            owner = "platform-ingestion-api" if service == "platform-media-init" else service
            image_value = overrides.get(owner, f"{SOLUTION}/helix-{owner}:{tag}")
        if image_value not in resolved:
            resolved[image_value] = resolve_reference(image_value)
        references[service] = resolved[image_value]
    if not references or not references.keys() >= PLATFORM_ROLES.keys():
        raise ValueError("Could not read the application service images from Compose.")
    return references


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag", required=True, help="Existing GitLab solution build tag")
    parser.add_argument("--platform-receipts", type=Path, help="Optional directory with the four Platform CI receipts")
    parser.add_argument("--web-ui", help="Override the Web UI with a verified GitLab image digest")
    parser.add_argument("--web-ui-admin", help="Override the Admin UI with a verified GitLab image digest")
    parser.add_argument("--output", type=Path, required=True, help="New digest inventory JSON file")
    args = parser.parse_args()
    try:
        if args.output.exists():
            raise ValueError("Select a new output file for the digest inventory.")
        frontends = {name: image for name, image in (("web-ui", args.web_ui), ("web-ui-admin", args.web_ui_admin)) if image}
        if any(not DIGEST.fullmatch(image) or not image.startswith("gitlab.vaxtor.com:5050/")
               for image in frontends.values()):
            raise ValueError("Frontend overrides must be full GitLab image references pinned by digest.")
        images = make_inventory(args.tag, args.platform_receipts, frontends)
        with args.output.open("x", encoding="utf-8") as output:
            json.dump(images, output, indent=2, sort_keys=True)
            output.write("\n")
    except (OSError, KeyError, TypeError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Helix GitLab inventory: {error}\n")


if __name__ == "__main__":
    main()
