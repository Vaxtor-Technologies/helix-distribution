# Helix distribution

Install the pilot on a clean Linux host with local PostgreSQL. The signed
release starts Caddy and Helix on one Docker network. Updates in this phase
replace only the web images and preserve the installation settings and CA.

## Install

Prepare Bash, Docker Compose, OpenSSL 3, `jq`, GNU tar and coreutils,
`gzip`, `curl`, `flock`, iproute2 and the PostgreSQL client tools. Install
PostgreSQL locally. For private images, log Docker in with read-only
registry access. To read private packages, put the HTTP authorization
header in `/etc/helix/package-headers`, owned by root with mode `0600`.

Install the tool using the HTTPS URL shown in Distribution under
**Deploy > Pages**:

```bash
pages_url='https://pages.example.com/helix/distribution'
curl -fsSL "$pages_url/install" | sudo bash
```

By default the installer uses the announced stable release. To select a
specific release, use `curl -fsSL "$pages_url/install" | sudo bash -s -- --version v0.0.3`.
To inspect the installer before running it, download `/install` to a file
and run it with `sudo bash`. The version-specific `bootstrap.sh` in each
GitLab Release is also available for offline use.

Obtain the verified scripts for the release you selected:

```bash
sudo helix postgres scripts
```

Use the scripts at the printed path to prepare the
[local databases and TLS](postgres/README.md). Then install and check status:

```bash
sudo helix install
sudo helix status
```

The installer selects the version of the CLI, then asks for the hostname,
interface, HTTPS mode and PostgreSQL inputs. It keeps installation state
under `/var/lib/helix` and reports the
path to the protected initial credentials file. In private HTTPS mode,
export the public CA with `sudo helix ca > helix-root-ca.crt` and trust it on
clients. Public mode requires a hostname and ingress reachable for ACME.

For an offline host, bring the self-contained bootstrap, the signed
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
`helix status`. Supply an explicit version or a local package to override
the stable channel. Older tools without a channel URL need an explicit
version or package.

## Repository map

- `docker-compose.yaml` and [`caddy/`](caddy/README.md): services and HTTPS.
- `config/web-ui*/`: runtime settings templates consumed by the web images.
- `auth/`, `nats/`, `observability/`: packaged service settings and bootstrap inputs.
- [`postgres/`](postgres/README.md): manual provisioning inputs signed as release assets.
- `helix` and `runtime/`: the Bash command and its private implementation.
- [`release_build/`](release_build/README.md): CI, release tooling and publication.
