#!/usr/bin/env bash
# Writes and signs release.json for a release the public repo's CI has already built and published.
#
#   tools/release.sh <tag> <private-key.pem> [dist-dir]
#
# <tag> is vX.Y.Z. The two launcher zips (nexus-ascension-launcher-<tag>-win-x64.zip and -linux-x64.zip) come from
# the GitHub release, or from <dist-dir> when one is given. The script writes release.json (version, size and
# SHA-256 of each zip), signs it (ECDSA P-256 / SHA-256, DER: what the launcher verifies), checks the signature
# against the public key embedded in the launcher, and prints the command that uploads the two files. It never
# runs that command, never prints or copies the key, and does not build anything.
set -euo pipefail

tag=${1:?usage: release.sh <vX.Y.Z> <private-key.pem> [dist-dir]}
key=${2:?usage: release.sh <vX.Y.Z> <private-key.pem> [dist-dir]}
dist=${3:-}
repo=LynxAU/nexus-ascension-launcher
here=$(cd "$(dirname "$0")/.." && pwd)

[[ $tag =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]] || { echo "tag must look like v0.8.2" >&2; exit 2; }
version=${BASH_REMATCH[1]}
[[ -r $key ]] || { echo "can't read the key file" >&2; exit 2; }
command -v openssl >/dev/null || { echo "openssl is required" >&2; exit 2; }

out=$here/out/release-$version
mkdir -p "$out"
rm -f "$out/release.json" "$out/release.json.sig"

# the zips, only to hash them: they are not copied into the release by this script
work=$(mktemp -d "$out/.dl.XXXXXX")
trap 'rm -rf "$work"' EXIT
names=()
for rid in win-x64 linux-x64; do
  name=nexus-ascension-launcher-$tag-$rid.zip
  names+=("$name")
  if [[ -n $dist ]]; then
    cp "$dist/$name" "$work/$name"
  else
    gh release download "$tag" -R "$repo" -p "$name" -D "$work"
  fi
done

notes=${RELEASE_NOTES:-}
if [[ -z $notes && -z $dist ]]; then
  notes=$(gh release view "$tag" -R "$repo" --json body -q .body | head -c 400 | tr '\n\r"\\' '    ' || true)
fi
notes=${notes//\"/}; notes=${notes//\\/}; notes=${notes//$'\n'/ }

{
  printf '{"v":1,"version":"%s","published":"%s","notes":"%s","assets":[' "$version" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$notes"
  sep=
  for i in 0 1; do
    rid=$([[ $i == 0 ]] && echo win-x64 || echo linux-x64)
    f=$work/${names[$i]}
    printf '%s{"rid":"%s","name":"%s","size":%s,"sha256":"%s"}' "$sep" "$rid" "${names[$i]}" "$(stat -c %s "$f")" "$(sha256sum "$f" | cut -d' ' -f1)"
    sep=,
  done
  printf ']}'
} > "$out/release.json"

openssl dgst -sha256 -sign "$key" -out "$out/release.json.sig" "$out/release.json"

# verify with the public key the launcher embeds (UpdateTrust.PublicKeyPem)
pub=$work/pub.pem
sed -n '/BEGIN PUBLIC KEY/,/END PUBLIC KEY/p' "$here/src/NexusAscension.Launcher.Core/Updater/UpdateTrust.cs" | sed 's/^ *//' > "$pub"
openssl dgst -sha256 -verify "$pub" -signature "$out/release.json.sig" "$out/release.json" >/dev/null \
  || { echo "the signature does not verify against the launcher's embedded public key (wrong key file?)" >&2; rm -f "$out/release.json.sig"; exit 1; }

echo "wrote and verified: $out/release.json  $out/release.json.sig"
echo
echo "To publish (not run):"
echo "  gh release upload $tag $out/release.json $out/release.json.sig -R $repo"
