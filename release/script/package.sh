#!/bin/sh
set -eu

REPO_ROOT=${MUOS_REPO_ROOT:?MUOS_REPO_ROOT is required}
DEVICE_ROOT=$REPO_ROOT/internal/device
KEY_ROOT=${MUOS_RELEASE_KEYS:-$REPO_ROOT/signing}
SIGNING_KEY=${MUOS_SIGNING_KEY:-$KEY_ROOT/andromeda-ed25519-private.pem}
PUBLIC_KEY=${MUOS_PUBLIC_KEY:-$KEY_ROOT/andromeda-ed25519-public.pem}

[ -f "$SIGNING_KEY" ] || { printf 'Signing key missing: %s\n' "$SIGNING_KEY" >&2; exit 1; }
[ -f "$PUBLIC_KEY" ] || { printf 'Public key missing: %s\n' "$PUBLIC_KEY" >&2; exit 1; }

for PACKAGE in "$DEVICE_ROOT"/*/package; do
	[ -d "$PACKAGE" ] || continue
	DEVICE=$(basename "$(dirname "$PACKAGE")")
	TEMPORARY=$PACKAGE/SHA256SUMS.tmp

	(
		cd "$PACKAGE"
		find . -type f ! -name 'SHA256SUMS*' -print |
			sed 's#^\./##' |
			LC_ALL=C sort |
			while IFS= read -r FILE; do
				sha256sum "$FILE"
			done
	) >"$TEMPORARY"

	mv "$TEMPORARY" "$PACKAGE/SHA256SUMS"
	openssl pkeyutl -sign -rawin -inkey "$SIGNING_KEY" \
		-in "$PACKAGE/SHA256SUMS" -out "$PACKAGE/SHA256SUMS.sig"
	chmod 0755 "$PACKAGE/SHA256SUMS"
	chmod 0755 "$PACKAGE/SHA256SUMS.sig"

	(
		cd "$PACKAGE"
		sha256sum -c SHA256SUMS >/dev/null
	)
	openssl pkeyutl -verify -rawin -pubin -inkey "$PUBLIC_KEY" \
		-in "$PACKAGE/SHA256SUMS" -sigfile "$PACKAGE/SHA256SUMS.sig" >/dev/null

	printf 'Updated %s\n' "$DEVICE"
done
