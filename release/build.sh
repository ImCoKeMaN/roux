#!/bin/sh
set -eu

BUILDER_ROOT=$(CDPATH='' cd "$(dirname "$0")" && pwd)
SCRIPT_ROOT=$BUILDER_ROOT/script

for BUILDER_MODULE in config.sh common.sh action.sh menu.sh; do
	[ -r "$SCRIPT_ROOT/$BUILDER_MODULE" ] || {
		printf "Missing builder module: %s\n" "$SCRIPT_ROOT/$BUILDER_MODULE" >&2
		exit 1
	}
	# shellcheck source=/dev/null
	. "$SCRIPT_ROOT/$BUILDER_MODULE"
done

case "${1:-menu}" in
	menu)
		UI_HOLD
		trap 'UI_RELEASE' EXIT
		trap 'exit 130' INT TERM
		ENSURE_SETUP
		CHECK_PREREQUISITES
		BUILDER_MENU
		;;
	help|-h|--help)
		BUILDER_USAGE
		;;
	list)
		LIST_ACTIONS
		;;
	run)
		shift
		[ "$#" -gt 0 ] || {
			BUILDER_USAGE >&2
			exit 1
		}
		ENSURE_SETUP
		CHECK_PREREQUISITES
		RUN_ACTION "$@"
		;;
	bulk)
		shift
		[ "$#" -ge 1 ] || {
			printf 'Usage: %s bulk gofile|mega [--reuse-rootfs] [DEVICE...]\n' "$0" >&2
			exit 1
		}
		ENSURE_SETUP
		CHECK_PREREQUISITES
		RUN_ACTION bulk "$@"
		;;
	*)
		printf "Unknown builder command: %s\n\n" "$1" >&2
		BUILDER_USAGE >&2
		exit 1
		;;
esac
