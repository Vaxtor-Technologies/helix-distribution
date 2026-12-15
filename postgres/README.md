# Prepare local PostgreSQL

## Automatic preparation

On a dedicated Ubuntu host with a fresh local PostgreSQL 18 cluster, run:

```bash
sudo helix postgres prepare
```

The command selects the online cluster and the VM interface address. Use
`--postgres-port PORT` or `--bind-ip IPV4` only if automatic selection is
ambiguous. It applies the verified SQL using the local `postgres` account.
To supply your own passwords instead of generating them, pass
`--postgres-passwords FILE` with a root-owned JSON file (mode `0600`)
containing `app` and `migrator` password strings.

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
