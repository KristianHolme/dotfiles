#!/usr/bin/env bash
#
# Push the already-rendered local Omarchy theme to SSH hosts reachable through
# a live ControlMaster. Never opens a new 2FA session.
#
# Usage:
#   dotfiles-theme-sync-remote.sh              # all active hosts
#   dotfiles-theme-sync-remote.sh --host ALIAS

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-dotfiles.sh
source "$SCRIPT_DIR/lib-dotfiles.sh"
# shellcheck source=lib-hosts.sh
source "$SCRIPT_DIR/lib-hosts.sh"

usage() {
	cat <<EOF
Usage: $0 [--host ALIAS]

Rsync the local staged Omarchy theme (~/.local/state/omarchy/current/theme)
to active SSH hosts from hosts.toml (or one host), then apply terminal/tmux
hooks on the remote. Requires rsync on both sides; --delete removes stale
theme files (e.g. light.mode). No Omarchy install is required on the replica.

  --host ALIAS   Sync only this inventory alias

Active = host ControlMaster up, or its jump host's (ProxyJump) master up.
Never opens a new 2FA session.
Skips backgrounds/preview.png. Applies btop, tmux (status + pane OSC),
terminals, gum env, pi, claude, helix, opencode, and neovim when present.
EOF
}

HOST_FILTER=""

while [[ $# -gt 0 ]]; do
	case "$1" in
	-h | --help)
		usage
		exit 0
		;;
	--host)
		HOST_FILTER="${2:-}"
		[[ -n "$HOST_FILTER" ]] || {
			log_error "--host requires an alias"
			exit 1
		}
		shift 2
		;;
	*)
		log_error "Unknown argument: $1"
		usage
		exit 1
		;;
	esac
done

LOCAL_CURRENT="${HOME}/.local/state/omarchy/current"
LOCAL_THEME="${LOCAL_CURRENT}/theme"

resolve_local_theme() {
	local name path
	if command -v omarchy-theme-current >/dev/null 2>&1; then
		name="$(omarchy-theme-current 2>/dev/null || true)"
		if [[ -n "$name" && "$name" != "Unknown" ]]; then
			echo "$name"
			return 0
		fi
	fi
	path="${LOCAL_CURRENT}/theme.name"
	if [[ -f "$path" ]]; then
		cat "$path"
		return 0
	fi
	return 1
}

# A host is reachable without a 2FA prompt when it or its first jump host
# has a ControlMaster.
theme_sync_master_available() {
	local jump
	ssh -O check "$1" >/dev/null 2>&1 && return 0
	jump="$(ssh_jump_hosts "$1" | head -n1)"
	[[ -n $jump ]] && ssh -O check "$jump" >/dev/null 2>&1
}

# Print inventory hosts with a live ControlMaster (theirs or their jump
# host's), excluding the local host.
hosts_active_ssh() {
	local host local_host
	local_host="$(hosts_local_hostname)"
	while IFS= read -r host; do
		[[ -n "$host" ]] || continue
		if [[ "${host,,}" == "${local_host,,}" ]]; then
			continue
		fi
		if theme_sync_master_available "$host"; then
			echo "$host"
		fi
	done < <(hosts_all_machines)
}

# SSH options: never block on interactive MFA. A host or its jump must have a ControlMaster.
_SSH_SYNC_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o PreferredAuthentications=publickey -o RequestTTY=no)

push_theme_files() {
	local host="$1"
	local ssh_cmd="ssh ${_SSH_SYNC_OPTS[*]}"

	if ! command -v rsync >/dev/null 2>&1; then
		log_warning "rsync not available locally; cannot sync $host"
		return 1
	fi
	if ! ssh "${_SSH_SYNC_OPTS[@]}" "$host" "command -v rsync >/dev/null 2>&1"; then
		log_warning "rsync not available on $host"
		return 1
	fi

	# shellcheck disable=SC2029
	ssh "${_SSH_SYNC_OPTS[@]}" "$host" "mkdir -p .local/state/omarchy/current/theme" || return 1

	rsync -az --delete \
		--exclude backgrounds/ \
		--exclude preview.png \
		-e "$ssh_cmd" \
		"${LOCAL_THEME}/" \
		"${host}:.local/state/omarchy/current/theme/" || return 1
	if [[ -f ${LOCAL_CURRENT}/theme.name ]]; then
		rsync -az -e "$ssh_cmd" \
			"${LOCAL_CURRENT}/theme.name" \
			"${host}:.local/state/omarchy/current/theme.name" || return 1
	fi
}

# Apply theme on one remote host. Shared homes need the file push only once.
sync_host() {
	local host="$1"
	local theme="$2"
	local push_files="$3"

	if ! theme_sync_master_available "$host"; then
		log_warning "Skip $host: no ControlMaster (will not open a new SSH/2FA session)"
		return 1
	fi

	if [[ $push_files == 1 ]]; then
		log_info "Pushing theme '$theme' -> $host"
	else
		log_info "Applying theme '$theme' -> $host"
	fi

	if ! ssh "${_SSH_SYNC_OPTS[@]}" "$host" "true" >/dev/null 2>&1; then
		log_warning "Skip $host: SSH not available (BatchMode/auth/timeout)"
		return 1
	fi

	if [[ $push_files == 1 ]] && ! push_theme_files "$host"; then
		log_warning "Theme file push failed on $host"
		return 1
	fi

	# Apply hooks from this machine so the remote need not have updated dotfiles yet.
	if ! ssh "${_SSH_SYNC_OPTS[@]}" "$host" bash -s <<REMOTE
set -euo pipefail
$(cat "$SCRIPT_DIR/lib-theme-replica.sh")
apply_omarchy_theme_replica
REMOTE
	then
		log_warning "Theme apply failed on $host (see remote stderr above)"
		return 1
	fi

	log_success "Theme synced on $host"
	return 0
}

sync_group() {
	local group="$1" theme="$2" host failed=0 pushed=0
	shift 2
	local lock="${HOME}/.cache/dotfiles/remote-theme-sync-${group}.lock"
	exec 9>"$lock"
	flock 9
	for host in "$@"; do
		if ((pushed)); then
			sync_host "$host" "$theme" 0 || failed=1
		elif sync_host "$host" "$theme" 1; then
			pushed=1
		else
			failed=1
		fi
	done
	((pushed)) || return 1
	return "$failed"
}

main() {
	local theme_name
	mkdir -p "${HOME}/.cache/dotfiles"
	if [[ ! -d $LOCAL_THEME ]]; then
		log_error "No local staged theme at $LOCAL_THEME (run omarchy theme set first)"
		exit 1
	fi

	theme_name="$(resolve_local_theme || echo unknown)"

	local -a targets=()

	if [[ -n "$HOST_FILTER" ]]; then
		targets=("$HOST_FILTER")
	else
		mapfile -t targets < <(hosts_active_ssh)
		if [[ ${#targets[@]} -eq 0 ]]; then
			log_info "No active SSH hosts to sync (theme=$theme_name)"
			return 0
		fi
	fi

	local host group key pid failed=0
	local -a groups=() members=() pids=()
	local -A group_targets=()
	for host in "${targets[@]}"; do
		group="$(hosts_machine_group "$host")"
		key="${group:-$host}"
		if [[ ! -v group_targets["$key"] ]]; then
			groups+=("$key")
			group_targets["$key"]="$host"
		else
			group_targets["$key"]+=$'\n'"$host"
		fi
	done
	for key in "${groups[@]}"; do
		mapfile -t members <<<"${group_targets[$key]}"
		sync_group "$key" "$theme_name" "${members[@]}" &
		pids+=("$!")
	done
	for pid in "${pids[@]}"; do
		if ! wait "$pid"; then
			failed=1
		fi
	done
	return "$failed"
}

main "$@"
