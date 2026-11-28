#!/usr/bin/env bash
#
# Apply an already-rendered Omarchy theme on a replica (no Omarchy install).
# Consumes ~/.local/state/omarchy/current/theme/{colors.toml,neovim.lua,...}.
# Sourced by remote theme sync; safe to run locally too.

if [[ -n "${LIB_THEME_REPLICA_SH_SOURCED:-}" ]]; then
	return 0
fi
LIB_THEME_REPLICA_SH_SOURCED=1

OMARCHY_CURRENT_DIR="${HOME}/.local/state/omarchy/current"
OMARCHY_CURRENT_THEME="${OMARCHY_CURRENT_DIR}/theme"

# Parse one key from the staged colors.toml (quoted values).
theme_replica_color() {
	local key="$1"
	local file="${OMARCHY_CURRENT_THEME}/colors.toml"
	[[ -f $file ]] || return 1
	awk -F'=' -v want="$key" '
		{
			k=$1
			gsub(/[ "'\''\t]/, "", k)
			if (k == want) {
				v=$0
				sub(/^[^=]*=/, "", v)
				if (v ~ /"/) {
					sub(/^[^"]*"/, "", v)
					sub(/".*/, "", v)
				} else {
					gsub(/^[ \t]+|[ \t]+$/, "", v)
					sub(/[ \t]*#.*$/, "", v)
				}
				print v
				exit
			}
		}
	' "$file"
}

theme_replica_export_gum_env() {
	local gum_env="${OMARCHY_CURRENT_THEME}/gum_env.lua"
	local key value
	[[ -f $gum_env ]] || return 0
	while IFS=$'\t' read -r key value; do
		[[ -n $key && -n $value ]] || continue
		export "${key}=${value}"
	done < <(awk -F'"' '/hl\.env\("[A-Z0-9_]+", "[^"]+"\)/ { print $2 "\t" $4 }' "$gum_env")
}

theme_replica_apply_btop() {
	local theme_src="${OMARCHY_CURRENT_THEME}/btop.theme"
	local themes_dir="${HOME}/.config/btop/themes"
	local link="${themes_dir}/current.theme"
	local conf="${HOME}/.config/btop/btop.conf"

	[[ -f $theme_src ]] || return 0

	mkdir -p "$themes_dir"
	ln -snf "$theme_src" "$link"

	mkdir -p "$(dirname "$conf")"
	if [[ -f $conf ]]; then
		if grep -qE '^[[:space:]]*color_theme[[:space:]]*=' "$conf"; then
			sed -i -E 's|^[[:space:]]*color_theme[[:space:]]*=.*|color_theme = "current"|' "$conf"
		else
			printf '\ncolor_theme = "current"\n' >>"$conf"
		fi
	else
		printf 'color_theme = "current"\n' >"$conf"
	fi

	pkill -SIGUSR2 btop >/dev/null 2>&1 || true
}

theme_replica_apply_pi() {
	local src="${OMARCHY_CURRENT_THEME}/pi.json"
	local dest="${HOME}/.pi/agent/themes/omarchy-system.json"
	[[ -f $src && -d ${HOME}/.pi/agent ]] || return 0
	mkdir -p "$(dirname "$dest")"
	cp -f "$src" "$dest"
}

theme_replica_apply_claude() {
	local src="${OMARCHY_CURRENT_THEME}/claude.json"
	local dest="${HOME}/.claude/themes/omarchy.json"
	[[ -f $src && -d ${HOME}/.claude ]] || return 0
	mkdir -p "$(dirname "$dest")"
	cp -f "$src" "$dest"
}

theme_replica_apply_helix() {
	if pgrep -x helix >/dev/null 2>&1; then
		pkill -USR1 helix >/dev/null 2>&1 || true
	fi
	if pgrep -x hx >/dev/null 2>&1; then
		pkill -USR1 hx >/dev/null 2>&1 || true
	fi
}

theme_replica_apply_opencode() {
	if pgrep -x opencode >/dev/null 2>&1; then
		killall -SIGUSR2 opencode >/dev/null 2>&1 || true
	fi
}

# LazyVim loads Omarchy themes via plugins/theme.lua (same as omarchy-nvim).
# Replicas only get the staged theme under ~/.local/state/...; without this
# link, nvim keeps LazyVim defaults (e.g. tokyonight) while the terminal
# is already light — unreadable contrast.
theme_replica_apply_neovim() {
	local src="${OMARCHY_CURRENT_THEME}/neovim.lua"
	local plugins_dir="${HOME}/.config/nvim/lua/plugins"
	local theme_link="${plugins_dir}/theme.lua"

	[[ -f $src ]] || return 0
	[[ -d ${HOME}/.config/nvim ]] || return 0

	mkdir -p "$plugins_dir"
	ln -snf "$src" "$theme_link"
}

apply_omarchy_theme_replica() {
	if [[ ! -d $OMARCHY_CURRENT_THEME ]]; then
		echo "No staged theme at $OMARCHY_CURRENT_THEME" >&2
		return 1
	fi
	theme_replica_export_gum_env
	theme_replica_apply_btop
	theme_replica_apply_pi
	theme_replica_apply_claude
	theme_replica_apply_helix
	theme_replica_apply_opencode
	theme_replica_apply_neovim
	return 0
}
