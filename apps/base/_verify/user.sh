# verify-system: check the running system after a switch. Exit 1 on errors; with --strict, also
# on warnings. VERIFY_DATA and VERIFY_ROOT_PART are set by apps/base/verify.nix.
# --audit lists every preserve/ephemeral entry with the file defining it and this boot's evidence.
strict=false
quick=false
audit=false
json=false
for arg in "$@"; do
	case $arg in
	--strict) strict=true ;;
	--quick) quick=true ;;
	--audit) audit=true ;;
	--json) json=true ;;
	-h | --help)
		echo "usage: verify-system [--strict] [--quick] | verify-system --audit [--json]"
		exit 0
		;;
	*)
		echo "unknown argument: $arg" >&2
		exit 2
		;;
	esac
done

as_root() {
	if [ "$(id -u)" -eq 0 ]; then "$@"; else run0 --no-ask-password "$@"; fi
}

if $audit; then
	raw=$(as_root "$VERIFY_ROOT_PART" --audit)
	result=$(jq '
    . as $all
    | [.[] | select(.kind == "backup" or .kind == "nobackup") | .path] as $kept
    | map(. as $e | .flags = (
        (if .kind == "ephemeral" then
           [$kept[] | select(. as $d | ($e.path | rtrimstr("/")) == $d or ($e.path | startswith($d + "/")))
            | "inside preserved \(.), so never lost"]
           + (if .writes == 0 then ["no writes this boot: wrong path, or the app has not run"] else [] end)
         else [] end)
        + (if .kind == "backup" or .kind == "nobackup" then
             (if .exists | not then ["missing at \(.location)"] else [] end)
             + (if (.mounted | not) and .how == "bindmount" then ["not mounted"] else [] end)
             + [$kept[] | select(. as $d | $e.path | startswith($d + "/")) | "nested in \(.)"]
           else [] end)
        + (if .kind == "claimed" and (.exists | not) then ["missing"] else [] end)
        + [$all[] | select(.path == $e.path and .file != $e.file) | "also \(.kind) in \(.file)"]))
    ' <<<"$raw")
	if $json; then
		printf '%s\n' "$result"
		exit 0
	fi
	{
		printf 'KIND\tPATH\tDEFINED IN\tTHIS BOOT\tFLAGS\n'
		jq -r --arg home "$HOME" '
      sort_by(.kind, .path)[]
      | [.kind, (.path | if startswith($home + "/") then "~" + ltrimstr($home) else . end), .file,
         (if .kind == "ephemeral" then "\(.writes) file\(if .writes == 1 then "" else "s" end) written"
          else "\(.size // "-")\(if .mounted then ", mounted" else "" end)" end),
         (if (.flags | length) > 0 then "! " + (.flags | join("; ")) else "" end)]
      | @tsv' <<<"$result"
	} | column -t -s $'\t'
	echo
	jq -r '"\(length) entries, \(map(select(.flags | length > 0)) | length) flagged"' <<<"$result"
	exit 0
fi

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

# --- Reachability -----------------------------------------------------------------------------
if failures=$("$VERIFY_HEALTH" now); then
	echo "✓ Reachable: default route, gateway answers, DNS servers configured, display manager up"
else
	errors=$((errors + 1))
	echo "✗ Not reachable / usable:"
	printf '%s\n' "$failures" | sed 's/^/    /'
fi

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
# --quick skips this: the zfs diff behind it costs ~10 s of CPU and grows with uptime.
if $quick; then
	out="__counts 0 0"
	echo "- Skipped preservation drift (--quick; run dradis verify for it)"
elif [ "$(id -u)" -eq 0 ]; then
	out=$("$VERIFY_ROOT_PART")
else
	out=$(run0 --no-ask-password "$VERIFY_ROOT_PART" 2>&1) || true
fi
counts=$(printf '%s\n' "$out" | sed -n 's/^__counts //p')
if [ -n "$counts" ]; then
	# grep exits 1 when nothing is left to print (always with --quick); not a failure
	printf '%s\n' "$out" | grep -v '^__counts ' || true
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
