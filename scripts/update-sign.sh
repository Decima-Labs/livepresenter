#!/bin/bash
set -euo pipefail
usage="usage: scripts/update-sign.sh new <key> | pubkey <key> | sign <key> <file> <version> | pack <key> <LivePresenter.app> <version> <url> <out> | channels <version> <beta.json's version> <stable.json's version>: makes, reads and signs with the Ed25519 key that signs LivePresenter's updates, in minisign's format, which the app checks before it installs one. new writes a key readable only by you at <key>; pubkey prints the public key as tauri.conf.json's plugins.updater.pubkey wants it; sign prints <file>'s signature, with <version> signed into it so a feed can't pass an older release off as a newer one, as an update feed wants it; pack writes the app as <out>/LivePresenter-<version>.app.tar.gz, signed, and prints the update feed that offers it from <url>/LivePresenter-<version>.app.tar.gz, as stable.json and beta.json hold it; channels prints the feeds a release of <version> moves, given the versions they offer now (\"\" for none), and refuses a release that would take a feed back to an older version. The private key never leaves <key>"
openssl="${LIVEPRESENTER_OPENSSL:-/opt/homebrew/opt/openssl@3/bin/openssl}"
fail() { echo "update-sign: $*" >&2; exit 1; }
[ -x "$openssl" ] || fail "no OpenSSL 3 at $openssl; brew install openssl@3, or set LIVEPRESENTER_OPENSSL"
[ "$#" -ge 2 ] || { echo "$usage" >&2; exit 2; }
command="$1" key="$2"

b64() { "$openssl" base64 -A; }
# The raw 32-byte public key
public() { "$openssl" pkey -in "$key" -pubout -outform DER | tail -c 32; }
# minisign names a key by 8 bytes; these come from the key itself, so nothing else needs keeping
key_id() { public | "$openssl" dgst -sha256 -binary | head -c 8; }
checked_key() {
  [ -f "$key" ] && [ ! -L "$key" ] || fail "$key isn't a key file"
  [ "$(stat -f %Su:%Lp "$key")" = "$(id -un):600" ] || fail "$key must be yours and readable by you alone: chmod 600 it"
}

case "$command" in
  new)
    [ "$#" -eq 2 ] || { echo "$usage" >&2; exit 2; }
    [ ! -e "$key" ] || fail "$key already exists; a new key would strand every app that trusts the old one"
    (umask 077 && "$openssl" genpkey -algorithm ed25519 -out "$key")
    checked_key
    ;;
  pubkey)
    [ "$#" -eq 2 ] || { echo "$usage" >&2; exit 2; }
    checked_key
    line="$({ printf 'Ed'; key_id; public; } | b64)"
    printf 'untrusted comment: LivePresenter updates\n%s\n' "$line" | b64
    echo
    ;;
  sign)
    [ "$#" -eq 4 ] || { echo "$usage" >&2; exit 2; }
    file="$3" version="$4"
    checked_key
    [ -f "$file" ] || fail "no file at $file"
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/update-sign.XXXXXX")"
    trap 'rm -rf "${scratch:?}"' EXIT
    # minisign's prehashed form: the key signs the file's BLAKE2b-512, then that signature and
    # the trusted comment together, which is what makes the version inside it trustworthy
    "$openssl" dgst -blake2b512 -binary "$file" > "$scratch/hash"
    "$openssl" pkeyutl -sign -inkey "$key" -rawin -in "$scratch/hash" -out "$scratch/signature"
    comment="timestamp:$(date +%s)	file:$(basename "$file")	version:$version"
    { cat "$scratch/signature"; printf '%s' "$comment"; } > "$scratch/global-input"
    "$openssl" pkeyutl -sign -inkey "$key" -rawin -in "$scratch/global-input" -out "$scratch/global"
    first="$({ printf 'ED'; key_id; cat "$scratch/signature"; } | b64)"
    printf 'untrusted comment: LivePresenter %s\n%s\ntrusted comment: %s\n%s\n' "$version" "$first" "$comment" "$(b64 < "$scratch/global")" | b64
    echo
    ;;
  pack)
    [ "$#" -eq 6 ] || { echo "$usage" >&2; exit 2; }
    app="$3" version="$4" url="$5" out="$6"
    checked_key
    [ "$(basename "$app")" = LivePresenter.app ] && [ -d "$app" ] || fail "no LivePresenter.app at $app"
    inside="$(/usr/libexec/PlistBuddy -c 'Print :LivePresenterVersion' "$app/Contents/Info.plist" 2>/dev/null)"
    [ "$inside" = "$version" ] || fail "$app says it is ${inside:-no version}, not $version"
    archive="$out/LivePresenter-$version.app.tar.gz"
    # No AppleDouble files: the app would unpack them as stray files that break its signature
    COPYFILE_DISABLE=1 /usr/bin/tar -czf "$archive" -C "$(dirname "$app")" LivePresenter.app
    signature="$("$0" sign "$key" "$archive" "$version")"
    python3 -I -c 'import json, sys, time
version, url, signature = sys.argv[1:]
print(json.dumps({"version": version, "notes": f"LivePresenter {version}",
                  "pub_date": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                  "platforms": {"darwin-aarch64": {"signature": signature, "url": url}}}, indent=2))' \
      "$version" "$url/LivePresenter-$version.app.tar.gz" "$signature"
    ;;
  channels)
    [ "$#" -eq 4 ] || { echo "$usage" >&2; exit 2; }
    version="$2" beta_now="$3" stable_now="$4"
    # later <a> <b>: whether <a> is a later release than <b>; a stable release is later than its betas
    later() {
      local status=0
      python3 -I -c 'import re, sys
def key(version):
    m = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:-beta\.(\d+))?", version)
    if not m:
        print(f"update-sign: {version} is no version", file=sys.stderr)
        sys.exit(2)
    *numbers, beta = m.groups()
    return (*map(int, numbers), float("inf") if beta is None else int(beta))
sys.exit(0 if key(sys.argv[1]) > key(sys.argv[2]) else 1)' "$1" "$2" || status=$?
      [ "$status" -le 1 ] || exit 2
      return "$status"
    }
    # An app never takes an older version, so a feed moved back strands every app newer than it
    if [[ "$version" == *-beta.* ]]; then
      [ -z "$beta_now" ] || later "$version" "$beta_now" || fail "beta.json already offers $beta_now, so no beta would take $version; release a version after $beta_now"
      echo beta
    else
      [ -z "$stable_now" ] || later "$version" "$stable_now" || fail "stable.json already offers $stable_now; release a version after it"
      if [ -z "$beta_now" ] || later "$version" "$beta_now"; then echo beta stable; else echo stable; fi
    fi
    ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
