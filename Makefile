.PHONY: build-tools check deploy ram-image build-on-nas

# The NAS address comes from distant-secret.nix (network.nasAddress); `make deploy NAS=…` overrides it.
# `make deploy` first moves nixpkgs to the latest nixos-26.11 commit (flake.lock changes; commit it
# afterwards). `make deploy UPDATE=0` deploys the lock as it is, e.g. to go back to a known-good one.
# NIX_SSHOPTS skips ~/.ssh/config: its macOS-only options (UseKeychain) make Linux ssh refuse it.
UPDATE ?= 1
RUN = podman run --rm -it -e NAS="$(NAS)" -e NIX_SSHOPTS="-F /dev/null" -v "$(CURDIR)":/src:z -v "$(HOME)/.ssh":/root/.ssh:ro,z -w /src nas-nix-tools bash -ic

build-tools:
	podman build -t nas-nix-tools -f Containerfile .
check:
	$(RUN) 'nix eval --raw path:.#nixosConfigurations.acelpb.config.system.build.toplevel.drvPath'
deploy:
	$(RUN) '$(if $(filter 1,$(UPDATE)),nix flake update nixpkgs --flake path:. && )NAS=$${NAS:-$$(nix eval --raw --file distant-secret.nix network.nasAddress)} && \
	  nix run nixpkgs#nixos-rebuild -- switch --flake path:.#acelpb --target-host root@$$NAS --build-host root@$$NAS'
# Builds the RAM-only system (ram-image/) on the NAS and keeps it at /root/ram-image. It changes
# nothing on the NAS beyond that store path: starting it (/root/ram-image/kexec-boot) is a
# separate, manual step.
ram-image:
	$(RUN) 'NAS=$${NAS:-$$(nix eval --raw --file distant-secret.nix network.nasAddress)} && \
	  out=$$(nix build --print-out-paths --no-link --eval-store auto --store ssh-ng://root@$$NAS \
	    path:.#nixosConfigurations.acelpb-ram.config.system.build.ramImage) && \
	  ssh -F /dev/null root@$$NAS nix-store --add-root /root/ram-image --realise $$out && \
	  echo "On the NAS: /root/ram-image/kexec-boot"'
# Builds a system on the NAS without activating it, and keeps it at /root/next-system.
# `make build-on-nas CONFIG=<name>` builds another nixosConfigurations output.
CONFIG ?= acelpb
build-on-nas:
	$(RUN) 'NAS=$${NAS:-$$(nix eval --raw --file distant-secret.nix network.nasAddress)} && \
	  out=$$(nix build --print-out-paths --no-link --eval-store auto --store ssh-ng://root@$$NAS \
	    path:.#nixosConfigurations.$(CONFIG).config.system.build.toplevel) && \
	  ssh -F /dev/null root@$$NAS nix-store --add-root /root/next-system --realise $$out && \
	  echo "On the NAS: /root/next-system -> $$out"'
