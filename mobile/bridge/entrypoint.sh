#!/bin/sh
set -eu
# A new Fly volume is root-owned. Restrict this private volume, then drop privileges.
mkdir -p /data/accounts /data/bridge
chown -R node:node /data
chmod 700 /data/accounts /data/bridge
exec runuser -u node -- node /app/server.mjs
