# repro-cloud-bundles

Public [Reprobuild](https://github.com/metacraft-labs/reprobuild) workspace bundles,
restored by the setup phase of cloud coding-agent environments (Claude Code on the web,
Codex cloud, Cursor cloud agents, GitHub Copilot coding agent, Antigravity remote agents).
Used by the cloud E2E bundle pilot (CEBP).

Each bundle carries three halves:

- **Nix**: the selection's development shell closure, plus the `repro` and `zstd` it uses;
- **sources**: a minimal, public workspace root and the member checkouts (all public);
- **native**: Reprobuild's store and action-cache records for the selection, so the first
  `repro test` in a fresh VM reuses the compile actions instead of running them.

## Fixed paths

Reprobuild records are valid only at the absolute paths they were created at
(Reprobuild's store-bundle design: same store root, action-cache root and workspace roots). These bundles are created at paths that exist
on every provider image, independent of `$HOME`:

| What | Path |
|---|---|
| store root (`REPRO_STORE_ROOT`) | `/var/tmp/cebp/repro-store` |
| workspace root | `/var/tmp/cebp/ws` |
| member checkout | `/var/tmp/cebp/ws/<repo>` |

## Use in a cloud environment's setup script

```sh
curl --proto '=https' -fsSL \
  https://raw.githubusercontent.com/metacraft-labs/repro-cloud-bundles/main/cloud-setup.sh \
  | bash -s -- <bundle> --activate
```

`cloud-setup.sh` installs single-user Nix when the image has none, resolves `latest` to a
commit, runs that commit's `restore.sh`, installs the `cebp` helper and writes timings,
disk and memory figures to `~/.cebp/setup.json`.

## Working in the restored workspace

```sh
cebp enter            # from the service's checkout: put its branch in /var/tmp/cebp/ws/<repo>
cd /var/tmp/cebp/ws/<repo>
cebp test             # repro test, timed, with cache hits counted -> ~/.cebp/runs.jsonl
cebp back             # fast-forward the service's checkout to the work, then push as usual
cebp report           # setup metrics and every run
```

## Layout

Written by `repro bundle publish --to=github:metacraft-labs/repro-cloud-bundles`
(Reprobuild's GitHub bundle layout):

- branch `latest`: `<bundle>/x86_64-linux/latest.json` and `restore.sh`;
- branches `<bundle>/x86_64-linux/<half>/<id>/bNN`: the content-addressed parts;
- branch `main`: this README, `cloud-setup.sh`, `cebp` and the `restore-check` workflow,
  which restores a bundle on a fresh GitHub-hosted VM and measures cache reuse against an
  empty-store control.

## Bundles

| Bundle | Repository | Branch |
|---|---|---|
| `nim-libvterm` | [metacraft-labs/nim-libvterm](https://github.com/metacraft-labs/nim-libvterm) | `agents` |
