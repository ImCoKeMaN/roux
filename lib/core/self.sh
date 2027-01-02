# Roux keeps itself current: when launched by hand with a network route, it fetches its own repository, moves
# forward to the newer commits if it can, and starts again on them. ROUX_SELF_UPDATE=no turns this off.

# Every Roux run holds a shared lock on output/.running for as long as it and the Roux it runs are alive, so an
# update only happens when nothing else is running from this checkout.
ROUX_SELF_UPDATE_CHECK() {
	mkdir -p "$ROUX_OUT_ROOT"
	# Started again after an update: the lock is already open, and only needs to let other runs in.
	if [ -n "${ROUX_SELF_CHECKED:-}" ]; then
		[ -z "${ROUX_UPDATED:-}" ] || ROUX_REPOS_UPDATE "$@" || :
		flock -s 8 2>/dev/null || :
		return 0
	fi
	exec 8>>"$ROUX_OUT_ROOT/.running"
	ROUX_SELF_CHECKED=1
	export ROUX_SELF_CHECKED
	if flock -n -x 8; then
		ROUX_SELF_UPDATE "$@" || :
		ROUX_REPOS_UPDATE "$@" || :
	elif [ "$ROUX_SELF_UPDATE" = yes ]; then
		ROUX_LOG "Another Roux is running from this checkout, so this one skips the update check"
	fi
	flock -s 8
}

ROUX_SELF_UPDATE() {
	[ "$ROUX_SELF_UPDATE" = yes ] || return 0
	[ "$ROUX_UPSTREAM" = 1 ] || return 0
	[ -d "$ROUX_ROOT/.git" ] && command -v git >/dev/null 2>&1 || return 0
	ROUX_SELF_GIT() {
		GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=${GIT_SSH_COMMAND:-ssh -o BatchMode=yes} git -C "$ROUX_ROOT" "$@"
	}
	ROUX_SELF_GIT rev-parse --verify --quiet '@{u}' >/dev/null || return 0
	ROUX_SU_STAMP=$ROUX_OUT_ROOT/.self-update-fetched
	if [ -z "$(find "$ROUX_SU_STAMP" -mmin "-${ROUX_SELF_UPDATE_MINUTES:-60}" 2>/dev/null)" ]; then
		ROUX_SELF_ONLINE || return 0
		if ! timeout 20 env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}" \
			git -C "$ROUX_ROOT" fetch --quiet 2>/dev/null; then
			ROUX_LOG "Could not reach the Roux repository, so Roux carries on without checking for an update"
			return 0
		fi
		: >"$ROUX_SU_STAMP"
	fi
	ROUX_SU_BEHIND=$(ROUX_SELF_GIT rev-list --count 'HEAD..@{u}')
	[ "$ROUX_SU_BEHIND" -gt 0 ] || return 0
	ROUX_SU_OLD=$(ROUX_SELF_GIT rev-parse --short HEAD)
	ROUX_SU_NEW=$(ROUX_SELF_GIT rev-parse --short '@{u}')
	if [ "$(ROUX_SELF_GIT rev-list --count '@{u}..HEAD')" -gt 0 ]; then
		ROUX_WARN "A Roux update is available ($ROUX_SU_BEHIND new commits), but this checkout has its own commits too"
		ROUX_LOG "Carrying on with the current version; run git pull in $ROUX_ROOT to merge them"
		return 0
	fi
	if ! ROUX_SU_KEPT=$(python3 -I "$ROUX_ROOT/lib/core/carry.py" "$ROUX_ROOT" "$ROUX_ROOT/.state/updates" 2>&1); then
		ROUX_WARN "A Roux update is available ($ROUX_SU_BEHIND new commits), but it changes files you have changed too:"
		ROUX_SU_FILES=$(printf '%s\n' "$ROUX_SU_KEPT" | sed -n 's/^\t/    /p' | head -n 10)
		printf '%s\n' "${ROUX_SU_FILES:-$ROUX_SU_KEPT}"
		ROUX_LOG "Roux stays on this version and your changes are as they were. To update and keep them, run:
    git -C $ROUX_ROOT stash
    $ROUX_ROOT/roux
    git -C $ROUX_ROOT stash pop"
		return 0
	fi
	ROUX_SU_PLURAL=$([ "$ROUX_SU_BEHIND" -eq 1 ] && echo commit || echo commits)
	ROUX_SU_LIST=$(ROUX_SELF_GIT log --format='- %s' -n 8 "$ROUX_SU_OLD..HEAD")
	[ "$ROUX_SU_BEHIND" -le 8 ] || ROUX_SU_LIST="$ROUX_SU_LIST
- and $((ROUX_SU_BEHIND - 8)) more"
	ROUX_OK "Roux updated from $ROUX_SU_OLD to $ROUX_SU_NEW ($ROUX_SU_BEHIND new $ROUX_SU_PLURAL):"
	printf '%s\n' "$ROUX_SU_LIST"
	[ -z "$ROUX_SU_KEPT" ] || ROUX_LOG "$ROUX_SU_KEPT"
	ROUX_LOG "Starting Roux again on the new version"
	ROUX_UPDATED="Roux was updated from $ROUX_SU_OLD to $ROUX_SU_NEW, $ROUX_SU_BEHIND new $ROUX_SU_PLURAL:

$ROUX_SU_LIST

Packages whose recipes changed rebuild the next time they are needed.${ROUX_SU_KEPT:+

$ROUX_SU_KEPT}"
	export ROUX_UPDATED
	exec "$ROUX_ROOT/roux" ${ROUX_ARCH_GIVEN:+-a "$ROUX_ARCH_GIVEN"} ${ROUX_PLATFORM:+-p "$ROUX_PLATFORM"} "$@"
}

ROUX_REPOS_UPDATE() {
	[ "$ROUX_REPO_UPDATE" = yes ] || return 0
	[ "$ROUX_UPSTREAM" = 1 ] || return 0
	[ "${1:-}" != setup ] || return 0
	command -v git >/dev/null 2>&1 || return 0
	ROUX_RU_LIST=$ROUX_ROOT/config/repos.list
	[ -r "$ROUX_RU_LIST" ] || return 0
	ROUX_REPO_GIT() {
		GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND=${GIT_SSH_COMMAND:-ssh -o BatchMode=yes} git -C "$ROUX_REPO_ROOT/$ROUX_RU_NAME" "$@"
	}
	ROUX_RU_NAMES=
	ROUX_RU_MISSING=
	for ROUX_RU_NAME in $(sed -e 's/#.*//' -e 's/[[:space:]].*//' "$ROUX_RU_LIST"); do
		if [ ! -d "$ROUX_REPO_ROOT/$ROUX_RU_NAME/.git" ]; then
			ROUX_RU_MISSING="$ROUX_RU_MISSING $ROUX_RU_NAME"
		elif ROUX_REPO_GIT rev-parse --verify --quiet '@{u}' >/dev/null; then
			ROUX_RU_NAMES="$ROUX_RU_NAMES $ROUX_RU_NAME"
		else
			ROUX_WARN "$ROUX_RU_NAME in $ROUX_REPO_ROOT has no upstream branch, so it is not kept up to date"
		fi
	done
	[ -z "$ROUX_RU_MISSING" ] || ROUX_WARN "Missing from $ROUX_REPO_ROOT:$ROUX_RU_MISSING; ./roux setup fetches them"
	[ -n "$ROUX_RU_NAMES" ] || return 0
	ROUX_RU_STAMP=$ROUX_OUT_ROOT/.repos-update-fetched
	if [ -z "$(find "$ROUX_RU_STAMP" -mmin "-${ROUX_SELF_UPDATE_MINUTES:-60}" 2>/dev/null)" ]; then
		ROUX_SELF_ONLINE || return 0
		ROUX_RU_FAILED=
		ROUX_RU_PIDS=
		for ROUX_RU_NAME in $ROUX_RU_NAMES; do
			timeout 20 env GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes}" \
				git -C "$ROUX_REPO_ROOT/$ROUX_RU_NAME" fetch --quiet 2>/dev/null &
			ROUX_RU_PIDS="$ROUX_RU_PIDS $!"
		done
		for ROUX_RU_PID in $ROUX_RU_PIDS; do
			wait "$ROUX_RU_PID" || ROUX_RU_FAILED=1
		done
		[ -n "$ROUX_RU_FAILED" ] && ROUX_LOG "Could not reach every MustardOS repository, so some were not checked for updates" || : >"$ROUX_RU_STAMP"
	fi
	for ROUX_RU_NAME in $ROUX_RU_NAMES; do
		ROUX_RU_BEHIND=$(ROUX_REPO_GIT rev-list --count 'HEAD..@{u}' 2>/dev/null) || continue
		[ "$ROUX_RU_BEHIND" -gt 0 ] || continue
		ROUX_RU_OLD=$(ROUX_REPO_GIT rev-parse --short HEAD)
		if [ "$(ROUX_REPO_GIT rev-list --count '@{u}..HEAD')" -gt 0 ]; then
			ROUX_WARN "$ROUX_RU_NAME has $ROUX_RU_BEHIND new commits upstream and its own commits too, so it stays at $ROUX_RU_OLD"
		elif ! ROUX_RU_BLOCKED=$(python3 -I "$ROUX_ROOT/lib/core/repo.py" "$ROUX_REPO_ROOT/$ROUX_RU_NAME" "$ROUX_WORKSPACE/var/replaced"); then
			ROUX_WARN "$ROUX_RU_NAME has $ROUX_RU_BEHIND new commits, but they change files you have changed too, so it stays at $ROUX_RU_OLD:
$ROUX_RU_BLOCKED"
		elif ROUX_REPO_GIT merge --ff-only --quiet '@{u}' >/dev/null 2>&1; then
			ROUX_OK "Updated $ROUX_RU_NAME from $ROUX_RU_OLD to $(ROUX_REPO_GIT rev-parse --short HEAD) ($ROUX_RU_BEHIND new $([ "$ROUX_RU_BEHIND" -eq 1 ] && echo commit || echo commits))"
		else
			ROUX_WARN "$ROUX_RU_NAME could not move to its $ROUX_RU_BEHIND new commits, so it stays at $ROUX_RU_OLD"
		fi
	done
}

# A default route is enough to try; the fetch itself has a time limit.
ROUX_SELF_ONLINE() {
	awk 'NR > 1 && $2 == "00000000" { found = 1 } END { exit !found }' /proc/net/route 2>/dev/null && return 0
	grep -q '^00000000000000000000000000000000 00 ' /proc/net/ipv6_route 2>/dev/null
}
