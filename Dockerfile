FROM node:24-slim

RUN apt-get update && apt-get install -y \
    git \
    bash \
    ripgrep \
    curl \
    ca-certificates \
    # Egress firewall toolchain (see init-firewall.sh):
    #   iptables/ipset = packet filtering; dnsutils = dig; jq = parse GitHub meta;
    #   aggregate = collapse CIDR ranges; iproute2 = `ip route`.
    iptables \
    ipset \
    dnsutils \
    jq \
    aggregate \
    iproute2 \
    && rm -rf /var/lib/apt/lists/*

# Claude Code version. Defaults to the latest published release at build time.
# To update (or pin) the in-sandbox CLI, rebuild with a specific version:
#   CLAUDE_VERSION=2.1.161 docker compose build
# Changing this arg invalidates only this layer, so the rebuild is fast.
# Auto-update inside the container is intentionally left to fail (the `claude`
# user can't write to the root-owned global npm dir) so the CLI still surfaces a
# "new version available" notice — whoever uses the sandbox then decides whether
# to rebuild. See "Updating Claude Code" in the README.
ARG CLAUDE_VERSION=latest
RUN npm install -g @anthropic-ai/claude-code@${CLAUDE_VERSION}

# GitHub CLI from the official repo (used by Claude to clone/push repos)
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      | dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg \
    && chmod go+r /usr/share/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh \
    && rm -rf /var/lib/apt/lists/*

# Git identity used by every commit made inside the container.
# Values come from build args (see docker-compose.yml → build.args).
ARG GIT_USER_EMAIL="claude@sandbox.local"
ARG GIT_USER_NAME="Claude Sandbox"
RUN git config --system user.email "${GIT_USER_EMAIL}" && \
    git config --system user.name "${GIT_USER_NAME}" && \
    git config --system init.defaultBranch main

# Non-root user. Claude Code refuses --dangerously-skip-permissions while
# running as root, so the container defaults to this user. uid is auto-assigned
# (the base image already uses 1000 for its built-in `node` user).
RUN useradd -m -s /bin/bash claude \
    && mkdir -p /workspace \
    && chown claude:claude /workspace

# Firewall scripts. These are only ever run by the separate `firewall` service
# (as root, with NET_ADMIN); the `claude` service never executes them and holds
# no capability to change iptables. See docker-compose.yml.
COPY init-firewall.sh /usr/local/bin/init-firewall.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/init-firewall.sh /usr/local/bin/entrypoint.sh

# Image default user is `claude`, so `docker compose exec claude bash` always
# lands as the unprivileged user — there is no root login path into the sandbox.
USER claude
WORKDIR /workspace

CMD ["bash"]