# Multi-stage Dockerfile for Cybernetic VSM Framework
# Stage 1: Build
FROM elixir:1.18.3-otp-27-alpine AS builder

# Install build dependencies
RUN apk add --no-cache \
    git \
    gcc \
    g++ \
    make \
    libc-dev \
    openssl-dev \
    ncurses-dev

# Set build environment
ENV MIX_ENV=prod

# Prepare build directory
WORKDIR /app

# Install hex and rebar
RUN mix local.hex --force && \
    mix local.rebar --force

# Copy mix files
COPY mix.exs mix.lock ./
COPY config config

# Get dependencies and compile them
RUN mix deps.get --only prod && \
    mix deps.compile

# Copy source code
COPY lib lib
COPY priv priv

# Compile application
RUN mix compile

# Build release
RUN mix release

# Stage 2: Runtime
# Alpine 3.21 (was 3.19): the Magg sidecar below needs
# Python >= 3.12 (magg 1.3.0's Requires-Python), which is
# 3.21's python3; 3.19 ships 3.11. The bump also aligns
# the runtime with the builder stage's Alpine.
FROM alpine:3.21

# Install runtime dependencies. git + elixir are the
# producing SDLC kinds' hands, not the app's: the coder
# executor diffs its working copy with git, and the
# tester/gates run the target repo's own test command
# (mix test) inside throwaway copies — the fleet host
# image must carry the toolchain the work needs
# (RESEARCH-SIX-QUESTIONS.md Q4: the job is the session).
# python3 + py3-pip carry the Magg sidecar (next RUN).
#
# The Python-target toolchain (container-capability
# build, 2026-12-06) rides the same principle for the
# gates' Python targets: ffmpeg is a documented
# prerequisite of real Python suites (recastroom-
# studio's setup.sh refuses to run without it, and its
# evidence builders shell out to it); chromium is the
# browser those suites' Playwright fixtures drive —
# Playwright's own browser downloads are glibc builds
# that cannot run on this musl image, so the musl
# Chromium is registered with the target venv's
# Playwright by the gate setup instead (RepoSetup);
# nodejs is the runtime that Playwright's driver —
# itself a glibc node binary as shipped — is re-pointed
# at by the same registration; and the compiler set
# (gcc/g++/make/libc-dev/python3-dev/libffi-dev) is
# what pip falls back to when a dependency ships no
# musl wheel and must build from source.
#
# podman + tar (Decision 31): the sandbox adapter's
# pre-execution trust chain verifies a podman binary at
# its configured path (/usr/bin/podman) before any check
# runs, dispatch mode included — the binary is verified
# in this image even though dispatch executes every
# podman call on the remote host. tar is the same story
# for the dispatch trust link's default /usr/bin/tar:
# Alpine's busybox applet lands only at /bin/tar, so the
# GNU tar package is what puts a trust-verifiable binary
# at the configured path (verified against alpine:3.21).
RUN apk add --no-cache \
    openssl \
    ncurses-libs \
    libstdc++ \
    bash \
    curl \
    jq \
    git \
    elixir \
    python3 \
    py3-pip \
    ffmpeg \
    chromium \
    nodejs \
    podman \
    tar \
    gcc \
    g++ \
    make \
    libc-dev \
    python3-dev \
    libffi-dev

# Playwright's channel="chrome" lookup expects Google
# Chrome at its conventional install path,
# /opt/google/chrome/chrome; the image's browser is
# Alpine's Chromium. Link the paths the lookup wants
# (the fixed install path, and the conventional binary
# name) to the browser the image carries.
RUN if [ -x /usr/bin/chromium ]; then \
      ln -sf /usr/bin/chromium /usr/bin/google-chrome; \
    elif [ -x /usr/bin/chromium-browser ]; then \
      ln -sf /usr/bin/chromium-browser /usr/bin/google-chrome; \
    fi && \
    mkdir -p /opt/google/chrome && \
    ln -sf /usr/bin/google-chrome /opt/google/chrome/chrome

# The Magg MCP aggregator sidecar (Track B): a pinned
# venv at /opt/magg, spawned by the bridge over stdio.
# Magg is AGPL-3.0 and stays a separate process — no Magg
# code is part of this application; the image carries the
# interpreter the bridge's contract needs, exactly as it
# carries git/elixir for the producing kinds. Magg
# persists its server config in .magg/config.json under
# its working directory, so MAGG_CD names a dedicated
# workdir (writable by the app user: an acquisition
# through the governed gate writes it). The bridge reads
# both paths from the env (config/runtime.exs), so the
# dev-machine defaults in config.exs never reach this
# image. Whether any node may actually use Magg's
# management tools is governance, not packaging:
# Cybernetic.VSM.Node.ToolAccess.
RUN python3 -m venv /opt/magg && \
    /opt/magg/bin/pip install --no-cache-dir magg==1.3.0 && \
    mkdir -p /opt/magg/workdir
ENV MAGG_COMMAND=/opt/magg/bin/magg \
    MAGG_CD=/opt/magg/workdir

# Create app user (and hand it the Magg sidecar: the
# bridge spawns it as this user, and a governed
# acquisition writes its config under the workdir)
RUN addgroup -g 1000 cybernetic && \
    adduser -D -s /bin/sh -u 1000 -G cybernetic cybernetic && \
    chown -R cybernetic:cybernetic /opt/magg

WORKDIR /app

# Copy release from builder
COPY --from=builder --chown=cybernetic:cybernetic /app/_build/prod/rel/cybernetic ./

# The sandbox adapter's required install layout (its
# moduledoc's "Required install layout"): the snapshot
# helper and the seccomp profile at the paths the
# operator sandbox config names
# (/usr/local/lib/vaos-sandbox/), root-owned and not
# group/other-writable, so the pre-execution trust chain
# verifies them in this image exactly as it does on the
# local fleet host (whose installed copies are
# byte-identical to the priv sources). The helper is
# verified as a :script — the interpreter's read bit is
# what the chain demands — so 0644 is its correct mode.
COPY priv/sandbox/seccomp.json priv/sandbox/snapshot_helper.py /usr/local/lib/vaos-sandbox/
RUN chmod 0644 /usr/local/lib/vaos-sandbox/seccomp.json /usr/local/lib/vaos-sandbox/snapshot_helper.py

# Set environment
ENV HOME=/app \
    LANG=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    LC_ALL=en_US.UTF-8 \
    PORT=4000 \
    RELEASE_COOKIE=cybernetic_cookie_change_in_prod \
    RELEASE_NODE=cybernetic@127.0.0.1

# Health check
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD curl -f http://localhost:4000/health || exit 1

# Switch to app user
USER cybernetic

# Expose ports
EXPOSE 4000 4369 9568

# Start the application
CMD ["bin/cybernetic", "start"]
