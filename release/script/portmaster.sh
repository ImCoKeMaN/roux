#!/bin/sh

set -e

ROUX_HOME=$(CDPATH='' cd "$(dirname "$0")/../.." && pwd)
ROUX="$ROUX_HOME/roux"

printf 'Checking for a newer PortMaster release than recipes/application/portmaster.roux pins\n'
"$ROUX" updates portmaster

if BUMP_OUTPUT=$("$ROUX" bump portmaster 2>&1); then
	printf '%s\n' "$BUMP_OUTPUT"
	printf '\nBuilding the updated PortMaster recipe\n'
	"$ROUX" build portmaster
	printf '\nPortMaster is updated in the recipe; the next image build ships it.\n'
else
	case "$BUMP_OUTPUT" in
		*"No update is known"*) printf '\nPortMaster is already at the latest release.\n' ;;
		*) printf '%s\n' "$BUMP_OUTPUT" >&2; exit 1 ;;
	esac
fi
