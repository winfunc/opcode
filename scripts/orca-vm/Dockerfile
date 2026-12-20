FROM node:22-bookworm-slim

ARG ORCA_VERSION=1.4.314
ARG TARGETARCH
ENV RUSTUP_HOME=/opt/rustup CARGO_HOME=/opt/cargo
ENV PATH=/opt/cargo/bin:$PATH

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl file gh git libayatana-appindicator3-dev \
    libgtk-3-dev librsvg2-dev libssl-dev libwebkit2gtk-4.1-dev libxdo-dev \
    openssh-server patchelf pkg-config ripgrep xauth \
    && rm -rf /var/lib/apt/lists/* /etc/ssh/ssh_host_*

RUN curl -fsSL https://sh.rustup.rs -o /tmp/install-rust \
    && sh /tmp/install-rust -y --no-modify-path --profile minimal \
    && rm /tmp/install-rust \
    && chown node:node /opt/cargo \
    && npm install -g bun@1.3.14 @anthropic-ai/claude-code @openai/codex \
    && npm cache clean --force

RUN case "$TARGETARCH" in amd64) arch=x64 ;; arm64) arch=arm64 ;; *) exit 1 ;; esac \
    && base="https://github.com/stablyai/orca/releases/download/v$ORCA_VERSION" \
    && archive="orca-server-linux-$arch.tar.gz" \
    && cd /tmp \
    && curl -fsSLO "$base/$archive" \
    && curl -fsSLO "$base/orca-server-sha256sums.txt" \
    && sha256sum --check --ignore-missing orca-server-sha256sums.txt \
    && mkdir /opt/orca \
    && tar -xzf "$archive" -C /opt/orca --strip-components=1 \
    && ln -s /opt/orca/bin/orca-ide /usr/local/bin/orca-ide \
    && rm "$archive" orca-server-sha256sums.txt

RUN install -d -o node -g node /workspace \
    && printf '%s\n' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' \
       'PermitRootLogin no' 'AllowUsers node' \
       'SetEnv PATH=/opt/cargo/bin:/usr/local/bin:/usr/bin:/bin CARGO_HOME=/opt/cargo RUSTUP_HOME=/opt/rustup' \
       > /etc/ssh/sshd_config.d/orca.conf

COPY ssh-entrypoint.sh /usr/local/bin/orca-docker-ssh-entrypoint
ENTRYPOINT ["/usr/local/bin/orca-docker-ssh-entrypoint"]
