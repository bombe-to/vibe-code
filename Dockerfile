FROM node:22-slim

# ── System dependencies ───────────────────────────────────────────────────────
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        gosu \
        git \
        curl \
        wget \
        jq \
        yq \
        sqlite3 \
        uuid-runtime \
        python3 \
        python3-pip \
        sudo \
        unzip \
        bash-completion \
        vim-tiny \
    && rm -rf /var/lib/apt/lists/*

# ── Node-based AI tools ───────────────────────────────────────────────────────
RUN npm install -g @anthropic-ai/claude-code @openai/codex \
    && claude --version \
    && codex --version

# ── Container user setup ──────────────────────────────────────────────────────
# Create a non-root user 'dev' as placeholder; UID/GID will be remapped at
# runtime by entrypoint.sh to match the host user who starts the container.
RUN groupadd -g 1000 dev \
    && useradd -m -s /bin/bash -u 1000 -g 1000 dev \
    && mkdir -p /home/dev/.npm-global \
    && chown -R dev:dev /home/dev \
    && printf 'PATH="/home/dev/.npm-global/bin:%s"\n' "$PATH" >> /etc/environment

ENV PATH="/home/dev/.npm-global/bin:${PATH}"

# ── npm global installs as dev user ──────────────────────────────────────────
USER dev
RUN npm config set prefix /home/dev/.npm-global
USER root

# ── Data and workspace directories ───────────────────────────────────────────
RUN mkdir -p /data /workspace \
    && chown -R dev:dev /data /workspace

# ── Scripts ───────────────────────────────────────────────────────────────────
COPY scripts/ /scripts/
RUN chmod +x /scripts/*.sh

COPY CLAUDE.md /home/dev/CLAUDE.md

# ── Entrypoint ────────────────────────────────────────────────────────────────
ENTRYPOINT ["/scripts/entrypoint.sh"]
CMD ["bash"]
