# Privileged half of verify-system (run through run0). Prints findings and ends with a
# `__counts <warnings> <errors>` line that the user half parses. With --audit, prints the audit
# entries as JSON with on-disk evidence added instead.
# VERIFY_DATA: JSON with preserved paths, ephemeral paths, audit entries and the rollback snapshot.

# Re-invoked in a private mount namespace: a non-recursive bind of / shows what the preservation
# mounts cover. Prints the preserved dir of each hidden file that differs from (or is missing in)
# the copy the mount now shows, so data already copied into the preserve root isn't reported.
if [ "${1-}" = --compare-hidden ]; then
	under=$(mktemp -d)
	mount --bind -o ro / "$under"
	while IFS=$'\t' read -r dir path; do
		cmp -s "$under$path" "$path" || printf '%s\n' "$dir"
	done <"$2"
	umount "$under"
	rmdir "$under"
	exit 0
fi

# Paths in the preserve roots that no preserve entry (or verify.claimed) accounts for: left over
# from removed entries. Sets the `orphans` array. Shared with `dradis prune`, which may delete
# only these.
find_orphans() {
	shopt -s nullglob dotglob
	declare -A claimed ancestor
	orphans=()
	walk() {
		local child
		for child in "$1"/*; do
			if [ -n "${claimed[$child]-}" ]; then
				continue
			elif [ -n "${ancestor[$child]-}" ] && [ -d "$child" ] && [ ! -L "$child" ]; then
				walk "$child"
			else
				orphans+=("$child")
			fi
		done
	}
	for root in $(jq -r '.preserved | keys[]' "$VERIFY_DATA"); do
		[ -d "$root" ] || continue
		claimed=()
		ancestor=()
		# On-disk paths: preserved entries under this root, plus paths used directly (verify.claimed)
		while IFS= read -r path; do
			claimed["$path"]=1
			parent=$path
			while parent=${parent%/*} && [ "${#parent}" -gt "${#root}" ]; do ancestor["$parent"]=1; done
		done < <(jq -r --arg r "$root" '
      (.preserved[$r] | .directories[], .files[] | $r + .),
      (.claimed[] | select(startswith($r + "/")))' "$VERIFY_DATA")
		walk "$root"
	done
	shopt -u nullglob dotglob
}

# One orphan per line, for `dradis prune`.
if [ "${1-}" = --orphans ]; then
	find_orphans
	if [ ${#orphans[@]} -gt 0 ]; then printf '%s\n' "${orphans[@]}"; fi
	exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Regular files created or modified on the root dataset since boot, one path per line.
# zfs diff escapes spaces etc. as \0ooo.
snapshot=$(jq -r '.rollbackSnapshot // empty' "$VERIFY_DATA")
: >"$tmp/writes"
if [ -n "$snapshot" ]; then
	zfs diff -FH "$snapshot" | gawk -F'\t' '
    function decode(s,   out) {
      out = ""
      while (match(s, /\\0[0-7][0-7][0-7]/)) {
        out = out substr(s, 1, RSTART - 1) sprintf("%c", strtonum(substr(s, RSTART + 1, 4)))
        s = substr(s, RSTART + 5)
      }
      return out s
    }
    $2 == "F" && $3 ~ /^\// { print decode($3) }' >"$tmp/writes"
fi

# --- Audit: evidence for every preserve/ephemeral entry --------------------------------------
if [ "${1-}" = --audit ]; then
	jq -c '.audit[]' "$VERIFY_DATA" | while IFS= read -r entry; do
		kind=$(jq -r .kind <<<"$entry")
		path=$(jq -r .path <<<"$entry")
		location=$(jq -r '.location // .path' <<<"$entry")
		writes=$(gawk -v p="$path" '
      ((substr(p, length(p)) == "/") ? (index($0, p) == 1) : ($0 == p || index($0, p "/") == 1)) { n++ }
      END { print n + 0 }' "$tmp/writes")
		exists=false size=null mounted=false
		if [ -e "$location" ]; then
			exists=true
			size=$(du -sh "$location" 2>/dev/null | cut -f1 | jq -R .)
		fi
		if [ "$kind" != ephemeral ] && findmnt -rn --mountpoint "$path" >/dev/null 2>&1; then
			mounted=true
		fi
		jq -c --argjson writes "$writes" --argjson exists "$exists" --argjson size "$size" \
			--argjson mounted "$mounted" '. + {$writes, $exists, $size, $mounted}' <<<"$entry"
	done | jq -s .
	exit 0
fi

warnings=0
errors=0
jq -r '.preserved[].directories[]' "$VERIFY_DATA" >"$tmp/dirs"
jq -r '.preserved[].files[]' "$VERIFY_DATA" >"$tmp/files"
jq -r '.ephemeral[]' "$VERIFY_DATA" >"$tmp/ephemeral"

# --- Writes on the rolled-back root dataset -------------------------------------------------
if [ -n "$snapshot" ]; then
	gawk -v dirsf="$tmp/dirs" -v filesf="$tmp/files" -v ephf="$tmp/ephemeral" \
		-v hiddenf="$tmp/hidden" -v driftf="$tmp/drift" '
    # Where a fix would go: an app directory, not the whole of ~/.config or /var/lib.
    function group(p,   n, a, depth, i, out) {
      n = split(p, a, "/")
      if (p ~ /^\/home\/[^\/]+\/\.(local\/(share|state))\//) depth = 6
      else if (p ~ /^\/home\/[^\/]+\/\.config\//) depth = 5
      else if (p ~ /^\/(home\/[^\/]+|var\/lib|root\/\.local\/(share|state))\//) depth = (p ~ /^\/root/) ? 5 : 4
      else depth = 3
      if (depth > n) depth = n
      out = ""
      for (i = 2; i <= depth; i++) out = out "/" a[i]
      return out
    }
    BEGIN {
      while ((getline l < dirsf) > 0) dirs[l] = 1
      while ((getline l < filesf) > 0) files[l] = 1
      while ((getline l < ephf) > 0) eph[l] = 1
    }
    {
      p = $0
      if (p in files) next # mountpoint of a preserved file
      for (d in dirs) if (index(p, d "/") == 1) { print d "\t" p > hiddenf; next }
      if (p in eph) next
      for (e in eph) if (e ~ /\/$/ && index(p, e) == 1) next
      drift[group(p)]++
    }
    END {
      for (g in drift) printf "%6d  %s\n", drift[g], g > driftf
    }' "$tmp/writes"

	if [ -s "$tmp/hidden" ]; then
		unshare --mount --propagation private "$0" --compare-hidden "$tmp/hidden" |
			sort | uniq -c | sed -E 's/^ *([0-9]+) /\1\t/' |
			awk -F'\t' '{printf "%6d  %s\n", $1, $2}' >"$tmp/shadowed"
	fi

	if [ -s "$tmp/shadowed" ]; then
		warnings=$((warnings + 1))
		echo "! Files hidden under preservation mounts (written to the root dataset before the mount"
		echo "  existed, e.g. a preserve entry added while the app was running; lost on reboot and the"
		echo "  app now sees the persisted copy instead):"
		sort -rn "$tmp/shadowed" | sed 's/^/    /'
		echo "  Inspect with: run0 mount --bind -o ro / /mnt && ls -A /mnt<path>"
	fi
	if [ -s "$tmp/drift" ]; then
		warnings=$((warnings + 1))
		echo "! Unpreserved writes (lost on reboot). Preserve them, or add an ephemeral entry:"
		sort -rn "$tmp/drift" | sed 's/^/    /'
	fi
	if [ ! -s "$tmp/shadowed" ] && [ ! -s "$tmp/drift" ]; then
		echo "✓ No unpreserved writes on the root dataset"
	fi
fi

# --- Orphans in the preserve roots ----------------------------------------------------------
find_orphans
if [ ${#orphans[@]} -gt 0 ]; then
	warnings=$((warnings + 1))
	echo "! Not claimed by any preserve entry (left over from removed entries? \`dradis prune\` lists"
	echo "  and deletes them, or re-add the entry):"
	du -sh "${orphans[@]}" 2>/dev/null | sed 's/^/    /'
elif [ -n "$(jq -r '.preserved | keys[]' "$VERIFY_DATA")" ]; then
	echo "✓ Everything in the preserve roots is claimed"
fi

echo "__counts $warnings $errors"
