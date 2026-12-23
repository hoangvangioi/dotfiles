#!/usr/bin/env bash
set -euo pipefail
shopt -s inherit_errexit 2>/dev/null || true

# Always operate relative to the repo root, no matter where the script is called from.
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

# ============================================
# Configuration
# ============================================
readonly CONFIG_DIR="${HOME}/.config"
readonly SCRIPTS_DIR="/usr/local/bin"
DATE=$(date +%Y%m%d_%H%M%S)
readonly DATE
TEMP_DIR=$(mktemp -d)
readonly TEMP_DIR
readonly LOG_FILE="${TEMP_DIR}/setup_${DATE}.log"
readonly FINAL_LOG="${HOME}/.local/share/arch-setup/setup_${DATE}.log"
# Destinations already backed up automatically by deploy_config (this run).
declare -A BACKED_UP_DESTS=()
# Post-install hooks that failed during this run (reported by main).
FAILED_HOOKS=()

# ============================================
# Colors (more compatible)
# ============================================
if [[ -t 1 ]]; then
    readonly GREEN='\e[0;32m'
    readonly YELLOW='\e[1;33m'
    readonly RED='\e[0;31m'
    readonly NO_COLOR='\e[0m'
else
    readonly GREEN=''
    readonly YELLOW=''
    readonly RED=''
    readonly NO_COLOR=''
fi

# ============================================
# Logging
# ============================================
_log() {
    local level="$1"
    local color="$2"
    local msg="$3"
    local timestamp
    timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    local log_line="[${timestamp}] [${level}] ${msg}"

    echo -e "${color}[${level}] ${msg}${NO_COLOR}"

    if [[ -f "${LOG_FILE}" ]]; then
        echo "${log_line}" >>"${LOG_FILE}"
    fi
}

log_info()  { _log "*" "${GREEN}" "$1"; }
log_warn()  { _log "!" "${YELLOW}" "$1"; }
log_error() { _log "✗" "${RED}" "$1" >&2; }

# ============================================
# Save log before cleanup
# ============================================
save_log() {
    if [[ -f "${LOG_FILE}" ]]; then
        mkdir -p "$(dirname "${FINAL_LOG}")"
        cp "${LOG_FILE}" "${FINAL_LOG}"
        echo "${FINAL_LOG}"
    fi
}

# ============================================
# Cleanup & Traps
# ============================================
cleanup() {
    local exit_code=$?

    local saved_log
    saved_log=$(save_log)

    if [[ -d "${TEMP_DIR}" ]]; then
        sudo rm -rf "${TEMP_DIR}" 2>/dev/null || rm -rf "${TEMP_DIR}" 2>/dev/null || true
    fi

    if [[ -n "${SUDO_PID:-}" ]] && kill -0 "${SUDO_PID}" 2>/dev/null; then
        kill "${SUDO_PID}" 2>/dev/null || true
    fi

    if [[ -n "${saved_log:-}" ]]; then
        echo -e "\e[0;34m[→] Log saved to: ${saved_log}\e[0m" >&2
    fi

    exit "${exit_code}"
}
trap cleanup EXIT INT TERM HUP

# ============================================
# Sudo Management
# ============================================
# Non-interactive bash redirects a background job's stdin to /dev/null, so
# the keepalive must explicitly read from /dev/tty to refresh sudo's timestamp
# (otherwise long installs start prompting for the password again).
refresh_sudo() {
    [[ -n "${SUDO_PID:-}" ]] && kill -0 "${SUDO_PID}" 2>/dev/null && return 0
    (
        while true; do
            sudo -n -v </dev/tty 2>/dev/null || sudo -n -v </dev/null 2>/dev/null || true
            sleep 50
        done
    ) &
    SUDO_PID=$!
}

# Authenticate at most once per run; keep the timestamp alive afterwards.
SUDO_READY=0
ensure_sudo() {
    ((SUDO_READY)) && return 0
    if ! sudo -v; then
        log_error "sudo authentication failed: use your user password (not the root password)."
        return 1
    fi
    SUDO_READY=1
    refresh_sudo
}

# ============================================
# TUI prerequisite — gum
# ============================================
# gum is required for the menu; install it automatically when missing,
# reusing the single sudo authentication for the rest of the run.
ensure_gum() {
    command -v gum &>/dev/null && return 0

    ensure_sudo || return 1
    log_info "Installing gum (TUI menu)..."
    sudo pacman -S --noconfirm --needed gum
}

# ============================================
# Generic helpers
# ============================================

# Split a whitespace-separated string into lines (safe with `set -u`).
split_words() {
    local str="${1:-}"
    [[ -n "${str}" ]] || return 0
    local -a arr=()
    read -r -a arr <<<"${str}"
    printf '%s\n' "${arr[@]}"
}

git_clone_if_not_exists() {
    local repo_url="$1"
    local target_dir="$2"

    if [[ -d "${target_dir}/.git" ]]; then
        log_warn "$(basename "${target_dir}") already exists, skipping."
        return 0
    fi

    git clone --depth 1 "${repo_url}" "${target_dir}"
}

enable_system_units() {
    command -v systemctl &>/dev/null || return 0
    local unit
    for unit in "$@"; do
        sudo systemctl enable --now "${unit}" 2>/dev/null ||
            sudo systemctl enable "${unit}" 2>/dev/null ||
            log_warn "Could not enable ${unit}"
    done
}

enable_user_units() {
    command -v systemctl &>/dev/null || return 0
    local unit
    for unit in "$@"; do
        systemctl --user enable --now "${unit}" 2>/dev/null || true
    done
}

# Copy an existing destination into the timestamped backup dir (once per
# destination per run), so overwriting a config is always recoverable even
# when the optional manual backup item was not selected.
backup_existing_dest() {
    local dest="$1" use_sudo="$2"
    [[ -e "${dest}" ]] || return 0
    [[ -z "${BACKED_UP_DESTS[$dest]:-}" ]] || return 0
    BACKED_UP_DESTS["${dest}"]=1

    local rel="${dest/#${HOME}/}"
    rel="${rel#/}"
    [[ -n "${rel}" ]] || rel="${dest#/}"
    local backup_path="${CONFIG_DIR}/backup_${DATE}/auto/${rel}"
    local parent
    parent="$(dirname "${backup_path}")"

    if ((use_sudo)); then
        sudo mkdir -p "${parent}"
        sudo cp -a "${dest}" "${backup_path}"
        sudo chown -R "$(id -u):$(id -g)" "${CONFIG_DIR}/backup_${DATE}/auto" 2>/dev/null || true
    else
        mkdir -p "${parent}"
        cp -a "${dest}" "${backup_path}"
    fi
}

# Deploy one config entry: "src::dest", with optional "sudo:" prefix on dest.
# `~` in dest is expanded to $HOME.
deploy_config() {
    local token="$1"
    local src="${token%%::*}"
    local dest="${token#*::}"
    local use_sudo=0

    if [[ "${dest}" == sudo:* ]]; then
        use_sudo=1
        dest="${dest#sudo:}"
    fi
    dest="${dest/#\~/${HOME}}"

    if [[ ! -e "./${src}" ]]; then
        log_warn "Source not found, skipping: ${src}"
        return 0
    fi

    backup_existing_dest "${dest}" "${use_sudo}"

    local parent
    parent="$(dirname "${dest}")"
    if ((use_sudo)); then
        sudo mkdir -p "${parent}"
    else
        mkdir -p "${parent}"
    fi

    if [[ -d "./${src}" ]]; then
        if ((use_sudo)); then
            sudo mkdir -p "${dest}"
            sudo cp -a "./${src}/." "${dest}/"
        else
            mkdir -p "${dest}"
            cp -a "./${src}/." "${dest}/"
        fi
    else
        if ((use_sudo)); then
            sudo cp -a "./${src}" "${dest}"
        else
            cp -a "./${src}" "${dest}"
        fi
    fi
}

# ============================================
# Item hooks (referenced by name from the registry below)
# ============================================
# The registry stores a hook *name* (e.g. create_backup) per item, and
# run_items() calls it indirectly with "$hook".
#
# Function names describe WHAT they do (install_grub_theme, enable_services,
# configure_zsh, ...). Timing is NOT encoded in the name — it is spelled out
# by PRE_HOOKS below: those three must run BEFORE any installs/copies, every
# other hook runs after configs are deployed. (install_yay is additionally
# called directly by the AUR phase to make sure yay exists before `yay -S`;
# it is idempotent.)
PRE_HOOKS=(system_update create_default_directories create_backup)

system_update() {
    log_info "Updating system..."
    # Full upgrade including the keyring; avoids leaving the system in a
    # partial-upgrade state (the old -Sy + -Syu sequence could do that).
    # Base tools (base-devel, curl, git, wget, perl) come from the base_tools
    # registry item during the pacman phase — not duplicated here.
    sudo pacman -Syu --noconfirm --needed archlinux-keyring
}

install_yay() {
    if command -v yay &>/dev/null || [[ -n "${YAY_INSTALLED:-}" ]]; then
        return 0
    fi

    log_info "Installing yay..."
    local yay_dir="${TEMP_DIR}/yay"
    git clone --depth 1 "https://aur.archlinux.org/yay.git" "${yay_dir}"
    (cd "${yay_dir}" && makepkg -si --noconfirm)

    # The AUR phase also calls this hook before `yay -S`; mark the build as
    # done so a second call in the same run is a no-op even if PATH has not
    # caught up with the freshly installed binary yet.
    YAY_INSTALLED=1
    if command -v yay &>/dev/null; then
        log_info "yay installed successfully."
    else
        log_warn "yay build finished but 'yay' is not on PATH yet."
    fi
}

create_default_directories() {
    log_info "Creating default directories..."
    mkdir -p "${HOME}/.config" "${HOME}/Pictures/wallpapers" "${HOME}/Pictures/screenshots"
    sudo mkdir -p /usr/local/bin /usr/share/themes
}

create_backup() {
    log_info "Creating backup of existing configs..."
    local backup_dir="${CONFIG_DIR}/backup_${DATE}"
    mkdir -p "${backup_dir}"

    local dir
    local -a config_dirs=()
    mapfile -t config_dirs < <(config_backup_dirs)
    for dir in "${config_dirs[@]}"; do
        local src="${CONFIG_DIR}/${dir}"
        if [[ -d "${src}" ]]; then
            cp -a "${src}" "${backup_dir}/"
        fi
    done

    if [[ -d "${SCRIPTS_DIR}" ]]; then
        local scripts_backup="${backup_dir}/usr-local-bin"
        sudo cp -a "${SCRIPTS_DIR}" "${scripts_backup}"
        sudo chown -R "$(id -u):$(id -g)" "${scripts_backup}" 2>/dev/null || true
    fi

    # Dotfiles that live outside ~/.config
    local file
    for file in .zshrc .xprofile; do
        if [[ -f "${HOME}/${file}" ]]; then
            cp -a "${HOME}/${file}" "${backup_dir}/"
        fi
    done

    log_info "All backups saved to: ${backup_dir}"
}

configure_zsh() {
    # zsh-autopair is AUR-only -git, so keep git clone (lighter than yay build)
    local data_plugins="${XDG_DATA_HOME:-$HOME/.local/share}/zsh/plugins"
    mkdir -p "${data_plugins}"
    git_clone_if_not_exists "https://github.com/hlissner/zsh-autopair.git" \
        "${data_plugins}/zsh-autopair"

    log_info "Setting Zsh as default shell..."
    local zsh_path
    zsh_path="$(command -v zsh)"
    if [[ "${SHELL:-}" != "${zsh_path}" ]]; then
        # `chsh` asks for the user's password itself; with sudo already
        # authenticated, running it under sudo avoids a second prompt.
        sudo chsh -s "${zsh_path}" "$(id -un)" ||
            log_warn "Could not change the default shell (chsh failed)."
    fi

}

# Append a flag to a Chromium-based app's *-flags.conf file, once.
add_autoscroll_flag() {
    local flags_file="$1" flag="$2"
    mkdir -p "$(dirname "${flags_file}")"
    touch "${flags_file}"
    grep -qxF -- "${flag}" "${flags_file}" || printf '%s\n' "${flag}" >> "${flags_file}"
}

# LibreWolf profiles are randomly named (*.default-release). Copy the
# template from config/librewolf into every profile; on a fresh install,
# let LibreWolf initialize the profile via --headless first.
deploy_librewolf_config() {
    local src="config/librewolf" profile
    local -a profiles=()
    [[ -d "${src}" ]] || { log_warn "LibreWolf template not found: ${src}"; return 0; }

    for profile in "${CONFIG_DIR}/librewolf/librewolf/"*.default-release; do
        [[ -d "${profile}" ]] && profiles+=("${profile}")
    done

    if ((${#profiles[@]} == 0)) && command -v librewolf &>/dev/null; then
        # --headless creates profiles.ini + a default-release profile by
        # itself; it does not exit on its own, so stop it with timeout.
        log_info "Initializing a LibreWolf profile..."
        timeout 6s librewolf --headless >/dev/null 2>&1 || true
        for profile in "${CONFIG_DIR}/librewolf/librewolf/"*.default-release; do
            [[ -d "${profile}" ]] && profiles+=("${profile}")
        done
    fi

    if ((${#profiles[@]} == 0)); then
        log_warn "No LibreWolf profile found; launch LibreWolf once, then re-run this installer."
        return 0
    fi

    for profile in "${profiles[@]}"; do
        backup_existing_dest "${profile}/user.js" 0
        backup_existing_dest "${profile}/chrome" 0
        cp -a "${src}/." "${profile}/"
    done
}

enable_edge_autoscroll() {
    # The Edge Beta launcher reads this flags file; append the feature once.
    add_autoscroll_flag "${CONFIG_DIR}/microsoft-edge-beta-flags.conf" \
        '--enable-features=MiddleClickAutoscroll'
}

configure_spicetify() {
    # Theme/extensions are deployed from config/spicetify/{Themes,Extensions};
    # everything else lives in Spicetify's own generated config-xpui.ini.
    command -v spicetify &>/dev/null || {
        log_warn "spicetify not found, skipping Spotify customization."
        return 0
    }

    # Spicetify only checks that this file exists. On a fresh install Spotify
    # has not run yet, so create a minimal placeholder; Spotify will fill it
    # in on first launch. Never touch an existing prefs file.
    local prefs="${XDG_CONFIG_HOME:-${HOME}/.config}/spotify/prefs"
    if [[ ! -f "${prefs}" ]]; then
        mkdir -p "$(dirname "${prefs}")"
        : >"${prefs}"
        log_info "Created placeholder Spotify prefs file."
    fi
    spicetify config prefs_path "${prefs}" || log_warn "spicetify: could not set prefs_path"

    # Each config call is isolated: a failed one is reported but does not
    # abort the rest of the hook (or the other post-install hooks).
    spicetify config current_theme Sleek || log_warn "spicetify: could not set current_theme"
    spicetify config color_scheme Dracula || log_warn "spicetify: could not set color_scheme"
    spicetify config inject_css 1 replace_colors 1 overwrite_assets 1 inject_theme_js 1 ||
        log_warn "spicetify: could not set injection options"
    spicetify config custom_apps lyrics-plus || log_warn "spicetify: could not set custom_apps"
    spicetify config extensions popupLyrics.js || log_warn "spicetify: could not add popupLyrics.js"
    spicetify config extensions shuffle+.js || log_warn "spicetify: could not add shuffle+.js"
    spicetify config spotify_launch_flags -- "--enable-blink-features=MiddleClickAutoscroll" ||
        log_warn "spicetify: could not set spotify_launch_flags"

    # Spicetify docs (Linux / AUR): grant write permissions to Spotify's
    # directory and Apps tree so `backup apply` can replace raw assets.
    local cfg="${CONFIG_DIR}/spicetify/config-xpui.ini"
    local spotify_dir apps_dir
    spotify_dir="$(sed -n 's/^[[:space:]]*spotify_path[[:space:]]*=[[:space:]]*//p' "${cfg}" 2>/dev/null | head -1)"
    if [[ -n "${spotify_dir}" && -d "${spotify_dir}" ]]; then
        apps_dir="${spotify_dir%/}/Apps"
        log_info "Granting Spicetify write access to ${spotify_dir}..."
        sudo chmod a+wr "${spotify_dir}" || log_warn "Could not chmod ${spotify_dir}"
        if [[ -d "${apps_dir}" ]]; then
            sudo chmod -R a+wr "${apps_dir}" || log_warn "Could not chmod ${apps_dir}"
        fi
    fi

    # First run: back up the stock Spotify app, then apply. If a backup
    # already exists, only re-apply so the original backup is preserved.
    if grep -A3 '^\[Backup\]' "${cfg}" 2>/dev/null |
        grep -qE '^version[[:space:]]*=[[:space:]]*[^[:space:]]'; then
        spicetify apply || log_warn "spicetify apply failed"
    else
        spicetify backup apply || log_warn "spicetify backup apply failed"
    fi
}

apply_gtk_theme() {
    # Copy GTK-4.0 assets for libadwaita apps
    if [[ -d "/usr/share/themes/Dracula" ]]; then
        mkdir -p "${CONFIG_DIR}/gtk-4.0"
        local file
        for file in gtk.css gtk-dark.css; do
            if [[ -f "/usr/share/themes/Dracula/gtk-4.0/${file}" ]]; then
                cp "/usr/share/themes/Dracula/gtk-4.0/${file}" "${CONFIG_DIR}/gtk-4.0/"
            fi
        done
        if [[ -d "/usr/share/themes/Dracula/assets" ]]; then
            cp -r "/usr/share/themes/Dracula/assets" "${CONFIG_DIR}/gtk-4.0/"
        fi
    fi

    # Set theme via gsettings if available
    if command -v gsettings &>/dev/null; then
        gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark' 2>/dev/null || true
        gsettings set org.gnome.desktop.interface gtk-theme "Dracula" 2>/dev/null || true
        gsettings set org.gnome.desktop.interface icon-theme "Dracula" 2>/dev/null || true
        gsettings set org.gnome.desktop.interface cursor-theme "Bibata-Modern-Ice" 2>/dev/null || true
    fi

    log_info "Dracula theme installed successfully."
}

install_sddm_theme() {
    if command -v systemctl &>/dev/null; then
        enable_system_units sddm.service
    fi

    # The theme lives on GitHub only. Clone into a staging dir first: never
    # remove the currently installed theme before a replacement is available.
    local dest="${XDG_CACHE_HOME:-$HOME/.cache}/sddm-arch-mauve"
    local staging="${TEMP_DIR}/sddm-arch-mauve"
    if ! git clone -q --depth 1 https://github.com/hoangvangioi/sddm-arch-mauve.git "${staging}"; then
        log_warn "could not fetch the theme repo, keeping the existing theme."
        return 0
    fi
    rm -rf "${dest}"
    if (cd "${staging}" && ./install.sh); then
        log_info "SDDM theme installed."
    else
        log_warn "theme install failed; the previous theme was removed."
        return 1
    fi
}

install_grub_theme() {
    log_info "Installing GRUB Bootloader theme..."
    local grub_dir="${TEMP_DIR}/arch-grub-theme"
    git_clone_if_not_exists "https://github.com/hoangvangioi/arch-grub-theme.git" "${grub_dir}"

    if [[ -f "${grub_dir}/install.sh" ]]; then
        (cd "${grub_dir}" && ./install.sh)
        log_info "GRUB theme installed."
    else
        log_warn "GRUB theme install script not found."
    fi
}

enable_services() {
    log_info "Enabling system services..."
    enable_system_units bluetooth.service NetworkManager.service systemd-timesyncd.service
    log_info "PipeWire user services..."
    enable_user_units pipewire.service pipewire-pulse.service wireplumber.service
}

enable_pipewire() {
    enable_user_units pipewire.service pipewire-pulse.service wireplumber.service
}

enable_bluetooth() { enable_system_units bluetooth.service; }
enable_network()   { enable_system_units NetworkManager.service; }

make_scripts_executable() {
    if [[ -d "${SCRIPTS_DIR}" ]]; then
        sudo find "${SCRIPTS_DIR}" -maxdepth 1 -type f -exec chmod +x {} +
    fi
}

# ============================================
# Item registry
# Each item = packages (pacman/AUR) + config + optional hook.
# Registry is data-driven so any single item can be installed/configured on its own.
# ============================================
# id | category | description | pacman | aur | config | hook | deps
# category drives the menu bundles; hook is a function name; deps is a
# category that this item needs (e.g. fcitx5 -> desktop).
declare -A ITEM_CATEGORY ITEM_DESC ITEM_PACMAN ITEM_AUR ITEM_CONFIG ITEM_HOOK ITEM_DEPS
ITEMS=()

add_item() {
    local id="$1" category="$2" desc="$3" pacman="${4:-}" aur="${5:-}" config="${6:-}" hook="${7:-}" deps="${8:-}"
    ITEMS+=("${id}")
    ITEM_CATEGORY["${id}"]="${category}"
    ITEM_DESC["${id}"]="${desc}"
    ITEM_PACMAN["${id}"]="${pacman}"
    ITEM_AUR["${id}"]="${aur}"
    ITEM_CONFIG["${id}"]="${config}"
    ITEM_HOOK["${id}"]="${hook}"
    ITEM_DEPS["${id}"]="${deps}"
}

add_item sys_update     system   "System update (pacman -Syu + keyring)" "" "" "" "system_update"
add_item yay            system   "Install yay (AUR helper)" "" "" "" "install_yay"
# perl is a common AUR build-time dependency (and is not in base-devel),
# so include it in the base tools installed before the AUR phase.
add_item base_tools     system   "Base tools (base-devel, curl, git, wget, perl)" "base-devel curl git wget perl"
add_item dirs           system   "Create default directories (~/.config, Pictures...)" "" "" "" "create_default_directories"
add_item backup         system   "Back up existing configs" "" "" "" "create_backup"
add_item scripts        system   "Install utility scripts to /usr/local/bin" \
    "" "" "bin::sudo:/usr/local/bin" "make_scripts_executable"
add_item services       system   "Enable services (bluetooth, NetworkManager, PipeWire)" "" "" "" "enable_services"
add_item zsh            tail     "Zsh + Starship + plugins (set as default shell)" \
    "zsh starship zoxide zsh-autosuggestions zsh-syntax-highlighting zsh-completions zsh-history-substring-search" "zsh-you-should-use" ".zshrc::~/.zshrc config/starship.toml::~/.config/starship.toml" "configure_zsh"
add_item alacritty      desktop  "Alacritty terminal" "alacritty" "" "config/alacritty::~/.config/alacritty"
add_item i3             desktop  "i3-wm + autotiling + config" \
    "i3-wm autotiling xclip" "" "config/i3::~/.config/i3 .xprofile::~/.xprofile"
add_item picom          desktop  "Compositor picom" "picom" "" "config/picom::~/.config/picom"
add_item polybar        desktop  "Polybar status bar" "polybar" "" "config/polybar::~/.config/polybar"
add_item rofi           desktop  "Rofi application launcher" "rofi" "" "config/rofi::~/.config/rofi"
add_item dunst          desktop  "Dunst notification daemon" "dunst libnotify" "" "config/dunst::~/.config/dunst"
add_item i3lock         desktop  "i3lock-color + i3-resurrect + xss-lock" "xss-lock" "i3lock-color i3-resurrect"
add_item xorg           desktop  "Xorg, xinit & ARandR" "xorg-server xorg-xinit xf86-video-vesa arandr"
add_item wallpaper      desktop  "Wallpaper + feh" "feh" "" "wallpapers::~/Pictures/wallpapers"
add_item screenshot     desktop  "Screenshots & recording" "maim slop ffmpeg flameshot xdotool"
add_item brightness     desktop  "Screen brightness & color temperature" \
    "brightnessctl gammastep" "" "config/gammastep::~/.config/gammastep"
add_item fcitx5         tail     "Fcitx5 + Bamboo (Vietnamese input)" \
    "fcitx5 fcitx5-bamboo fcitx5-gtk fcitx5-qt" "" "config/fcitx5::~/.config/fcitx5" "" "desktop"
add_item pipewire       audio    "PipeWire audio stack + firmware" \
    "pipewire pipewire-alsa pipewire-pulse pipewire-jack wireplumber alsa-utils sof-firmware" "" "" "enable_pipewire"
add_item audio_utils    audio    "Audio utilities (pulsemixer, pavucontrol, cava)" \
    "pulsemixer pavucontrol cava lxappearance" "" "config/cava::~/.config/cava"
add_item bluetooth      system   "Bluetooth (bluez + enable service)" "bluez bluez-utils" "" "" "enable_bluetooth"
add_item network        system   "NetworkManager + applet" "networkmanager network-manager-applet wmctrl" "" "" "enable_network"
add_item nemo           files    "Nemo file manager" "nemo"
add_item yazi           files    "Yazi terminal file manager" "yazi"
add_item archive        cli      "Archive & filesystem (unzip, 7zip, ntfs-3g)" "unzip 7zip ntfs-3g xdg-utils"
add_item cli_utils      cli      "CLI utilities (jq, ripgrep, fd, fzf, bat, eza...)" \
    "bc jq ripgrep fd fzf bat eza tree pacman-contrib reflector"
add_item btop           system   "btop system monitor" "btop" "" "config/btop::~/.config/btop"
add_item fastfetch      system   "fastfetch system info" "fastfetch" "" "config/fastfetch::~/.config/fastfetch"
add_item power          desktop  "Power management (upower)" "upower"
add_item edge_beta      tail     "Microsoft Edge Beta" "" "microsoft-edge-beta-bin" "" "enable_edge_autoscroll"
add_item librewolf      tail     "LibreWolf browser + config" "librewolf" "" "" "deploy_librewolf_config"
add_item spotify        tail     "Spotify (AUR) + Spicetify config" \
    "" "spotify spicetify-cli" "config/spicetify/Themes::~/.config/spicetify/Themes config/spicetify/Extensions::~/.config/spicetify/Extensions" "configure_spicetify"
add_item playerctl      desktop  "playerctl (media keys)" "playerctl"
add_item neovim         tail     "Neovim + LazyVim config" "neovim" "" "config/nvim::~/.config/nvim" "" "cli"
add_item zathura        files    "Zathura PDF viewer" "zathura zathura-pdf-mupdf" "" "config/zathura::~/.config/zathura"
add_item dracula        theme    "Dracula GTK theme + icons (AUR)" \
    "" "dracula-gtk-theme dracula-icons-theme bibata-cursor-theme-bin" "config/gtk-3.0::~/.config/gtk-3.0" "apply_gtk_theme"
add_item fonts          theme    "Fonts & icon theme (Nerd, Noto, Papirus)" \
    "ttf-jetbrains-mono-nerd ttf-iosevka-nerd ttf-nerd-fonts-symbols-mono noto-fonts noto-fonts-cjk noto-fonts-emoji papirus-icon-theme"
add_item sddm           tail     "SDDM + theme Arch Mauve" \
    "sddm qt6-declarative qt6-svg qt6-multimedia qt6-virtualkeyboard" "" "" "install_sddm_theme"
add_item grub           tail     "GRUB bootloader theme" "" "" "" "install_grub_theme"

category_items() {
    local target="$1" id
    for id in "${ITEMS[@]}"; do
        if [[ "${ITEM_CATEGORY[$id]}" == "${target}" ]]; then
            printf '%s\n' "${id}"
        fi
    done
}

# Directories covered by the backup hook, derived from the registry so a
# new config entry does not also require editing a second static list.
# Only ~/.config entries are included; dotfiles outside it are handled
# explicitly in create_backup().
config_backup_dirs() {
    local id token src
    local -a out=()
    for id in "${ITEMS[@]}"; do
        while IFS= read -r token; do
            [[ -n "${token}" ]] || continue
            src="${token%%::*}"
            if [[ "${src}" == config/* ]]; then
                src="${src#config/}"
                src="${src%%/*}"
                if [[ -n "${src}" ]] && ! contains "${src}" "${out[@]}"; then
                    out+=("${src}")
                fi
            fi
        done < <(split_words "${ITEM_CONFIG[$id]:-}")
    done
    printf '%s\n' "${out[@]}"
}

# Bundles are derived from ITEM_CATEGORY via category_items() — no separate
# item lists to keep in sync. MENU_BUNDLES sets display order and labels.
# Optional components such as fcitx5 are not forced by the system bundle.
MENU_BUNDLES=(system desktop audio cli files theme)
declare -A BUNDLE_LABELS=(
    [system]="System & Utilities — base, Bluetooth, NetworkManager, monitors"
    [desktop]="Desktop & Window Manager — i3 bundle incl. Alacritty"
    [audio]="Audio & Multimedia — PipeWire stack + utilities"
    [files]="Files & Documents — Nemo, Yazi, Zathura"
    [cli]="CLI Tools — archive + command-line utilities"
    [theme]="Theme — Dracula, cursor, fonts"
)

# Tail items are listed one by one after all MENU_BUNDLES (theme included)
# in exactly this order; their category is “tail” in the registry above.
TAIL_STANDALONE_ITEMS=(
    zsh neovim fcitx5 librewolf spotify edge_beta sddm grub
)

# Sanity-check the registry before doing anything: every hook name must be
# a defined function, and every category must be a known bundle or “tail”.
validate_registry() {
    local id hook category ok=0
    for id in "${ITEMS[@]}"; do
        hook="${ITEM_HOOK[$id]:-}"
        if [[ -n "${hook}" ]] && ! declare -F "${hook}" >/dev/null; then
            log_error "Registry error: missing hook function '${hook}' for item '${id}'"
            ok=1
        fi
        category="${ITEM_CATEGORY[$id]:-}"
        if [[ "${category}" != "tail" ]] && ! contains "${category}" "${MENU_BUNDLES[@]}"; then
            log_error "Registry error: unknown category '${category}' for item '${id}'"
            ok=1
        fi
    done
    return "${ok}"
}

# ============================================
# Selection UI (gum)
# ============================================
format_item_label() {
    local id="$1"
    local tags=""
    [[ -n "${ITEM_PACMAN[$id]:-}" ]] && tags+="pacman "
    [[ -n "${ITEM_AUR[$id]:-}" ]] && tags+="AUR "
    [[ -n "${ITEM_CONFIG[$id]:-}" ]] && tags+="config "
    tags="${tags% }"

    # Display text only; label_to_selector maps it back to a selector.
    printf '%s (%s)' "${ITEM_DESC[$id]}" "${tags:-action}"
}

# Prints the labels chosen by the user, one per line.
choose_from_list() {
    local header="$1"
    shift
    local -a labels=("$@")
    ((${#labels[@]})) || return 1

    # Short checklist only, so no search/filter is needed:
    # x toggles an entry, Ctrl+A selects all, Enter confirms.
    # Do not add --ordered: despite its help text, gum then sorts the
    # displayed options alphabetically (verified in a PTY), breaking
    # the intentional menu order above.
    local out
    local -a args=(choose --no-limit --height 24 --header "${header}"
        -- "${labels[@]}")
    # With `curl ... | bash`, stdin is the script itself, so gum needs /dev/tty.
    if [[ ! -t 0 ]] && : 2>/dev/null </dev/tty; then
        out=$(gum "${args[@]}" </dev/tty) || return 1
    else
        out=$(gum "${args[@]}") || return 1
    fi
    printf '%s\n' "${out}"
}

contains() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        [[ "${item}" == "${needle}" ]] && return 0
    done
    return 1
}

SELECTED_ITEMS=()

# Append any not-yet-selected items, and say so once if anything was added.
add_missing_items() {
    local reason="$1"
    shift
    local before=${#SELECTED_ITEMS[@]}
    local candidate
    for candidate in "$@"; do
        if contains "${candidate}" "${ITEMS[@]}" && ! contains "${candidate}" "${SELECTED_ITEMS[@]}"; then
            SELECTED_ITEMS+=("${candidate}")
        fi
    done
    if ((${#SELECTED_ITEMS[@]} > before)); then
        log_info "Adding ${reason} automatically."
    fi
}

# Expands menu selectors (MENU_BUNDLES) and item IDs into SELECTED_ITEMS,
# deduplicated and in order, then applies one-way ITEM_DEPS.
expand_selection() {
    local selector candidate dep title id
    local -a candidates=() dep_items=()
    SELECTED_ITEMS=()

    for selector in "$@"; do
        if contains "${selector}" "${MENU_BUNDLES[@]}"; then
            mapfile -t candidates < <(category_items "${selector}")
        elif contains "${selector}" "${ITEMS[@]}"; then
            candidates=("${selector}")
        else
            log_warn "Skipping invalid choice: ${selector}"
            candidates=()
        fi

        for candidate in "${candidates[@]}"; do
            if contains "${candidate}" "${ITEMS[@]}" && ! contains "${candidate}" "${SELECTED_ITEMS[@]}"; then
                SELECTED_ITEMS+=("${candidate}")
            fi
        done
    done

    # One-way dependencies from ITEM_DEPS: picking an item pulls in the
    # category it needs (the reverse never happens — e.g. Desktop does not
    # force Fcitx5, and CLI Tools does not force Neovim).
    local -a initial=("${SELECTED_ITEMS[@]}")
    for id in "${initial[@]}"; do
        dep="${ITEM_DEPS[$id]:-}"
        [[ -n "${dep}" ]] || continue
        mapfile -t dep_items < <(category_items "${dep}")
        title="${BUNDLE_LABELS[$dep]:-${dep}}"
        title="${title%% — *}"
        add_missing_items "${title} (required by ${id})" "${dep_items[@]}"
    done
}

interactive_select() {
    # Labels are display text only; label_to_selector maps them back to
    # bundle/item selectors. Bundles first, then tail standalone items.
    local -a item_labels=()
    local -A label_to_selector=()
    local label id bundle
    for bundle in "${MENU_BUNDLES[@]}"; do
        label="${BUNDLE_LABELS[$bundle]}"
        item_labels+=("${label}")
        label_to_selector["${label}"]="${bundle}"
    done

    for id in "${TAIL_STANDALONE_ITEMS[@]}"; do
        label="$(format_item_label "${id}")"
        item_labels+=("${label}")
        label_to_selector["${label}"]="${id}"
    done

    local out=""
    if ! out=$(choose_from_list "Select options to install" "${item_labels[@]}"); then
        return 1
    fi

    local -a selectors=()
    local chosen
    while IFS= read -r chosen; do
        [[ -n "${chosen}" ]] || continue
        if [[ -n "${label_to_selector[${chosen}]:-}" ]]; then
            selectors+=("${label_to_selector[${chosen}]}")
        else
            log_warn "Skipping invalid choice: ${chosen}"
        fi
    done <<<"${out}"
    ((${#selectors[@]})) || { log_warn "Nothing was selected."; return 1; }

    expand_selection "${selectors[@]}"

    ((${#SELECTED_ITEMS[@]})) || { log_warn "No valid package/config was selected."; return 1; }
}

show_plan() {
    local -a pacman_count=() aur_count=() config_count=() part=()
    local id
    for id in "${SELECTED_ITEMS[@]}"; do
        mapfile -t part < <(split_words "${ITEM_PACMAN[$id]:-}")
        if ((${#part[@]})); then pacman_count+=("${part[@]}"); fi
        mapfile -t part < <(split_words "${ITEM_AUR[$id]:-}")
        if ((${#part[@]})); then aur_count+=("${part[@]}"); fi
        mapfile -t part < <(split_words "${ITEM_CONFIG[$id]:-}")
        if ((${#part[@]})); then config_count+=("${part[@]}"); fi
    done
    log_info "Plan: ${#SELECTED_ITEMS[@]} selected (${#pacman_count[@]} pacman, ${#aur_count[@]} AUR, ${#config_count[@]} config entries)."
}

# ============================================
# Execution
# ============================================
run_items() {
    # Phases: (1) collect packages/configs/hooks, (2) PRE_HOOKS,
    # (3) pacman, (4) AUR via yay, (5) deploy configs, (6) remaining hooks.
    local -a pacman_list=() aur_list=() configs=() hooks=()
    local id hook p token

    for id in "$@"; do
        if ! contains "${id}" "${ITEMS[@]}"; then
            log_error "Unknown package/config: ${id}"
            return 1
        fi

        local -a part=()
        mapfile -t part < <(split_words "${ITEM_PACMAN[$id]:-}")
        if ((${#part[@]})); then pacman_list+=("${part[@]}"); fi
        mapfile -t part < <(split_words "${ITEM_AUR[$id]:-}")
        if ((${#part[@]})); then aur_list+=("${part[@]}"); fi
        mapfile -t part < <(split_words "${ITEM_CONFIG[$id]:-}")
        if ((${#part[@]})); then configs+=("${part[@]}"); fi

        hook="${ITEM_HOOK[$id]:-}"
        [[ -n "${hook}" ]] && hooks+=("${hook}")
    done

    log_info "Total: ${#pacman_list[@]} pacman packages, ${#aur_list[@]} AUR packages, ${#configs[@]} config entries."

    # Phase 2: PRE_HOOKS (system_update/create_default_directories/create_backup) must run first.
    for hook in "${hooks[@]}"; do
        if contains "${hook}" "${PRE_HOOKS[@]}"; then
            "${hook}"
        fi
    done

    if ((${#pacman_list[@]})); then
        log_info "Installing ${#pacman_list[@]} packages with pacman..."
        sudo pacman -S --noconfirm --needed "${pacman_list[@]}"
    fi

    if ((${#aur_list[@]})); then
        if ! command -v yay &>/dev/null; then
            log_warn "AUR packages need yay — installing yay first..."
            install_yay
        fi

        # i3lock-color provides/conflicts with i3lock; remove the old package
        # first so a previous installation does not block the upgrade.
        local need_i3lock=0
        for p in "${aur_list[@]}"; do
            [[ "${p}" == "i3lock-color" ]] && need_i3lock=1
        done
        if ((need_i3lock)); then
            sudo pacman -Rns --noconfirm i3lock 2>/dev/null || true
        fi

        log_info "Installing ${#aur_list[@]} packages with yay..."
        yay -S --noconfirm --needed "${aur_list[@]}"
    fi

    if ((${#configs[@]})); then
        log_info "Deploying ${#configs[@]} config entries..."
        for token in "${configs[@]}"; do
            deploy_config "${token}"
        done
    fi

    # Phase 6: every remaining hook configures/enables what was just
    # installed. Isolate failures: one bad hook must not stop the others;
    # main() reports FAILED_HOOKS at the end.
    for hook in "${hooks[@]}"; do
        if ! contains "${hook}" "${PRE_HOOKS[@]}"; then
            if ! "${hook}"; then
                FAILED_HOOKS+=("${hook}")
                log_warn "Hook failed: ${hook}"
            fi
        fi
    done
}

# ============================================
# Error Handler
# ============================================
error_handler() {
    local line_no="$1"
    local error_code="$2"
    log_error "Error at line ${line_no}: exit code ${error_code}"
    log_error "Check log: ${LOG_FILE}"
}
trap 'error_handler ${LINENO} $?' ERR

main() {
    if [[ "${EUID}" -eq 0 ]]; then
        log_error "Do not run this script as root. Use a regular user with sudo access."
        exit 1
    fi

    # gum may leave the terminal in raw mode if interrupted → the password
    # would be garbled. Reset the terminal before sudo asks for it.
    [[ -t 0 ]] && stty sane 2>/dev/null || true

    validate_registry || exit 1

    # gum (and its one sudo authentication, if missing) comes before the
    # menu; pressing Enter in the menu starts the installation.
    ensure_gum || exit 1
    interactive_select || exit 0
    show_plan

    [[ -t 0 ]] && stty sane 2>/dev/null || true
    ensure_sudo || exit 1

    run_items "${SELECTED_ITEMS[@]}"

    local saved_log
    saved_log=$(save_log)

    log_info "Setup complete! (${#SELECTED_ITEMS[@]} package/config entries selected)"
    if [[ -n "${saved_log:-}" ]]; then
        log_info "Log saved to: ${saved_log}"
    fi
    log_info "Please reboot your system to apply all changes."

    if ((${#FAILED_HOOKS[@]})); then
        log_error "Some post-install hooks failed: ${FAILED_HOOKS[*]}"
        exit 1
    fi
}

# Only run when executed directly (keeps the file sourceable for tests).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
