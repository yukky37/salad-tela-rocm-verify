#!/usr/bin/env bash
# Unified-condition GPU comparison render (pool prompt/guide/ref).
# Inputs are baked into the image only as an encrypted tarball
# (/opt/verify/inputs.enc); the passphrase arrives via GP_CMP_KEY env.
# The output video is encrypted with the same passphrase and served
# over HTTP on port 8000 (Salad Container Gateway) for retrieval:
#   GET /status      -> plain-text progress
#   GET /output.enc  -> encrypted mp4 (openssl enc -aes-256-cbc -pbkdf2)
#   GET /summary.txt -> timing summary
# Deliberately avoids the auto-stop watch trigger phrases in logs:
# the group must stay up until the output has been downloaded, then
# be stopped manually from the Portal.
set -u
cd "$(dirname "$0")"
# shellcheck source=common.sh
. ./common.sh

STATUS_FILE="$RESULT_DIR/status.txt"
echo "starting" > "$STATUS_FILE"

serve() {
  # IPv6 dual-stack static server over RESULT_DIR (gateway requirement).
  python3 - "$RESULT_DIR" <<'PY' &
import http.server, socket, sys, os
os.chdir(sys.argv[1])
class S(http.server.ThreadingHTTPServer):
    address_family = socket.AF_INET6
    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()
S(("::", 8000), http.server.SimpleHTTPRequestHandler).serve_forever()
PY
  log "gpucmp http server on :8000 pid=$!"
}
serve

fail() { echo "failed: $1" > "$STATUS_FILE"; log "gpucmp FAILED: $1"; exec sleep infinity; }

[ -n "${GP_CMP_KEY:-}" ] || fail "GP_CMP_KEY not set"
mkdir -p /work/inputs
openssl enc -d -aes-256-cbc -pbkdf2 -pass env:GP_CMP_KEY \
  -in /opt/verify/inputs.enc -out /tmp/inputs.tar.gz || fail "decrypt inputs"
tar -xzf /tmp/inputs.tar.gz -C /work/inputs || fail "extract inputs"
rm -f /tmp/inputs.tar.gz
ls -la /work/inputs
echo "inputs ready" > "$STATUS_FILE"

# Model stack: Ref2VA INT8 (same file the 2080S job fetched by URL)
# + text w4a8 + VAEs, into the TELA_MODELS layout.
echo "downloading models" > "$STATUS_FILE"
run_logged gpucmp-download ./download-models-ref2va.sh || fail "model download"

echo "rendering" > "$STATUS_FILE"
PROMPT_TEXT_CONTENT="$(cat /work/inputs/prompt.txt)"
run_render() {
  "$TELA_BIN" render \
    --checkpoint minimax_h3_ref2va_pruned_int8_convrot.safetensors \
    --quant dit=int8 --quant text=w4a8 \
    --ref "/work/inputs/ref.png:0.92mp" \
    --ref "/work/inputs/guide.mp4" \
    --sampler euler --cfg 1.0 --steps 4 \
    --lora "https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/loras/minimax_h3_ref2v_turbo_4step_v0.1_comfyui_bf16.safetensors:1.0:fold" \
    --shift 12/3 --size 544x960 --frames 185 \
    --seed 42 --metadata none --spark on \
    --ram-budget "${RAM_BUDGET:-20gb}" \
    --prompt "$PROMPT_TEXT_CONTENT" \
    "$@" \
    -o "$RESULT_DIR/gpucmp_output.mp4" 2>&1 | tee "$RESULT_DIR/gpucmp-render.log"
  return "${PIPESTATUS[0]}"
}
start=$(date +%s)
# Same flags as the 2080S job; if the release binary rejects
# --step-cache liteca / --audio forced, retry once without them
# (recorded in summary.txt so the difference is explicit).
run_render --audio forced --step-cache liteca
rc=$?
if [ "$rc" -ne 0 ] && [ $(( $(date +%s) - start )) -lt 120 ] \
   && grep -qiE 'unknown|unrecognized|invalid|unexpected' "$RESULT_DIR/gpucmp-render.log"; then
  log "gpucmp: flag fallback, retrying without --audio forced / --step-cache liteca"
  echo "gpucmp flag-fallback used" >> "$RESULT_DIR/summary.txt"
  start=$(date +%s)
  run_render --audio generate
  rc=$?
fi
elapsed=$(( $(date +%s) - start ))
printf 'gpucmp-render rc=%s elapsed_s=%s\n' "$rc" "$elapsed" >> "$RESULT_DIR/summary.txt"
log "gpucmp render rc=$rc elapsed=${elapsed}s"
[ "$rc" -eq 0 ] && [ -s "$RESULT_DIR/gpucmp_output.mp4" ] || fail "render rc=$rc"

openssl enc -aes-256-cbc -pbkdf2 -pass env:GP_CMP_KEY \
  -in "$RESULT_DIR/gpucmp_output.mp4" -out "$RESULT_DIR/output.enc" || fail "encrypt output"
rm -f "$RESULT_DIR/gpucmp_output.mp4"
sha256sum "$RESULT_DIR/output.enc" | tee "$RESULT_DIR/output.sha256"
echo "done elapsed_s=$elapsed" > "$STATUS_FILE"
log "gpucmp done elapsed=${elapsed}s; output.enc ready for download; stop the group manually after retrieval"
exec sleep infinity
