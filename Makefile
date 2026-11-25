.PHONY: build-tools check deploy

# The NAS address comes from distant-secret.nix (network.nasAddress); `make deploy NAS=…` overrides it.
# NIX_SSHOPTS skips ~/.ssh/config: its macOS-only options (UseKeychain) make Linux ssh refuse it.
RUN = podman run --rm -it -e NAS="$(NAS)" -e NIX_SSHOPTS="-F /dev/null" -v "$(CURDIR)":/src:z -v "$(HOME)/.ssh":/root/.ssh:ro,z -w /src nas-nix-tools bash -ic

build-tools:
	podman build -t nas-nix-tools -f Containerfile .
check:
	$(RUN) 'nix eval --raw path:.#nixosConfigurations.acelpb.config.system.build.toplevel.drvPath'
deploy:
	$(RUN) 'NAS=$${NAS:-$$(nix eval --raw --file distant-secret.nix network.nasAddress)} && \
	  nix run nixpkgs#nixos-rebuild -- switch --flake path:.#acelpb --target-host root@$$NAS --build-host root@$$NAS'
