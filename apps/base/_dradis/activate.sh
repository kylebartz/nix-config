# dradis-activate <switch|test|boot> <toplevel>: runs as root in a transient systemd unit started
# by `dradis switch`, so it finishes even if the caller's session or network dies.
#
# switch/test: snapshot health, activate the new generation without making it the boot default,
# and require health to hold (two passing checks, 5 s apart, within ~45 s). Pass: switch also makes
# it the boot default. Fail: re-activate the generation that was running before.
# boot: only make it the boot default (applies at next reboot).
mode=$1
new=$2
old=$(readlink -f /run/current-system)
snapshot=$(mktemp)
trap 'rm -f "$snapshot"' EXIT

make_default() {
	nix-env --profile /nix/var/nix/profiles/system --set "$new"
	"$new/bin/switch-to-configuration" boot
}

if [ "$mode" = boot ]; then
	make_default
	echo "dradis: $new is the boot default; it activates at the next reboot"
	exit 0
fi

dradis-health snapshot >"$snapshot"
echo "dradis: activating (rollback armed; previous: $old)"
activation=0
"$new/bin/switch-to-configuration" test || activation=$?

healthy=0
failures=""
for _ in $(seq 1 9); do
	sleep 5
	if failures=$(dradis-health check "$snapshot"); then
		healthy=$((healthy + 1))
		[ "$healthy" -ge 2 ] && break
	else
		healthy=0
	fi
done

if [ "$healthy" -lt 2 ]; then
	echo "dradis: health check failed after activation:"
	printf '  %s\n' "$failures"
	echo "dradis: rolling back to $old"
	"$old/bin/switch-to-configuration" test || true
	if failures=$(dradis-health check "$snapshot"); then
		echo "dradis: rolled back; health restored"
	else
		echo "dradis: rolled back, but health is still failing:"
		printf '  %s\n' "$failures"
	fi
	exit 3
fi
echo "dradis: health checks passed"

if [ "$mode" = switch ]; then
	make_default
fi
# a non-zero activation (e.g. a unit failed to start) is reported, not rolled back: the machine
# is reachable, and `dradis verify` shows what failed
exit "$activation"
