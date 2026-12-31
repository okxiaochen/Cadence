#!/bin/sh
# On Fly: the volume is root's when it is new, and Cadence is not root.
set -eu
chown cadence /data
exec cadence serve --listen network --address "${CADENCE_ADDRESS:-https://$FLY_APP_NAME.fly.dev}"
