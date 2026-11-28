#!/usr/bin/env bash
#
# Shared package inventory helpers backed by a single TOML file.
# Sourced by dotfiles-setup-packages.sh, dotfiles-setup-replica.sh,
# dotfiles-setup-zotero.sh, and lib-install.sh:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib-packages.sh"
#
# TOML is parsed once per shell via toml_to_json (go-yq) and queried with jq.
#
# The TOML file is $PACKAGES_TOML if set, else packages.toml at the repo root.
# Query an array with packages_list, e.g. packages_list .cargo.install
#
# Schema:
#   [packages]
#   install = ["pkg", ...]
#   remove  = ["pkg", ...]
#
#   [webapps]
#   remove = ["WebAppName", ...]
#
#   [cargo]
#   install = ["crate", "crate:command", "git-url:command", ...]
#
#   [uv]
#   install = ["package", "package[extras]:command", ...]  # desktop uv tool CLIs
#
#   [uv.replica]
#   install = ["package", "package:command", ...]
#
#   [bin.replica]
#   prereq  = ["spec:command", ...]
#   install = ["spec:command", ...]
#
#   [gh]
#   extensions = ["owner/repo", ...]
#
#   [yazi]
#   install = ["owner/repo", "owner/repo:subdir", ...]
#
#   [omarchy.themes]
#   install = ["https://github.com/owner/omarchy-name-theme", "https://github.com/owner/repo#branch", ...]
#
#   [omarchy.plugins]
#   install = ["https://github.com/owner/plugin.git", ...]
#
#   [julia.packages]   # read by bin/julia-setup.jl (no bash accessors)
#   install = ["PkgName", ...]
#
#   [julia.apps]
#   install = ["AppName", "https://github.com/owner/App.jl#rev", ...]
#
#   [julia.registries]
#   install = ["https://github.com/owner/Registry", ...]
#
#   [zotero.plugins.<key>]
#   display_name = "..."
#   github_repo = "owner/repo"
#   search_pattern = "..."
#   extension_id = "...@..."

if [[ -n "${LIB_PACKAGES_SH_SOURCED:-}" ]]; then
    return 0
fi
LIB_PACKAGES_SH_SOURCED=1

_LIB_PACKAGES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! command -v ensure_cmd >/dev/null 2>&1; then
    # shellcheck source=lib-dotfiles.sh
    source "$_LIB_PACKAGES_DIR/lib-dotfiles.sh"
fi

# Path of packages.toml: $PACKAGES_TOML, else the repo root next to bin/.
packages_toml_path() {
    echo "${PACKAGES_TOML:-$(dirname "$_LIB_PACKAGES_DIR")/packages.toml}"
}

_PACKAGES_JSON=""

# Load packages.toml into $_PACKAGES_JSON in the current shell (safe to call repeatedly).
# Must not run on the left of a pipe, or the cache is lost to the pipeline subshell.
_packages_ensure() {
    [[ -n "$_PACKAGES_JSON" ]] && return 0
    local f
    f="$(packages_toml_path)"
    if [[ ! -f "$f" ]]; then
        log_error "packages.toml not found: $f"
        return 1
    fi
    ensure_cmd jq
    _PACKAGES_JSON="$(toml_to_json "$f")" || return 1
}

# Print each entry of the array at a jq path, e.g. packages_list .cargo.install
packages_list() {
    _packages_ensure || return 1
    jq -r "$1[]?" <<<"$_PACKAGES_JSON"
}

zotero_plugin_keys() {
    _packages_ensure || return 1
    jq -r '.zotero.plugins // {} | keys[]' <<<"$_PACKAGES_JSON" | sort
}

zotero_plugin_field() {
    local key="$1" field="$2"
    _packages_ensure || return 1
    jq -r --arg k "$key" --arg f "$field" '.zotero.plugins[$k][$f] // empty' <<<"$_PACKAGES_JSON"
}

zotero_plugin_exists() {
    local key="$1"
    _packages_ensure || return 1
    [[ -n "$(jq -r --arg k "$key" '.zotero.plugins[$k] // empty' <<<"$_PACKAGES_JSON")" ]]
}
