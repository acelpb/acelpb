FROM nixos/nix

# Tools for formatting and linting, plus what deploys need: flakes, git that accepts the
# bind-mounted repo (owned by another uid), and an ssh-agent for the passphrase-protected key.
RUN echo 'experimental-features = nix-command flakes' >> /etc/nix/nix.conf && \
    nix profile install \
        nixpkgs#nixfmt \
        nixpkgs#statix \
        nixpkgs#deadnix && \
    git config --global --add safe.directory /src && \
    mkdir -p /usr/local/bin && ln -s /root/.nix-profile/bin/bash /usr/local/bin/bash && \
    echo 'eval $(ssh-agent -a /tmp/ssh-agent.sock -s) > /dev/null && ssh-add 2>/dev/null' >> /root/.bashrc
