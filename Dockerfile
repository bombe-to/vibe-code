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
        util-linux \
        uuid-runtime \
        tmux \
        python3 \
        python3-pip \
        sudo \
        unzip \
        bash-completion \
        vim-tiny \
        locales \
        default-jdk-headless \
        maven \
    && rm -rf /var/lib/apt/lists/*

RUN sed -i 's/^# *\(de_DE.UTF-8 UTF-8\)/\1/' /etc/locale.gen \
    && locale-gen de_DE.UTF-8

ENV LANG=de_DE.UTF-8
ENV LC_ALL=de_DE.UTF-8

# ── Node-based AI tools ───────────────────────────────────────────────────────
RUN npm install -g @anthropic-ai/claude-code @openai/codex \
    && claude --version \
    && codex --version

# ── Container user setup ──────────────────────────────────────────────────────
# Create a non-root user 'dev' as placeholder; UID/GID will be remapped at
# runtime by entrypoint.sh to match the host user who starts the container.
# The base Node image already ships a uid/gid 1000 user/group, so reuse and
# rename that identity instead of assuming 1000 is free.
RUN existing_group="$(getent group 1000 | cut -d: -f1)" \
    && if [ -n "$existing_group" ] && [ "$existing_group" != "dev" ]; then groupmod -n dev "$existing_group"; elif [ -z "$existing_group" ]; then groupadd -g 1000 dev; fi \
    && existing_user="$(getent passwd 1000 | cut -d: -f1)" \
    && if [ -n "$existing_user" ] && [ "$existing_user" != "dev" ]; then usermod -l dev -d /home/dev -m "$existing_user"; elif [ -z "$existing_user" ]; then useradd -m -s /bin/bash -u 1000 -g 1000 dev; fi \
    && mkdir -p /home/dev/.npm-global \
    && chown -R dev:dev /home/dev \
    && printf 'PATH="/home/dev/.npm-global/bin:%s"\n' "$PATH" >> /etc/environment \
    && echo 'dev ALL=(ALL) NOPASSWD: /usr/bin/apt-get, /usr/bin/apt' >> /etc/sudoers.d/dev-apt \
    && chmod 440 /etc/sudoers.d/dev-apt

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
