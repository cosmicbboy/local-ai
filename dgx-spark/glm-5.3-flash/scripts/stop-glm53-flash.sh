#!/usr/bin/env bash
# Stop both GLM-5.3-Flash ranks (head on node 1, worker on node 2) and any leftover
# drop_caches sidecar. Exits non-zero only if node 2 is unreachable.
set -uo pipefail
REPO="${GLM53_REPO:-$HOME/glm53-flash}"
ENV_FILE="${GLM53_ENV:-$REPO/glm53-cluster.env}"
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

docker rm -f glm53-dropcaches >/dev/null 2>&1 || true
ssh -o BatchMode=yes -o ConnectTimeout=10 "$WORKER_SSH" 'docker rm -f glm53-dropcaches >/dev/null 2>&1; true' || exit 1
cd "$REPO" && ./start.sh stop
