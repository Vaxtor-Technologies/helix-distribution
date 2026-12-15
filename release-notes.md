# Helix v0.0.7

- The bootstrap sets the CLI runtime directory permissions automatically.
  `helix --help` and `helix version` now work without `sudo`.
- Added `helix --version` as an alias for `helix version`.

To update an existing CLI, run the `v0.0.7` bootstrap. No manual permission
changes are needed. Updating the CLI leaves the installed application and
its data unchanged.
