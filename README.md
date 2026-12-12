# tfc-vast-h3

A public Docker image that turns a rented vast.ai GPU box into a MiniMax-H3 ComfyUI server: stock ComfyUI v0.47.0 (H3 nodes are native, no custom nodes), Python 3.12.16, torch 2.14.1+cu130, every Python package pinned. Model weights are not in the image; `onstart.sh` pulls them from their public Hugging Face repos at start, in parallel, resumable and size-checked.

Image: `ghcr.io/eslamabdullatif/tfc-vast-h3:latest` (also `:comfy0.47.0-torch2.14.1-cu130-r3`: -r2 added gcc + libc6-dev for Triton's JIT, -r3 writes H3_SET to /etc/tfc/h3.env for SSH shells; and `:sha-<commit>`), built by `.github/workflows/build.yml`.

## Host requirements

- NVIDIA driver >= 580.65.06 (CUDA 13.0). On vast.ai filter `cuda_vers >= 13.0`.
- torch cu130 wheels carry kernels up to sm_120, so Ada (L40S, RTX 4090), Hopper and Blackwell (RTX PRO 6000, B200, RTX 5090) all work.
- 48 GB+ VRAM recommended (the int8 set is what an L40S 48 GB runs).

## vast.ai template

| Field | Value |
|---|---|
| Image | `ghcr.io/eslamabdullatif/tfc-vast-h3:latest` |
| Launch mode | SSH (direct), no Jupyter |
| On-start script | `bash /opt/tfc/onstart.sh` |
| Disk | 120 GB for `H3_SET=default`, 200 GB for `H3_SET=full` |
| Env | `-e H3_SET=default` (or `full`); optional `-e HF_TOKEN=...` for higher HF rate limits |
| Ports | none; ComfyUI listens on 127.0.0.1:8188, reach it with `ssh -L 8188:127.0.0.1:8188 ...` |

The on-start call returns at once and keeps working in the background. Watch it with `tail -f /workspace/h3-onstart.log`; the last line is `READY: ...` with the total time. ComfyUI logs to `/workspace/comfyui.log`; outputs, inputs, user settings and temp live in `/workspace/output`, `/workspace/input`, `/workspace/user`, `/workspace/temp`.

## Model sets (`models.txt`)

`default` = the exact files gpu1 runs (78.0 GB):

| ComfyUI/models/... | Source | Bytes |
|---|---|---|
| diffusion_models/minimax_h3_fl2va_pruned_int8_convrot.safetensors | Comfy-Org/MiniMax-H3 @ 4b53a351 | 20,970,379,616 |
| diffusion_models/minimax_h3_image_pruned_int8_convrot.safetensors | Comfy-Org/MiniMax-H3-Image @ a70325ac | 20,979,314,802 |
| text_encoders/qwen3vl_32b_minimax_h3_int8_convrot.safetensors | Comfy-Org/MiniMax-H3 @ 4b53a351 | 27,141,342,152 |
| loras/minimax_h3_fl2v_turbo_8step_v1.0_768p_comfyui_bf16.safetensors | lightx2v/Minimax-h3-Turbo @ ff0edf44 | 1,956,193,000 |
| vae/minimax_h3_audio_vae_fp32.safetensors | Comfy-Org/MiniMax-H3 @ 4b53a351 | 605,254,808 |
| vae/minimax_h3_video_vae_fp16.safetensors | Comfy-Org/MiniMax-H3 @ 4b53a351 | 5,207,808,496 |
| vae/minimax_h3_image_vae_fp16.safetensors | Comfy-Org/MiniMax-H3-Image @ a70325ac | 1,168,505,312 |

`full` swaps the three int8 files for bf16 (140.9 GB): `diffusion_models/minimax_h3_fl2va_pruned_bf16.safetensors` (40,225,724,176), `diffusion_models/minimax_h3_image_pruned_bf16.safetensors` (40,234,657,162), `text_encoders/qwen3vl_32b_minimax_h3_bf16.safetensors` (51,506,295,256); LoRA and VAEs as above. Workflows must then point at the bf16 file names.

Every URL is pinned to a commit: `https://huggingface.co/<repo>/resolve/<commit>/<path>`.

## onstart.sh knobs

`H3_SET`, `H3_ONLY=<regex>` (subset of files), `H3_MODELS_DIR`, `H3_LOG_DIR`, `H3_DRY_RUN=1` (print plan and exit), `H3_NO_COMFY=1` (download only), `H3_FOREGROUND=1`, `COMFY_PORT`, `COMFY_LISTEN`, `COMFY_ARGS`, `HF_TOKEN`.

Re-running is safe: complete files are skipped, partial ones resume, a ComfyUI already listening is left alone, and a lock stops two copies running at once.

## Local test without a GPU

```
docker run --rm ghcr.io/eslamabdullatif/tfc-vast-h3:latest bash -c "cd /opt/ComfyUI && python main.py --cpu --quick-test-for-ci"
docker run --rm -e H3_DRY_RUN=1 ghcr.io/eslamabdullatif/tfc-vast-h3:latest /opt/tfc/onstart.sh
```
