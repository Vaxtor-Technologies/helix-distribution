# Prepare local PostgreSQL

Use a fresh PostgreSQL 18 instance with TLS. After installing the CLI,
run `sudo helix postgres scripts` to verify and save the SQL files for its
release. From the directory it prints, run the files in order as the
PostgreSQL administrator, with `psql -f`:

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
