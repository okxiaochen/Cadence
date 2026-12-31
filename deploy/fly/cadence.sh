#!/bin/sh
# The `cadence` command on Fly. Whoever types it there is root, and a file root
# made is one the server cannot read.
export HOME=/data CADENCE_DB=/data/cadence.sqlite
[ "$(id -u)" = 0 ] || exec /opt/cadence/cadence "$@"
exec setpriv --reuid=cadence --regid=cadence --init-groups /opt/cadence/cadence "$@"
