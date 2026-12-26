ARG VEASEL_REPO=https://github.com/veasel-labs/veasel.git
ARG VEASEL_REF=main
ARG VEASEL_VERSION=0.1.0-selfhosted

# Stage 1: Fetch Veasel source (or extract veasel-local-src.tar.gz when provided)
FROM debian:bookworm-slim AS veasel_src
ARG VEASEL_REPO
ARG VEASEL_REF
WORKDIR /src
COPY .gitignore veasel-local-src.tar.g[z] /tmp/local-src/
RUN if [ -f /tmp/local-src/veasel-local-src.tar.gz ]; then \
        tar -xzf /tmp/local-src/veasel-local-src.tar.gz -C /src; \
    else \
        apt-get update && apt-get install -y --no-install-recommends \
            ca-certificates \
            git \
        && rm -rf /var/lib/apt/lists/* \
        && git init /src \
        && git remote add origin "${VEASEL_REPO}" \
        && git fetch --depth 1 origin "${VEASEL_REF}" \
        && git checkout FETCH_HEAD; \
    fi

# Stage 2: Build Desktop Web UI static assets
FROM node:22.22.0-bookworm-slim AS web-builder
RUN corepack enable && corepack prepare pnpm@10.33.0 --activate
WORKDIR /src/desktop
COPY --from=veasel_src /src/desktop/package.json /src/desktop/pnpm-lock.yaml ./
RUN pnpm install --frozen-lockfile
COPY --from=veasel_src /src/desktop/index.html \
    /src/desktop/tsconfig.json \
    /src/desktop/vite.config.mts \
    /src/desktop/vite-plugin-eslint.d.ts \
    /src/desktop/eslint.config.mjs \
    /src/desktop/.prettierrc.js \
    /src/desktop/vulpi.config.json \
    ./
COPY --from=veasel_src /src/desktop/public ./public
COPY --from=veasel_src /src/desktop/src ./src
RUN pnpm build

# Stage 3: Build V compiler at pinned commit and compile static-SQLite veasel binary
FROM debian:bookworm-slim AS v-builder
ARG VEASEL_VERSION
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        clang \
        curl \
        gcc \
        git \
        make \
        xz-utils \
    && rm -rf /var/lib/apt/lists/*

COPY --from=veasel_src /src/.v-version /tmp/.v-version
RUN V_COMMIT="$(tr -d '[:space:]' < /tmp/.v-version)" \
    && git clone --filter=blob:none https://github.com/vlang/v.git /opt/v \
    && cd /opt/v \
    && git checkout "${V_COMMIT}" \
    && V_TS="$(git show -s --format=%ct "${V_COMMIT}")" \
    && git clone --filter=blob:none https://github.com/vlang/vc.git /opt/v/vc \
    && VC_COMMIT="$(git -C /opt/v/vc rev-list -n 1 --before="${V_TS}" HEAD)" \
    && git -C /opt/v/vc checkout "${VC_COMMIT}" \
    && make local=1 CC=clang V_CI_REPORT_TCC=0 \
    && make latest_tcc \
    && ln -sf /opt/v/v /usr/local/bin/v \
    && v run /opt/v/vlib/db/sqlite/install_thirdparty_sqlite.vsh \
    && rm -rf /opt/v/.git /opt/v/vc /opt/v/thirdparty/tcc/.git

WORKDIR /src
COPY --from=veasel_src /src/*.v /src/*.c /src/*.h /src/v.mod /src/.v-version ./
COPY --from=veasel_src /src/bundled ./bundled
COPY --from=veasel_src /src/extensions ./extensions
COPY --from=veasel_src /src/static ./static
RUN mkdir -p /out /tmp/no-pkgconfig \
    && V_EXTRA_FLAGS="" \
    && if v help build 2>&1 | grep -q 'max-generic-instances'; then V_EXTRA_FLAGS="-max-generic-instances 16384"; fi \
    && PKG_CONFIG_PATH="" PKG_CONFIG_LIBDIR="/tmp/no-pkgconfig" VJOBS=1 \
       v -no-parallel -cc clang -prod ${V_EXTRA_FLAGS} -d "veasel_version=${VEASEL_VERSION}" -o /out/veasel .

# Stage 4: Minimal non-root runtime image
FROM debian:bookworm-slim AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        ripgrep \
        sqlite3 \
        tini \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 veasel \
    && useradd --uid 10001 --gid 10001 --home-dir /var/lib/veasel --shell /usr/sbin/nologin veasel \
    && mkdir -p /app/web /var/lib/veasel \
    && chown -R veasel:veasel /app /var/lib/veasel

COPY --from=v-builder /out/veasel /usr/local/bin/veasel
COPY --from=web-builder --chown=veasel:veasel /src/desktop/dist /app/web

ENV HOME=/var/lib/veasel \
    VEASEL_DATA_DIR=/var/lib/veasel \
    VEASEL_SELF_HOSTED=1 \
    VEASEL_WEB_DIR=/app/web

VOLUME ["/var/lib/veasel"]
EXPOSE 4097

USER veasel
WORKDIR /var/lib/veasel

HEALTHCHECK --interval=15s --timeout=5s --start-period=10s --retries=5 \
    CMD curl -fsS http://127.0.0.1:4097/v1/readyz || exit 1

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/veasel"]
CMD ["serve", "--self-hosted", "--bind", "0.0.0.0", "--port", "4097", "--web-dir", "/app/web"]
