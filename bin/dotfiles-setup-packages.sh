#!/usr/bin/env bash
set -Eeuo pipefail

# Omarchy prune/install script
# - Removes selected default webapps and packages
# - Installs requested packages (packages.toml at repo root)
# - Refreshes application launchers

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib-install.sh"

OMARCHY_BIN="$HOME/.local/share/omarchy/bin"
DESKTOP_DIR="$HOME/.local/share/applications"

# Return 0 if $1 is a line in newline-separated list $2.
line_in_list() {
    local needle="$1"
    local haystack="$2"
    grep -qxF "$needle" <<<"$haystack"
}

remove_webapp() {
    local name="$1"
    if [[ -f "$DESKTOP_DIR/$name.desktop" ]]; then
        log_info "Removing web app: $name"
        "$OMARCHY_BIN/omarchy-webapp-remove" "$name" || true
    else
        log_info "Skip web app (not found): $name"
    fi
}

pkg_installed() { yay -Qi "$1" >/dev/null 2>&1; }

remove_pkg() {
    local pkg="$1"
    if pkg_installed "$pkg"; then
        log_info "Removing package: $pkg"
        yay -Rns --noconfirm "$pkg" || true
    else
        log_info "Skip package (not installed): $pkg"
    fi
}

install_pkg() {
    local pkg="$1"
    log_info "Installing package: $pkg"
    yay -S --needed --noconfirm "$pkg"
}

install_pkgs() {
    local -a pkgs=("$@")
    if [[ ${#pkgs[@]} -eq 0 ]]; then
        return 0
    fi
    log_info "Installing packages: ${pkgs[*]}"
    yay -S --needed --noconfirm "${pkgs[@]}"
}

install_latex_template() {
    local name="$1"
    local url="$2"
    local target_dir="$3"
    local check_file="$4"

    if [[ -f "$check_file" ]]; then
        log_info "LaTeX template $name already installed; skipping"
        return 0
    fi

    log_info "Installing LaTeX template: $name"

    # Create temporary directory
    local temp_dir=$(mktemp -d)
    cd "$temp_dir"

    # Download and extract
    curl -fsSL -o template.zip "$url"
    unzip -q template.zip

    # Create target directory if it doesn't exist
    mkdir -p "$target_dir"

    # Copy files to target directory
    cp -r * "$target_dir/"

    # Clean up
    cd - >/dev/null
    rm -rf "$temp_dir"

    log_info "LaTeX template $name installed successfully"
}

refresh_latex_database() {
    # Refresh LaTeX file database so it can find newly installed templates
    if command -v mktexlsr >/dev/null 2>&1; then
        log_info "Refreshing LaTeX file database..."
        mktexlsr "$HOME/texmf" || log_warning "Warning: Could not refresh LaTeX file database"
    else
        log_info "mktexlsr not found; skipping LaTeX database refresh"
    fi
}

setup_tailscale() {
    # Install and configure Tailscale
    log_info "Setting up Tailscale..."

    # Check if Tailscale is already installed
    if command -v tailscale >/dev/null 2>&1; then
        log_info "Tailscale already installed and configured; skipping setup"
    else
        log_info "Installing Tailscale..."
        curl -fsSL https://tailscale.com/install.sh | sh

        log_info "Starting Tailscale connection..."
        sudo tailscale up

        # Ask if user wants to enable SSH using gum (skipped in unattended --all runs)
        if [[ "${DOTFILES_SETUP_UNATTENDED:-0}" == "1" ]]; then
            log_info "Unattended mode; skipping Tailscale SSH prompt"
            log_info "To enable SSH later, run: tailscale set --ssh"
        elif command -v gum >/dev/null 2>&1; then
            if gum confirm "Enable Tailscale SSH access to this machine?"; then
                log_info "Enabling Tailscale SSH..."
                tailscale set --ssh
                log_success "Tailscale SSH enabled successfully"
            else
                log_info "Skipping Tailscale SSH setup"
            fi
        else
            log_warning "gum not available; skipping SSH setup choice"
            log_info "To enable SSH later, run: tailscale set --ssh"
        fi

        log_success "Tailscale setup completed"
    fi
}

setup_syncthing() {
    # Setup Syncthing service
    log_info "Setting up Syncthing..."

    if ! pkg_installed syncthing; then
        log_warning "Syncthing package not installed; skipping service setup"
        return 0
    fi

    # Enable and start syncthing user service
    log_info "Enabling Syncthing user service..."
    systemctl --user enable syncthing.service
    systemctl --user start syncthing.service

    log_success "Syncthing service enabled and started"
    log_info "Web UI available at: http://localhost:8384"
}

setup_television() {
    local tv_cable_dir="$HOME/.config/television/cable"

    if ! command -v tv >/dev/null 2>&1; then
        log_warning "tv not on PATH; skipping update-channels"
        return 0
    fi
    if ! tv --version >/dev/null 2>&1; then
        log_warning "tv command not working; skipping update-channels"
        return 0
    fi

    if [[ ! -d "$tv_cable_dir" ]]; then
        log_info "Creating Television cable directory..."
        mkdir -p "$tv_cable_dir"
        log_info "Updating Television channels..."
    elif [[ -n "$(find "$tv_cable_dir" -mindepth 1 -print -quit 2>/dev/null)" ]]; then
        log_info "Television cable dir already populated; skipping update-channels"
        return 0
    else
        log_info "Television cable dir is empty; updating channels..."
    fi

    tv update-channels || log_warning "tv update-channels failed (non-critical)"
}

setup_github_cli_extensions() {
    if ! command -v gh >/dev/null 2>&1; then
        log_warning "gh not on PATH; skipping GitHub CLI extensions"
        return 0
    fi

    if ! gh auth status -h github.com >/dev/null 2>&1; then
        log_info "gh not authenticated for github.com; run 'gh auth login' for full API access (extensions can still be installed)"
    fi

    local ext
    while IFS= read -r ext; do
        [[ -z "${ext// /}" ]] && continue
        if gh extension list 2>/dev/null | grep -qF "$ext"; then
            log_info "gh extension already installed: $ext"
        else
            log_info "Installing gh extension: $ext"
            gh extension install "$ext" || log_warning "Failed to install gh extension: $ext (non-critical)"
        fi
    done < <(packages_list .gh.extensions)
}

# https://github.com/marcosnils/bin — bootstrap via AUR bin-bin, self-install, then drop the package.
setup_marcosnils_bin() {
    INSTALL_DIR="${INSTALL_DIR:-$HOME/.local/bin}"

    if command -v bin >/dev/null 2>&1 && ! pkg_installed bin-bin; then
        log_info "marcosnils/bin already on PATH; skipping AUR bootstrap"
        ensure_marcos_bin_config_default_path || true
        return 0
    fi

    if ! pkg_installed bin-bin; then
        log_info "Installing bin-bin (AUR) to bootstrap marcosnils/bin"
        install_pkg bin-bin
    fi

    if ! command -v bin >/dev/null 2>&1; then
        log_error "bin not on PATH after installing bin-bin"
        return 1
    fi

    ensure_marcos_bin_config_default_path || true

    log_info "Installing marcosnils/bin via bin (self-manage)"
    bin install github.com/marcosnils/bin || {
        log_error "marcosnils/bin self-install failed"
        return 1
    }

    if pkg_installed bin-bin; then
        log_info "Removing AUR bootstrap package bin-bin"
        remove_pkg bin-bin
    fi

    log_success "marcosnils/bin ready"
}

# Single source of truth: menu label and bash function name gum returns (label:function).
# Order here is the safe execution order; gum selection order is ignored.
SETUP_STEPS=(
    'Remove webapps:step_remove_webapps'
    'Remove packages:step_remove_packages'
    'Install Node dev env + Bitwarden CLI:step_install_node'
    'Install packages:step_install_packages'
    'Setup cargo crates:step_setup_cargo_crates'
    'Setup Yazi plugins:step_setup_yazi_plugins'
    'Install Omarchy themes:step_setup_omarchy_themes'
    'Install Omarchy plugins:step_setup_omarchy_plugins'
    'Install GitHub CLI extensions:step_install_gh_extensions'
    'Setup marcosnils/bin:step_setup_marcosnils_bin'
    'Setup Television:step_setup_television'
    'Zotero setup:step_setup_zotero'
    'Setup zotero-cli:step_setup_zotero_cli'
    'LaTeX templates:step_latex_templates'
    'Setup tmux TPM:step_setup_tmux_tpm'
    'Setup Tailscale:step_setup_tailscale'
    'Setup Syncthing:step_setup_syncthing'
    'Setup Julia (juliaup):step_setup_julia'
)

install_packages_from_gum() {
    local -a pkg_lines=()
    local selected

    mapfile -t pkg_lines < <(packages_list .packages.install)
    if [[ ${#pkg_lines[@]} -eq 0 ]]; then
        log_warning "No packages listed in $(packages_toml_path); skipping installs."
        return 0
    fi

    if ! selected=$(
        printf '%s\n' "${pkg_lines[@]}" | gum choose --no-limit --selected='*' \
            --header="Select packages to install (tab toggles, enter confirms)"
    ); then
        return 1
    fi
    if [[ -z "${selected//[$'\t\r\n ']/}" ]]; then
        log_info "No packages selected; skipping package installs."
        return 0
    fi

    local -a selected_pkgs=()
    while IFS= read -r pkg || [[ -n "$pkg" ]]; do
        [[ -z "${pkg// /}" ]] && continue
        selected_pkgs+=("$pkg")
    done <<<"$selected"

    install_pkgs "${selected_pkgs[@]}"
}

step_remove_webapps() {
    local name
    while IFS= read -r name; do
        remove_webapp "$name"
    done < <(packages_list .webapps.remove)
}

step_remove_packages() {
    local pkg
    while IFS= read -r pkg; do
        if [[ "$pkg" == "yq" ]] && ! go_yq_available; then
            log_warning "Skipping removal of yq until go-yq is available"
            continue
        fi
        remove_pkg "$pkg"
    done < <(packages_list .packages.remove)
}

step_install_node() {
    omarchy-install-dev-env node
    # Bitwarden CLI from npm: the standalone build starts slower and ignores
    # NODE_OPTIONS preloads that the qs-bitwarden-cli plugin uses.
    mise use -g npm:@bitwarden/cli@latest || log_warning "Bitwarden CLI install failed; continuing"
}

step_install_packages() {
    if [[ "${DOTFILES_SETUP_UNATTENDED:-0}" == "1" ]]; then
        local -a pkgs=()
        mapfile -t pkgs < <(packages_list .packages.install)
        install_pkgs "${pkgs[@]}"
    else
        install_packages_from_gum || return 1
    fi
}

step_setup_cargo_crates() {
    setup_cargo_crates || log_warning "cargo crate setup failed; continuing"
}

step_setup_yazi_plugins() {
    setup_yazi_plugins
}

step_setup_omarchy_themes() {
    setup_omarchy_themes || log_warning "Omarchy theme setup failed; continuing"
}

step_setup_omarchy_plugins() {
    setup_omarchy_plugins || log_warning "Omarchy plugin setup failed; continuing"
}

step_install_gh_extensions() {
    setup_github_cli_extensions
}

step_setup_marcosnils_bin() {
    setup_marcosnils_bin || log_warning "marcosnils/bin setup failed; continuing"
}

step_setup_television() {
    setup_television
}

step_setup_zotero() {
    if pkg_installed zotero-bin; then
        log_info "Setting up Zotero extensions..."
        "$HOME/dotfiles/bin/dotfiles-setup-zotero.sh" || log_info "Zotero setup failed (non-critical)"
    fi
}

step_setup_zotero_cli() {
    setup_zotero_mcp_cli local || log_warning "zotero-cli setup failed; continuing"
}

step_latex_templates() {
    install_latex_template \
        "UiO Beamer Theme" \
        "https://www.mn.uio.no/ifi/tjenester/it/hjelp/latex/uiobeamer.zip" \
        "$HOME/texmf/tex/latex/beamer/uiobeamer" \
        "$HOME/texmf/tex/latex/beamer/uiobeamer/beamerthemeUiO.sty"
    refresh_latex_database
}

step_setup_tmux_tpm() {
    install_tpm
}

step_setup_tailscale() {
    setup_tailscale
}

step_setup_syncthing() {
    setup_syncthing
}

step_setup_julia() {
    install_juliaup_and_setup "$HOME/dotfiles/bin/julia-setup.jl"
}

all_main_step_keys() {
    local entry
    for entry in "${SETUP_STEPS[@]}"; do
        printf '%s\n' "${entry#*:}"
    done
}

pick_main_steps() {
    local selected=""
    if ! selected=$(
        printf '%s\n' "${SETUP_STEPS[@]}" | gum choose --no-limit --selected='*' --label-delimiter=':' \
            --header="Select setup steps (tab toggles, enter confirms)"
    ); then
        return 1
    fi
    if [[ -z "${selected//[$'\t\r\n ']/}" ]]; then
        log_error "No setup steps selected; aborting."
        return 1
    fi
    printf '%s' "$selected"
}

run_selected_steps() {
    local steps="$1" entry fn
    for entry in "${SETUP_STEPS[@]}"; do
        fn="${entry#*:}"
        line_in_list "$fn" "$steps" || continue
        if ! declare -F "$fn" >/dev/null; then
            log_error "Missing step function: $fn"
            return 1
        fi
        "$fn"
    done
}

main() {
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        cat <<EOF
Usage: $0 [--all]

Prune selected Omarchy webapps/packages and install the package set used on this machine
(yay). By default, uses gum to select which steps (and which packages) to run.

  --all   Run every step and install all packages from the list; no menus (non-interactive).
EOF
        exit 0
    fi

    DOTFILES_SETUP_UNATTENDED=0
    if [[ "${1:-}" == "--all" ]]; then
        DOTFILES_SETUP_UNATTENDED=1
        shift
    fi

    if [[ -n "${1:-}" ]]; then
        log_error "Unknown argument: $1"
        exit 1
    fi

    ensure_cmd yay

    if ! ensure_toml_parser_arch; then
        exit 1
    fi

    local steps=""

    if [[ "$DOTFILES_SETUP_UNATTENDED" == "1" ]]; then
        steps=$(all_main_step_keys) || {
            log_error "Failed to build step list"
            exit 1
        }
    else
        ensure_cmd gum
        if ! steps=$(pick_main_steps); then
            log_error "Setup step selection cancelled or failed."
            exit 1
        fi
    fi

    run_selected_steps "$steps"

    update-desktop-database ~/.local/share/applications/ || true

    log_info "Done."
}

main "$@"
