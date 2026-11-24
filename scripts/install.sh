#!/usr/bin/env bash
# Kept for reference: this is how the NAS was first installed (2026-11-24). Not needed again.
# It wipes the NVMe SSD set as disks.system in distant-secret.nix.
#
# Run from the repo root, in the Nix container (see README). Usage: ./scripts/install.sh <nas-ip>
#
# Known issue: after the kexec phase the installer can get a new DHCP lease, so the wait loop
# below polls the old address forever. If that happens, run phase 3 by hand against the new IP.
set -euo pipefail
NAS="${1:?usage: ./install.sh <nas-ip>}"
SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null)
NA=(nix run github:nix-community/nixos-anywhere --)

[ -f distant-secret.nix ] || { echo "Create distant-secret.nix first (see distant-secret.example.nix)"; exit 1; }

echo "== Phase 1: kexec into the NixOS installer (disk untouched) =="
"${NA[@]}" --flake path:.#acelpb --target-host "root@$NAS" --phases kexec

echo "== Waiting for the installer to answer SSH, then arming the watchdog =="
until ssh "${SSH_OPTS[@]}" -o ConnectTimeout=3 "root@$NAS" true 2>/dev/null; do sleep 2; done
ssh "${SSH_OPTS[@]}" "root@$NAS" 'modprobe it87_wdt && dmesg | grep -i it87'

if [ "${BACKUP:-0}" = "1" ]; then
  echo "== Phase 2: backing up the UGOS SSD to ./ugos-dxp4800plus.img.zst =="
  DISK=$(nix eval --raw --file distant-secret.nix disks.system)
  ssh "${SSH_OPTS[@]}" "root@$NAS" "dd if=$DISK bs=4M status=progress" | zstd -T0 -o ugos-dxp4800plus.img.zst
  ls -lh ugos-dxp4800plus.img.zst
else
  echo "== Phase 2: no UGOS backup (run with BACKUP=1 to make one) =="
fi
read -r -p "Type WIPE to partition the SSD and install NixOS: " ok
[ "$ok" = "WIPE" ] || { echo "Aborted; reboot the NAS to get back to UGOS."; exit 1; }

echo "== Phase 3: disko + install + reboot =="
"${NA[@]}" --flake path:.#acelpb --target-host "root@$NAS" \
  --phases disko,install,reboot \
  --build-on remote \
  --generate-hardware-config nixos-generate-config ./hardware/generated.nix
git add hardware/generated.nix
echo "Done. After reboot: ssh <user>@$NAS"
