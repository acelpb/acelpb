# ACELPB v2

Acelpb homecoming. After running on soyoustart then OVH for the last 10 years I've decided to relocate my little server home. Considering the load on the system I should pay back the hardware within 14 months. Also it gives me an occasion to play around linux.

# Hardware
I selected a UGREEN DXP4800 plus. 4 bays (I can expand), x86_64 cpu makes it easier to install packages, easy to install a custom distro on it.
I hope to keep it a 8+ years.


## Watchdog
The firmware leaves the ITE IT8613E watchdog running (about 180 s). The NAS reboots unless something feeds the watchdog. Useful if the system freezes.

Since upstream commit `88b2ab346436`, `it87_wdt` reports the watchdog as "left running by firmware", so the kernel feeds it once the module loads. That fix is also proposed for the 5.10 to 6.19 stable kernels. The config loads `it87_wdt` and lets systemd drive it with a 30 s timeout.
Verified on the default 26.05 kernel (6.18): `wdctl` shows `IT87 WDT`. NixOS 26.11 stays on the 6.18 LTS line.

## Storage
Stay on the default kernel. ZFS is an out-of-tree module and may not support
`linuxPackages_latest`.

ZFS pool `tank` is a mirror of two 4TB WD disks.

- Pool options: `ashift=12`, `compression=zstd`, `atime=off`, `xattr=sa`, `acltype=posixacl`,
  `dnodesize=auto`, `normalization=formD`.
- Encryption: `aes-256-gcm`. The key is not on the NAS (see "Unlocking tank").
- NixOS imports the pool (`boot.zfs.extraPools`), and runs scrub and trim on a schedule.

## Unlocking tank

After every reboot `tank` stays locked: Nextcloud is down, everything on the SSD (DNS,
monitoring) runs. ntfy.sh sends "acelpb: tank is locked" at boot and every hour after; tapping
it opens https://unlock.acelpb.com, where Apple Passwords fills in the key (entry
"unlock.acelpb.com", user `tank`). The page loads the key and starts Nextcloud
(`modules/tank-unlock/`).

The key: 64 hex characters (`keyformat=hex`, `keylocation=prompt`), in Apple Passwords and on
paper. Losing both means losing everything on `tank`. To check a copy without changing anything:

```sh
read -rs -p 'Key: ' k; echo; printf '%s\n' "$k" | zfs load-key -n -L prompt tank && echo 'key OK'
```

Without the page, over SSH: the same with `zfs load-key -L prompt tank`, then `zfs mount -a` and
`systemctl start nextcloud-setup phpfpm-nextcloud`.

Setup, once:

1. GoDaddy: an A and an AAAA record for `unlock` (any address: `ddns-update` corrects them).
2. ntfy topic: `(umask 077; head -c 18 /dev/urandom | base64 | tr '+/' '-_' > /var/lib/secrets/ntfy-topic)`,
   then subscribe to it in the ntfy iPhone app (server ntfy.sh).
3. New key, in RAM only, in your own SSH session (never paste it into a chat or a tool):

   ```sh
   (umask 077; od -An -vtx1 -N32 /dev/urandom | tr -d ' \n' > /run/tank-newkey; echo >> /run/tank-newkey)
   cat /run/tank-newkey     # into Apple Passwords, and on paper
   read -rs -p 'Key from Apple Passwords: ' k; echo; [ "$k" = "$(cat /run/tank-newkey)" ] && echo SAME || echo DIFFERENT
   ```

4. Only when it says `SAME`: rewrap the pool's master key (seconds, no data rewritten), check
   again, and delete the old key:

   ```sh
   zfs change-key -o keyformat=hex -o keylocation=file:///run/tank-newkey tank
   zfs set keylocation=prompt tank
   read -rs -p 'Key: ' k; echo; printf '%s\n' "$k" | zfs load-key -n -L prompt tank && echo 'key OK'
   shred -u /run/tank-newkey /etc/zfs/keys/tank.key
   ```

`zfs change-key` only rewraps the master key. Old copies of the former key file (in the SSD
backups under `/srv/ssd-backup`) no longer open the pool, but someone with one of them and the
disks might still find the old wrapped master key in unused blocks. Only copying the data into a
new encryption root would rule that out.

## System SSD encryption

The root partition (`disk-main-root`) is LUKS2 (AES-XTS, argon2id) since 2026-12-05. It was
converted in place over SSH, from a RAM-only system started with kexec (`ram-image/`): no
reinstall, no USB stick, no screen. Backup of the SSD state from just before:
`/srv/ssd-backup/2026-12-05-1147-before-luks` on `tank`.

Key slots (since 2026-12-06):

- 0: the TPM, bound to PCR 7 (Secure Boot state and keys) and PCR 15 being still zero.
- 1: the passphrase (Apple Passwords, "acelpb SSD (LUKS)", and on paper).
- 3: a recovery key (`systemd-cryptenroll --recovery-key`), on paper, kept apart from the
  passphrase. It is typed at the same prompt as the passphrase.

`systemd-cryptenroll /dev/disk/by-partlabel/disk-main-root` lists them. Right after
unlocking, the initrd measures the volume key into PCR 15 (`tpm2-measure-pcr=yes`, made to run
without systemd-stub by `systemd.tpm2_measured_os=1`), so the TPM key cannot be unsealed again
until the next reboot. A non-zero `/sys/class/tpm/tpm0/pcr-sha256/15` on the running system shows
it worked.

When the TPM refuses (firmware update, Secure Boot keys or state changed): `ssh -p 2222
root@<NAS>` (the initrd, with its own host key in `/etc/secrets/initrd`, fingerprint
`SHA256:mytdoCO0D4G/tc93P1DJv2v2/B5Pn5uwKqteKu8lwmc`), then `systemd-tty-ask-password-agent` and
the passphrase. Then, once booted, re-enroll the TPM key (asks for the passphrase again):

```sh
systemd-cryptenroll --wipe-slot=tpm2 --tpm2-device=auto --tpm2-pcrs=7+15:sha256=0000000000000000000000000000000000000000000000000000000000000000 /dev/disk/by-partlabel/disk-main-root
```

PCR 15 is no longer zero on the running system, so `:sha256=0…` gives the value the TPM must
see at unlock time instead of reading the current one.

Before changing anything the TPM measures (Secure Boot on or off, its keys, a firmware update),
check that the passphrase or the recovery key works:
`cryptsetup open --test-passphrase /dev/disk/by-partlabel/disk-main-root && echo OK`.

### If the passphrase is lost but the TPM still unlocks

Done on 2026-12-06, after Secure Boot was switched on with the passphrase misplaced. You cannot
add a passphrase from the running system: the TPM refuses because PCR 15 is no longer zero, and
the volume key sits in the kernel keyring as a `logon` key, which userspace cannot read. So:

1. If the TPM refuses because PCR 7 changed, put the firmware back as it was (for example
   Secure Boot off, keys kept). It then unlocks again.
2. Deploy a generation without `systemd.tpm2_measured_os=1` (`modules/boot.nix`) with
   `nixos-rebuild boot`, and reboot. PCR 15 stays zero.
3. `systemd-cryptenroll --unlock-tpm2-device=auto --password <partition>`, and
   `--recovery-key` likewise. Test the new passphrase, then `--wipe-slot=` the old one.
4. Put the kernel parameter back, deploy, reboot. Restore the firmware setting, unlock with
   the new passphrase and re-enroll the TPM key (above).

## Boot loader and Secure Boot

Limine, signed with our own Secure Boot keys (`modules/boot.nix`). The keys are in
`/var/lib/sbctl` (copy in `/srv/ssd-backup/sbctl-keys` on `tank`) and enrolled in the firmware
with `sbctl enroll-keys -m` (Microsoft keys kept). Limine's config, with the kernel command line
and BLAKE2b hashes of every kernel and initrd, is enrolled into the signed binary, and the menu
editor is off.

- The firmware puts entries written from Linux last, so Limine is installed only at the fallback
  path `\EFI\BOOT\BOOTX64.EFI` (firmware entry "UEFI OS") and no other boot loader is on the ESP.
- Limine has no boot counting: a generation that does not boot means finding a screen and
  picking an older one in the menu. Try risky changes with `nixos-rebuild test` first.
- Secure Boot is enforced since 2026-12-06 (`sbctl status`: Setup Mode disabled, Secure Boot
  enabled). Anything unsigned by these keys (a stock NixOS installer, another OS) only boots
  after switching it off in the firmware, which also changes PCR 7: see "System SSD
  encryption" for unlocking afterwards.

How it was done, for next time (about an hour of downtime):

1. Build the encrypted system on the NAS without activating it (`make build-on-nas`, from a
   flake output with the LUKS layout), and back up the SSD state to `tank`.
2. `/root/ram-image/kexec-boot`, then `touch /run/stay` in the RAM system (otherwise it reboots
   back after 15 minutes).
3. `e2fsck -f`, shrink ext4 by 64 MiB with `resize2fs` (room for the 32 MiB header).
4. `cryptsetup reencrypt --encrypt --type luks2 --reduce-device-size 32M <partition>`: asks for
   the passphrase twice and for `YES` in capitals. Resumable (`--resume-only`).
5. `cryptsetup open … cryptroot`, `resize2fs` to fill the volume, mount it and the ESP on `/mnt`.
6. `nixos-enter --root /mnt`, set the system profile to the prebuilt system and run its
   `switch-to-configuration boot` (writes the boot entry and appends the initrd SSH key).
7. Unmount, close, reboot, unlock over SSH.

If the encrypted system ever does not come back, recovery needs a screen and keyboard: boot the
NixOS installer from USB (with Secure Boot on, a signed installer, or Secure Boot switched off in
the firmware first), open the volume with the passphrase and fix the boot loader from there.

## Network encryption

Nothing leaves the NAS in plain text where an encrypted protocol exists:

- SSH: keys only (`AuthenticationMethods publickey`), also in the initrd.
- Web (`modules/web.nix`): port 80 only redirects to HTTPS (and serves Let's Encrypt checks).
  HTTPS for a name the NAS has no site for is refused at the handshake. HSTS on both sites.
- DNS: the NAS asks Quad9 over DNS-over-TLS (systemd-resolved, strict), and so does Blocky for the
  home network. Devices still ask Blocky in plain DNS on the LAN.
- Time: chrony with NTS (Netnod, PTB, Cloudflare) instead of plain NTP.

Still plain text, on the home network only: DNS from devices to Blocky, and mDNS (Avahi, for
`acelpb.local`). Services behind nginx (Grafana, Prometheus, Loki, PostgreSQL, Redis) talk over
127.0.0.1 or Unix sockets, which never leave the machine.

## Other disks

The Seagate drive is mounted on `/srv/seagate` with `nofail`, so the NAS boots without it.
There is no file sharing (Samba was removed); Avahi still makes `acelpb.local` resolve on the
home network.

## Nextcloud

`https://cloud.acelpb.com`, reachable from the internet over IPv6 and IPv4 (the Proximus box
forwards TCP 80 and 443 to the NAS). Office documents open in Collabora,
`https://collabora.acelpb.com` (`modules/collabora.nix`). The NAS uses a fixed
IPv6 suffix (`network.ipv6Token` in `distant-secret.nix`), and the AAAA record points to
`<ISP prefix>` + that suffix. `modules/ddns/` keeps the A and AAAA records up to date through
the GoDaddy API: at once when the IPv6 address changes, and every 15 minutes for the public IPv4.
It needs a GoDaddy token (scopes `domains.domain:read` and `domains.dns:update`) in
`/var/lib/secrets/godaddy-token`, and exactly one A and one AAAA record for each name it keeps
(every site in `sites.hosts`, `modules/web.nix`). The zone's wildcard `*` and `@`
point to the OVH server; these explicit records override it.

Every address change the NAS sees is logged, to study how often Proximus changes them:

```sh
journalctl -u ddns-update -o short-iso -g '^IP (change|first seen):'
```

Data in the ZFS dataset `tank/nextcloud` (`/srv/nextcloud`: `config/config.php` and `data/`),
database in PostgreSQL 18 on the system disk. Apps come from Nix only (`extraApps`); an app
enabled in the database but missing there ends up disabled. Mail goes out through the VPS's
mail server, logged in as `cloud@acelpb.com` on port 465 (TLS).

Before the first deploy, on the NAS:

```sh
zfs create -o mountpoint=/srv/nextcloud tank/nextcloud
install -d -m 700 /var/lib/secrets
(umask 077; cat > /var/lib/secrets/nextcloud-smtp-password)   # paste, Enter, Ctrl-D
```

Without the password file the Nextcloud units do not start. systemd copies it when a unit starts: after changing it, `systemctl restart phpfpm-nextcloud`.

### Move from the VPS (December 2026)

Nextcloud ran on the OVH VPS (`../acelpb`) until December 2026. The data was seeded from the old
QNAP backup of the VPS, then synced from the VPS with rsync (previews copied last). The database
came over as a `pg_dump`. Kept from the VPS's
`config.php`: `instanceid`, `passwordsalt`, `secret` (encrypted values and the
`appdata_<instanceid>` folder depend on them) and the settings set with `occ`. The data folder
moved, so its storage id in `oc_storages` was renamed from `local::/var/www/nextcloud/data/` to
`local::/srv/nextcloud/data/`.

The NixOS `override.config.php` merges into `config.php` with `array_replace_recursive`, so a
list there replaces entries by position only: a longer list in `config.php` keeps its extra
entries. The VPS's `apps_paths`, `trusted_proxies`, `default_certificates_bundle_path` and tool
paths were therefore deleted from `config.php`. `overwrite.cli.url` must stay in `config.php`
itself: notify_push reads only that file.

## Monitoring

Grafana at `https://grafana.acelpb.com`, from the home network only (nginx refuses everyone
else). `http://acelpb.local` redirects there. The name has public A and AAAA records at GoDaddy, for
the Let's Encrypt check, kept up to date by `modules/ddns/` like `local`; on the home network
Blocky answers it with the NAS's own addresses.
Prometheus keeps metrics for 90 days (CPU, memory, network, temperatures, ZFS, SMART, systemd
units), and Loki keeps the systemd journal for 90 days, shipped by Grafana Alloy. Dashboards are
provisioned from the repo: "NAS overview" (`modules/monitoring-overview.nix`) and "Node Exporter
Full" (grafana.com 1860). Only Grafana is reachable from outside the NAS; everything else listens
on 127.0.0.1.

Before the first deploy, on the NAS:

```sh
(umask 077; head -c 24 /dev/urandom | base64 > /var/lib/secrets/grafana-admin-password)
(umask 077; head -c 32 /dev/urandom | base64 > /var/lib/secrets/grafana-secret-key)
```

Log in as the login user with that password. Grafana only reads it on its first start.

## Ad blocking (Blocky)

DNS with ad blocking for the whole home network, with Blocky through its native NixOS module
(`modules/pihole.nix`). Everything is declared there: upstream (Quad9), blocklist (Steven
Black's unified hosts, refreshed every 4 hours), allowlist. Blocky keeps no state. The NAS takes
a second, fixed IPv4 address for it (`network.dnsAddress` in `distant-secret.nix`), outside the
box's DHCP pool. Port 53 is open to the home network only. The NAS itself does not use Blocky,
so its own DNS keeps working if Blocky is down.

- Stats: the "blocky" dashboard in Grafana (Prometheus metrics). Its buttons pause and resume
  blocking.
- Query log: Loki, `{unit="blocky.service"}` in Grafana Explore, kept 90 days.
- To unblock a domain for good, add it to `blocking.allowlists` and deploy.

In the Proximus box:

- DHCPv4, "Serveur(s) DNSv4": `network.dnsAddress` only. A second server would let devices
  bypass the blocking at random.
- IPv6 RA, "Serveur(s) DNSv6": the NAS's public IPv6 (ISP prefix + `network.ipv6Token`).
  Update it if the ISP prefix changes.

To bypass Blocky when the NAS is down, put the box (`network.router`) back as DNS server.

## Media (Jellyfin)

`https://media.acelpb.com`, from the home network only (`modules/media.nix`, native NixOS
module). On the Samsung TV: the Jellyfin app, server `https://media.acelpb.com`.

Files are on the dataset `tank/media` (`/srv/media`), library in `library/`, one folder per
kind and language (`movies-en`, `movies-fr`, `movies-de`, `series-en`, `series-fr`, …), group
`media` (the login user is in it). Like Nextcloud, Jellyfin waits for the unlock. Hardware
transcoding: Intel Quick Sync (QSV), preset on its first start.

Setup, once:

1. GoDaddy: an A and an AAAA record for `media` (`modules/ddns/` corrects them).
2. Deploy. Then, on the NAS:

   ```sh
   zfs create -o mountpoint=/srv/media -o recordsize=1M tank/media
   install -d -m 2775 -g media /srv/media /srv/media/library \
     /srv/media/library/movies-en /srv/media/library/series-en   # and so on
   systemctl start jellyfin
   ls -l /dev/dri   # renderD128 must exist for hardware transcoding
   ```

3. At once, `https://media.acelpb.com`: the setup wizard (the first visitor creates the admin
   account). One library per folder: `…/movies-en` as Movies in English, `…/series-fr` as Shows
   in French, and so on, so that each gets metadata in its language.
   Then one account per family member (Dashboard → Users).
4. Dashboard → Playback → Transcoding: check that Intel QuickSync is selected, play something
   that needs transcoding, and look for `h264_qsv`/`hevc_qsv` in the playback info.

Name files the way Jellyfin expects (`Movie Name (2010)/Movie Name (2010).mkv`,
`Show/Season 01/Show S01E01.mkv`): https://jellyfin.org/docs/general/server/media/movies and
`…/shows`.

## Working on it

Home system is not Nix based. Everything runs in a Podman container (ensure enough RAM).

The `Makefile` targets mount `~/.ssh` read-only in the container, start an ssh-agent there and ask for the key's passphrase.

Everything builds from `path:.`: the folder as it is on disk, untracked files included (a git
flake would not see `distant-secret.nix`). To evaluate without SSH or a passphrase prompt:

```sh
podman run --rm -v nas-nix-store:/nix -v nas-nix-cache:/root/.cache/nix -v "$PWD":/src:z -w /src nas-nix-tools bash -c 'nix eval --raw path:.#nixosConfigurations.acelpb.config.system.build.toplevel.drvPath'
```

The two volumes keep the Nix store and Nix's download cache between runs (the `Makefile` uses
them too); without them every run downloads nixpkgs again. `make build-tools` empties them.

## Deploying

```sh
make deploy        # nixos-rebuild switch, built on the NAS, as root@$NAS
make deploy NAS=…  # if the IP changed
make deploy UPDATE=0  # keep flake.lock as it is
```

- Each deploy first updates nixpkgs to the latest `nixos-26.11` commit, so `flake.lock` changes.
  Commit it once the NAS runs fine; to go back, `git checkout flake.lock` and `make deploy UPDATE=0`.

- A deploy ships the folder as it is on disk (`path:.`), including uncommitted and untracked files.
- Without the container: copy the folder to the NAS and build there, then delete the copy (it
  holds `distant-secret.nix`):

  ```sh
  rsync -a --delete --exclude .git ./ root@$NAS:/root/nas-flake-deploy/
  ssh root@$NAS 'cd /root/nas-flake-deploy && nixos-rebuild boot --flake path:.#acelpb && rm -rf /root/nas-flake-deploy'
  ```
- New kernel modules only load after a reboot.
- `system.stateVersion` is `26.05`. Do not change it.


## Open items

- [ ] With a screen and keyboard: set a firmware administrator password, so Secure Boot cannot
      be switched off from the setup menu without it.
- [ ] Spot-check files on `tank/data` against what the QNAP held: the last rsync dry run was not
      checked before the source disk was wiped. (The scrub of 2026-12-01 found no errors.)

## Plans
- Snapshots and off-site backup with sanoid/syncoid and `zfs send`. The Seagate (1 TB) is too
  small for all of `tank`, but can hold the most important folders.
- Mail for acelpb.com, hosted here, paying only for outbound sending.
- Home Assistant through the NixOS module (`extraComponents`, no add-ons).
