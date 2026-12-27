# SaladCloud AMD (RX 9060 XT class) verification image for tela-rocm.
#
# NOT built yet: the authoring VM has no docker/podman. See README.md.
#
# Salad constraints baked in here:
# - ROCm >= 7.1 in the image (7.0 and older fail GPU enumeration on Salad).
# - rocminfo present (Salad's AMD readiness check).
# - No models in the image (~39 GB stack is downloaded at runtime;
#   Salad image limit is 35 GB compressed).
# - LD_LIBRARY_PATH / PYTHONPATH are never assigned in this Dockerfile or
#   the scripts: Salad injects host paths (librocdxg bridge, /usr/lib/wsl/lib)
#   into them and overwriting breaks GPU access. Scripts append only.
#
# Base tag verified on Docker Hub 2026-12-25:
#   rocm/dev-ubuntu-24.04:7.2.4-complete  (linux/amd64, 6.89 GB compressed)
#   rocm/dev-ubuntu-24.04:7.2.4           (linux/amd64, 1.13 GB compressed, slim)
# The -complete variant is used for both stages because tela-rocm needs
# rocBLAS + hipCUB headers/libs at build time and the ROCm runtime +
# rocminfo at run time; whether the slim tag carries all of those is
# unverified. If image size becomes a problem, try ROCM_TAG=7.2.4 and
# check gate 1 (rocminfo) first.

ARG ROCM_TAG=7.2.4-complete
ARG TELA_ROCM_REPO=https://github.com/jaseyou/tela-rocm.git
# Pinned to the commit inspected on 2026-12-25 (v0.5.23-rocm.1 era,
# gfx1200 default target). Override to track a newer commit deliberately.
ARG TELA_ROCM_REF=9c98a1ade179e290a6acca93d7632b5d0d5a7965
ARG BUILD_JOBS=4

# ---------------------------------------------------------------- builder
FROM rocm/dev-ubuntu-24.04:${ROCM_TAG} AS builder
ARG TELA_ROCM_REPO
ARG TELA_ROCM_REF
ARG BUILD_JOBS

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      git cmake ninja-build ca-certificates \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
# WSL2/dxg (Salad): Linux path reserves >=128GiB VA in one shot and fails;
# enable the Windows staged fallback (32GiB -> 1.5x VRAM -> 1x VRAM).
COPY patches/heap-wsl2-fallback.patch /src/heap-wsl2-fallback.patch
RUN git clone "${TELA_ROCM_REPO}" tela-rocm \
    && cd tela-rocm \
    && git checkout "${TELA_ROCM_REF}" \
    && git apply /src/heap-wsl2-fallback.patch \
    && git rev-parse HEAD > /src/tela-rocm-commit.txt

# Build per upstream README "Quick Build (Linux / ROCm)", with the default
# arch set of v0.5.23-rocm.1 (gfx1201;gfx1200;gfx1100) so the same image
# also runs on 9070 XT / 7900 XTX classes if 9060 XT allocation is scarce.
# Only the CLI target is built (output name: tela). tela_w4a4 is a shared
# library the engine may dlopen; build it too and ship it next to the binary.
RUN cd /src/tela-rocm \
    && cmake -S native -B build-rocm -G Ninja \
         -DTELA_ROCM=ON \
         -DTELA_ROCM_ROOT=/opt/rocm \
         -DTELA_ROCM_ARCHS="gfx1201;gfx1200;gfx1100" \
         -DCMAKE_BUILD_TYPE=Release \
    && cmake --build build-rocm --target tela-cli tela_w4a4 -j "${BUILD_JOBS}"

# Stage the runtime layout tela expects relative to the executable:
#   bin/tela, assets/qwen2-tokenizer, presets/
# (tokenizer and preset search both check exe-relative ../assets, ../presets)
RUN mkdir -p /opt/tela/bin \
    && cp /src/tela-rocm/build-rocm/tela /opt/tela/bin/tela \
    && cp /src/tela-rocm/build-rocm/*.so* /opt/tela/bin/ 2>/dev/null || true \
    && cp -r /src/tela-rocm/native/assets /opt/tela/assets \
    && cp -r /src/tela-rocm/native/presets /opt/tela/presets \
    && cp /src/tela-rocm-commit.txt /opt/tela/tela-rocm-commit.txt \
    && ls -la /opt/tela/bin

# ---------------------------------------------------------------- runtime
FROM rocm/dev-ubuntu-24.04:${ROCM_TAG} AS runtime

ENV DEBIAN_FRONTEND=noninteractive
# ffmpeg: tela runtime muxing requirement. curl/jq: model download + upload.
RUN apt-get update && apt-get install -y --no-install-recommends \
      ffmpeg curl ca-certificates jq procps \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /opt/tela /opt/tela
COPY scripts/ /opt/verify/scripts/
COPY prompts/ /opt/verify/prompts/
RUN chmod +x /opt/verify/scripts/*.sh \
    && mkdir -p /work/models /work/results

# Do NOT set LD_LIBRARY_PATH/PYTHONPATH here (see header). The tela binary
# carries an rpath to /opt/rocm/lib from the build; entrypoint appends
# /opt/rocm/lib only if missing, preserving Salad's injected entries.
ENV TELA_BIN=/opt/tela/bin/tela \
    TELA_MODELS=/work/models \
    RESULT_DIR=/work/results \
    GATE=1

WORKDIR /work
ENTRYPOINT ["/opt/verify/scripts/entrypoint.sh"]
