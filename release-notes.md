# Helix on-premises pilot

This release installs Helix on a clean Linux host with local PostgreSQL
already prepared. HTTPS supports a private installation CA or public ACME.
Updates are limited to the two web images. Migration from an existing manual
installation, schema-changing updates and validated backup and restore are
outside the pilot.

The CLI bootstrap now makes its runtime directory readable and traversable
by non-root users. Run this release's bootstrap to replace a previously
installed CLI; no manual permission changes are required. Use `helix version`
or `helix --version` to confirm the new CLI. Application images are unchanged.
