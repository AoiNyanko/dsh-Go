#!/usr/bin/env bash
# The AOSP testkey is public. It must never sign the regular application ID.
set -euo pipefail
input=$1
output=$2
badging=$(aapt dump badging "$input")
grep -q "^package: name='io\.aoinyanko\.dshapp\.test' " <<< "$badging"
grep -q '^application-debuggable' <<< "$badging"

work=$(mktemp -d)
trap 'rm -f "$work/testkey.pk8" "$work/testkey.x509.pem"; rmdir "$work"' EXIT
base=https://android.googlesource.com/platform/build/+/refs/tags/android-15.0.0_r1/target/product/security
for file in testkey.pk8 testkey.x509.pem; do
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 3 "$base/$file?format=TEXT" | base64 -d > "$work/$file"
done
(
  cd "$work"
  sha256sum --check <<'HASHES'
495675d32e89a149d5abe191f4e9c0e218b9068714e9b53a7c91e164a0741a23  testkey.pk8
a4384ba815b9499a5ce349b4e33c1755278873fe2eac150a068823f526e6dbde  testkey.x509.pem
HASHES
)
apksigner sign --key "$work/testkey.pk8" --cert "$work/testkey.x509.pem" \
  --v1-signing-enabled false --v2-signing-enabled true \
  --v3-signing-enabled true --v4-signing-enabled true --out "$output" "$input"
