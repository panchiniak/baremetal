# Changelog

All notable changes to baremetal are documented here. Releases are signed
tags on `master`; each release ships a `git archive` tarball with a
SHA256SUMS file and a detached GPG signature (key `41CBD5950866AE66`,
public key bundled at `tools/keys/release-signing.asc`).

## [1.0.0] - 2026-12-07

First released version. Snapshot of `master` as it stood at this tag:

- VM lifecycle wrapper (`up`, `down`, `status`, `destroy`) around Vagrant
  with fixed-IP and port management.
- SSH chains across hosts (`chain-connect`) with key propagation and
  `--status` / `--status-update` reporting.
- Ansible provisioning (host and guest defaults, dynamic inventory,
  geerlingguy roles via `requirements.yml`).
- Release tooling: `tools/release.sh` (signed tag + tarball + checksums +
  signature), `tools/verify-release.sh`, and
  `tools/release-install.sh` (HTTPS download → verify → extract, no git).
- Version provenance: `VERSION` carries the exact commit SHA in every
  archive (export-subst).

[1.0.0]: https://github.com/panchiniak/baremetal/releases/tag/v1.0.0
