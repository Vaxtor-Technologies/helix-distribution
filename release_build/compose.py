#!/usr/bin/env python3
"""Prepare versioned Compose inputs and bind each service to a release digest."""

import argparse
import json
import os
from pathlib import Path
import re
import tempfile


DISTRIBUTION = Path(__file__).resolve().parents[1]
DIGEST = re.compile(r"[a-z0-9][a-z0-9./:_-]*@sha256:[a-f0-9]{64}")
IMAGE_LINE = re.compile(r"^  ([a-z0-9-]+):\n(?:(?!^  [^\s]).*\n)*?    image: [^\n]+", re.MULTILINE)
APP_FILES = (
    "docker-compose.yaml", "auth/api/appsettings.Production.json",
    "auth/database-seeder/appsettings.Production.json", "config/web-ui/environment.json",
    "config/web-ui-admin/environment.json", "observability/grafana/dashboards/helix-core.json",
    "observability/grafana/provisioning/dashboards/dashboards.yaml",
    "observability/grafana/provisioning/datasources/datasources.yaml",
    "observability/loki.yaml", "observability/otel-collector.yaml",
    "observability/prometheus.yaml", "observability/tempo.yaml",
)
HTTPS_FILES = (
    "caddy/Caddyfile", "caddy/routes.caddy",
    "caddy/tls/private.caddy", "caddy/tls/public.caddy",
)
AUTH_TEMPLATES = (
    "roles.json", "tenants.json", "users.json", "applications.json",
    "bootstrap.json", "migration-manifest.json",
)
SOURCE_FILES = (
    *APP_FILES, *HTTPS_FILES, "nats/inventory.json",
    *(f"auth/bootstrap/{name}" for name in AUTH_TEMPLATES),
)
PAYLOAD_FILES = (*SOURCE_FILES, "images.json")


def release_files(inventory):
    files = {name: (DISTRIBUTION / name).read_bytes() for name in SOURCE_FILES}
    images = json.loads(inventory.read_text(encoding="utf-8"))
    compose = files["docker-compose.yaml"].decode()
    services = {match[1] for match in IMAGE_LINE.finditer(compose)}
    if not isinstance(images, dict) or services != images.keys() or not {"web-ui", "web-ui-admin"} <= services:
        raise ValueError("The digest inventory must cover every application Compose service exactly once.")
    if any(not isinstance(image, str) or not DIGEST.fullmatch(image) for image in images.values()):
        raise ValueError("All application and third-party images must use SHA-256 digest references.")
    if images["platform-media-init"] != images["platform-ingestion-api"]:
        raise ValueError("The Platform media initializer must reuse the ingestion API image.")

    files["docker-compose.yaml"] = IMAGE_LINE.sub(replace_image, compose).encode()
    files["images.json"] = json.dumps(images, sort_keys=True).encode()
    return files


def replace_image(match):
    prefix, _, _ = match[0].rpartition("    image:")
    key = "HELIX_RELEASE_IMAGE_" + match[1].upper().replace("-", "_")
    return f'{prefix}    image: "${{{key}:?Missing signed image reference}}"'


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("images", "output"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    args = parser.parse_args()
    try:
        files = release_files(args.images)
        target = args.output.resolve()
        if target.exists():
            raise ValueError("The prepared payload directory already exists.")
        with tempfile.TemporaryDirectory(dir=target.parent) as scratch:
            staging = Path(scratch) / "payload"
            for name, data in files.items():
                path = staging / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data)
            staging.rename(target)
    except (OSError, ValueError) as error:
        parser.exit(1, f"Helix Compose: {error}\n")


if __name__ == "__main__":
    main()
