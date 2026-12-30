#!/bin/bash
# Proves: Runs scripts/speech-model.sh twice at once on an empty cache, the way two singer loops started together do,
# with a curl that is slow to finish and a different model than the real one. Both runs succeed and print the model's
# path, the model in the cache is the one that was pinned, and no half-fetched file is left beside it.
# Owns: ^scripts/speech-model\.sh$
# Paths: ^scripts/verify/speech-model-concurrent\.sh$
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
# The model is only ever visible in the cache after a rename, so the mode it has when the rename runs is the mode anyone can see it at.
setup_to "$tools/mv" printf '#!/bin/sh\nif [ "$(uname)" = Darwin ]; then mode="$(stat -f %%Lp "$1")"; else mode="$(stat -c %%a "$1")"; fi\necho "$mode" >> "%s/mv-modes"\nexec /bin/mv "$@"\n' "$fetches"
setup chmod 755 "$tools/mv"

cache="$scratch/home/Library/Caches/livepresenter/speech"
run() { (cd "$repo" && HOME="$scratch/home" PATH="$tools:$PATH" bash scripts/speech-model.sh > "$evidence/run-$1.out" 2> "$evidence/run-$1.err"; echo $? > "$evidence/run-$1.code") & }
setup mkdir -p "$cache"
setup_to "$cache/stand-in.bin.part" printf "half of a fetch the old script left"
run a
run b
wait
[ "$(cat "$evidence/run-a.code")" = 0 ] && [ "$(cat "$evidence/run-b.code")" = 0 ] \
  && ok "both runs finished fetching at once" || fail "the runs ended with $(cat "$evidence/run-a.code") and $(cat "$evidence/run-b.code"): $(tail -n 2 "$evidence/run-a.err" "$evidence/run-b.err")"
[ "$(cat "$evidence/run-a.out")" = "$cache/stand-in.bin" ] && [ "$(cat "$evidence/run-b.out")" = "$cache/stand-in.bin" ] \
  && ok "both print the model's path" || fail "the runs printed $(cat "$evidence/run-a.out") and $(cat "$evidence/run-b.out")"
[ "$(shasum -a 256 "$cache/stand-in.bin" 2>/dev/null | cut -d' ' -f1)" = "$sha" ] && [ "$(ls "$cache" | wc -l | tr -d ' ')" = 1 ] \
  && ok "the model in the cache is the pinned one and nothing half-fetched is beside it" || fail "the cache holds $(ls "$cache" | tr '\n' ' ')"
[ ! -e "$cache/stand-in.bin.part" ] \
  && ok "the .part the old script left in the cache is gone" || fail "the stale $cache/stand-in.bin.part is still there"
[ "$(wc -l < "$fetches/mv-modes" 2>/dev/null | tr -d ' ')" = 2 ] && ! grep -qvx 644 "$fetches/mv-modes" \
  && ok "each run's model was already mode 644 when it was renamed into the cache, so it is never visible at 600" \
  || fail "the modes the model had at its rename: $(tr '\n' ' ' < "$fetches/mv-modes" 2>/dev/null), want 644 twice"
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

# A model already cached and valid, beside a .part the old script left: no fetch, the model untouched, the .part gone.
rm -rf "$cache" "$fetches"
setup mkdir -p "$cache" "$fetches"
setup_to "$tools/curl" printf '#!/bin/sh\necho fetched >> "%s/fetched"\nexit 22\n' "$fetches"
setup chmod 755 "$tools/curl"
setup_to "$cache/stand-in.bin" printf 'first halfsecond half'
setup_to "$cache/stand-in.bin.part" printf "half of a fetch the old script left"
(cd "$repo" && HOME="$scratch/home" PATH="$tools:$PATH" bash scripts/speech-model.sh > "$evidence/cached.out" 2> "$evidence/cached.err")
code=$?
[ "$code" = 0 ] && [ "$(cat "$evidence/cached.out")" = "$cache/stand-in.bin" ] && [ ! -e "$fetches/fetched" ] \
  && [ "$(shasum -a 256 "$cache/stand-in.bin" | cut -d' ' -f1)" = "$sha" ] && [ ! -e "$cache/stand-in.bin.part" ] \
  && ok "a valid cached model is used without a fetch, and the stale .part beside it is removed" \
  || fail "a valid cached model with a stale .part: exit $code, cache holds $(ls -A "$cache" | tr '\n' ' '), $(cat "$fetches/fetched" 2> /dev/null)"

if [ "$failures" -eq 0 ]; then
  note "speech-model-concurrent: passed; evidence in ${evidence#"$root"/}"
else
  note "speech-model-concurrent: $failures step(s) failed; evidence in ${evidence#"$root"/}"
  exit 1
fi
