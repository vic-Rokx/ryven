# The ryven frontend: the vapor app, built and served by nginx.
#
#   docker build -t ryven-web .
#   docker run -p 127.0.0.1:5173:80 ryven-web
#
# The backend's address is built in: BACKEND_BASE_URL (default
# http://localhost:8080, as the browser sees it; empty for same-origin).
# GOOGLE_CLIENT_ID is the OAuth client sign-in uses; it must be the
# backend's GOOGLE_CLIENT_ID.
FROM debian:bookworm-slim AS build

ARG ZIG_VERSION=0.16.0
ARG TARGETARCH
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl xz-utils \
 && rm -rf /var/lib/apt/lists/* \
 && case "$TARGETARCH" in \
      amd64|"") arch=x86_64 ;; \
      arm64) arch=aarch64 ;; \
      *) echo "unsupported architecture $TARGETARCH" >&2; exit 1 ;; \
    esac \
 && curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/zig-$arch-linux-$ZIG_VERSION.tar.xz" | tar -xJ -C /opt \
 && ln -s "/opt/zig-$arch-linux-$ZIG_VERSION/zig" /usr/local/bin/zig

WORKDIR /src
COPY build.zig build.zig.zon ./
COPY src src
ARG BACKEND_BASE_URL=http://localhost:8080
ARG GOOGLE_CLIENT_ID=
RUN zig build -Doptimize=ReleaseSmall -Dbackend_base_url="$BACKEND_BASE_URL" \
      ${GOOGLE_CLIENT_ID:+-Dgoogle_client_id="$GOOGLE_CLIENT_ID"}

FROM nginx:1.27-alpine
COPY deploy/nginx.conf /etc/nginx/conf.d/default.conf
COPY template.html /usr/share/nginx/html/
COPY assets /usr/share/nginx/html/assets
COPY --from=build /src/zig-out/bin/vapor.wasm /src/zig-out/bin/bundle.min.js /src/zig-out/bin/browser.min.js /usr/share/nginx/html/zig-out/bin/
