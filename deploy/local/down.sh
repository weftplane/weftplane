#!/usr/bin/env bash
# Tear down the Weftplane T0 local dev cluster created by up.sh.
# Docker dev images are kept on disk; remove them with make local-clean.
set -euo pipefail

CLUSTER="weftplane-dev"

command -v kind >/dev/null 2>&1 || { echo "error: kind not found in PATH" >&2; exit 1; }

if kind get clusters 2>/dev/null | grep -qx "$CLUSTER"; then
  kind delete cluster --name "$CLUSTER"
else
  echo "kind cluster '$CLUSTER' not found — nothing to do"
fi
