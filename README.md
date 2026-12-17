# Helix distribution

The signed Helix distribution pilot runs on a dedicated Linux host with
local PostgreSQL. Release packages are available from
[GitHub Releases](https://github.com/Vaxtor-Technologies/helix-distribution/releases).
Pulling the application images requires access to the private registry.

## Operator guides

- [Install Helix](docs/install.md): prepare the server, choose HTTPS,
  install a signed release and verify both web apps.
- [Update Helix](docs/update.md): check and update the CLI or application.
- [Operate Helix](docs/operate.md): plan recovery and diagnose failures.

Use the guide from the tag of the release you are operating. On GitHub,
open the release's tag and then this README; its links stay within that
revision. Earlier tags may predate these guides.

## Repository map

- `docker-compose.yaml` and [`caddy/`](caddy/README.md): services and HTTPS.
- `config/web-ui*/`: runtime settings templates consumed by the web images.
- `auth/`, `nats/`, `observability/`: packaged service settings and bootstrap inputs.
- [`postgres/`](postgres/README.md): manual provisioning inputs signed as release assets.
- `helix` and `runtime/`: the Bash command and its private implementation.
- [`release_build/`](release_build/README.md): CI, release tooling and publication.
- [`tests/`](tests/README.md): public CLI/package and PostgreSQL checks.
