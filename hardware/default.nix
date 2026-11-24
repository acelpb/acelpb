# Everything tied to this machine's hardware.
{
  imports = [
    ./generated.nix # nixos-generate-config output; overwritten on regeneration, do not edit
    ./disks.nix # disko layout of the system disk, other mounts
  ];
}
