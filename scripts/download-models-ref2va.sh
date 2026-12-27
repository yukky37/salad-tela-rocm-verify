#!/usr/bin/env bash
# Download the minimal Ref2VA INT8 + text-W4A8 model stack (~39 GB total)
# into $TELA_MODELS. File names and repos follow tela/tela-rocm
# docs/cli.md "Download the default INT8 stack" + INT4 text encoder.
# Resumable: re-running continues partial files. Nothing is baked into
# the image (Salad compressed image limit is 35 GB).
set -u
cd "$(dirname "$0")"
# shellcheck source=common.sh
. ./common.sh

HF="https://huggingface.co"
# dest-relative-path <TAB> url <TAB> minimum plausible size in bytes
# (size floor catches HTML error pages saved as .safetensors)
MODELS="
diffusion_models/minimax_h3_ref2va_pruned_int8_convrot.safetensors	$HF/Comfy-Org/MiniMax-H3/resolve/main/diffusion_models/minimax_h3_ref2va_pruned_int8_convrot.safetensors	19000000000
text_encoders/qwen3vl_32b_minimax_h3_int4.safetensors	$HF/sfumato-ai/MiniMax-H3-INT4/resolve/main/text_encoders/qwen3vl_32b_minimax_h3_int4.safetensors	13000000000
vae/minimax_h3_video_vae_int8_convrot.safetensors	$HF/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_video_vae_int8_convrot.safetensors	1000000000
vae/minimax_h3_audio_vae_fp32.safetensors	$HF/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_audio_vae_fp32.safetensors	100000000
"

fail=0
printf '%s\n' "$MODELS" | while IFS="$(printf '\t')" read -r rel url minsize; do
  [ -n "$rel" ] || continue
  dest="$TELA_MODELS/$rel"
  mkdir -p "$(dirname "$dest")"
  if [ -f "$dest" ] && [ "$(stat -c%s "$dest")" -ge "$minsize" ]; then
    log "have $rel ($(stat -c%s "$dest") bytes)"
    continue
  fi
  log "downloading $rel"
  # HF_TOKEN is honoured by curl header only if provided at deploy time.
  if [ -n "${HF_TOKEN:-}" ]; then
    curl -fL -C - --retry 5 --retry-delay 10 \
      -H "Authorization: Bearer $HF_TOKEN" -o "$dest.part" "$url" || exit 1
  else
    curl -fL -C - --retry 5 --retry-delay 10 -o "$dest.part" "$url" || exit 1
  fi
  mv "$dest.part" "$dest"
  size=$(stat -c%s "$dest")
  log "got $rel ($size bytes)"
  if [ "$size" -lt "$minsize" ]; then
    log "ERROR $rel smaller than expected floor $minsize; wrong file?"
    exit 1
  fi
done
rc=$?
# Note: the while loop runs in a subshell due to the pipe; rc is its status.
if [ "$rc" -ne 0 ]; then
  log "model download FAILED rc=$rc"
  exit "$rc"
fi
df -h "$TELA_MODELS" | tee "$RESULT_DIR/disk-after-download.log"
log "models ready in $TELA_MODELS"
