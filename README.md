# Helix distribution

Install the pilot on a clean Linux host with local PostgreSQL. The signed
release starts Caddy and Helix on one Docker network. Updates in this phase
replace only the web images and preserve the installation settings and CA.

## Install

1. Prepare Bash, Docker Compose, OpenSSL 3, `jq`, GNU tar and coreutils,
   `gzip`, `curl`, `flock`, iproute2 and the PostgreSQL client tools.
   Prepare the [local databases and TLS](postgres/README.md).
2. From the approved GitLab Release, download `bootstrap.sh` and
   `helix-cli-v1.0.0.tar.gz` from the same version. Use the actual release
   version in the commands below. For private images, log Docker in with
   read-only registry access. For private package downloads, put the HTTP
   authorization header in `/etc/helix/package-headers`, owned by root with
   mode `0600`. These credentials are separate.
3. Install the tool, then the selected application release:

   ```bash
   sudo bash bootstrap.sh --file ./helix-cli-v1.0.0.tar.gz
   sudo helix install --version v1.0.0
   sudo helix status
   ```

The installer asks for the hostname, interface, HTTPS mode and PostgreSQL
inputs. It keeps installation state under `/var/lib/helix` and reports the
path to the protected initial credentials file. In private HTTPS mode,
export the public CA with `sudo helix ca > helix-root-ca.crt` and trust it on
clients. Public mode requires a hostname and ingress reachable for ACME.

For an offline host, bring the bootstrap and CLI archive, the signed
application package, and all images at their recorded digests. Install with
`sudo helix install --package /media/helix/v1.0.0`.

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
`helix status`. The pilot requires an explicit version or local package;
the stable channel is not published yet.

## Repository map

- `docker-compose.yaml` and [`caddy/`](caddy/README.md): services and HTTPS.
- `config/web-ui*/`: runtime settings templates consumed by the web images.
- `auth/`, `nats/`, `observability/`: packaged service settings and bootstrap inputs.
- [`postgres/`](postgres/README.md): manual database provisioning outside the release.
- `helix` and `runtime/`: the Bash command and its private implementation.
- [`release_build/`](release_build/README.md): CI, release tooling and publication.
