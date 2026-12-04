# Roux keeps itself current: when launched by hand with a network route, it fetches its own repository, moves
# forward to the newer commits if it can, and starts again on them. ROUX_SELF_UPDATE=no turns this off.

# Every Roux run holds a shared lock on output/.running for as long as it and the Roux it runs are alive, so an
# update only happens when nothing else is running from this checkout.
ROUX_SELF_UPDATE_CHECK() {
	mkdir -p "$ROUX_OUT_ROOT"
	# Started again after an update: the lock is already open, and only needs to let other runs in.
	if [ -n "${ROUX_SELF_CHECKED:-}" ]; then
		flock -s 8 2>/dev/null || :
		return 0
	fi
	exec 8>>"$ROUX_OUT_ROOT/.running"
	ROUX_SELF_CHECKED=1
	export ROUX_SELF_CHECKED
	if flock -n -x 8; then
		ROUX_SELF_UPDATE "$@" || :
	elif [ "$ROUX_SELF_UPDATE" = yes ]; then
		ROUX_LOG "Another Roux is running from this checkout, so this one skips the update check"
	fi
	flock -s 8
}

ROUX_SELF_UPDATE() {
	[ "$ROUX_SELF_UPDATE" = yes ] || return 0
	[ "$ROUX_UPSTREAM" = 1 ] || return 0
	[ -d "$ROUX_ROOT/.git" ] && command -v git >/dev/null 2>&1 || return 0
	ROUX_SELF_ONLINE || return 0
	ROUX_SELF_GIT() {
		GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=${GIT_SSH_COMMAND:-ssh -o BatchMode=yes} git -C "$ROUX_ROOT" "$@"
	}
	ROUX_SELF_GIT rev-parse --verify --quiet '@{u}' >/dev/null || return 0
	if ! timeout 20 env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}" \
		git -C "$ROUX_ROOT" fetch --quiet 2>/dev/null; then
		ROUX_LOG "Could not reach the Roux repository, so Roux carries on without checking for an update"
		return 0
	fi
	ROUX_SU_BEHIND=$(ROUX_SELF_GIT rev-list --count 'HEAD..@{u}')
	[ "$ROUX_SU_BEHIND" -gt 0 ] || return 0
	ROUX_SU_OLD=$(ROUX_SELF_GIT rev-parse --short HEAD)
	ROUX_SU_NEW=$(ROUX_SELF_GIT rev-parse --short '@{u}')
	if [ "$(ROUX_SELF_GIT rev-list --count '@{u}..HEAD')" -gt 0 ]; then
		ROUX_LOG "A Roux update is available ($ROUX_SU_BEHIND new commits), but this checkout has its own commits too"
		ROUX_LOG "Carrying on with the current version; run git pull in $ROUX_ROOT to merge them"
		return 0
	fi
	if ! ROUX_SU_ERROR=$(ROUX_SELF_GIT merge --ff-only --quiet '@{u}' 2>&1); then
		ROUX_LOG "A Roux update is available ($ROUX_SU_BEHIND new commits), but local changes are in the way:"
		printf '%s\n' "$ROUX_SU_ERROR" | sed -n 's/^\t/    /p' | head -n 10
		ROUX_LOG "Carrying on with the current version; commit or put those changes aside, then start Roux again"
		return 0
	fi
	ROUX_SU_PLURAL=$([ "$ROUX_SU_BEHIND" -eq 1 ] && echo commit || echo commits)
	ROUX_SU_LIST=$(ROUX_SELF_GIT log --format='- %s' -n 8 "$ROUX_SU_OLD..HEAD")
	[ "$ROUX_SU_BEHIND" -le 8 ] || ROUX_SU_LIST="$ROUX_SU_LIST
- and $((ROUX_SU_BEHIND - 8)) more"
	printf '\033[1;32m✓\033[0m Roux updated from %s to %s (%s new %s):\n%s\n' \
		"$ROUX_SU_OLD" "$ROUX_SU_NEW" "$ROUX_SU_BEHIND" "$ROUX_SU_PLURAL" "$ROUX_SU_LIST"
	ROUX_LOG "Starting Roux again on the new version"
	ROUX_UPDATED="Roux was updated from $ROUX_SU_OLD to $ROUX_SU_NEW, $ROUX_SU_BEHIND new $ROUX_SU_PLURAL:

$ROUX_SU_LIST

Packages whose recipes changed rebuild the next time they are needed."
	export ROUX_UPDATED
	exec "$ROUX_ROOT/roux" ${ROUX_ARCH_GIVEN:+-a "$ROUX_ARCH_GIVEN"} ${ROUX_PLATFORM:+-p "$ROUX_PLATFORM"} "$@"
}

# A default route is enough to try; the fetch itself has a time limit.
ROUX_SELF_ONLINE() {
	awk 'NR > 1 && $2 == "00000000" { found = 1 } END { exit !found }' /proc/net/route 2>/dev/null && return 0
	grep -q '^00000000000000000000000000000000 00 ' /proc/net/ipv6_route 2>/dev/null
}
