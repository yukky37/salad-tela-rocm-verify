#!/usr/bin/env bash
# Salad entrypoint: run the selected gate, then stay alive.
# Salad bills only while running, but an exited container may be
# restarted by the platform, re-running (and re-billing) the gate.
# So by default we sleep after finishing; stop/delete the container
# group from the Portal when done. Set EXIT_AFTER_GATE=1 to exit.
set -u
cd "$(dirname "$0")"

if [ "${GATE:-}" = "gpucmp" ]; then
  # Unified-condition comparison; gpucmp.sh serves the encrypted
  # output over HTTP and stays up until manually stopped.
  exec ./gpucmp.sh
fi

./verify.sh
rc=$?
echo "[entrypoint] gate finished rc=$rc"

if [ "${EXIT_AFTER_GATE:-0}" = "1" ]; then
  exit "$rc"
fi
echo "[entrypoint] sleeping; stop/delete the container group in the Salad Portal to end billing"
exec sleep infinity
