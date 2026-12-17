# Prepare local PostgreSQL

## Automatic preparation

On a dedicated Ubuntu host with a fresh local PostgreSQL 18 cluster, run:

```bash
sudo helix postgres prepare
```

The command selects the online cluster and the VM interface address. Use
`--postgres-port PORT` or `--bind-ip IPV4` only if automatic selection is
ambiguous. It applies the verified SQL using the local `postgres` account.

Helix creates a local PostgreSQL CA and a server certificate for
`postgres.helix.internal`; Compose maps that name to the VM address. The
cluster's `/etc/postgresql/18/<cluster>/helix/` directory holds the certificates,
private keys and managed configuration. The CA private key is readable
only by root. The server key is owned by root and readable by the `postgres`
group. The original `pg_hba.conf` remains in place. Helix's rules allow
`helix_app` and `helix_migrator` to connect over TLS with SCRAM to both
databases from the VM address and the Helix Docker subnet (`172.30.110.0/24`).
Helix refuses a shared cluster, unrelated Helix roles or databases, and
custom listener, TLS or network authentication settings.

Helix adds a configuration include and restarts the cluster when needed.
Before reporting success it tests both accounts on both databases with
`verify-full`. If the new configuration fails startup or verification,
it restores the previous configuration and restarts the cluster. Retry
with the same release if it was interrupted. Existing Helix preparation
state and keys are reused; the command does not rotate passwords or
certificates.

Expect `PostgreSQL databases prepared: identity and platform. TLS verified.`
The root-only `/var/lib/helix/postgres-passwords.json` records the service
passwords and connection settings used by `sudo helix install`.

### Use your own passwords

On the PostgreSQL server, create a separate root-only file before running
`prepare`. From Bash:

```bash
sudo sh -c 'umask 077; exec nano /root/helix-postgres-passwords.json'
```

In the editor, replace the placeholders with two distinct passwords and
save the file. Use at least 16 characters for each password, using only
letters, digits, `_` or `-`.

```json
{
  "app": "<password for helix_app>",
  "migrator": "<password for helix_migrator>"
}
```

Run preparation with the protected file:

```bash
sudo helix postgres prepare --postgres-passwords /root/helix-postgres-passwords.json
```

To inspect the saved configuration, use a private administrator terminal:

```bash
sudo cat /var/lib/helix/postgres-passwords.json
```

If preparation already finished but Helix is not installed yet, change
the role passwords in PostgreSQL first. Connect with
`sudo -u postgres psql -X -p 5432 -d postgres`, using the same port as
`prepare`. Run `\password helix_app` and `\password helix_migrator`,
then `\q`. Use `sudoedit /var/lib/helix/postgres-passwords.json` to make
the `app` and `migrator` entries match. Editing the JSON file alone does
not change the database roles. After installation, rotate the database
roles and the deployed services together.

## DBA-managed preparation

For manual preparation, run `sudo helix postgres scripts` to verify and
save the SQL files without changing PostgreSQL. From the directory it
prints, run the files in order as the PostgreSQL administrator, with `psql -f`:

1. `create-roles.sql` creates the shared service roles. Set passwords for
   `helix_app` and `helix_migrator` interactively using `psql`'s `\password`.
2. `provision-identity.sql` creates the Auth database and its grants.
3. `provision-platform.sql` creates the Platform database and its grants.

`helix_migrator` is the installation's schema-owner account. The application
containers use `helix_app`; `helix_admin` is an optional DBA login with the
owner role and is not used by the installer. Configure PostgreSQL to listen
on the VM interface and present a certificate for the database hostname.
Allow `hostssl` connections with `scram-sha-256` for both roles and databases
from the VM address and the Helix Docker subnet. Give `helix install` the
certificate hostname, port, public CA path and service passwords. Passwords
must have at least 16 characters using letters, digits, `_` or `-`.

These SQL files create databases and grants, not application tables. The
seeders apply EF Core migrations when a new release is installed. Web-only
updates do not run the seeders.

## Manage PostgreSQL backups

Helix backs up the dedicated PostgreSQL 18 cluster prepared by
`helix postgres prepare`, including `identity`, `platform`, and PostgreSQL
roles, using the default tablespaces. Install pgBackRest with PostgreSQL 18
and block incremental support.
Managed scheduling requires systemd and the bootstrapped Helix CLI.
Installation files, application volumes, and PostgreSQL configuration
outside the cluster data directory require separate protection.

### Configure and enable

Generate and edit the policy before installation or on an existing host:

```bash
helix backup defaults > backup-policy.json
${EDITOR:-vi} backup-policy.json
```

During installation, pass `sudo helix install --backup-policy backup-policy.json --enable-backup`.
Omit `--enable-backup` to save the policy and leave managed backups disabled.
Without backup options the installer leaves backups disabled. On an existing
installation, use:

```bash
sudo helix backup configure --file backup-policy.json
sudo helix backup enable
sudo helix backup create --full
sudo helix backup status
```

Enabling or disabling continuous WAL archiving restarts the dedicated
cluster. Run it in an appropriate maintenance window on an existing
installation. Enabling schedules the daily job and checks the archive.
Protection remains incomplete until the explicit first physical base
finishes. `helix backup disable` stops managed scheduling and archiving;
it preserves existing copies and requires a new base before reporting
continuous protection again.

The generated policy starts at `03:00` local host time. The daily job runs
an incremental except when the previous full backup is at least
`fullEveryDays` old (28 days). Keep `retainFull` full chains (default 2).
Provision room for an additional full before expiration can free the old
chain, and for WAL and incrementals. These are counts and intervals, not a
guaranteed retention period. Track actual storage usage and restore time
before tightening policy. Scheduling never creates the initial full
backup implicitly.

### Choose the repository

- **Local:** set `repository.type` to `local` and `repository.path` to an
  existing directory writable by `postgres`, for example
  `/srv/helix-backups/postgres`. A repository on the same host is useful
  for upgrade recovery, but it does not protect against loss of that host.
  To create the default directory on the lab host, run
  `sudo install -d -o postgres -g postgres -m 0700 /srv/helix-backups/postgres`.
- **NAS:** use `type: "nas"`, `path` below the mounted share, `mount` for the
  mount point, `source` exactly as reported by `findmnt`, and `cipherKeyFile`.
  Make the unmounted directory inaccessible for writes by `postgres` and
  arrange for the client to mount the share on boot. Helix checks the source
  and mount when accessing the repository, including WAL archiving.
- **Remote:** use `{"type":"native"}` with a native
  [pgBackRest configuration](https://pgbackrest.org/user-guide.html) for the
  `helix` stanza and a single `repo1`, for example an SSH repository host
  or an S3-compatible service. Provision credentials in the protected
  native configuration. Set `pg1-path` and `pg1-port` to the dedicated local
  primary. Keep count-based full retention and let Helix own scheduling and
  expiration for this repository. Helix reports remote capacity as unknown
  when the repository has no local filesystem to measure.

For managed encryption, give `cipherKeyFile` a root-owned regular file
(mode `0600`) with 32-128 base64-compatible characters. Keep the key
recoverable separately from the server and repository. Use a distinct
repository if changing the encryption key. To change destinations, disable
backups first, release any registered restore points you no longer need,
apply the policy, then enable and take a new base. Keep the old repository
and its key until its recovery coverage is no longer needed.

### Check capacity and diagnose failures

```bash
sudo helix backup check
sudo helix backup status
sudo helix backup list
sudo helix backup verify
sudo helix backup support > helix-backup-status.json
```

`check` enforces `minFreeGiB` and checks for exhausted inodes on the
measurable filesystems. `warnFreePercent` is an earlier warning in
**Backups and storage** in Admin UI. The UI also warns about failed or
overdue backups and WAL archiving problems; it uses read-only reports
from the host. A full backup to a local filesystem also checks the
estimated uncompressed database size plus reserve. These checks are
estimates and do not reserve bytes. Keep additional headroom for database
growth, archive interruptions, and the isolated restore destination.

Use `df -h`, `df -i`, and `findmnt -T /path/to/repository` to diagnose
capacity and mounts. Check the service log locally with
`sudo journalctl -u helix-backup.service`. Use the separate `support` JSON
when reporting an issue; it excludes repository paths and credentials.
Do not delete PostgreSQL WAL files to reclaim space. Fix the destination
or expand storage, then check whether the archive and backup chain still
cover the required recovery window.

### Create and restore a point

If a recent incremental is useful, take it while the application is
still serving traffic. For a point that must preserve all writes accepted
before maintenance, drain and stop writers before creating the point:

```bash
sudo helix backup create
sudo helix backup restore-point
```

The second command verifies an existing backup and the archived WAL up
to the marker; it does not create another full or incremental backup.
Retain the reported name, or list the registered points with
`sudo helix backup points`. While a Helix point is registered, scheduled
backup continues and repository expiration is paused. After the point is
no longer required, release it and apply retention:

```bash
sudo helix backup forget-point helix_20261215T170029Z_de14c9203c40
sudo helix backup expire
```

To stage a recovery, use an isolated host or a separate cluster directory
with enough capacity. Supply the same repository access and encryption key.
On a recovery-only host, use the protected native pgBackRest `helix`
configuration to connect to the existing repository. There is no need to
activate scheduling or register a new primary on that host.

```bash
sudo install -d -o postgres -g postgres -m 0700 /srv/helix-restore
sudo helix backup restore --point helix_20261215T170029Z_de14c9203c40 --target /srv/helix-restore
```

For disaster recovery without a named marker, use `--latest-backup` to
stage recovery to the end of the latest successful backup, or
`--time 2026-12-15T17:00:00Z` to choose a UTC time covered by the archive.

This stages a physical restore in the empty directory. Start it with an
isolated PostgreSQL listener using the same major version, required
extensions and compatible cluster configuration. WAL replay pauses at
the requested point. Verify the target and data with read-only checks
before promotion. This command does not overwrite or promote the live
cluster. Applying migrations and restoring the previous service release
from `helix update` are a separate rollout phase.
