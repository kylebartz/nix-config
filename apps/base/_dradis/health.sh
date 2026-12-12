# dradis-health: is this machine still reachable and usable?
#   snapshot          print the current state as JSON
#   check <snapshot>  compare now against a snapshot: everything healthy then must be healthy now
#   now               absolute checks (verify, boot gate): default route, gateway answers, DNS
#                     servers configured, enabled display manager running
# Exit 0 when healthy; failures are printed one per line. Deliberately offline-safe: no lookups of
# internet names, so an ISP outage doesn't look like a broken system.

# Units whose loss cuts access to the machine. Only the ones active at snapshot time are required.
watched_units=(
	NetworkManager.service
	systemd-networkd.service
	systemd-resolved.service
	display-manager.service
	sshd.service
	tailscaled.service
)
# Extra units to watch, e.g. to exercise the rollback path in a test
read -ra extra <<<"${DRADIS_HEALTH_EXTRA_UNITS-}"
watched_units+=("${extra[@]}")

state() {
	local ifaces gw gwok=false dns units sessions
	# interfaces that are up with a global (non link-local) address, minus loopback
	ifaces=$(ip -j addr show up | jq -c '[.[] | select(.ifname != "lo")
    | select(any(.addr_info[]; .scope == "global")) | .ifname] | sort')
	gw=$(ip -j -4 route show default | jq -r '.[0].gateway // empty')
	if [ -n "$gw" ] && ping -c 1 -W 2 "$gw" >/dev/null 2>&1; then gwok=true; fi
	if command -v resolvectl >/dev/null && systemctl -q is-active systemd-resolved.service; then
		dns=$(resolvectl dns 2>/dev/null | grep -c ':.*[0-9a-f]' || true)
	else
		dns=$(grep -c '^nameserver' /etc/resolv.conf 2>/dev/null || true)
	fi
	units=$(for u in "${watched_units[@]}"; do systemctl -q is-active "$u" && echo "$u"; done | jq -R . | jq -sc .)
	sessions=$(loginctl list-sessions -j 2>/dev/null | jq '[.[] | select(.class == "user" and .seat != null)] | length' || echo 0)
	jq -nc --argjson ifaces "$ifaces" --arg gw "$gw" --argjson gwok "$gwok" --argjson dns "${dns:-0}" \
		--argjson units "$units" --argjson sessions "${sessions:-0}" \
		'{$ifaces, gateway: $gw, $gwok, $dns, $units, $sessions}'
}

case ${1-} in
snapshot)
	state
	;;
check)
	before=$(cat "$2")
	now=$(state)
	failures=$(jq -rn --argjson b "$before" --argjson n "$now" '
    ($b.ifaces - $n.ifaces | map("interface \(.) lost its address")[]),
    (if $b.gateway != "" and $n.gateway == "" then "default route is gone" else empty end),
    (if $b.gwok and ($n.gwok | not) then "gateway \($b.gateway) no longer answers" else empty end),
    (if $b.dns > 0 and $n.dns == 0 then "no DNS servers configured" else empty end),
    ($b.units - $n.units | map("\(.) is no longer running")[]),
    (if $n.sessions < $b.sessions then "an active seat session ended" else empty end)')
	failures=$(sed '/^$/d' <<<"$failures")
	if [ -n "$failures" ]; then
		printf '%s\n' "$failures"
		exit 1
	fi
	;;
now)
	now=$(state)
	failures=""
	gw=$(jq -r .gateway <<<"$now")
	if [ -z "$gw" ]; then
		failures+="no default route"$'\n'
	elif [ "$(jq .gwok <<<"$now")" != true ]; then
		failures+="gateway $gw does not answer"$'\n'
	fi
	[ "$(jq .dns <<<"$now")" -gt 0 ] || failures+="no DNS servers configured"$'\n'
	if systemctl -q is-enabled display-manager.service 2>/dev/null &&
		! systemctl -q is-active display-manager.service; then
		failures+="display-manager.service is not running"$'\n'
	fi
	if [ -n "$failures" ]; then
		printf '%s' "$failures"
		exit 1
	fi
	;;
*)
	echo "usage: dradis-health snapshot | check <snapshot-file> | now" >&2
	exit 2
	;;
esac
