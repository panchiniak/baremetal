# Changelog

All notable changes to baremetal are documented here. Releases are signed
tags on `master`; each release ships a `git archive` tarball with a
SHA256SUMS file and a detached GPG signature (key `41CBD5950866AE66`,
public key bundled at `tools/keys/release-signing.asc`).

## [Unreleased]

- `chain-connect` now supports a per-hop SSH user via `user@IP` hop syntax
  (e.g. `baremetal chain-connect 192.168.56.10 rodrigo@192.168.129.35
  192.168.129.154`).  Plain IPs keep using the `--user` default (`vagrant`),
  the registry stores a per-hop `users` array, and `--status` /
  `--status-update` probe each hop with its own user.

## [1.1.0] - 2026-12-23

- New `baremetal assign` verb: give an already-registered machine (e.g. one
  that only answers on `127.0.0.1` via forwarded ports) a `--fixed-ip`
  and/or `--fixed-ip-public` address — with optional explicit IP values
  (`--fixed-ip=<ip>`, `--fixed-ip-public=<ip>`), duplicate detection across
  machines, warnings for out-of-range / reserved host-only addresses, and
  `--reload` to apply the change immediately (`vagrant reload` on a running
  machine, `vagrant up` otherwise).
- `chain-connect --status` now supports `--format text|diagram|json|html`
  (with `--diagram` / `--json` / `--html` shortcuts):
  - `diagram` renders the topology as a drawing made of text (UTF-8 box
    drawing with an ASCII fallback for non-UTF-8 terminals), including node
    roles and a cross-chain machines overview.
  - `json` emits a stable, engine-neutral topology document (version 1:
    `chains`, `nodes`, `links` with statuses and verification times) that can
    feed any graph engine.
  - `html` embeds that JSON in a self-contained page rendered with
    Cytoscape.js + dagre (pinned CDN), falling back to readable static tables
    when offline.
  - The original `text` output remains the default.
- Release tooling: drop `--batch` from artifact signing so pinentry can
  prompt interactively, and refresh the bundled release-signing public key.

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
[1.1.0]: https://github.com/panchiniak/baremetal/releases/tag/v1.1.0
