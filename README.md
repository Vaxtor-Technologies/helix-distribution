# Helix distribution

Install the pilot on a clean Linux host with local PostgreSQL. The signed
release starts Caddy and Helix on one Docker network. Updates in this phase
replace only the web images and preserve the installation settings and CA.

## Install

Prepare Bash, Docker Compose, OpenSSL 3, `jq`, GNU tar and coreutils,
`gzip`, `curl`, `flock`, iproute2 and the PostgreSQL client tools. Install
PostgreSQL locally. For private images, run
`sudo docker login gitlab.vaxtor.com:5050` with read-only registry access.

When the release assets are publicly downloadable, install the tool using
the HTTPS URL shown in Distribution under **Settings > Pages**:

```bash
pages_url='https://pages.example.com/helix/distribution'
curl -fsSL "$pages_url/install" | sudo bash
```

By default the installer uses the announced stable release. To select a
specific GitHub release, use `curl -fsSL "$pages_url/install" | sudo bash -s -- --version 0.0.5`
with a version published in GitHub Releases. Both the Pages installer and
the Helix CLI accept `--version 0.0.5` and `--version v0.0.5`; both select
the same GitHub tag, `v0.0.5`.
To inspect the installer before running it, download `/install` to a file
and run it with `sudo bash`. The version-specific `bootstrap.sh` in each
GitHub Release is also available for offline use.

Prepare the roles and both empty databases on a fresh local PostgreSQL server:

```bash
sudo helix postgres prepare
```

Helix generates and saves the database credentials for installation.
See [local database preparation](postgres/README.md) for custom credentials,
manual preparation and TLS. Then install and check status:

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

For a private repository or an offline host, download the approved GitHub
Release assets first. Run the matching `bootstrap.sh` and pass `--package DIR`
to both `sudo helix postgres prepare` and `sudo helix install`, using the
directory with the signed release and its three SQL files. Add `--pull`
to the install command to pull private images using Docker's login.
On an offline host, load the images by digest first and omit `--pull`.

## Back up PostgreSQL

Use `helix backup defaults` to start an editable policy. Apply it at install
time with `--backup-policy FILE` or on an existing host with
`sudo helix backup configure --file FILE`. See
[Manage PostgreSQL backups](postgres/README.md#manage-postgresql-backups)
for scheduling, destinations, capacity checks and isolated recovery.

## Update the Helix CLI

```bash
helix --version
sudo helix self-update --check
sudo helix self-update
helix --version
```

`self-update` checks the stable channel, verifies the signed release
manifest and installs a newer CLI only after verifying the bootstrap
against the manifest. It leaves the running application and its data
unchanged. If the installed CLI does not have `self-update` or a stable
channel URL, install a current CLI using the Pages installer above.

## Check and apply an application update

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

## Publish a release

Push one new protected `vMAJOR.MINOR.PATCH` tag on a validated commit from
`main`. Use a version higher than every release already published, including
pre-releases and the historical `v0.0.3`. Pull requests run the CLI/package
and PostgreSQL checks. A tag must point to a merged PR's tested tree. The
release workflow checks that evidence without rerunning the PR suite.

GitHub Actions publishes a **pre-release** after installing the signed package
in a clean system container. A second lab downloads and installs the published
assets. Stable promotion is disabled by default during the test pilot.
See the [publishing guide](release_build/README.md#publish-a-new-version)
for the tag commands and [GitHub configuration](release_build/README.md#configure-the-github-repository)
for the two tag rulesets and signing secrets.

## Repository map

- `docker-compose.yaml` and [`caddy/`](caddy/README.md): services and HTTPS.
- `config/web-ui*/`: runtime settings templates consumed by the web images.
- `auth/`, `nats/`, `observability/`: packaged service settings and bootstrap inputs.
- [`postgres/`](postgres/README.md): manual provisioning inputs signed as release assets.
- `helix` and `runtime/`: the Bash command and its private implementation.
- [`release_build/`](release_build/README.md): CI, release tooling and publication.
- [`tests/`](tests/README.md): local and CI distribution smoke tests.
