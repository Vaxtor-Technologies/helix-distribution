#!/usr/bin/env python3
"""Resolve the packaged Compose without a daemon or installation credentials."""

import argparse
import json
import os
from pathlib import Path
import subprocess


def verify(payload):
    images = json.loads((payload / "images.json").read_text())
    settings = {
        "HELIX_PUBLIC_BASE_URL": "https://helix.example.test",
        "HELIX_PUBLIC_HOST": "helix.example.test",
        "HELIX_BIND_ADDRESS": "192.0.2.10",
        "HELIX_WEB_UI_CLIENT_ID": "fixture-web",
        "HELIX_WEB_UI_ADMIN_CLIENT_ID": "fixture-admin",
        "POSTGRES_HOST": "postgres.example.test",
        "POSTGRES_APP_PASSWORD": "test-not-a-credential",
        "POSTGRES_MIGRATOR_PASSWORD": "test-not-a-credential",
        "NATS_PASSWORD": "test-not-a-credential",
        "GRAFANA_ADMIN_PASSWORD": "test-not-a-credential",
        "HELIX_INTERNAL_DOCS_PASSWORD": "test-not-a-credential",
        "HELIX_AUTH_ADMIN_PASSWORD": "test-not-a-credential",
    }
    image_settings = {f"HELIX_RELEASE_IMAGE_{name.upper().replace('-', '_')}": image
                      for name, image in images.items()}
    for mode, replicas in (("private", None), ("public", None), ("private", "3")):
        environment = dict(os.environ, **settings, **image_settings, HELIX_CADDY_TLS_MODE=mode)
        environment.pop("HELIX_INGESTION_REPLICAS", None)
        if replicas is not None:
            environment["HELIX_INGESTION_REPLICAS"] = replicas
        resolved = subprocess.check_output(
            ["docker", "compose", "--env-file", os.devnull, "-f", str(payload / "docker-compose.yaml"),
             "config", "--format", "json"], env=environment,
        )
        model = json.loads(resolved)
        services = model["services"]
        if {name: service["image"] for name, service in services.items()} != images:
            raise ValueError("Resolved Compose images do not match the inventory.")
        if {name for name, service in services.items() if service.get("ports")} != {"caddy"}:
            raise ValueError("Only Caddy may publish ports in the distribution.")
        if any("helix" not in service.get("networks", {}) for service in services.values()):
            raise ValueError("The services must share the Helix network.")
        expected_host = settings["HELIX_PUBLIC_HOST"]
        caddy = services["caddy"]
        if (caddy["environment"]["HELIX_CADDY_TLS_MODE"] != mode
                or expected_host not in caddy["networks"]["helix"]["aliases"]):
            raise ValueError("Caddy must use the selected HTTPS mode and the public hostname on the internal network.")
        expected_replicas = int(replicas or "1")
        ingestion = services["platform-ingestion-api"]
        if (ingestion.get("scale", 1) != expected_replicas or ingestion.get("container_name")
                or services["platform-api"].get("scale", 1) != 1
                or caddy["environment"]["HELIX_INGESTION_REPLICAS"] != str(expected_replicas)
                or caddy["environment"]["HELIX_COMPOSE_PROJECT"] != model["name"]):
            raise ValueError("Compose and Caddy must agree on the ingestion replica count and project name.")
        if not any(volume.get("source") == "platform-media" and volume.get("target") == "/app/media"
                   for volume in ingestion.get("volumes", [])):
            raise ValueError("Ingestion replicas must use the shared Platform media volume.")
        backup_health = [
            (name, volume)
            for name, service in services.items()
            for volume in service.get("volumes", [])
            if volume.get("target") == "/run/helix-backup"
        ]
        if (len(backup_health) != 1
                or backup_health[0][0] != "platform-api"
                or backup_health[0][1].get("type") != "bind"
                or not backup_health[0][1].get("read_only")):
            raise ValueError("Only Platform management may read the host backup status.")
        print(f"Compose resolved with {mode} HTTPS, {len(images)} pinned services and {expected_replicas} ingestion replica(s).")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("payload", type=Path)
    args = parser.parse_args()
    try:
        verify(args.payload.resolve())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Helix verification: {error}\n")
