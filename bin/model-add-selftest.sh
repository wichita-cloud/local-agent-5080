#!/usr/bin/env bash
# model-add-selftest.sh: checks `bin/model.sh add` (the Windows installer's "Custom" model) without a graphics card,
# on a scratch copy of the repo, so the real models/ and MODEL_DIR are never touched. Model files are sparse
# (they take no disk). NO_NET=1 skips the two checks that ask Hugging Face for a file's size.
#   bin/model-add-selftest.sh
set -u
src_repo="$(cd "$(dirname "$0")/.." && pwd)"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/repo" "$t/models" "$t/in"
cp -r "$src_repo/bin" "$src_repo/console" "$src_repo/models" "$src_repo/config" "$t/repo/"
rm -f "$t/repo/config/stack.env" "$t/repo/config/secrets.env"
sed "s|^MODEL_DIR=.*|MODEL_DIR=$t/models|" "$src_repo/config/stack.env.example" > "$t/repo/config/stack.env"
M="$t/repo/bin/model.sh"
export VRAM_MIB=16000
pass=0; fail=0
ok()  { echo "  ok    $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL  $1"; fail=$((fail + 1)); }
val() { sed -n "s/^$2=//p" "$t/repo/models/$1.env" | tr -d '"'; }
refuses() {   # refuses <label> <src>: add must fail and leave no new profile
  local before after
  before=$(ls "$t/repo/models" | wc -l)
  if "$M" add "$2" >"$t/out" 2>&1; then bad "$1: was accepted"; else
    after=$(ls "$t/repo/models" | wc -l)
    if [ "$before" = "$after" ]; then ok "$1: refused ($(grep -o 'FAIL.*' "$t/out" | cut -c7-90)...)"; else bad "$1: refused but left a profile"; fi
  fi
}

echo "local file"
truncate -s 200M "$t/in/Tiny-Model_Q4.gguf"
out=$("$M" add "$t/in/Tiny-Model_Q4.gguf" 2>&1)
n=$(printf '%s\n' "$out" | sed -n 's/^profile=//p')
[ "$n" = custom-tiny-model_q4 ] && ok "profile name $n" || bad "profile name: '$n' ($out)"
[ -f "$t/repo/models/$n.env" ] && ok "profile file written" || bad "no profile file"
[ "$(val "$n" MODEL_FILE)" = Tiny-Model_Q4.gguf ] && ok "MODEL_FILE" || bad "MODEL_FILE=$(val "$n" MODEL_FILE)"
[ "$(val "$n" MIN_BYTES)" = 209715200 ] && ok "MIN_BYTES is the file's exact size" || bad "MIN_BYTES=$(val "$n" MIN_BYTES)"
[ "$(val "$n" CTX)" = 32768 ] && ok "small file: 32k context" || bad "CTX=$(val "$n" CTX)"
[ "$(val "$n" MEASURED)" = no ] && ok "MEASURED=no" || bad "MEASURED=$(val "$n" MEASURED)"
[ -z "$(val "$n" MODEL_URL)" ] && ok "no download link" || bad "MODEL_URL=$(val "$n" MODEL_URL)"
grep -q '^MODEL_SHA256=' "$t/repo/models/$n.env" && bad "kept the base model's checksum" || ok "no inherited checksum"
[ "$(val "$n" MIN_FREE_MIB)" = 1700 ] && ok "MIN_FREE_MIB = file + 1.5 GB" || bad "MIN_FREE_MIB=$(val "$n" MIN_FREE_MIB)"
[ "$(stat -c%s "$t/models/Tiny-Model_Q4.gguf" 2>/dev/null)" = 209715200 ] && ok "file copied into MODEL_DIR" || bad "file not copied"
( . "$t/repo/bin/lib.sh"; load_profile "$n" >/dev/null 2>&1 && [ "$CTX" = 32768 ] && [ "$GPU_LAYERS" = 99 ] ) && ok "load_profile reads it" || bad "load_profile fails on it"
"$M" download "$n" >"$t/out" 2>&1 && grep -q 'ready' "$t/out" && ok "download: nothing to fetch, ready" || bad "download of a copied file: $(cat "$t/out")"
"$M" list 2>/dev/null | grep -q "$n .*present" && ok "list shows it present" || bad "list: $("$M" list 2>&1 | grep "$n")"
out=$("$M" add "$t/in/Tiny-Model_Q4.gguf" 2>&1)
printf '%s\n' "$out" | grep -q 'already exists; using it' && printf '%s\n' "$out" | grep -q "^profile=$n$" && ok "running it again reuses the profile (Setup resumed)" || bad "second run: $out"

echo "context from what is left on the card"
# made inside MODEL_DIR, so add finds them already there (a copy would first ask for file + 5 GB of free disk)
truncate -s 12000M "$t/models/Mid-Q4_K_M.gguf"
"$M" add "$t/models/Mid-Q4_K_M.gguf" >/dev/null 2>&1; [ "$(val custom-mid-q4_k_m CTX)" = 16384 ] && ok "12 GB file on 16 GB: 16k" || bad "12 GB: CTX=$(val custom-mid-q4_k_m CTX)"
[ "$(val custom-mid-q4_k_m MIN_FREE_MIB)" = 13500 ] && ok "MIN_FREE_MIB 13500" || bad "MIN_FREE_MIB=$(val custom-mid-q4_k_m MIN_FREE_MIB)"
truncate -s 13800M "$t/models/Near-IQ4_XS.gguf"
"$M" add "$t/models/Near-IQ4_XS.gguf" >/dev/null 2>&1; [ "$(val custom-near-iq4_xs CTX)" = 8192 ] && ok "13.5 GB file on 16 GB: 8k" || bad "13.5 GB: CTX=$(val custom-near-iq4_xs CTX)"
[ "$(val custom-near-iq4_xs MIN_FREE_MIB)" = 15300 ] && ok "MIN_FREE_MIB capped at the card minus 700 MB" || bad "MIN_FREE_MIB=$(val custom-near-iq4_xs MIN_FREE_MIB)"
rm -f "$t/models/"*.gguf

echo "refused"
truncate -s 15G "$t/in/Big-Q8_0.gguf";               refuses "too big for the card" "$t/in/Big-Q8_0.gguf"
truncate -s 1M "$t/in/small.gguf";                    refuses "under 100 MB" "$t/in/small.gguf"
truncate -s 200M "$t/in/Split-00001-of-00003.gguf";   refuses "one part of a split model" "$t/in/Split-00001-of-00003.gguf"
truncate -s 200M "$t/in/model.bin";                   refuses "not a .gguf" "$t/in/model.bin"
truncate -s 200M "$t/in/bad;name.gguf";               refuses "odd characters in the name" "$t/in/bad;name.gguf"
refuses "missing file" "$t/in/nothing.gguf"
refuses "not Hugging Face" "https://example.com/x/y/resolve/main/m.gguf"
refuses "Hugging Face page, not a file" "https://huggingface.co/Qwen/Qwen3-8B-GGUF"
[ -z "$(ls -A "$t/models")" ] && ok "nothing refused was copied" || bad "a refused file was copied"

if [ "${NO_NET:-0}" != 1 ]; then
  echo "Hugging Face links (asks for the size only, downloads nothing)"
  out=$("$M" add "https://huggingface.co/Qwen/Qwen3-8B-GGUF/blob/main/Qwen3-8B-Q4_K_M.gguf?download=true" 2>&1)
  n=$(printf '%s\n' "$out" | sed -n 's/^profile=//p')
  [ "$n" = custom-qwen3-8b-q4_k_m ] && ok "profile from a page (blob) link: $n" || bad "blob link: $out"
  [ "$(val "$n" MODEL_URL)" = "https://huggingface.co/Qwen/Qwen3-8B-GGUF/resolve/main/Qwen3-8B-Q4_K_M.gguf" ] && ok "link turned into the file (resolve) link" || bad "MODEL_URL=$(val "$n" MODEL_URL)"
  [ "$(val "$n" MIN_BYTES)" -gt 4000000000 ] 2>/dev/null && ok "MIN_BYTES from the server: $(val "$n" MIN_BYTES)" || bad "MIN_BYTES=$(val "$n" MIN_BYTES)"
  [ -z "$(ls -A "$t/models")" ] && ok "nothing downloaded by add" || bad "it downloaded something"
  refuses "a link that does not exist" "https://huggingface.co/Qwen/Qwen3-8B-GGUF/resolve/main/No-Such-File.gguf"
fi

echo "model.sh add self-test: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
