# One memory folder per repository, shared by every AI coding agent. Claude Code keeps its
# native auto memory (it loads MEMORY.md itself): its per-project memory folder is turned into a
# link into the shared root. Other harnesses (Codex) get MEMORY.md from a session-start hook.

root="${AGENT_MEMORY_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/agent-memory}"
# claude_config_dir is set by agent-memory.nix to the Claude Code config directory
claude_projects="${CLAUDE_CONFIG_DIR:-$claude_config_dir}/projects"

usage() {
	cat <<'USAGE'
Usage: agent-memory <command> [dir]

  dir [dir]          print the shared memory folder for the repository containing dir
  link [dir]         point Claude Code's memory folder for that repository at the shared one,
                     moving any memories already there
  hook claude|codex  session-start hook: reads the hook's JSON on stdin; codex also prints
                     MEMORY.md as context
USAGE
}

# Project key, derived as Claude Code does: the main worktree of the git repository (so
# worktrees share it), else the directory itself, with every non-alphanumeric made a dash
key() {
	local dir=$1 common
	if common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) &&
		[[ $(basename "$common") == .git ]]; then
		dir=$(dirname "$common")
	fi
	printf '%s' "$dir" | sed 's/[^A-Za-z0-9]/-/g'
}

link() {
	local k shared claude entry
	k=$(key "$1")
	shared="$root/$k"
	claude="$claude_projects/$k/memory"
	mkdir -p "$shared"

	if [[ -L $claude ]]; then
		[[ $(readlink "$claude") == "$shared" ]] && return 0
		echo "agent-memory: $claude links elsewhere ($(readlink "$claude")), left alone" >&2
		return 0
	fi
	if [[ -d $claude ]]; then
		for entry in "$claude"/* "$claude"/.[!.]*; do
			[[ -e $entry ]] || continue
			if [[ -e $shared/$(basename "$entry") ]]; then
				echo "agent-memory: $(basename "$entry") is in both $claude and $shared; merge by hand" >&2
				return 0
			fi
		done
		for entry in "$claude"/* "$claude"/.[!.]*; do
			[[ -e $entry ]] && mv "$entry" "$shared/"
		done
		rmdir "$claude"
	fi
	mkdir -p "$(dirname "$claude")"
	ln -sfn "$shared" "$claude"
}

# Context for harnesses without native memory: where the folder is, how to write to it, and
# the index, capped like Claude Code's (200 lines, 25 KB)
context() {
	local dir=$1 shared index
	shared="$root/$(key "$dir")"
	index="$shared/MEMORY.md"
	cat <<CONTEXT
# Memory

You have a persistent file-based memory at \`$shared/\`, shared with the other AI coding agents
on this machine (Claude Code reads and writes the same files). Each memory is one Markdown file
holding one fact, with frontmatter:

\`\`\`markdown
---
name: <short-kebab-case-slug>
description: <one-line summary, used to decide relevance during recall>
metadata:
  type: user | feedback | project | reference
---

<the fact; for feedback/project, follow with **Why:** and **How to apply:** lines. Link related memories with [[their-name]].>
\`\`\`

\`user\`: who the user is and how they like to work. \`feedback\`: guidance on how you should work,
corrections and confirmed approaches, with the why. \`project\`: ongoing work, goals or
constraints that the code and git history don't show; write dates as absolute dates.
\`reference\`: pointers to external resources.

After writing a file, add a one-line pointer to \`MEMORY.md\` (\`- [Title](file.md) — hook\`), the
index loaded at the start of every session: one line per memory, never memory content. Update an
existing memory rather than adding a duplicate, and delete ones that turn out to be wrong. Don't
save what the repository already records, what only matters to this conversation, or secrets.
Memories describe what was true when written: verify files, commands and flags they name before
relying on them. Read a memory file when its index line looks relevant.
CONTEXT
	if [[ -s $index ]]; then
		printf '\n## Contents of %s\n\n' "$index"
		head -n 200 "$index" | head -c 25000
	else
		printf '\nMEMORY.md does not exist yet: this repository has no memories.\n'
	fi
}

hook_dir() {
	local input dir=""
	if [[ ! -t 0 ]]; then
		input=$(cat)
		dir=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null || true)
	fi
	printf '%s' "${dir:-$PWD}"
}

case "${1-}" in
dir) printf '%s\n' "$root/$(key "${2:-$PWD}")" ;;
link) link "${2:-$PWD}" ;;
hook)
	dir=$(hook_dir)
	case "${2-}" in
	# never fail the session: a hook error must not get in the way of starting the agent
	claude) link "$dir" || true ;;
	codex)
		link "$dir" || true
		context "$dir"
		;;
	*)
		usage >&2
		exit 2
		;;
	esac
	;;
-h | --help | help) usage ;;
*)
	usage >&2
	exit 2
	;;
esac
