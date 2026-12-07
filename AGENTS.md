# AGENTS.md

NixOS flake for the home NAS. It holds the family's only copy of a lot of data, on an encrypted
ZFS mirror. See `README.md` for hardware, storage, deployment and open items.

## Owner preferences

- **Native NixOS first. This is a core principle.** When nixpkgs has a NixOS module or a
  package for something, use it. Fall back to a container only when no native option exists,
  and say why.
- Podman over Docker, FOSS over proprietary, everything declared in Nix rather than set by hand
  on the NAS.
- Give sources and be precise for factual claims (option names, versions, hardware
  behaviour). Say when something is unverified.

## Stack

- NixOS `nixos-26.11`, as a flake. `flake.lock` pins nixpkgs and disko. `make deploy` moves
  nixpkgs to the latest `nixos-26.11` commit first (`UPDATE=0` skips that). Do not update the
  lock otherwise unless asked, and never move to another channel.
- `system.stateVersion = "26.05"` (the release the NAS was installed with). Do not change it,
  even when the channel moves on.
- Default (LTS) kernel. Do not switch to `linuxPackages_latest` or a custom kernel without
  checking that ZFS supports it and that `it87_wdt` still works. Without the watchdog driver,
  the NAS reboots every few minutes.
- `networking.hostId` must not change, or ZFS will refuse to import the pool.

## Layout

`flake.nix` lists the modules. New services get their own file in `modules/`, added to that list.
`modules/boot.nix` is the boot loader, Secure Boot and initrd SSH; `modules/web.nix` the
nginx and ACME defaults every site shares; `ram-image/` a RAM-only system started with kexec,
for work on the SSD without a USB stick.

Scripts and programs go in their own files (`.sh`, `.py`) next to the module, in a folder per
module (`modules/tank-unlock/`, `modules/ddns/`), read with `builtins.readFile` into
`writeShellApplication` or `pkgs.writers.writePython3Bin`, which lint them at build time. Pass
values from Nix through the unit's `environment`, not by interpolating into the script, so the
files stay plain shell or Python. Short config snippets (nginx `extraConfig`) can stay inline.
Our own services merge a sandbox set from `lib/sandbox.nix` into `serviceConfig` (`strict` for
unprivileged ones, with `DynamicUser` or their own user; `rootSystemWide` only for root work
that must affect the whole system). A unit with no `User=` runs as root: avoid that. Check a
unit with `systemd-analyze security` (`--offline=true` on a built unit file).
`hardware/generated.nix` is generated and gets overwritten whole: do not edit it, put
hardware settings in `hardware/default.nix` instead. `hardware/disks.nix` holds the disko
layout, used at install time, and the other mounts. Only ever declare the NVMe system disk
under `disko.devices`, never the ZFS data disks.

## Data safety

- Never run commands that change `tank` (`zpool`/`zfs` destroy, rollback, detach, replace,
  `labelclear`, `wipefs`, or disko on the data disks) unless explicitly asked for that action.
- Refer to disks by `/dev/disk/by-id/…` (or `by-uuid`), never by `sdX`. The ids live in
  `distant-secret.nix` under `disks`.
- The `tank` key is not on the NAS (`keylocation=prompt`, `modules/tank-unlock/`). Never ask
  for it, print it or put it on the NAS's disks. The owner types it in the unlock page or in
  their own SSH session.

## Boot chain and SSD encryption

Secure Boot is enforced with our own keys, the SSD is LUKS2, and the TPM unlocks it only while
PCR 7 (Secure Boot state) is unchanged and PCR 15 is still zero (`modules/boot.nix`, README
"System SSD encryption").

- LUKS passphrases and recovery keys never pass through tools or chat: give the owner the
  commands, they run them in their own SSH session.
- Before any change to what the TPM measures (Secure Boot, its keys, firmware, the TPM
  enrollment), have the owner check that the passphrase works
  (`cryptsetup open --test-passphrase`). On 2026-12-06 it was missing when Secure Boot went on.
- Do not remove `systemd.tpm2_measured_os=1` or change the crypttab TPM options except as the
  README's recovery procedure describes, and put them back right after.
- Limine has no boot counting and the kernel command line is hashed into the signed binary:
  a generation that does not boot needs a screen. Prefer `nixos-rebuild test` for risky changes.

## Secrets

- `distant-secret.nix` is gitignored and holds personal values: login user, SSH keys, LAN
  ranges, NAS address, disk ids. Never force-add it or print it. When you add a value to it, add a placeholder to
  `distant-secret.example.nix` too, and read it in modules through the `secrets` argument.
- Build with `path:.` (as the `Makefile` does). A git flake does not see the untracked file.
- Assume the repo may become public. Never commit passwords, keys or password hashes. Point
  options at files on the NAS instead (for example `passwordFile`, `environmentFile`).
- Do not commit LAN addresses, disk serials or UUIDs either: put them in `distant-secret.nix`.

## Deploying

**Never deploy without an explicit instruction for that deploy.** That covers `make deploy`,
`nixos-rebuild`, reboots, and any state-changing command over SSH to the NAS. Read-only
commands for diagnosis (`systemctl status`, `zpool status`, `journalctl`) are fine.

- A deploy builds the folder as it is on disk (`path:.`), including uncommitted and
  untracked files.
- New kernel modules only load after a reboot.

## Checking changes

1. Look up option and package names with the `nixos` MCP server (see `.mcp.json`), using
   channel `26.11`. Its default is `unstable`.
2. Evaluate the whole system. `make check` asks for the owner's SSH key passphrase; without a
   prompt: `podman run --rm -v "$PWD":/src:z -w /src nas-nix-tools bash -c 'nix eval --raw
   path:.#nixosConfigurations.acelpb.config.system.build.toplevel.drvPath'`.
3. Run `prek run --all-files` (trailing whitespace, end-of-file, `nixfmt`, `statix`, `deadnix`).
   The Nix tools run in the `nas-nix-tools` image from `make build-tools`.
4. Say which of these you ran, and that nothing has been tested on the NAS.

If the hook cannot run, do not bypass it with `--no-verify` without saying so.

## Git

- `master` is the main branch. Commit, push or open a PR only when asked.
