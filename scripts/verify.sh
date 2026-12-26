#!/usr/bin/env bash
# Verification gates for tela-rocm on SaladCloud AMD (RX 9060 XT class).
# Select with GATE=1|2|3|4|5|all (default 1). Each gate logs to
# $RESULT_DIR and uploads results after every gate if UPLOAD_URL is set,
# so a preemption loses at most the running gate.
#
# Gate map (failure isolation):
#   1 enumerate   rocminfo + amd-smi. Fail = WSL2/ROCm-version/LD_LIBRARY_PATH
#                 problem, tela not involved yet.
#   2 startup     tela --version + tela doctor. Fail = build/arch problem.
#   3 smoke       model DL + 864x480 124f 4 steps + LoRA fold.
#                 On failure retries once without the LoRA to isolate
#                 fold-path failure from engine failure.
#   4 full-part   544x960 243f 20 steps, --vram-budget swept over
#                 $VRAM_BUDGETS (default "6gb 8gb 10gb"), stops at first
#                 success unless GATE4_ALL=1. OOM here = residency budget,
#                 not arch. NOTE: --vram-budget is the DiT residency
#                 budget, not a total VRAM cap (7900 XTX at 16gb budget
#                 peaked at 22.53 GiB), so 16gb on a 16 GB card is wrong.
#   5 spectral    short render, same seed, --spectral on vs off.
set -u
cd "$(dirname "$0")"
# shellcheck source=common.sh
. ./common.sh

GATE="${GATE:-1}"
SMOKE_PROMPT="${SMOKE_PROMPT:-/opt/verify/prompts/smoke.txt}"
# Optional runtime-supplied inputs (never baked into the image):
#   FIRST_FRAME_URL  image URL downloaded to /work/first-frame.<ext>
#   PROMPT_FILE      path inside the container to use instead of smoke.txt
#   PROMPT_TEXT      literal prompt text (written to a temp file)
PROMPT_ARG="@$SMOKE_PROMPT"
if [ -n "${PROMPT_TEXT:-}" ]; then
  printf '%s' "$PROMPT_TEXT" > /tmp/prompt-runtime.txt
  PROMPT_ARG="@/tmp/prompt-runtime.txt"
elif [ -n "${PROMPT_FILE:-}" ]; then
  PROMPT_ARG="@$PROMPT_FILE"
fi

FIRST_FRAME_ARGS=()
if [ -n "${FIRST_FRAME_URL:-}" ]; then
  ext="${FIRST_FRAME_URL##*.}"; ext="${ext%%\?*}"
  case "$ext" in png|jpg|jpeg|webp) ;; *) ext=png ;; esac
  if curl -fsSL -o "/work/first-frame.$ext" "$FIRST_FRAME_URL"; then
    FIRST_FRAME_ARGS=(--first-frame "/work/first-frame.$ext")
    log "first frame downloaded"
  else
    log "WARNING first frame download failed; continuing text-to-video"
  fi
fi

gate1() {
  log "=== GATE 1: enumerate ==="
  if [ "${TELA_CUDA:-0}" = "1" ]; then run_logged gate1-nvidia-smi nvidia-smi; local rc=$?; upload_results; return "$rc"; fi
  ls -l /dev/dxg 2>&1 | tee "$RESULT_DIR/gate1-devices.log"
  run_logged gate1-rocminfo rocminfo
  local rc=$?
  # amd-smi: Salad injects a DXG-capable build first on PATH; the image's
  # own copy checks /proc/modules and fails under WSL2, so just call it.
  run_logged gate1-amd-smi amd-smi || true
  grep -i -E 'gfx1200|gfx1201|gfx1100|Marketing Name|VRAM|Memory' \
    "$RESULT_DIR/gate1-rocminfo.log" | tee "$RESULT_DIR/gate1-summary.log" || true
  if [ "$rc" -ne 0 ]; then
    log "GATE 1 FAILED: rocminfo could not enumerate. Check ROCm >= 7.1 in image and that LD_LIBRARY_PATH was not overwritten."
  fi
  upload_results
  return "$rc"
}

gate2() {
  log "=== GATE 2: tela startup ==="
  cat /opt/tela/tela-rocm-commit.txt 2>/dev/null | tee "$RESULT_DIR/gate2-commit.log"
  run_logged gate2-version "$TELA_BIN" --version || { upload_results; return 1; }
  run_logged gate2-doctor "$TELA_BIN" doctor
  local rc=$?
  # doctor exits 1 before model download and on unrelated checks
  # (e.g. comfyui_version mismatch); gate2 only needs the GPU seen.
  if grep -qE "supported|gfx1200|RX 9060" "$RESULT_DIR/gate2-doctor.log" 2>/dev/null; then
    log "GATE 2 PASSED (GPU supported; doctor rc=$rc expected before model download)"
    upload_results
    return 0
  fi
  log "GATE 2 FAILED: doctor did not report a supported GPU (rc=$rc)"
  upload_results
  return 1
}

# render <name> <extra args...>
render() {
  local name="$1"; shift
  local -a common
  mapfile -t common < <(render_common_args)
  run_logged "$name" "$TELA_BIN" render "${common[@]}" \
    --prompt "$PROMPT_ARG" "${FIRST_FRAME_ARGS[@]}" "$@" \
    -o "$RESULT_DIR/$name.mp4"
}

gate3() {
  log "=== GATE 3: smoke (864x480, 124f, 4 steps, LoRA fold if LORA_URL set) ==="
  run_logged gate3-download ./download-models.sh || { upload_results; return 1; }
  # 4 steps is below LoRA's recommended 20; this gate only checks that
  # the fold path loads and the engine completes, not output quality.
  if render gate3-smoke --size 864x480 --frames 124 --steps 4 \
       --vram-budget "${SMOKE_VRAM_BUDGET:-8gb}" \
       --lora "$LORA_SPEC"; then
    log "GATE 3 PASSED with LoRA fold"
    upload_results
    return 0
  fi
  if [ -z "$LORA_URL" ]; then log "GATE 3 FAILED (no LoRA configured)"; upload_results; return 1; fi
  log "smoke with fold failed; retrying without LoRA to isolate"
  if render gate3-smoke-nolora --size 864x480 --frames 124 --steps 4 \
       --vram-budget "${SMOKE_VRAM_BUDGET:-8gb}" --lora none; then
    log "GATE 3 PARTIAL: engine OK, LoRA fold path FAILED (see gate3-smoke.log)"
    upload_results
    return 2
  fi
  log "GATE 3 FAILED: engine did not complete even without LoRA"
  upload_results
  return 1
}

gate4() {
  log "=== GATE 4: full part (544x960, 243f, 20 steps) ==="
  run_logged gate4-download ./download-models.sh || { upload_results; return 1; }
  local budgets="${VRAM_BUDGETS:-6gb 8gb 10gb}"
  local b
  for b in $budgets; do
    if render "gate4-full-$b" --size 544x960 --frames 243 --steps 20 \
         --vram-budget "$b" --lora "$LORA_SPEC"; then
      log "GATE 4 PASSED at --vram-budget $b"
      grep -i -E 'peak|vram|resident|DiT' "$RESULT_DIR/gate4-full-$b.log" \
        | tail -20 | tee "$RESULT_DIR/gate4-summary-$b.log" || true
      upload_results
      [ "${GATE4_ALL:-0}" = "1" ] || return 0
    else
      log "gate4 at $b failed (OOM? see log); trying next budget"
      upload_results
    fi
  done
  log "GATE 4 FAILED at all budgets: $budgets"
  return 1
}

gate5() {
  log "=== GATE 5: spectral on/off (short, same seed) ==="
  run_logged gate5-download ./download-models.sh || { upload_results; return 1; }
  local rc=0
  render gate5-spectral-on --size 544x960 --frames 124 --steps 8 \
    --vram-budget "${SMOKE_VRAM_BUDGET:-8gb}" --spectral on \
    --lora "$LORA_SPEC" || rc=1
  upload_results
  render gate5-spectral-off --size 544x960 --frames 124 --steps 8 \
    --vram-budget "${SMOKE_VRAM_BUDGET:-8gb}" --spectral off \
    --lora "$LORA_SPEC" || rc=1
  log "compare gate5-spectral-on.mp4 vs gate5-spectral-off.mp4 frames by eye"
  upload_results
  return "$rc"
}

case "$GATE" in
  1) gate1 ;;
  2) gate2 ;;
  3) gate3 ;;
  4) gate4 ;;
  5) gate5 ;;
  all)
    gate1 && gate2 && gate3 && gate4 && gate5
    ;;
  *)
    log "unknown GATE=$GATE (use 1|2|3|4|5|all)"
    exit 64
    ;;
esac
rc=$?
log "verify finished GATE=$GATE rc=$rc"
cat "$RESULT_DIR/summary.txt" 2>/dev/null || true
exit "$rc"
