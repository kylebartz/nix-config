# Root side of `dradis prune`: deletes leftovers in the preserve roots, i.e. only paths that
# `verify-system-root --orphans` reports (no preserve entry claims them). Before deleting, it
# snapshots each affected dataset as <dataset>@dradis-prune-<time>, recording the deleted paths in
# the snapshot's dradis:pruned property, so `--undo` can copy them back. The snapshots expire
# after PRUNE_KEEP_DAYS (dradis-prune-expire.timer).
#
#   prune.sh --list               size<TAB>path of every leftover
#   prune.sh --delete [path...]   snapshot, then delete the given leftovers (default: all)
#   prune.sh --snapshots          the prune snapshots and what each one deleted
#   prune.sh --undo path...       restore paths from the newest prune snapshot holding them
#   prune.sh --expire             destroy prune snapshots older than PRUNE_KEEP_DAYS
# VERIFY_ROOT_PART and PRUNE_KEEP_DAYS are set by apps/base/verify.nix.

prefix=dradis-prune-

mapfile -t orphans < <("$VERIFY_ROOT_PART" --orphans)

is_orphan() {
	local o
	for o in "${orphans[@]}"; do [ "$o" = "$1" ] && return 0; done
	return 1
}

# Every prune snapshot, oldest first: name<TAB>creation (epoch)<TAB>pruned paths (comma-separated)
snapshots() {
	zfs list -H -p -t snapshot -o name,creation,dradis:pruned -s creation |
		awk -F'\t' -v p="@$prefix" 'index($1, p)'
}

case "${1-}" in
--list)
	for o in "${orphans[@]}"; do du -sh "$o" 2>/dev/null; done
	;;

--delete)
	shift
	if [ $# -eq 0 ]; then
		targets=("${orphans[@]}")
	else
		targets=()
		for p in "$@"; do
			p=${p%/}
			if ! is_orphan "$p"; then
				echo "dradis: not a leftover in a preserve root (see \`dradis prune\`): $p" >&2
				exit 1
			fi
			targets+=("$p")
		done
	fi
	if [ ${#targets[@]} -eq 0 ]; then
		echo "Nothing to prune: everything in the preserve roots is claimed"
		exit 0
	fi
	for p in "${targets[@]}"; do
		case $p in *,*)
			echo "dradis: can't record a path containing a comma: $p" >&2
			exit 1
			;;
		esac
	done

	# Group by dataset; one snapshot per dataset, before anything is deleted.
	declare -A paths
	for p in "${targets[@]}"; do
		ds=$(zfs list -H -o name "$p")
		paths[$ds]+="${paths[$ds]:+,}$p"
	done
	stamp=$(date +%Y%m%d-%H%M%S)
	for ds in "${!paths[@]}"; do
		zfs snapshot -o "dradis:pruned=${paths[$ds]}" "$ds@$prefix$stamp"
		echo "Snapshot $ds@$prefix$stamp (undo: dradis prune --undo <path>)"
	done
	for p in "${targets[@]}"; do
		size=$(du -sh "$p" 2>/dev/null | cut -f1)
		rm -rf -- "$p"
		printf '  deleted %6s  %s\n' "$size" "$p"
	done
	;;

--snapshots)
	keep=$((PRUNE_KEEP_DAYS * 86400))
	found=false
	while IFS=$'\t' read -r name creation pruned; do
		found=true
		expires=$(date -d "@$((creation + keep))" +%F)
		echo "$name  (expires $expires)"
		tr ',' '\n' <<<"$pruned" | sed 's/^/    /'
	done < <(snapshots)
	$found || echo "No prune snapshots"
	;;

--undo)
	shift
	if [ $# -eq 0 ]; then
		echo "usage: dradis prune --undo <path>... (see dradis prune --snapshots)" >&2
		exit 2
	fi
	for p in "$@"; do
		p=${p%/}
		# newest snapshot that recorded this path
		snap=$(snapshots | awk -F'\t' -v p="$p" '
      { n = split($3, a, ","); for (i = 1; i <= n; i++) if (a[i] == p) s = $1 }
      END { print s }')
		if [ -z "$snap" ]; then
			echo "dradis: no prune snapshot holds $p" >&2
			exit 1
		fi
		if [ -e "$p" ] || [ -L "$p" ]; then
			echo "dradis: $p exists again; not overwriting it" >&2
			exit 1
		fi
		ds=${snap%@*}
		mnt=$(zfs get -H -o value mountpoint "$ds")
		if [ "$mnt" = legacy ] || [ "$mnt" = none ]; then
			mnt=$(findmnt -n -o TARGET -S "$ds" | head -n1)
		fi
		src="$mnt/.zfs/snapshot/${snap#*@}${p#"$mnt"}"
		mkdir -p "$(dirname "$p")"
		cp -a -- "$src" "$p"
		echo "Restored $p from $snap"
	done
	;;

--expire)
	now=$(date +%s)
	keep=$((PRUNE_KEEP_DAYS * 86400))
	while IFS=$'\t' read -r name creation _; do
		if [ $((now - creation)) -gt "$keep" ]; then
			zfs destroy "$name"
			echo "Destroyed expired $name"
		fi
	done < <(snapshots)
	;;

*)
	echo "usage: prune.sh --list | --delete [path...] | --snapshots | --undo path... | --expire" >&2
	exit 2
	;;
esac
