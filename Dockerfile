# ryven: the dashboard and its API, one static binary.
#
#   docker build -t ryven .
#   docker run -p 127.0.0.1:8080:8080 -e DATABASE_URL=postgres://... \
#     -e ALLOW_ANY_HOST_WITHOUT_SIGN_IN=1 ryven
#
# It listens on 0.0.0.0 inside the container, so it starts only with
# sign-in on, or with ALLOW_ANY_HOST_WITHOUT_SIGN_IN=1 when the port is
# published on the machine's loopback alone, as above. GOOGLE_CLIENT_ID is
# the OAuth client sign-in uses; it must be the server's GOOGLE_CLIENT_ID.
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
 && echo "$arch" > /arch \
 && curl -fsSL "https://ziglang.org/download/$ZIG_VERSION/zig-$arch-linux-$ZIG_VERSION.tar.xz" | tar -xJ -C /opt \
 && ln -s "/opt/zig-$arch-linux-$ZIG_VERSION/zig" /usr/local/bin/zig

WORKDIR /src
COPY build.zig build.zig.zon template.html ./
COPY src src
COPY assets assets
COPY backend/build.zig backend/build.zig.zon backend/
COPY backend/src backend/src
COPY backend/tools backend/tools
# Fetched first, and again on a dropped connection: a build fetches a
# dozen packages at once, and one failing fails the build.
RUN for i in 1 2 3 4 5; do zig build --fetch=all && break; sleep 5; done \
 && cd backend && for i in 1 2 3 4 5; do zig build --fetch=all && break; sleep 5; done
ARG GOOGLE_CLIENT_ID=
# Static (musl), so the image needs no C library of its own.
RUN target="$(cat /arch)-linux-musl" \
 && zig build ryven -Dryven-target="$target" \
      ${GOOGLE_CLIENT_ID:+-Dgoogle_client_id="$GOOGLE_CLIENT_ID"} \
 && cd backend && zig build -Doptimize=ReleaseSafe -Dtarget="$target"

FROM alpine:3.20
# The roots sslmode=verify-full checks a server's certificate against.
RUN apk add --no-cache ca-certificates && adduser -D -u 10001 app
# ryven-seed-errors fills the error tables with sample reports:
#   docker compose exec ryven ryven-seed-errors
COPY --from=build /src/zig-out/bin/ryven /src/backend/zig-out/bin/ryven-seed-errors /usr/local/bin/
USER app
WORKDIR /home/app
ENV HOST=0.0.0.0
EXPOSE 8080
CMD ["ryven"]
