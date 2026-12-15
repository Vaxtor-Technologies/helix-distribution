# Prepare local PostgreSQL

Use `sudo helix postgres prepare` for a fresh local PostgreSQL 18 instance.
It applies the verified SQL using the local `postgres` account and saves
the generated service credentials for `helix install`. To supply your own,
pass `--postgres-passwords FILE` with a root-owned JSON file (mode `0600`)
containing `app` and `migrator` password strings. Helix does not modify
PostgreSQL listener or TLS configuration.

For manual preparation, run `sudo helix postgres scripts` to verify and
save the SQL files without changing PostgreSQL. From the directory it
prints, run the files in order as the PostgreSQL administrator, with `psql -f`:

1. `create-roles.sql` creates the shared service roles. Set passwords for
   `helix_app` and `helix_migrator` interactively using `psql`'s `\password`.
2. `provision-identity.sql` creates the Auth database and its grants.
3. `provision-platform.sql` creates the Platform database and its grants.

`helix_migrator` is the installation's schema-owner account. The application
containers use `helix_app`; `helix_admin` is an optional DBA login with the
owner role and is not used by the installer. Give the installer the database
hostname on the TLS certificate, the public CA file and the two service
passwords. The pilot expects at least 16 characters using letters, digits,
`_` or `-`.

These SQL files create databases and grants, not application tables. The
seeders apply EF Core migrations when a new release is installed. Web-only
updates do not run the seeders.
