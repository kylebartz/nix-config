# verify-system: check the running system after a switch. Exit 1 on errors; with --strict, also
# on warnings. VERIFY_DATA and VERIFY_ROOT_PART are set by apps/base/verify.nix.
strict=false
for arg in "$@"; do
	case $arg in
	--strict) strict=true ;;
	-h | --help)
		echo "usage: verify-system [--strict]"
		exit 0
		;;
	*)
		echo "unknown argument: $arg" >&2
		exit 2
		;;
	esac
done

warnings=0
errors=0
# lstat: when the current generation was activated
since=$(stat -c %Y /run/current-system)
echo "Checking $(readlink /run/current-system) (activated $(date -d "@$since" '+%F %T'))"

# --- Units ------------------------------------------------------------------------------------
for scope in system user; do
	failed=$(systemctl "--$scope" --failed --no-legend --plain | awk '{print $1}')
	if [ -n "$failed" ]; then
		errors=$((errors + 1))
		echo "✗ Failed $scope units:"
		for unit in $failed; do
			echo "    $unit"
			journalctl "--$scope" -u "$unit" -n 5 --no-pager -o cat 2>/dev/null | sed 's/^/        /'
		done
	else
		echo "✓ No failed $scope units"
	fi
done

# --- Journal errors since activation ----------------------------------------------------------
ignore=$(jq -c '.journalIgnore' "$VERIFY_DATA")
for scope in system user; do
	found=$(journalctl "--$scope" -p err --since "@$since" -o json --no-pager 2>/dev/null |
		jq -rs --argjson ignore "$ignore" '
      map(
        {unit: (._SYSTEMD_USER_UNIT // ._SYSTEMD_UNIT // .SYSLOG_IDENTIFIER // "?"),
         msg: (.MESSAGE | if type == "array" then implode else tostring end)}
        | select(.msg as $m | $ignore | all(. as $re | $m | test($re) | not)))
      | group_by(.unit)
      | map("\(length)\t\(.[0].unit)\t\(.[-1].msg | .[0:160])")
      | .[]')
	if [ -n "$found" ]; then
		warnings=$((warnings + 1))
		echo "! $scope journal errors since activation (count, unit, latest message):"
		printf '%s\n' "$found" | sort -rn | awk -F'\t' '{printf "    %4d  %s: %s\n", $1, $2, $3}'
	else
		echo "✓ No $scope journal errors since activation"
	fi
done

# --- Coredumps since activation ---------------------------------------------------------------
dumps=$( (coredumpctl list --since "@$since" --json=short --no-pager 2>/dev/null || true) |
	jq -r '.[].exe | split("/") | last' | sort | uniq -c)
if [ -n "$dumps" ]; then
	warnings=$((warnings + 1))
	echo "! Coredumps since activation (see coredumpctl):"
	printf '%s\n' "$dumps" | sed 's/^ */    /'
else
	echo "✓ No coredumps since activation"
fi

# --- Preservation (needs root) ----------------------------------------------------------------
if [ "$(id -u)" -eq 0 ]; then
	out=$("$VERIFY_ROOT_PART")
else
	out=$(run0 --no-ask-password "$VERIFY_ROOT_PART" 2>&1) || true
fi
counts=$(printf '%s\n' "$out" | sed -n 's/^__counts //p')
if [ -n "$counts" ]; then
	printf '%s\n' "$out" | grep -v '^__counts '
	read -r w e <<<"$counts"
	warnings=$((warnings + w))
	errors=$((errors + e))
else
	warnings=$((warnings + 1))
	echo "! Skipped preservation checks (could not run as root):"
	printf '%s\n' "$out" | sed 's/^/    /'
fi

echo
echo "$errors error(s), $warnings warning(s)"
if [ "$errors" -gt 0 ] || { $strict && [ "$warnings" -gt 0 ]; }; then
	exit 1
fi
