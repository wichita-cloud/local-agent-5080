#!/usr/bin/env bash
# gpu-busy-selftest.sh: checks the "not enough graphics memory" warning without a graphics card or Docker.
# bin/llama-up.sh runs on a scratch copy of the repo with stand-ins for docker and nvidia-smi (FAKE_FREE = free MiB,
# FAKE_GPU_OTHERS = containers the stand-in reports on the card), so nothing real is started or stopped.
#   bin/gpu-busy-selftest.sh
set -u
src_repo="$(cd "$(dirname "$0")/.." && pwd)"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/repo" "$t/models" "$t/state" "$t/home/.local/bin"
cp -r "$src_repo/bin" "$src_repo/console" "$src_repo/services" "$src_repo/models" "$src_repo/config" "$t/repo/"
rm -f "$t/repo/config/stack.env" "$t/repo/config/secrets.env"
sed -e "s|^MODEL_DIR=.*|MODEL_DIR=$t/models|" -e "s|^STATE_DIR=.*|STATE_DIR=$t/state|" -e 's|^ACTIVE_MODEL=.*|ACTIVE_MODEL=qwen3-8b-q4km|' \
  "$src_repo/config/stack.env.example" > "$t/repo/config/stack.env"
grep -q '^ACTIVE_MODEL=' "$t/repo/config/stack.env" || echo 'ACTIVE_MODEL=qwen3-8b-q4km' >> "$t/repo/config/stack.env"
truncate -s 4600M "$t/models/Qwen3-8B-Q4_K_M.gguf"         # sparse: passes the size check, takes no disk

cat > "$t/home/.local/bin/nvidia-smi" <<'EOF'
#!/bin/sh
echo "${FAKE_FREE:-0}"
EOF
cat > "$t/home/.local/bin/docker" <<'EOF'
#!/bin/sh
# stand-in: records what llama-up.sh asks for; reports FAKE_GPU_OTHERS as running GPU containers
case "$1" in
  info|rm) exit 0 ;;
  ps) [ -n "${FAKE_GPU_OTHERS:-}" ] && echo "id1"; echo "id2"; exit 0 ;;
  inspect)
    case "$*" in
      *DeviceRequests*)
        for n in $FAKE_GPU_OTHERS; do echo "/$n [{\"Driver\":\"\",\"Count\":-1,\"Capabilities\":[[\"gpu\"]]}]"; done
        echo "/local-agent-searxng null"; exit 0 ;;
      *State.Running*) echo false; exit 0 ;;
      *State.Status*) echo exited; exit 0 ;;
    esac ;;
  run) echo "run" >> "$FAKE_LOG"; echo fakeid; exit 0 ;;
  logs) exit 0 ;;
esac
exit 0
EOF
chmod +x "$t/home/.local/bin/"*
pass=0; fail=0
ok()  { echo "  ok    $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; fail=$((fail + 1)); }
up() {   # up <free MiB> <other containers>: runs llama-up.sh, output in $t/out
  rm -f "$t/run.log"
  ( export HOME="$t/home" SMI_WIN=/nonexistent FAKE_FREE="$1" FAKE_GPU_OTHERS="$2" FAKE_LOG="$t/run.log" GPU_WAIT_TRIES=4
    cd "$t/repo" && timeout 60 bash bin/llama-up.sh ) >"$t/out" 2>&1
  echo $?
}

echo "another AI model on the card"
s=$(date +%s); rc=$(up 900 "other-agent-llama"); el=$(( $(date +%s) - s ))
[ "$rc" != 0 ] && ok "refused (exit $rc)" || bad "it started anyway"
last=$(sed 's/\x1b\[[0-9;]*m//g' "$t/out" | grep -v '^\s*$' | tail -n1)
case "$last" in *"Not enough graphics memory"*"another AI model"*"other-agent-llama"*) ok "last line names it: ${last:0:110}...";; *) bad "last line: $last";; esac
grep -q "other-agent-llama" "$t/state/gpu-busy" 2>/dev/null && ok "warning saved for the chat and console (gpu-busy)" || bad "no gpu-busy file"
grep -q "local-agent-searxng" "$t/state/gpu-busy" 2>/dev/null && bad "named a container that does not use the card" || ok "only GPU containers named"
[ ! -f "$t/run.log" ] && ok "no model container started" || bad "docker run was called"
[ "$el" -lt 30 ] && ok "gave up quickly (${el}s)" || bad "took ${el}s"

echo "card full, nothing else in Docker (a game or another program)"
rc=$(up 900 "")
[ "$rc" != 0 ] && ok "refused" || bad "it started anyway"
grep -q "A game, another AI program or the display" "$t/state/gpu-busy" && ok "says a game or another program" || bad "gpu-busy: $(cat "$t/state/gpu-busy" 2>/dev/null)"

echo "enough memory"
rc=$(up 15000 "other-agent-llama")
grep -q "free VRAM before launch: 15000 MiB" "$t/out" && ok "passes the check" || bad "check output: $(tail -n3 "$t/out")"
[ -f "$t/run.log" ] && ok "goes on to start the model" || bad "did not start the model"
[ ! -f "$t/state/gpu-busy" ] && ok "old warning cleared" || bad "gpu-busy left behind"

echo "FORCE=1 overrides"
rm -f "$t/run.log"
( export HOME="$t/home" SMI_WIN=/nonexistent FAKE_FREE=900 FAKE_GPU_OTHERS=x FAKE_LOG="$t/run.log" GPU_WAIT_TRIES=4 FORCE=1
  cd "$t/repo" && timeout 60 bash bin/llama-up.sh ) >"$t/out" 2>&1
[ -f "$t/run.log" ] && ok "FORCE=1 launches anyway" || bad "FORCE=1 did not launch"

echo "what the chat and console show"
printf 'Not enough graphics memory: test\n' > "$t/state/gpu-busy"
m=$(cd "$t/repo/services" && STATE_DIR="$t/state" python3 -c "import ready_proxy; print(ready_proxy.gpu_busy())" 2>&1)
[ "$m" = "Not enough graphics memory: test" ] && ok "readiness gate reads the warning" || bad "gate: $m"
rm -f "$t/state/gpu-busy"
m=$(cd "$t/repo/services" && STATE_DIR="$t/state" python3 -c "import ready_proxy; print(repr(ready_proxy.gpu_busy()))" 2>&1)
[ "$m" = "''" ] && ok "no warning when the file is gone" || bad "gate without file: $m"

echo "gpu-busy self-test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
