# syntax=docker/dockerfile:1

# ---- Node/Python LSPs, uv, OpenCode CLI ----
FROM docker.io/library/node:22 AS node-tools

ARG OPENCODE_VERSION=latest

ENV NPM_CONFIG_PREFIX=/usr/local/share/npm-global \
    UV_LINK_MODE=copy \
    UV_TOOL_DIR=/usr/local/share/uv-tools \
    UV_TOOL_BIN_DIR=/usr/local/share/uv-tools/bin

COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /usr/local/bin/

RUN mkdir -p /usr/local/share/npm-global && chown -R node:node /usr/local/share/npm-global

RUN npm install -g typescript-language-server
RUN npm install -g typescript
RUN npm install -g vscode-langservers-extracted
RUN npm install -g yaml-language-server
RUN uv tool install pyright
RUN npm install -g opencode-ai@${OPENCODE_VERSION}
RUN npm install -g @earendil-works/pi-coding-agent

# ---- cecli CLI ----
FROM docker.io/library/node:20 AS cecli

ENV UV_LINK_MODE=copy \
    UV_TOOL_DIR=/opt/cecli-tools \
    UV_TOOL_BIN_DIR=/opt/cecli-tools/bin

COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /usr/local/bin/

RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-venv \
  && apt-get clean && rm -rf /var/lib/apt/lists/*

RUN uv tool install --native-tls --python python3 cecli-dev

# ---- Rust + rust-analyzer ----
FROM docker.io/library/node:20 AS rust
USER node
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable
RUN /home/node/.cargo/bin/rustup component add rust-analyzer

# ---- Go + gopls ----
FROM docker.io/library/node:20 AS golang
RUN GO_VERSION=$(curl -s https://go.dev/VERSION?m=text | head -n 1) && \
    curl -sSL "https://dl.google.com/go/${GO_VERSION}.linux-amd64.tar.gz" | tar -xz -C /usr/local
USER node
ENV PATH=/usr/local/go/bin:$PATH
RUN go install golang.org/x/tools/gopls@latest
# ddocs: DevDocs in the terminal (https://github.com/tatjam/ddocs). Stdlib only.
# Bump DDOCS_REF to a branch, tag or commit to force a fresh clone past the cache.
ARG DDOCS_REF=master
RUN git init -q /home/node/ddocs \
  && cd /home/node/ddocs \
  && git remote add origin https://github.com/tatjam/ddocs.git \
  && git fetch -q --depth 1 origin "${DDOCS_REF}" \
  && git checkout -q --detach FETCH_HEAD \
  && go build -o ddocs ddocs.go

# ---- Lean4 via elan (Lean 4 binary acts natively as its own LSP server via `lean --server`) ----
FROM docker.io/library/node:20 AS lean
USER node
RUN curl https://elan.lean-lang.org/elan-init.sh -sSf | sh -s -- -y --default-toolchain leanprover/lean4:stable

# ---- Julia via juliaup ----
# Bake in only the juliaup launcher. Julia versions and the package/cache depot
# live in a separate agent depot mounted from the host (default
# ~/.julia-agents, see opencode-container), so nothing is downloaded at build
# time and the host toolchain stays untouched.
FROM docker.io/library/node:20 AS julia
ARG JULIAUP_VERSION=1.24.0
RUN curl -fsSL "https://github.com/JuliaLang/juliaup/releases/download/v${JULIAUP_VERSION}/juliaup-${JULIAUP_VERSION}-x86_64-unknown-linux-musl-portable.tar.gz" \
      | tar -xz -C /tmp \
  && mkdir -p /home/node/.juliaup/bin \
  && mv /tmp/julia /home/node/.juliaup/bin/julialauncher \
  && mv /tmp/juliaup /home/node/.juliaup/bin/juliaup \
  && ln -s /home/node/.juliaup/bin/julialauncher /home/node/.juliaup/bin/julia \
  && rm -f /tmp/juliaupgui \
  && printf '%s\n' '{"StartupSelfUpdateInterval":0,"ModifyPath":false,"JuliaupChannel":"release"}' \
      > /home/node/.juliaup/juliaupself.json

# ---- aven task manager ----
FROM docker.io/library/node:20 AS aven
USER node
RUN curl -fsSL https://raw.githubusercontent.com/raine/aven/main/scripts/install | bash
RUN /home/node/.local/bin/aven update --yes

# ---- Helix editor ----
FROM docker.io/library/node:20 AS helix
ARG HELIX_VERSION=25.01.1
RUN apt-get update && apt-get install -y --no-install-recommends xz-utils \
  && apt-get clean && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL "https://github.com/helix-editor/helix/releases/download/${HELIX_VERSION}/helix-${HELIX_VERSION}-x86_64-linux.tar.xz" \
  | tar -xJ -C /opt \
  && mv /opt/helix-${HELIX_VERSION}-x86_64-linux /opt/helix

# ---- Nim + nimlangserver ----
FROM docker.io/library/node:20 AS nim
RUN apt-get update && apt-get install -y --no-install-recommends git \
  && apt-get clean && rm -rf /var/lib/apt/lists/*
USER node
# nimble/nim write linker args and other temp files into the CWD,
# so it must be writable by node
WORKDIR /home/node
RUN curl https://nim-lang.org/choosenim/init.sh -sSf | sh -s -- -y
ENV PATH=/home/node/.nimble/bin:$PATH
RUN nimble install -g nimlangserver

########################################
# Final image: system packages first (rarely change), then cheap
# COPY layers from the stages above.
########################################
FROM docker.io/library/node:22

# System packages, one layer per dep so unchanged ones stay cached
RUN apt-get update

RUN apt-get install -y --no-install-recommends git
RUN apt-get install -y --no-install-recommends procps
RUN apt-get install -y --no-install-recommends sudo
RUN apt-get install -y --no-install-recommends fzf
RUN apt-get install -y --no-install-recommends zsh
RUN apt-get install -y --no-install-recommends man-db
RUN apt-get install -y --no-install-recommends unzip
RUN apt-get install -y --no-install-recommends gnupg2
RUN apt-get install -y --no-install-recommends gh
RUN apt-get install -y --no-install-recommends iptables
RUN apt-get install -y --no-install-recommends iproute2
RUN apt-get install -y --no-install-recommends dnsutils
RUN apt-get install -y --no-install-recommends aggregate
RUN apt-get install -y --no-install-recommends jq
RUN apt-get install -y --no-install-recommends python3 python3-pip python3-venv
RUN apt-get install -y --no-install-recommends build-essential
RUN apt-get install -y --no-install-recommends clangd
RUN apt-get install -y --no-install-recommends curl
RUN apt-get update && apt-get install -y --no-install-recommends chromium

RUN apt-get clean && rm -rf /var/lib/apt/lists/*

# Toolchains and tools from the stages above
COPY --from=ghcr.io/astral-sh/uv:latest /uv /uvx /usr/local/bin/
COPY --from=node-tools /usr/local/share/npm-global /usr/local/share/npm-global
COPY --from=node-tools /usr/local/share/uv-tools /usr/local/share/uv-tools
COPY --from=node-tools /usr/local/share/uv-tools/bin/ /usr/local/bin/
COPY --from=cecli /opt/cecli-tools /opt/cecli-tools
# xclip shim: pyperclip "clipboard" via OSC 52 escape sequences (no X11 needed;
# works over SSH and in containers). Requires DISPLAY set so pyperclip picks
# its xclip backend, hence the ENV below.
COPY bin/xclip /opt/cecli-tools/bin/xclip
COPY --from=rust /home/node/.cargo /home/node/.cargo
COPY --from=rust /home/node/.rustup /home/node/.rustup
COPY --from=golang /usr/local/go /usr/local/go
COPY --from=golang /home/node/go /home/node/go
COPY --from=golang /home/node/ddocs/ddocs /usr/local/bin/ddocs
COPY --from=lean /home/node/.elan /home/node/.elan
COPY --from=julia --chown=node:node /home/node/.juliaup /home/node/.juliaup
COPY --from=aven /home/node/.local /home/node/.local
COPY --from=nim /home/node/.choosenim /home/node/.choosenim
COPY --from=nim /home/node/.nimble /home/node/.nimble
COPY --from=helix /opt/helix /opt/helix

ENV DEVCONTAINER=true \
    NPM_CONFIG_PREFIX=/usr/local/share/npm-global \
    UV_LINK_MODE=copy \
    UV_TOOL_DIR=/usr/local/share/uv-tools \
    UV_TOOL_BIN_DIR=/usr/local/bin
ENV PATH=$PATH:/usr/local/share/npm-global/bin:/opt/cecli-tools/bin:/usr/local/go/bin:/home/node/.cargo/bin:/home/node/.elan/bin:/home/node/go/bin:/home/node/.juliaup/bin:/home/node/.local/bin:/home/node/.nimble/bin:/opt/helix
ENV HELIX_RUNTIME=/opt/helix/runtime
# Dummy DISPLAY so pyperclip selects the xclip backend, which our OSC 52
# shim implements. Harmless: no X server is used.
ENV DISPLAY=:0

# Point browser-harness at the Debian chromium binary
ENV CHROME_PATH=/usr/bin/chromium
ENV CHROMIUM_PATH=/usr/bin/chromium
ENV PI_CLIPBOARD_OSC52=1

# Fix messy permissions
RUN mkdir -p /workspace /home/node/.opencode /home/node/.cecli \
  /home/node/.config/opencode \
  /home/node/.local/share/opencode \
  /home/node/.local/state/opencode \
  /home/node/.julia \
  /home/node/.cache/uv && \
  chown -R node:node /workspace /home/node/.opencode /home/node/.cecli /home/node/.config /home/node/.local /home/node/.julia /home/node/.cache && \
  chown -R node:node /usr/local/share/uv-tools /opt/cecli-tools && \
  chown node:node /usr/local/bin

RUN chmod 1777 /tmp /var/tmp

# The tool documents itself as `ddoc`; keep `ddocs` as the canonical binary.
RUN ln -s /usr/local/bin/ddocs /usr/local/bin/ddoc

ARG USERNAME=node

# Allow passwordless sudo
RUN echo "$USERNAME ALL=(root) NOPASSWD:ALL" > /etc/sudoers.d/$USERNAME \
  && chmod 0440 /etc/sudoers.d/$USERNAME

WORKDIR /workspace

USER node

CMD ["opencode", "--auto"]
