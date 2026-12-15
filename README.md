# Helix distribution

Install the pilot on a clean Linux host with local PostgreSQL. The signed
release starts Caddy and Helix on one Docker network. Updates in this phase
replace only the web images and preserve the installation settings and CA.

## Install

1. Prepare Bash, Docker Compose, OpenSSL 3, `jq`, GNU tar and coreutils,
   `gzip`, `curl`, `flock`, iproute2 and the PostgreSQL client tools.
   Install PostgreSQL locally.
2. From the approved GitLab Release, download `bootstrap.sh` and
   the matching `helix-cli-<version>.tar.gz` into a folder on the Linux
   host. For private images, log Docker in with
   read-only registry access. For private package downloads, put the HTTP
   authorization header in `/etc/helix/package-headers`, owned by root with
   mode `0600`. These credentials are separate.
3. From that folder, install the tool and obtain the scripts for its release:

   ```bash
   sudo bash bootstrap.sh --file ./helix-cli-*.tar.gz
   sudo helix postgres scripts
   ```

4. Use the verified scripts at the printed path to prepare the
   [local databases and TLS](postgres/README.md). Then install:

   ```bash
   sudo helix install
   sudo helix status
   ```

The installer selects the version of the CLI, then asks for the hostname,
interface, HTTPS mode and PostgreSQL
inputs. It keeps installation state under `/var/lib/helix` and reports the
path to the protected initial credentials file. In private HTTPS mode,
export the public CA with `sudo helix ca > helix-root-ca.crt` and trust it on
clients. Public mode requires a hostname and ingress reachable for ACME.

For an offline host, bring the bootstrap and CLI archive, the signed
application package with its three SQL files, and all images at their
recorded digests. Pass `--package DIR` to both `sudo helix postgres scripts`
and `sudo helix install`, using the directory that holds the signed files.

## Check and apply an update

```bash
sudo helix update --check --version v1.0.1
sudo helix update --version v1.0.1
sudo helix status
```

For a local package use `--package DIR`. The check verifies the signed
metadata; the installer checks compatibility before changing containers.
If the new web images fail their checks, it attempts to restore the previous
images. If an operation is interrupted, retry the same release shown by
`helix status`. An update requires an explicit version or local package;
the stable channel is not published yet.

## Repository map

- `docker-compose.yaml` and [`caddy/`](caddy/README.md): services and HTTPS.
- `config/web-ui*/`: runtime settings templates consumed by the web images.
- `auth/`, `nats/`, `observability/`: packaged service settings and bootstrap inputs.
- [`postgres/`](postgres/README.md): manual provisioning inputs signed as release assets.
- `helix` and `runtime/`: the Bash command and its private implementation.
- [`release_build/`](release_build/README.md): CI, release tooling and publication.
