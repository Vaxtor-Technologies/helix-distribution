# Helix distribution

The first delivery phase installs Helix with prepared local PostgreSQL and
Auth installation inputs. It also updates the web images without running
database migrations. Cloud publication, automatic database provisioning,
and data-changing upgrades have separate acceptance criteria.

Release preparation runs from this repository alone. Service repositories
build the images; distribution consumes their digests. The application and
Caddy Compose files, Auth bootstrap templates, JetStream inventory and
observability settings are versioned here. When a shared Auth catalog or
JetStream contract changes, review the corresponding distribution inputs
explicitly. A release must remain rebuildable without an Aspire or solution
checkout.

## Build a signed release

On Linux, use Python 3.11+ and OpenSSL 3. The image inventory is a JSON object whose keys are the service
names in `docker-compose.yaml` and whose values
are complete `repository@sha256:...` references. Include application and
third-party images. Services that share an image still need their own
inventory entry. Caddy is pinned separately in `compose.caddy.yaml`. Run
these commands from the distribution checkout:

```bash
python3 release_build/compose.py \
  --images /release-inputs/images.json \
  --output /release-work/v1.3.0

python3 release_build/package.py v1.3.0 \
  --payload /release-work/v1.3.0 \
  --key /protected/release-signing.pem \
  --notes /release-inputs/release-notes.md \
  --output /release-output/v1.3.0
```

The first command prepares the Compose payload without a signing key. The
second reads that directory and produces the archive, `release.json`, its
Ed25519 signature, and separate release notes. The manifest binds the
version to the archive and each packaged file. CI can pass the prepared
directory as an artifact to the protected signing job.

### Development releases from GitLab Container Registry

While Docker Hub publishing is unavailable, build both pilot packages with
GitLab image references. Log Docker in to `gitlab.vaxtor.com:5050` with
`read_registry` access and resolve an existing solution build tag:

```bash
python3 release_build/gitlab_inventory.py \
  --tag 0.4.8 \
  --output /release-inputs/gitlab-0.4.8-images.json
```

Pass the result to `compose.py --images`. This resolves the actual digests
without publishing or modifying a tag. Use `--platform-receipts DIR` to
replace the four Platform images with GitLab digests from one CI pipeline
(`api.json`, `ingestion-api.json`, `database-seeder.json`, `outbox-worker.json`).
The `0.4.8` frontends predate the current runtime configuration. For a full
installation trial, pass current GitLab digests through `--web-ui` and
`--web-ui-admin`, or select a newer solution build with both compatible
frontends. Keep the same non-web references in the two pilot packages so
the update guard can accept the web-only change.

Platform's protected default-branch pipeline temporarily defaults to
`HELIX_ONPREM_REGISTRY=gitlab`. Set `HELIX_ONPREM_REGISTRY=dockerhub` and
use the existing Docker Hub credentials to publish an official build after
the Docker Hub push permission is restored. Third-party images keep their
upstream repositories. The Linux host needs its own GitLab registry login
with read-only access for `helix install --pull` or `helix update --pull`.

## Publish the administration tool

The public release key and the official URLs are selected when building the
CLI artifact. This step does not use a private key:

```bash
python3 release_build/cli.py v1.0.0 \
  --key /trusted-inputs/helix-release-public.pem \
  --cli-url https://distribution.example.com/helix-cli-v1.0.0.tar.gz \
  --channel-url https://distribution.example.com/stable.json \
  --packages-url https://gitlab.example.com/api/v4/projects/123/packages/generic/helix \
  --output /release-output/cli-v1.0.0
```

Publish `bootstrap.sh` through the trusted distribution channel. It verifies
the CLI archive against its built-in SHA-256 digest and installs `helix`.
Omit the URLs when building an offline-only tool. The CLI uses the
embedded Ed25519 public key for application releases; the stable channel
only suggests a version. The package source must serve the three verified
files under `<packages-url>/<version>/`. If GitLab requires authorization,
place the HTTP request headers in the root-owned mode-0600
`/etc/helix/package-headers` file. Authenticate Docker separately on the host
if the selected image registry is private.

## Install Helix

Use a dedicated Linux host with Bash, Docker Compose, OpenSSL 3, `jq`, GNU
tar, `gzip`, `curl`, `flock`, iproute2 and the PostgreSQL client tools.
Prepare PostgreSQL locally with fresh `identity` and `platform` databases,
the `helix_app` and `helix_migrator` logins, and verified TLS. For this pilot,
use database passwords of at least 16 characters using letters, digits,
`_` or `-`. Keep the hostname in the database TLS certificate and the
public CA file ready.

The DBA can use the [`postgres/`](postgres/) SQL on a fresh PostgreSQL
instance to create the roles, databases and grants. Run `create-roles.sql`
first, set the login passwords interactively with `psql`'s `\password`,
then run `provision-identity.sql` and `provision-platform.sql` as the
PostgreSQL administrator. These inputs are for manual preparation and are
outside the signed application payload.

```bash
sudo bash bootstrap.sh
sudo helix install
sudo helix status
```

For an offline host, load the images by digest and use the local artifacts:

```bash
sudo bash bootstrap.sh --file /media/helix/helix-cli-v1.0.0.tar.gz
sudo helix install --package /media/helix/v1.3.0
```

The tool asks for the Helix hostname, local interface address and HTTPS
mode, plus the local PostgreSQL TLS and credential inputs. The passwords
are read without echo. For automation, pass `--non-interactive`,
`--hostname`, `--bind-ip`, `--tls`, `--postgres-host`, `--postgres-port`,
`--postgres-ca` and `--postgres-passwords`. The latter points to a mode-0600
root-owned JSON file with `app` and `migrator` string properties. Password
values never appear in command arguments.

Helix generates its own Auth signing key, browser client IDs, initial
catalog and service credentials, and keeps them under `/var/lib/helix`.
Read the initial operator credentials from the mode-0600 file reported
after installation. Caddy creates its HTTPS state on the host; in private
mode enroll the public CA on clients.

## Check and apply an update

```bash
sudo helix update --check
sudo helix update --version v1.3.1
sudo helix status
```

Use `helix update --package DIR` for a local signed release. This phase
admits changes to the Web UI and Admin UI images. Other image or packaged
configuration changes are rejected before recreating services. If a
readiness check fails, the tool reapplies the previous web images.
`helix status` reports the active release, the phase of a pending
operation and the Docker service state. Retry a pending operation with the
same version or local package. PostgreSQL provisioning, data-changing
updates and backup/restore remain separate work.
