# Shared helpers for the Salad tela-rocm verification gates. Sourced, not run.
# shellcheck shell=bash

RESULT_DIR="${RESULT_DIR:-/work/results}"
TELA_BIN="${TELA_BIN:-/opt/tela/bin/tela}"
TELA_MODELS="${TELA_MODELS:-/work/models}"
export TELA_MODELS
mkdir -p "$RESULT_DIR" "$TELA_MODELS"

# Salad injects host library paths into LD_LIBRARY_PATH (librocdxg bridge,
# /usr/lib/wsl/lib). Never assign it; append /opt/rocm/lib only if absent.
case ":${LD_LIBRARY_PATH:-}:" in
  *":/opt/rocm/lib:"*) ;;
  *) export LD_LIBRARY_PATH="${LD_LIBRARY_PATH:+$LD_LIBRARY_PATH:}/opt/rocm/lib" ;;
esac
# PYTHONPATH is left completely untouched for the same reason.

log() { printf '[verify %s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }

# run_logged <name> <cmd...>: run, tee to $RESULT_DIR/<name>.log, return rc.
run_logged() {
  local name="$1"; shift
  log "RUN $name: $*"
  local start end rc
  start=$(date +%s)
  "$@" 2>&1 | tee "$RESULT_DIR/$name.log"
  rc=${PIPESTATUS[0]}
  end=$(date +%s)
  log "DONE $name rc=$rc elapsed=$((end - start))s"
  printf '%s rc=%s elapsed_s=%s\n' "$name" "$rc" "$((end - start))" >> "$RESULT_DIR/summary.txt"
  return "$rc"
}

# upload_results: if UPLOAD_URL is set, PUT a tarball of RESULT_DIR there.
# The URL (e.g. a presigned S3/R2 PUT URL) is supplied at deploy time via
# environment; no credentials are baked into the image. Failure to upload
# is reported but does not fail the gate.
upload_results() {
  if [ -z "${UPLOAD_URL:-}" ]; then
    log "UPLOAD_URL not set; results stay in $RESULT_DIR (lost on preemption)"
    return 0
  fi
  local tarball="/tmp/results-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
  tar -czf "$tarball" -C "$(dirname "$RESULT_DIR")" "$(basename "$RESULT_DIR")" || return 0
  log "uploading $tarball ($(stat -c%s "$tarball") bytes)"
  curl -fsS -X "${UPLOAD_METHOD:-PUT}" --data-binary "@$tarball" "$UPLOAD_URL" \
    && log "upload ok" || log "upload FAILED (results still in $RESULT_DIR)"
}

# Common render arguments matching the local 2080 Super setup, minus the
# parts tela-rocm does not have (LiteCa step-cache is not in tela-rocm;
# --step-cache only offers off/reuse/tea/taylor there, so it is omitted).
# Spectral is added per-gate, not here.
# Optional LoRA supplied at deploy time via LORA_URL (no default).
LORA_URL="${LORA_URL:-}"
if [ -n "$LORA_URL" ]; then LORA_SPEC="$LORA_URL:${LORA_STRENGTH:-0.8}:fold"; else LORA_SPEC="none"; fi
render_common_args() {
  printf '%s\n' \
    --checkpoint minimax_h3_fl2va_pruned_int8_convrot.safetensors \
    --quant dit=int8 \
    --quant text=w4a8 \
    --sampler euler --cfg 1.0 --shift 12/3 --seed 42 \
    --metadata none --spark on --audio generate \
    --ram-budget "${RAM_BUDGET:-30gb}"
}
