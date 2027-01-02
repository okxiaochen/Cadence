# Cadence for a machine that is always on. From the root of the repository:
#
#   docker build -f deploy/Dockerfile -t cadence .
#
# The image holds the program and nothing of yours: tasks, settings, backups
# and the list of devices are all under /data, which wants to be a volume.
#
# `--target fly` is the same for Fly (deploy/fly), and
# `--target files` is only the program, for a machine without Docker
# (scripts/linux-package.sh).
FROM swift:6.2-bookworm AS build
RUN apt-get -qq update && apt-get -qq install -y libsqlite3-dev >/dev/null && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Package.swift Package.resolved project.yml ./
COPY Cadence ./Cadence
COPY Tests ./Tests
COPY deploy/linux ./linux
ARG TARGETARCH
# Swift's own libraries go inside the binary, so it runs where there is no
# Swift: any Linux with glibc 2.35 — Debian 12, Ubuntu 22.04 — or newer.
RUN --mount=type=cache,target=/build,id=cadence-build-$TARGETARCH \
    swift build -c release --product cadence --static-swift-stdlib --scratch-path /build \
 && mkdir -p /out && cp /build/release/cadence /out/ && strip /out/cadence \
 && cp -R Cadence/WebUI linux/* /out/ \
 && sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml > /out/VERSION

FROM scratch AS files
COPY --from=build /out /cadence

FROM debian:bookworm-slim AS server
RUN apt-get -qq update && apt-get -qq install -y libsqlite3-0 libstdc++6 tzdata ca-certificates curl >/dev/null \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /out /opt/cadence
RUN ln -s /opt/cadence/cadence /usr/local/bin/cadence && useradd --uid 1000 --home-dir /data cadence \
 && mkdir /data && chown cadence /data
ENV HOME=/data CADENCE_DB=/data/cadence.sqlite
VOLUME /data
EXPOSE 8790

FROM server AS fly
# Fly mounts the volume as root's, and `fly ssh console` arrives as root. The
# program is neither, so both go through these.
COPY deploy/fly/start.sh /start.sh
RUN rm /usr/local/bin/cadence
COPY --chmod=755 deploy/fly/cadence.sh /usr/local/bin/cadence
CMD ["/bin/sh", "/start.sh"]

# Last, so that it is what a build without --target makes.
FROM server
USER cadence
CMD ["cadence", "serve", "--listen", "network"]
