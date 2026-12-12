# ComfyUI v0.47.0 + torch 2.14.1+cu130 for MiniMax-H3 (native nodes, no custom nodes).
# CUDA 13 runtime comes from the torch/nvidia-* wheels, so the base needs no CUDA; the host driver must be >= 580.65.06.
FROM ubuntu:24.04

ARG COMFY_REF=v0.47.0
ARG COMFY_SHA=4ff9e8438fef74e5953a852e9ce22b738f0c837a
ARG PYTHON_VERSION=3.12.16
ARG UV_VERSION=0.13.14

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    UV_PYTHON_INSTALL_DIR=/opt/python \
    UV_LINK_MODE=copy \
    UV_NO_CACHE=1 \
    VIRTUAL_ENV=/opt/venv \
    PATH=/opt/venv/bin:/opt/uv:$PATH \
    COMFY_DIR=/opt/ComfyUI \
    HF_XET_HIGH_PERFORMANCE=1 \
    PYTHONUNBUFFERED=1

RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl git procps iproute2 tini gcc libc6-dev \
 && rm -rf /var/lib/apt/lists/*

RUN curl -LsSf "https://astral.sh/uv/${UV_VERSION}/install.sh" | env UV_INSTALL_DIR=/opt/uv UV_NO_MODIFY_PATH=1 sh \
 && uv python install "${PYTHON_VERSION}" \
 && uv venv --python "${PYTHON_VERSION}" /opt/venv

COPY requirements.txt /opt/tfc/requirements.txt
RUN uv pip install --python /opt/venv/bin/python \
      --index-url https://pypi.org/simple \
      --extra-index-url https://download.pytorch.org/whl/cu130 \
      --index-strategy unsafe-best-match \
      -r /opt/tfc/requirements.txt

RUN git clone --depth 1 --branch "${COMFY_REF}" https://github.com/comfyanonymous/ComfyUI.git "${COMFY_DIR}" \
 && test "$(git -C "${COMFY_DIR}" rev-parse HEAD)" = "${COMFY_SHA}" \
 && rm -rf "${COMFY_DIR}/.git"

COPY onstart.sh models.txt /opt/tfc/
RUN chmod +x /opt/tfc/onstart.sh && mkdir -p /workspace

WORKDIR /workspace
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["bash", "-c", "H3_FOREGROUND=1 /opt/tfc/onstart.sh"]
