{
  description = "NixOS on UGREEN DXP4800 Plus";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    disko.url = "github:nix-community/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs =
    { nixpkgs, disko, ... }:
    let
      secrets =
        if builtins.pathExists ./distant-secret.nix then
          import ./distant-secret.nix
        else
          throw "distant-secret.nix not found: copy distant-secret.example.nix, and build with `path:.` (a git flake does not see untracked files)";
    in
    {
      nixosConfigurations.acelpb = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit secrets; };
        modules = [
          disko.nixosModules.disko
          ./hardware
          ./configuration.nix
          ./modules/boot.nix
          ./modules/nextcloud.nix
          ./modules/collabora.nix
          ./modules/ddns
          ./modules/media.nix
          ./modules/monitoring.nix
          ./modules/pihole.nix
          ./modules/web.nix
          ./modules/tank-unlock
        ];
      };

      # RAM-only system started with kexec, for work on the system SSD without a USB stick.
      # `make ram-image` builds it on the NAS.
      nixosConfigurations.acelpb-ram = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = { inherit secrets; };
        modules = [ ./ram-image ];
      };
    };
}
