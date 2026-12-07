#!/usr/bin/env bash
#
# Common library for dotfiles scripts: logging, dependency checks, symlinks.
# Installation/bootstrap helpers live in lib-install.sh.
# Should be sourced by other scripts:
#   source "$(dirname "${BASH_SOURCE[0]}")/lib-dotfiles.sh"

if [[ -n "${LIB_DOTFILES_SH_SOURCED:-}" ]]; then
    return 0
fi
LIB_DOTFILES_SH_SOURCED=1

# Standard error handling - inherit from calling script if already set
if [[ ! "${-}" =~ e ]]; then
    set -Eeuo pipefail
fi

_LIB_DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-gum.sh
source "$_LIB_DOTFILES_DIR/lib-gum.sh"
omarchy_gum_env_load
unset _LIB_DOTFILES_DIR


# Colors for output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

# Centralized logging functions
# Usage: log_info "This is an info message"
log_info() { echo -e "${BLUE}[INFO]${NC} $*" >&2; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*" >&2; }
log_warning() { echo -e "${YELLOW}[WARNING]${NC} $*" >&2; }
log_error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

gh_is_authed() {
    command -v gh >/dev/null 2>&1 && gh auth status -h github.com >/dev/null 2>&1
}

# Prepend user-local and dotfiles bin dirs. SSH command sessions skip interactive .bashrc.
dotfiles_prepend_user_path() {
    export PATH="$HOME/.local/bin:$HOME/dotfiles/bin${PATH:+:$PATH}"
}

# Standardized dependency check
# Usage: ensure_cmd "git" "curl"
ensure_cmd() {
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || {
            log_error "Missing required command: $cmd"
            exit 1
        }
    done
}

# Quote one argument for copy-paste into POSIX/bash shells.
dotfiles_shell_quote() {
    local arg="$1"
    local safe_re='^[a-zA-Z0-9_./:@%+=,-]+$'
    if [[ -n "$arg" && "$arg" =~ $safe_re ]]; then
        printf '%s' "$arg"
    else
        printf "'%s'" "${arg//\'/\'\\\'\'}"
    fi
}

# Format a command array into a single shell-quoted line.
dotfiles_format_cmd() {
    local out="" arg quoted
    for arg in "$@"; do
        quoted="$(dotfiles_shell_quote "$arg")"
        if [[ -z "$out" ]]; then
            out="$quoted"
        else
            out+=" $quoted"
        fi
    done
    printf '%s\n' "$out"
}

# True when mikefarah go-yq is on PATH (the preferred TOML parser).
go_yq_available() {
    command -v yq >/dev/null 2>&1 && yq --version 2>/dev/null | grep -q mikefarah
}

# Print JSON for a TOML file (mikefarah go-yq).
toml_to_json() {
    local file="$1"
    if go_yq_available; then
        yq -p toml -o json "$file"
        return 0
    fi
    log_error "No TOML parser available; install go-yq (Arch: yay -S go-yq; replica: packages.toml [bin.replica])"
    return 1
}

# Creates a symlink to a target file or directory, backing up the target if it exists and is not already a symlink.
# This function is idempotent.
# Usage: create_symlink_with_backup "/path/to/source" "/path/to/target" "Description for logging"
create_symlink_with_backup() {
    local source_path="$1"
    local target_path="$2"
    local description="$3"

    # Check if source exists
    if [[ ! -e "$source_path" ]]; then
        log_warning "Source for $description not found: $source_path; skipping"
        return 0
    fi

    # Check if already correctly symlinked
    if [[ -L "$target_path" ]]; then
        local current_target
        current_target="$(readlink "$target_path")"
        if [[ "$current_target" == "$source_path" ]] || [[ "$(realpath "$target_path" 2>/dev/null)" == "$(realpath "$source_path" 2>/dev/null)" ]]; then
            log_info "$description already symlinked correctly; skipping"
            return 0
        fi

        # Different symlink exists, remove it
        log_warning "Removing existing incorrect symlink: $target_path -> $current_target"
        rm "$target_path"
    elif [[ -e "$target_path" ]]; then
        # File/directory exists but isn't a symlink, backup it
        local backup_path="$target_path.backup.$(date +%Y%m%d_%H%M%S)"
        log_info "Backing up existing $description: $target_path -> $backup_path"
        mv "$target_path" "$backup_path"
    fi

    # Create parent directory if needed
    mkdir -p "$(dirname "$target_path")"

    # Create the symlink
    log_info "Creating symlink for $description: $target_path -> $source_path"
    ln -sf "$source_path" "$target_path"
}

# Copy a directory's contents into a target directory, following source symlinks.
# Replaces a target symlink so consumers that do not follow directory symlinks
# can read regular files throughout the copied tree.
# Existing regular files in the target are updated; unrelated files are kept.
# Dangling source symlinks are removed first: cp -LR aborts on them, and they
# appear when a stowed file is renamed/removed without a restow.
# Usage: copy_directory_contents "/path/to/source" "/path/to/target" "Description"
copy_directory_contents() {
    local source_path="$1"
    local target_path="$2"
    local description="$3"
    local dangling

    if [[ ! -d "$source_path" ]]; then
        log_warning "Source for $description not found: $source_path; skipping"
        return 0
    fi

    if [[ -L "$target_path" ]]; then
        log_info "Replacing symlink for $description: $target_path"
        rm "$target_path"
    elif [[ -e "$target_path" && ! -d "$target_path" ]]; then
        log_error "Cannot copy $description: target is not a directory: $target_path"
        return 1
    fi

    while IFS= read -r -d '' dangling; do
        log_warning "Removing dangling symlink before $description copy: $dangling"
        rm -f "$dangling"
    done < <(find "$source_path" -xtype l -print0 2>/dev/null)

    mkdir -p "$target_path"

    # cp -L cannot replace a symlink in the target with a real directory
    local entry
    for entry in "$source_path"/*; do
        if [[ -L "$target_path/${entry##*/}" ]]; then
            log_info "Replacing symlink in $description: ${entry##*/}"
            rm "$target_path/${entry##*/}"
        fi
    done
    cp -LR "$source_path/." "$target_path/"
    log_success "Copied $description into $target_path"
}

# True when ~/.ssh/config enables ControlMaster for this alias.
_ssh_controlmaster_enabled() {
    local cm
    cm=$(ssh -G "$1" 2>/dev/null | awk '$1 == "controlmaster" { print $2; exit }')
    case "$cm" in
    auto | autoask | yes | ask) return 0 ;;
    *) return 1 ;;
    esac
}

# Jump hosts in alias $1's ProxyJump, one per line, without user or port.
ssh_jump_hosts() {
    local jumps j
    jumps=$(ssh -G "$1" 2>/dev/null | awk '$1 == "proxyjump" { print $2; exit }')
    [[ -n "$jumps" && "$jumps" != none ]] || return 0
    IFS=',' read -ra jumps <<<"$jumps"
    for j in "${jumps[@]}"; do
        j="${j##*@}"
        echo "${j%%:*}"
    done
}

# True when alias $1 has a working ControlMaster. A master whose connection
# died (network change, sleep) still answers -O check; only a command through
# it shows that it is stale.
ssh_master_alive() {
    ssh -O check "$1" >/dev/null 2>&1 &&
        timeout 10 ssh -o BatchMode=yes "$1" true >/dev/null 2>&1
}

# Lock held while ControlMasters start: overlapping logins send duplicate 2FA pushes.
SSH_LOGIN_LOCK="${XDG_RUNTIME_DIR:-/tmp}/dotfiles-ssh-login.lock"

# Start a background ControlMaster for alias $1 unless a working one exists.
# Replaces a stale master. The caller holds SSH_LOGIN_LOCK.
ssh_master_login() {
    local host="$1"
    ssh_master_alive "$host" && return 0
    ssh -O exit "$host" >/dev/null 2>&1 || true
    ssh -fN "$host" 9>&-
}

# True when alias $1 and its jump hosts already have working ControlMasters
# (or do not enable ControlMaster).
_ssh_controlmaster_ready() {
    local host="$1" j
    while IFS= read -r j; do
        [[ -n "$j" ]] || continue
        _ssh_controlmaster_ready "$j" || return 1
    done < <(ssh_jump_hosts "$host")
    _ssh_controlmaster_enabled "$host" || return 0
    ssh_master_alive "$host"
}

# Make sure alias $1 and its jump hosts have working ControlMasters, when
# ~/.ssh/config enables multiplexing. Jump hosts go first, so 2FA happens
# once per host, in order.
ensure_ssh_controlmaster() {
    _ssh_controlmaster_ready "$1" && return 0
    (
        if ! flock -n 9; then
            log_info "$1: waiting for SSH login lock ($SSH_LOGIN_LOCK)"
            flock -w 300 9 || true
        fi
        _ensure_ssh_controlmaster_locked "$1"
    ) 9>"$SSH_LOGIN_LOCK"
}

_ensure_ssh_controlmaster_locked() {
    local host="$1" j
    while IFS= read -r j; do
        [[ -n "$j" ]] && _ensure_ssh_controlmaster_locked "$j"
    done < <(ssh_jump_hosts "$host")
    _ssh_controlmaster_enabled "$host" || return 0
    ssh_master_alive "$host" && return 0
    log_info "$host: starting SSH master connection (may prompt for 2FA)"
    ssh_master_login "$host" || log_warning "$host: could not start master connection; continuing"
}

# True when FLAG appears in the remaining args (e.g. stow_flags_include -D "${flags[@]}").
stow_flags_include() {
    local flag="$1"
    shift
    local arg
    for arg in "$@"; do
        if [[ "$arg" == "$flag" ]]; then
            return 0
        fi
    done
    return 1
}

# Directories where a harness reads one skill per <name>/SKILL.md. Each holds
# other content too (Claude's synced/, Omarchy's skill links in Antigravity's),
# so each skill is linked individually.
agent_skill_dirs() {
    printf '%s\n' \
        "$HOME/.claude/skills" \
        "$HOME/.gemini/config/skills"
}

# Symlink each ~/.agents/skills/<name> into every directory from agent_skill_dirs.
link_agent_skills() {
    local skill dir
    while IFS= read -r dir; do
        for skill in "$HOME"/.agents/skills/*/; do
            [[ -d "$skill" ]] || continue
            skill="${skill%/}"
            create_symlink_with_backup "$skill" "$dir/${skill##*/}" "skill ${skill##*/} in $dir"
        done
    done < <(agent_skill_dirs)
}

AGENT_INSTRUCTIONS_MARKER="<!-- Generated by dotfiles: edit ~/.agents/AGENTS.md (dotfiles repo) or ~/.agents/AGENTS.local.md (this machine), then rerun dar/dac. -->"

# Global instruction files each harness loads by default.
# On Omarchy, omarchy-agent-instructions links ~/.claude/CLAUDE.md to
# ~/.agents/AGENTS.md, so it is not generated here.
agent_instruction_targets() {
    command -v omarchy-agent-instructions >/dev/null 2>&1 ||
        printf '%s\n' "$HOME/.claude/CLAUDE.md"
    printf '%s\n' \
        "$HOME/.codex/AGENTS.md" \
        "$HOME/.pi/agent/AGENTS.md" \
        "$HOME/.gemini/GEMINI.md" \
        "$HOME/.cursor/rules/global-agents.mdc"
}

# Write ~/.agents/AGENTS.md (from dotfiles) plus the optional machine-local
# ~/.agents/AGENTS.local.md into each harness's global instructions file.
# Real files, not symlinks: Codex does not follow symlinks into ~/.agents.
# A target without the generated marker is backed up before it is replaced.
install_agent_instructions() {
    local general="$HOME/.agents/AGENTS.md"
    local local_file="$HOME/.agents/AGENTS.local.md"
    local body target tmp

    if [[ ! -f "$general" ]]; then
        log_warning "Global agent instructions not found: $general; skipping"
        return 0
    fi

    body="$(
        echo "$AGENT_INSTRUCTIONS_MARKER"
        echo
        cat "$general"
        if [[ -f "$local_file" ]]; then
            echo
            cat "$local_file"
        fi
    )"

    while IFS= read -r target; do
        mkdir -p "$(dirname "$target")"
        if [[ -e "$target" || -L "$target" ]] && ! grep -qF "$AGENT_INSTRUCTIONS_MARKER" "$target" 2>/dev/null; then
            if [[ -s "$target" ]]; then
                log_info "Backing up $target -> $target.backup.$(date +%Y%m%d_%H%M%S)"
                mv "$target" "$target.backup.$(date +%Y%m%d_%H%M%S)"
            else
                rm -f "$target"
            fi
        fi
        tmp="$(mktemp "$target.XXXXXX")"
        if [[ "$target" == *.mdc ]]; then
            printf -- '---\ndescription: Global agent instructions\nalwaysApply: true\n---\n\n%s\n' "$body" >"$tmp"
        else
            printf '%s\n' "$body" >"$tmp"
        fi
        chmod 644 "$tmp"
        mv "$tmp" "$target"
        log_info "Wrote global agent instructions: $target"
    done < <(agent_instruction_targets)
}

# Program Resume hooks, so Rex starts coding agents again after a server
# restart: Claude Code's SessionStart hook runs Rex's own reporter, and
# Antigravity's PreInvocation hook runs ~/.agents/hooks/rex-resume-agy.sh.
# Both files are also written by their apps, so the hooks are merged in
# rather than linked; an app whose config folder is missing is skipped.
install_agent_hooks() {
    if ! command -v python3 >/dev/null 2>&1; then
        log_warning "python3 not found; skipping agent resume hooks"
        return 0
    fi
    python3 -I - "$HOME" <<'PY'
import json, os, sys

home = sys.argv[1]

def update(path, change):
    if not os.path.isdir(os.path.dirname(path)):
        return
    try:
        with open(path) as f:
            data = json.load(f)
    except FileNotFoundError:
        data = {}
    except ValueError:
        print(f"[WARNING] {path} is not valid JSON; skipping", file=sys.stderr)
        return
    if not change(data):
        return
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(tmp, path)
    print(f"[INFO] Added Rex resume hook to {path}", file=sys.stderr)

REX_CLAUDE = "/bin/sh -c 'rex __internal session-start --agent claude --feature-session-naming=false 2>/dev/null || true'"

def claude(data):
    starts = data.setdefault("hooks", {}).setdefault("SessionStart", [])
    if any("rex __internal session-start" in h.get("command", "")
           for entry in starts for h in entry.get("hooks", [])):
        return False
    starts.append({"hooks": [{"type": "command", "command": REX_CLAUDE, "timeout": 5}]})
    return True

def antigravity(data):
    want = {"PreInvocation": [{"command": f"sh '{home}/.agents/hooks/rex-resume-agy.sh'",
                               "timeout": 5, "type": "command"}]}
    if data.get("rex") == want:
        return False
    data["rex"] = want
    return True

update(os.path.join(home, ".claude", "settings.json"), claude)
update(os.path.join(home, ".gemini", "config", "hooks.json"), antigravity)
PY
}

# Link ~/.agents skills into each harness, copy them to Codex, and write the
# generated instructions and hooks.
install_agent_configs() {
    local agents_dir="$HOME/.agents"
    if [[ ! -d "$agents_dir" ]]; then
        log_info "~/.agents not found, skipping agent configs"
        return 0
    fi
    log_info "Linking agent skills to Claude Code, Antigravity and Cursor..."
    link_agent_skills
    copy_directory_contents "$agents_dir/skills" "$HOME/.codex/skills" "Codex skills"
    create_symlink_with_backup "$agents_dir/skills" "$HOME/.cursor/skills" "Cursor skills"
    install_agent_instructions
    install_agent_hooks
}

# Remove agent symlinks created by install_agent_configs when they point into ~/.agents.
unlink_agent_configs() {
    local agents_dir="$HOME/.agents" target resolved agents_real dir
    local -a targets=(
        "$HOME/.cursor/skills"
    )
    while IFS= read -r dir; do
        for target in "$dir"/*; do
            targets+=("$target")
        done
    done < <(agent_skill_dirs)

    for target in "${targets[@]}"; do
        [[ -L "$target" ]] || continue
        resolved="$(realpath "$target" 2>/dev/null || true)"
        agents_real="$(realpath "$agents_dir" 2>/dev/null || echo "$agents_dir")"
        if [[ -n "$resolved" && "$resolved" == "$agents_real/"* ]]; then
            log_info "Removing agent symlink: $target"
            rm "$target"
        fi
    done

    while IFS= read -r target; do
        if grep -qF "$AGENT_INSTRUCTIONS_MARKER" "$target" 2>/dev/null; then
            log_info "Removing generated agent instructions: $target"
            rm "$target"
        fi
    done < <(agent_instruction_targets)
}

# Merge script defaults with user stow flags for apply mode. Sets merged flags via nameref.
# Defaults to restow (-R) so files renamed or removed in the repo do not leave
# dangling symlinks in the target.
merge_apply_stow_flags() {
    local -n _merged="$1"
    shift
    _merged=(--dotfiles)
    stow_flags_include --no-folding "$@" || _merged+=(--no-folding)
    if ! stow_flags_include -S "$@" && ! stow_flags_include -R "$@"; then
        _merged+=(-R)
    fi
    _merged+=("$@")
}
