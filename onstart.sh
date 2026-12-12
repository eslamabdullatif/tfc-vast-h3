#!/bin/bash
# vast.ai onstart: fetch the MiniMax-H3 weights into ComfyUI/models (parallel, resumable, size-checked),
# then start ComfyUI on 127.0.0.1:8188. Safe to re-run: complete files are skipped, a running ComfyUI is left alone.
#
# Env: H3_SET=default|full   default = gpu1's int8 set, full = bf16 video/image models + bf16 text encoder
#      H3_ONLY=<regex>       only files whose path matches (e.g. audio_vae)
#      H3_MODELS_DIR=<dir>   default $COMFY_DIR/models
#      H3_LOG_DIR=<dir>      default /workspace
#      H3_DRY_RUN=1          print the plan and exit
#      H3_NO_COMFY=1         download only
#      H3_FOREGROUND=1       do not detach (the vast onstart call detaches by default)
#      COMFY_PORT=8188  COMFY_LISTEN=127.0.0.1  COMFY_ARGS="..."   HF_TOKEN (optional, repos are public)
set -uo pipefail

COMFY_DIR=${COMFY_DIR:-/opt/ComfyUI}
H3_SET=${H3_SET:-default}
H3_MODELS_DIR=${H3_MODELS_DIR:-$COMFY_DIR/models}
H3_LOG_DIR=${H3_LOG_DIR:-/workspace}
MODELS_TXT=${MODELS_TXT:-/opt/tfc/models.txt}
COMFY_PORT=${COMFY_PORT:-8188}
COMFY_LISTEN=${COMFY_LISTEN:-127.0.0.1}
PY=${PY:-/opt/venv/bin/python}
HF=${HF:-/opt/venv/bin/hf}
export HF_XET_HIGH_PERFORMANCE=${HF_XET_HIGH_PERFORMANCE:-1}
mkdir -p "$H3_LOG_DIR"
LOG=$H3_LOG_DIR/h3-onstart.log

if [ "${H3_FOREGROUND:-0}" != 1 ] && [ "${H3_DRY_RUN:-0}" != 1 ]; then
  H3_FOREGROUND=1 setsid nohup "$0" >>"$LOG" 2>&1 < /dev/null &
  echo "h3-onstart detached (pid $!), log: $LOG"
  exit 0
fi

exec 9>"${TMPDIR:-/tmp}/h3-onstart.lock"
flock -n 9 || { echo "another h3-onstart is running"; exit 0; }

ts() { date -u +%H:%M:%SZ; }
say() { echo "[$(ts)] $*"; }
T0=$(date +%s)
phase_start=$T0
phase() { local now; now=$(date +%s); say "PHASE $1 took $((now - phase_start))s (total $((now - T0))s)"; phase_start=$now; }

case "$H3_SET" in
  default) want='^(default|both)$' ;;
  full)    want='^(full|both)$' ;;
  *) say "H3_SET must be default or full, got: $H3_SET"; exit 2 ;;
esac

say "h3-onstart set=$H3_SET models=$H3_MODELS_DIR"
# SSH shells don't inherit this env; record the set for run_job.py and login shells
if [ "${H3_DRY_RUN:-0}" != 1 ]; then
  { mkdir -p /etc/tfc && printf 'H3_SET=%s\nCOMFY_PORT=%s\n' "$H3_SET" "$COMFY_PORT" > /etc/tfc/h3.env &&
    printf 'set -a; . /etc/tfc/h3.env; set +a\n' > /etc/profile.d/tfc-h3.sh; } 2>/dev/null ||
    say "could not write /etc/tfc/h3.env (not root?); export H3_SET=$H3_SET in job shells"
fi
mapfile -t PLAN < <(grep -vE '^[[:space:]]*(#|$)' "$MODELS_TXT" | awk -v w="$want" '$1 ~ w' | grep -E "${H3_ONLY:-.}")
[ ${#PLAN[@]} -gt 0 ] || { say "no files selected"; exit 2; }

total=0
for row in "${PLAN[@]}"; do
  read -r _set repo rev path sub bytes <<<"$row"
  total=$((total + bytes))
  dest=$H3_MODELS_DIR/$sub/$(basename "$path")
  have=$(stat -c %s "$dest" 2>/dev/null || echo 0)
  state=missing; [ "$have" = "$bytes" ] && state=complete
  printf '  %-9s %14s  %s/%s  https://huggingface.co/%s/resolve/%s/%s\n' "$state" "$bytes" "$sub" "$(basename "$path")" "$repo" "$rev" "$path"
done
say "selected ${#PLAN[@]} files, $((total / 1000000)) MB"
free_kb=$(df -Pk "$(dirname "$H3_MODELS_DIR")" | awk 'NR==2{print $4}')
say "free on models fs: $((free_kb / 1000)) MB"
[ "${H3_DRY_RUN:-0}" = 1 ] && { say "dry run, stopping"; exit 0; }

fetch() {
  local repo=$1 rev=$2 path=$3 sub=$4 bytes=$5
  local name dest stage t got
  name=$(basename "$path")
  dest=$H3_MODELS_DIR/$sub/$name
  stage=$H3_MODELS_DIR/.h3dl
  mkdir -p "$H3_MODELS_DIR/$sub" "$stage"
  if [ "$(stat -c %s "$dest" 2>/dev/null || echo 0)" = "$bytes" ]; then say "skip $name (complete)"; return 0; fi
  t=$(date +%s)
  for attempt in 1 2 3; do
    if [ "$attempt" -lt 3 ]; then
      "$HF" download "$repo" "$path" --revision "$rev" --local-dir "$stage/$repo" >/dev/null 2>"$stage/$name.err" || true
      got=$stage/$repo/$path
    else
      say "$name: hf failed twice, trying curl resume"
      mkdir -p "$stage/curl"
      got=$stage/curl/$name
      curl -fL --retry 5 -C - ${HF_TOKEN:+-H "Authorization: Bearer $HF_TOKEN"} \
        -o "$got" "https://huggingface.co/$repo/resolve/$rev/$path" 2>"$stage/$name.err" || true
    fi
    if [ "$(stat -c %s "$got" 2>/dev/null || echo 0)" = "$bytes" ]; then
      mv -f "$got" "$dest"
      local s=$(( $(date +%s) - t )); [ "$s" -gt 0 ] || s=1
      say "done $name $((bytes / 1000000)) MB in ${s}s ($((bytes / 1000000 / s)) MB/s)"
      rm -f "$stage/$name.err"
      return 0
    fi
    say "$name: attempt $attempt size $(stat -c %s "$got" 2>/dev/null || echo 0) != $bytes: $(tail -c 300 "$stage/$name.err" 2>/dev/null | tr '\n' ' ')"
  done
  return 1
}

pids=()
for row in "${PLAN[@]}"; do
  read -r _set repo rev path sub bytes <<<"$row"
  fetch "$repo" "$rev" "$path" "$sub" "$bytes" & pids+=($!)
done
fail=0
for p in "${pids[@]}"; do wait "$p" || fail=1; done
phase download

bad=0
for row in "${PLAN[@]}"; do
  read -r _set repo rev path sub bytes <<<"$row"
  dest=$H3_MODELS_DIR/$sub/$(basename "$path")
  [ "$(stat -c %s "$dest" 2>/dev/null || echo 0)" = "$bytes" ] || { say "MISSING/SHORT $dest"; bad=1; }
done
[ $bad = 0 ] && [ $fail = 0 ] && rm -rf "$H3_MODELS_DIR/.h3dl"
phase verify
[ $bad = 0 ] || { say "model set incomplete; re-run $0 to resume"; exit 1; }

[ "${H3_NO_COMFY:-0}" = 1 ] && { say "H3_NO_COMFY=1, not starting ComfyUI"; exit 0; }
if ss -ltn 2>/dev/null | grep -q ":$COMFY_PORT "; then
  say "port $COMFY_PORT already listening, ComfyUI left as is"
  exit 0
fi
mkdir -p "$H3_LOG_DIR/output" "$H3_LOG_DIR/input" "$H3_LOG_DIR/user"
cd "$COMFY_DIR"
# shellcheck disable=SC2086
setsid nohup "$PY" main.py --listen "$COMFY_LISTEN" --port "$COMFY_PORT" \
  --output-directory "$H3_LOG_DIR/output" --input-directory "$H3_LOG_DIR/input" \
  --user-directory "$H3_LOG_DIR/user" --temp-directory "$H3_LOG_DIR" ${COMFY_ARGS:-} \
  >>"$H3_LOG_DIR/comfyui.log" 2>&1 < /dev/null 9>&- &
echo $! > "$H3_LOG_DIR/comfyui.pid"
for _ in $(seq 1 300); do
  curl -fs "http://127.0.0.1:$COMFY_PORT/system_stats" >/dev/null 2>&1 && break
  kill -0 "$(cat "$H3_LOG_DIR/comfyui.pid")" 2>/dev/null || { say "ComfyUI exited, see $H3_LOG_DIR/comfyui.log"; exit 1; }
  sleep 1
done
curl -fs "http://127.0.0.1:$COMFY_PORT/system_stats" >/dev/null 2>&1 || { say "ComfyUI not answering after 300s"; exit 1; }
phase comfy_start
say "READY: ComfyUI on $COMFY_LISTEN:$COMFY_PORT (pid $(cat "$H3_LOG_DIR/comfyui.pid")), total $(( $(date +%s) - T0 ))s"
