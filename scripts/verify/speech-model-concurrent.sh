#!/bin/bash
# Proves: Runs scripts/speech-model.sh twice at once on an empty cache, the way two singer loops started together do,
# with a curl that is slow to finish and a different model than the real one. Both runs succeed and print the model's
# path, the model in the cache is the one that was pinned, and no half-fetched file is left beside it.
# Paths: ^scripts/speech-model\.sh$
set -uo pipefail
usage="usage: scripts/verify/speech-model-concurrent.sh: runs scripts/speech-model.sh twice at once on a scratch home with a slow stand-in for curl, and proves both runs end with the pinned model in place and nothing half-fetched beside it"
[ "$#" -eq 0 ] || { echo "$usage" >&2; exit 2; }
root="$(git rev-parse --show-toplevel)" || exit 2
source "$root/scripts/verify/setup_step.sh"

evidence="$root/evidence/speech-model-concurrent/$(date +%Y%m%d-%H%M%S)-$$"
setup mkdir -p "$evidence"
setup_into scratch mktemp -d "${TMPDIR:-/tmp}/speech-model-concurrent.XXXXXX"
log="$evidence/steps.log"
failures=0

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" | tee -a "$log" >&2; }
ok() { note "ok   $*"; }
fail() { note "FAIL $*"; failures=$((failures + 1)); }
cleanup() { rm -rf "${scratch:?}"; }
trap cleanup EXIT

repo="$scratch/repo"
tools="$scratch/tools"
fetches="$scratch/fetches"
setup mkdir -p "$repo/crates/engine/src" "$repo/scripts" "$tools" "$fetches" "$scratch/home"
setup cp "$root/scripts/speech-model.sh" "$repo/scripts/speech-model.sh"
sha="$(printf 'first halfsecond half' | shasum -a 256 | cut -d' ' -f1)"
setup_to "$repo/crates/engine/src/speech.rs" printf 'pub const MODEL_FILE: &str = "stand-in.bin";\npub const MODEL_SHA256: &str = "%s";\n' "$sha"
setup git -C "$repo" init -q
# The first curl to ask finishes after a second, the second after three, each having written half of the file at once
setup_to "$tools/curl" printf '#!/bin/sh\nwhile [ "$#" -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done\nmkdir "%s/first" 2>/dev/null && wait=1 || wait=3\nprintf "first half" > "$out"\nsleep "$wait"\nprintf "second half" >> "$out"\nprintf "%%s %%s\n" "$(dirname "$out")" "$(ls -i "$out" | cut -d" " -f1)" >> "%s/written"\n' "$fetches" "$fetches"
setup chmod 755 "$tools/curl"

cache="$scratch/home/Library/Caches/livepresenter/speech"
run() { (cd "$repo" && HOME="$scratch/home" PATH="$tools:$PATH" bash scripts/speech-model.sh > "$evidence/run-$1.out" 2> "$evidence/run-$1.err"; echo $? > "$evidence/run-$1.code") & }
run a
run b
wait
[ "$(cat "$evidence/run-a.code")" = 0 ] && [ "$(cat "$evidence/run-b.code")" = 0 ] \
  && ok "both runs finished fetching at once" || fail "the runs ended with $(cat "$evidence/run-a.code") and $(cat "$evidence/run-b.code"): $(tail -n 2 "$evidence/run-a.err" "$evidence/run-b.err")"
[ "$(cat "$evidence/run-a.out")" = "$cache/stand-in.bin" ] && [ "$(cat "$evidence/run-b.out")" = "$cache/stand-in.bin" ] \
  && ok "both print the model's path" || fail "the runs printed $(cat "$evidence/run-a.out") and $(cat "$evidence/run-b.out")"
[ "$(shasum -a 256 "$cache/stand-in.bin" 2>/dev/null | cut -d' ' -f1)" = "$sha" ] && [ "$(ls "$cache" | wc -l | tr -d ' ')" = 1 ] \
  && ok "the model in the cache is the pinned one and nothing half-fetched is beside it" || fail "the cache holds $(ls "$cache" | tr '\n' ' ')"
mode="$(stat -f '%Lp' "$cache/stand-in.bin" 2>/dev/null)"
[ "$(uname)" = Darwin ] || mode="$(stat -c '%a' "$cache/stand-in.bin" 2>/dev/null)"
[ "$mode" = 644 ] && ok "the cached model is readable by everyone, mode 644" || fail "the cached model's mode is ${mode:-missing}, not 644"
inode="$(ls -i "$cache/stand-in.bin" 2>/dev/null | cut -d' ' -f1)"
written="$(sort -u "$fetches/written" 2>/dev/null | tr '\n' ';')"
[ -n "$inode" ] && grep -qxF "$cache $inode" "$fetches/written" && ok "the cached model is the file curl wrote, in the cache folder, moved into place rather than copied" \
  || fail "curl wrote ${written:-nothing}, and the cached model is $cache inode ${inode:-missing}"

# A fetch whose bytes are wrong, and one where curl fails: each exits non-zero and leaves the cache empty.
for bad in wrong fails; do
  rm -rf "$cache" "$fetches"
  setup mkdir -p "$fetches"
  if [ "$bad" = wrong ]; then
    setup_to "$tools/curl" printf '#!/bin/sh\nwhile [ "$#" -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done\nprintf "not the model" > "$out"\n'
  else
    setup_to "$tools/curl" printf '#!/bin/sh\nwhile [ "$#" -gt 0 ]; do [ "$1" = -o ] && out="$2"; shift; done\nprintf "first half" > "$out"\nexit 22\n'
  fi
  setup chmod 755 "$tools/curl"
  (cd "$repo" && HOME="$scratch/home" PATH="$tools:$PATH" bash scripts/speech-model.sh > "$evidence/bad-$bad.out" 2> "$evidence/bad-$bad.err")
  code=$?
  left="$(ls -A "$cache" 2>/dev/null | tr '\n' ' ')"
  [ "$code" != 0 ] && [ -z "$left" ] \
    && ok "a fetch that $bad exits $code and leaves the cache empty" \
    || fail "a fetch that $bad: exit $code, cache holds ${left:-nothing}; $(tail -n 2 "$evidence/bad-$bad.err")"
done

if [ "$failures" -eq 0 ]; then
  note "speech-model-concurrent: passed; evidence in ${evidence#"$root"/}"
else
  note "speech-model-concurrent: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
