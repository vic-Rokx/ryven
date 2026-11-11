# The ryven backend alone: the API, for a frontend served elsewhere. For
# all of ryven in one image, use the Dockerfile at the repository's root.
#
#   docker build -t ryven-backend backend
#   docker run -p 127.0.0.1:8080:8080 --env-file backend/.env ryven-backend
#
# It listens on 0.0.0.0 inside the container, so it starts only with
# sign-in on, or with ALLOW_ANY_HOST_WITHOUT_SIGN_IN=1 when the port is
# published on the machine's loopback alone, as above.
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
COPY tools tools
# Fetched first, and again on a dropped connection; see ../Dockerfile.
RUN for i in 1 2 3 4 5; do zig build --fetch=all && break; sleep 5; done
RUN zig build -Doptimize=ReleaseSafe

FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --create-home --uid 10001 app
# ryven-seed-errors fills the error tables with sample reports:
#   docker compose exec backend ryven-seed-errors
COPY --from=build /src/zig-out/bin/ryven-backend /src/zig-out/bin/ryven-seed-errors /usr/local/bin/
USER app
WORKDIR /home/app
ENV HOST=0.0.0.0 PORT=8080
EXPOSE 8080
CMD ["ryven-backend"]
