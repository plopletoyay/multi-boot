#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)"
SRC_BOOT="$SCRIPT_DIR/boot"
SRC_LIB_DIR="$SCRIPT_DIR/lib"

BIN_DIR="/usr/local/bin"
BIN_PATH="$BIN_DIR/boot"
SYS_LIB_DIR="/usr/local/lib/multi-boot"
LIBEXEC_DIR="/usr/local/libexec"
HELPER_PATH="$LIBEXEC_DIR/multiboot-efi-read"
SUDOERS_DIR="/etc/sudoers.d"
SUDOERS_PATH="$SUDOERS_DIR/multiboot"
LEGACY_SUDOERS_PATH="$SUDOERS_DIR/efiboot-next"
SYS_STATE_DIR="/var/lib/multiboot"
SYS_MANIFEST="$SYS_STATE_DIR/system-files.manifest"

SYS_PROFILE_SH="/etc/profile.d/multiboot.sh"
SYS_PROFILE_CSH="/etc/profile.d/multiboot.csh"
SYS_BASH_COMP_DIR="/usr/local/share/bash-completion/completions"
SYS_BASH_COMP="$SYS_BASH_COMP_DIR/boot"
SYS_ZSH_COMP_DIR="/usr/local/share/zsh/site-functions"
SYS_ZSH_COMP="$SYS_ZSH_COMP_DIR/_boot"
SYS_FISH_FUNC_DIR="/usr/share/fish/vendor_functions.d"
SYS_FISH_FUNC="$SYS_FISH_FUNC_DIR/boot.fish"
SYS_FISH_COMP_DIR="/usr/share/fish/vendor_completions.d"
SYS_FISH_COMP="$SYS_FISH_COMP_DIR/boot.fish"

readonly -a LIB_SH_FILES=(
    "core.sh"
    "windows_detect.sh"
    "macos_detect.sh"
    "linux_detect.sh"
    "unix_detect.sh"
    "scanners.sh"
    "ui_render.sh"
    "boot_actions.sh"
)
readonly -a LIB_PY_FILES=(
    "binary_helper.py"
)

resolve_initial_target_user() {
    local candidate="" login_uid=""
    if (( EUID != 0 )); then
        id -un 2>/dev/null || printf '%s' "${USER:-$EUID}"
        return 0
    fi
    if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" && "$SUDO_USER" != "0" ]]; then
        printf '%s' "$SUDO_USER"
        return 0
    fi
    if [[ -n "${DOAS_USER:-}" && "$DOAS_USER" != "root" && "$DOAS_USER" != "0" ]]; then
        printf '%s' "$DOAS_USER"
        return 0
    fi
    if [[ -n "${PKEXEC_UID:-}" && "$PKEXEC_UID" =~ ^[0-9]+$ && "$PKEXEC_UID" != "0" ]]; then
        printf '%s' "$PKEXEC_UID"
        return 0
    fi
    if command -v logname >/dev/null 2>&1; then
        candidate="$(logname 2>/dev/null || true)"
        if [[ -n "$candidate" && "$candidate" != "root" && "$candidate" != "0" ]]; then
            printf '%s' "$candidate"
            return 0
        fi
    fi
    if [[ -r /proc/self/loginuid ]]; then
        login_uid="$(tr -d '[:space:]' < /proc/self/loginuid 2>/dev/null || true)"
        if [[ "$login_uid" =~ ^[0-9]+$ && "$login_uid" != "0" && "$login_uid" != "4294967295" ]]; then
            printf '%s' "$login_uid"
            return 0
        fi
    fi
    printf '%s' "${USER:-$(id -un)}"
}

TARGET_USER="$(resolve_initial_target_user)"
PASSWD_RECORD=""
if command -v getent >/dev/null 2>&1; then
    PASSWD_RECORD="$(getent passwd "$TARGET_USER" 2>/dev/null || true)"
fi
if [[ -z "$PASSWD_RECORD" ]]; then
    if [[ "$TARGET_USER" =~ ^[0-9]+$ ]]; then
        PASSWD_RECORD="$(awk -F: -v uid="$TARGET_USER" '$3 == uid { print; exit }' /etc/passwd 2>/dev/null || true)"
    else
        PASSWD_RECORD="$(awk -F: -v user="$TARGET_USER" '$1 == user { print; exit }' /etc/passwd 2>/dev/null || true)"
    fi
fi
if [[ -z "$PASSWD_RECORD" ]]; then
    printf '%s\n' "Unable to resolve the target user account." >&2
    exit 1
fi

TARGET_USER="${PASSWD_RECORD%%:*}"
TARGET_UID="$(printf '%s\n' "$PASSWD_RECORD" | cut -d: -f3)"
TARGET_GID="$(printf '%s\n' "$PASSWD_RECORD" | cut -d: -f4)"
TARGET_HOME="$(printf '%s\n' "$PASSWD_RECORD" | cut -d: -f6)"
TARGET_SHELL="$(printf '%s\n' "$PASSWD_RECORD" | cut -d: -f7)"
TARGET_GROUP="$(id -gn "$TARGET_USER" 2>/dev/null || true)"
if [[ -z "$TARGET_GROUP" ]] && command -v getent >/dev/null 2>&1; then
    TARGET_GROUP="$(getent group "$TARGET_GID" 2>/dev/null | cut -d: -f1 || true)"
fi
[[ -n "$TARGET_GROUP" ]] || TARGET_GROUP="$TARGET_USER"
[[ -n "$TARGET_HOME" ]] || TARGET_HOME="/root"
if [[ "$TARGET_HOME" != "/" ]]; then
    TARGET_HOME="${TARGET_HOME%/}"
fi
if [[ "$TARGET_HOME" == *$'\n'* || "$TARGET_HOME" == *$'\r'* ]]; then
    printf '%s\n' "Invalid control characters in target user home directory path." >&2
    exit 1
fi

HOME_PREFIX="$TARGET_HOME"
[[ "$HOME_PREFIX" == "/" ]] && HOME_PREFIX=""

FISH_DIR="$HOME_PREFIX/.config/fish"
FISH_FUNC_DIR="$FISH_DIR/functions"
FISH_COMP_DIR="$FISH_DIR/completions"
FISH_DATA_DIR="$HOME_PREFIX/.local/share/fish"
ZSH_COMP_DIR="$HOME_PREFIX/.zsh/completions"
BASH_COMP_DIR="$HOME_PREFIX/.local/share/bash-completion/completions"
NU_DIR="$HOME_PREFIX/.config/nushell"
ELVISH_DIR="$HOME_PREFIX/.config/elvish"
ELVISH_LIB_DIR="$ELVISH_DIR/lib"
XONSH_DIR="$HOME_PREFIX/.config/xonsh"
XONSH_RCD_DIR="$XONSH_DIR/rc.d"
PWSH_DIR="$HOME_PREFIX/.config/powershell"
OILS_DIR="$HOME_PREFIX/.config/oils"
ION_DIR="$HOME_PREFIX/.config/ion"
STATE_DIR="$HOME_PREFIX/.local/share/multiboot"
STATE_FILE="$STATE_DIR/installed-directives"
CACHE_DIR="$HOME_PREFIX/.cache/multiboot"

if [[ -z "${NO_COLOR:-}" && -t 1 && "${TERM:-dumb}" != "dumb" ]]; then
    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    RED=$'\033[1;31m'
    GREEN=$'\033[1;32m'
    YELLOW=$'\033[1;33m'
    BLUE=$'\033[1;34m'
    CYAN=$'\033[1;36m'
    RESET=$'\033[0m'
else
    BOLD=""
    DIM=""
    RED=""
    GREEN=""
    YELLOW=""
    BLUE=""
    CYAN=""
    RESET=""
fi

APT_UPDATED=0
SUDO_AUTHENTICATED=0
AUTO_YES=0
EFI_BIN=""
MCOPY_BIN=""
MDIR_BIN=""
PYTHON_BIN=""
SYSTEMCTL_BIN=""
LOGINCTL_BIN=""
BOOTCTL_BIN=""
GRUB_REBOOT_BIN=""
REBOOT_BIN=""
VISUDO_BIN=""
NTFSCAT_BIN=""
DEBUGFS_BIN=""
_ACTIVE_CLEANUP_DIR=""

declare -A BIN_CACHE=()
declare -A DETECTED_SHELLS=()

cleanup_active_state() {
    if [[ -n "${_ACTIVE_CLEANUP_DIR:-}" && -d "$_ACTIVE_CLEANUP_DIR" ]]; then
        rm -rf -- "$_ACTIVE_CLEANUP_DIR" 2>/dev/null || true
    fi
    _ACTIVE_CLEANUP_DIR=""
    if (( EUID != 0 && SUDO_AUTHENTICATED == 1 )); then
        sudo -k 2>/dev/null || true
        SUDO_AUTHENTICATED=0
    fi
}

trap cleanup_active_state EXIT INT TERM HUP

say() {
    printf '%b\n' "$*"
}

authenticate_root() {
    if (( EUID == 0 )); then
        return 0
    fi
    if ! command -v sudo >/dev/null 2>&1; then
        say "${RED}[!] sudo is required for privileged system operations.${RESET}"
        return 1
    fi
    if sudo -v; then
        SUDO_AUTHENTICATED=1
        return 0
    fi
    return 1
}

run_root() {
    if (( EUID == 0 )); then
        "$@"
    else
        sudo -- "$@"
    fi
}

is_trusted_root_binary() {
    local target="${1:-}"
    local resolved="" current="" owner="" gid="" group="" mode=""
    [[ -n "$target" && "$target" == /* && -f "$target" && -x "$target" ]] || return 1
    resolved="$(readlink -f -- "$target" 2>/dev/null || true)"
    [[ -n "$resolved" && "$resolved" == /* && -f "$resolved" && -x "$resolved" ]] || return 1
    for current in "$target" "$resolved"; do
        while [[ -n "$current" ]]; do
            [[ -e "$current" || -L "$current" ]] || return 1
            owner="$(stat -c '%u' -- "$current" 2>/dev/null || printf '1')"
            [[ "$owner" == "0" ]] || return 1
            if [[ -L "$current" ]]; then
                [[ -e "$current" ]] || return 1
                mode="$(stat -L -c '%a' -- "$current" 2>/dev/null || printf '777')"
                gid="$(stat -L -c '%g' -- "$current" 2>/dev/null || printf '1')"
                group="$(stat -L -c '%G' -- "$current" 2>/dev/null || printf '')"
            else
                mode="$(stat -c '%a' -- "$current" 2>/dev/null || printf '777')"
                gid="$(stat -c '%g' -- "$current" 2>/dev/null || printf '1')"
                group="$(stat -c '%G' -- "$current" 2>/dev/null || printf '')"
            fi
            (( (8#$mode & 8#0002) == 0 )) || return 1
            if (( (8#$mode & 8#0020) != 0 )); then
                if [[ "$gid" != "0" && !( "$current" == /usr/local* && "$group" == "staff" ) ]]; then
                    return 1
                fi
            fi
            [[ "$current" == "/" ]] && break
            current="$(dirname -- "$current")"
        done
    done
    return 0
}

resolve_binary() {
    local name="${1:-}"
    [[ -n "$name" ]] || return 1
    if [[ -n "${BIN_CACHE[$name]+x}" ]]; then
        [[ -n "${BIN_CACHE[$name]}" ]] || return 1
        printf '%s' "${BIN_CACHE[$name]}"
        return 0
    fi
    local path="" dir="" seen="|"
    local -a search_dirs=("/usr/bin" "/usr/sbin" "/bin" "/sbin" "/usr/local/bin" "/usr/local/sbin" "/run/current-system/sw/bin" "/nix/var/nix/profiles/default/bin")
    local -a path_dirs=()
    IFS=':' read -ra path_dirs <<< "${PATH:-}"
    if (( ${#path_dirs[@]} > 0 )); then
        for dir in "${path_dirs[@]}"; do
            [[ -n "$dir" && "$dir" == /* ]] && search_dirs+=("$dir")
        done
    fi
    for dir in "${search_dirs[@]}"; do
        [[ "$seen" == *"|${dir}|"* ]] && continue
        seen+="${dir}|"
        path="${dir%/}/$name"
        if is_trusted_root_binary "$path"; then
            BIN_CACHE[$name]="$path"
            printf '%s' "$path"
            return 0
        fi
    done
    BIN_CACHE[$name]=""
    return 1
}

diagnose_binary() {
    local name="$1"
    local found_untrusted="" dir="" owner="" mode=""
    local -a search_dirs=("/usr/bin" "/usr/sbin" "/bin" "/sbin" "/usr/local/bin" "/usr/local/sbin")
    for dir in "${search_dirs[@]}"; do
        if [[ -e "$dir/$name" || -L "$dir/$name" ]]; then
            found_untrusted="$dir/$name"
            break
        fi
    done
    if [[ -z "$found_untrusted" ]]; then
        found_untrusted="$(command -v -- "$name" 2>/dev/null || true)"
    fi
    if [[ -z "$found_untrusted" ]]; then
        printf 'not found on system'
        return 0
    fi
    if [[ ! -e "$found_untrusted" ]]; then
        printf 'broken symlink at %s' "$found_untrusted"
        return 0
    fi
    owner="$(stat -c '%u' -- "$found_untrusted" 2>/dev/null || printf '?')"
    mode="$(stat -L -c '%a' -- "$found_untrusted" 2>/dev/null || printf '?')"
    printf 'untrusted path %s (uid=%s, mode=%s)' "$found_untrusted" "$owner" "$mode"
}

run_as_target_user() {
    if (( EUID != 0 )) || [[ "$TARGET_UID" == "0" ]]; then
        "$@"
        return $?
    fi
    local runuser_bin="" su_bin="" bash_bin="" cmd_str="" arg=""
    runuser_bin="$(resolve_binary runuser 2>/dev/null || true)"
    if [[ -n "$runuser_bin" ]]; then
        "$runuser_bin" -u "$TARGET_USER" -- "$@"
        return $?
    fi
    su_bin="$(resolve_binary su 2>/dev/null || true)"
    bash_bin="$(resolve_binary bash 2>/dev/null || printf '/bin/bash')"
    if [[ -n "$su_bin" ]]; then
        for arg in "$@"; do
            cmd_str+="$(printf '%q ' "$arg")"
        done
        cmd_str="${cmd_str% }"
        "$su_bin" -s "$bash_bin" "$TARGET_USER" -c "$cmd_str"
        return $?
    fi
    return 1
}

detect_all_shells() {
    DETECTED_SHELLS=()
    local line="" bin="" base="" dir=""
    local -a shell_names=(bash zsh fish nu elvish xonsh pwsh tcsh csh ksh ksh93 mksh oksh pdksh dash ash osh ysh ion murex)
    local -a extra_dirs=("/bin" "/usr/bin" "/usr/local/bin" "/sbin" "/usr/sbin" "/opt/homebrew/bin" "/home/linuxbrew/.linuxbrew/bin" "/run/current-system/sw/bin" "/nix/var/nix/profiles/default/bin" "$HOME_PREFIX/.nix-profile/bin" "$HOME_PREFIX/.local/bin" "$HOME_PREFIX/.cargo/bin")

    if [[ -n "$TARGET_SHELL" ]]; then
        base="${TARGET_SHELL##*/}"
        case "$base" in
            bash|zsh|fish|nu|elvish|xonsh|pwsh|tcsh|csh|ksh|ksh93|mksh|oksh|pdksh|dash|ash|osh|ysh|ion|murex|sh)
                DETECTED_SHELLS["$base"]="$TARGET_SHELL"
                ;;
        esac
    fi

    if [[ -r /etc/shells ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            line="${line%%#*}"
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%"${line##*[![:space:]]}"}"
            [[ -n "$line" && -x "$line" ]] || continue
            base="${line##*/}"
            DETECTED_SHELLS["$base"]="$line"
        done < /etc/shells
    fi

    for base in "${shell_names[@]}"; do
        if [[ -z "${DETECTED_SHELLS[$base]+x}" ]]; then
            bin="$(command -v -- "$base" 2>/dev/null || true)"
            if [[ -n "$bin" && -x "$bin" ]]; then
                DETECTED_SHELLS["$base"]="$bin"
                continue
            fi
            for dir in "${extra_dirs[@]}"; do
                if [[ -x "$dir/$base" ]]; then
                    DETECTED_SHELLS["$base"]="$dir/$base"
                    break
                fi
            done
        fi
    done

    [[ -f "$HOME_PREFIX/.bashrc" || -f "$HOME_PREFIX/.bash_profile" || -f "$HOME_PREFIX/.bash_login" || -d "$BASH_COMP_DIR" ]] && DETECTED_SHELLS["bash"]="${DETECTED_SHELLS[bash]:-/bin/bash}"
    [[ -f "$HOME_PREFIX/.zshrc" || -f "$HOME_PREFIX/.zprofile" || -f "$HOME_PREFIX/.zshenv" || -d "$HOME_PREFIX/.zsh" ]] && DETECTED_SHELLS["zsh"]="${DETECTED_SHELLS[zsh]:-/bin/zsh}"
    [[ -d "$FISH_DIR" ]] && DETECTED_SHELLS["fish"]="${DETECTED_SHELLS[fish]:-/usr/bin/fish}"
    [[ -d "$NU_DIR" ]] && DETECTED_SHELLS["nu"]="${DETECTED_SHELLS[nu]:-/usr/bin/nu}"
    [[ -d "$ELVISH_DIR" ]] && DETECTED_SHELLS["elvish"]="${DETECTED_SHELLS[elvish]:-/usr/bin/elvish}"
    [[ -f "$HOME_PREFIX/.xonshrc" || -d "$XONSH_DIR" ]] && DETECTED_SHELLS["xonsh"]="${DETECTED_SHELLS[xonsh]:-/usr/bin/xonsh}"
    [[ -d "$PWSH_DIR" ]] && DETECTED_SHELLS["pwsh"]="${DETECTED_SHELLS[pwsh]:-/usr/bin/pwsh}"
    [[ -f "$HOME_PREFIX/.tcshrc" ]] && DETECTED_SHELLS["tcsh"]="${DETECTED_SHELLS[tcsh]:-/bin/tcsh}"
    [[ -f "$HOME_PREFIX/.cshrc" ]] && DETECTED_SHELLS["csh"]="${DETECTED_SHELLS[csh]:-/bin/csh}"
    [[ -f "$HOME_PREFIX/.kshrc" ]] && DETECTED_SHELLS["ksh"]="${DETECTED_SHELLS[ksh]:-/bin/ksh}"
    [[ -f "$HOME_PREFIX/.mkshrc" ]] && DETECTED_SHELLS["mksh"]="${DETECTED_SHELLS[mksh]:-/bin/mksh}"
    [[ -d "$OILS_DIR" ]] && DETECTED_SHELLS["osh"]="${DETECTED_SHELLS[osh]:-/usr/bin/osh}"
    [[ -d "$ION_DIR" ]] && DETECTED_SHELLS["ion"]="${DETECTED_SHELLS[ion]:-/usr/bin/ion}"
    [[ -f "$HOME_PREFIX/.murex_profile" || -f "$HOME_PREFIX/.murex_preload" ]] && DETECTED_SHELLS["murex"]="${DETECTED_SHELLS[murex]:-/usr/bin/murex}"
}

has_shell_family() {
    local family="$1"
    case "$family" in
        bash) [[ -n "${DETECTED_SHELLS[bash]+x}" ]] ;;
        zsh) [[ -n "${DETECTED_SHELLS[zsh]+x}" ]] ;;
        fish) [[ -n "${DETECTED_SHELLS[fish]+x}" ]] ;;
        nu) [[ -n "${DETECTED_SHELLS[nu]+x}" ]] ;;
        elvish) [[ -n "${DETECTED_SHELLS[elvish]+x}" ]] ;;
        xonsh) [[ -n "${DETECTED_SHELLS[xonsh]+x}" ]] ;;
        pwsh) [[ -n "${DETECTED_SHELLS[pwsh]+x}" ]] ;;
        tcsh) [[ -n "${DETECTED_SHELLS[tcsh]+x}" || -n "${DETECTED_SHELLS[csh]+x}" ]] ;;
        ksh) [[ -n "${DETECTED_SHELLS[ksh]+x}" || -n "${DETECTED_SHELLS[ksh93]+x}" || -n "${DETECTED_SHELLS[mksh]+x}" || -n "${DETECTED_SHELLS[oksh]+x}" || -n "${DETECTED_SHELLS[pdksh]+x}" ]] ;;
        oils) [[ -n "${DETECTED_SHELLS[osh]+x}" || -n "${DETECTED_SHELLS[ysh]+x}" ]] ;;
        ion) [[ -n "${DETECTED_SHELLS[ion]+x}" ]] ;;
        murex) [[ -n "${DETECTED_SHELLS[murex]+x}" ]] ;;
        posix) [[ -n "${DETECTED_SHELLS[dash]+x}" || -n "${DETECTED_SHELLS[ash]+x}" || -n "${DETECTED_SHELLS[sh]+x}" ]] ;;
        *) return 1 ;;
    esac
}

format_detected_shells_list() {
    detect_all_shells
    local out=""
    has_shell_family bash && out+="Bash, "
    has_shell_family zsh && out+="Zsh, "
    has_shell_family fish && out+="Fish, "
    has_shell_family nu && out+="Nushell, "
    has_shell_family elvish && out+="Elvish, "
    has_shell_family xonsh && out+="Xonsh, "
    has_shell_family pwsh && out+="PowerShell, "
    has_shell_family tcsh && out+="Tcsh/Csh, "
    has_shell_family ksh && out+="Ksh/Mksh, "
    has_shell_family oils && out+="Oils, "
    has_shell_family ion && out+="Ion, "
    has_shell_family murex && out+="Murex, "
    has_shell_family posix && out+="POSIX sh, "
    if [[ -n "$out" ]]; then
        printf '%s' "${out%, }"
    else
        printf 'POSIX sh'
    fi
}

has_pm() {
    command -v -- "$1" >/dev/null 2>&1 || resolve_binary "$1" >/dev/null 2>&1
}

detect_distro_id() {
    local os_id=""
    if [[ -r /etc/os-release ]]; then
        os_id="$(awk -F= '/^ID=/ {gsub(/["'\'']/, "", $2); print tolower($2); exit}' /etc/os-release 2>/dev/null || true)"
    fi
    printf '%s' "${os_id:-linux}"
}

detect_distro_pretty() {
    local pretty=""
    if [[ -r /etc/os-release ]]; then
        pretty="$(awk -F= '/^PRETTY_NAME=/ {sub(/^PRETTY_NAME=/, ""); gsub(/^["'\'']|["'\'']$/, ""); print; exit}' /etc/os-release 2>/dev/null || true)"
    fi
    if [[ -n "$pretty" ]]; then
        printf '%s' "$pretty"
    else
        detect_distro_id
    fi
}

detect_package_manager() {
    local os_id="" os_like=""
    if [[ -r /etc/os-release ]]; then
        os_id="$(awk -F= '/^ID=/ {gsub(/["'\'']/, "", $2); print tolower($2); exit}' /etc/os-release 2>/dev/null || true)"
        os_like="$(awk -F= '/^ID_LIKE=/ {gsub(/["'\'']/, "", $2); print tolower($2); exit}' /etc/os-release 2>/dev/null || true)"
    fi
    if has_pm rpm-ostree && [[ -f /run/ostree-booted ]]; then
        printf 'rpm-ostree'
        return 0
    fi
    case " $os_id $os_like " in
        *" debian "*|*" ubuntu "*|*" linuxmint "*|*" pop "*|*" kali "*|*" elementary "*|*" zorin "*|*" neon "*|*" tuxedo "*|*" parrot "*|*" mx "*)
            if has_pm apt-get; then printf 'apt-get'; return 0; fi ;;
        *" arch "*|*" manjaro "*|*" endeavouros "*|*" cachyos "*|*" garuda "*|*" artix "*|*" steamos "*)
            if has_pm pacman; then printf 'pacman'; return 0; fi ;;
        *" fedora "*|*" rhel "*|*" centos "*|*" rocky "*|*" almalinux "*|*" ol "*|*" nobara "*|*" bazzite "*)
            if has_pm dnf; then printf 'dnf'; return 0; fi
            if has_pm yum; then printf 'yum'; return 0; fi ;;
        *" suse "*|*" opensuse "*|*" sles "*)
            if has_pm zypper; then printf 'zypper'; return 0; fi ;;
        *" alpine "*)
            if has_pm apk; then printf 'apk'; return 0; fi ;;
        *" void "*)
            if has_pm xbps-install; then printf 'xbps-install'; return 0; fi ;;
        *" gentoo "*)
            if has_pm emerge; then printf 'emerge'; return 0; fi ;;
        *" nixos "*)
            if has_pm nix-env; then printf 'nix-env'; return 0; fi ;;
        *" solus "*)
            if has_pm eopkg; then printf 'eopkg'; return 0; fi ;;
        *" clear-linux-os "*)
            if has_pm swupd; then printf 'swupd'; return 0; fi ;;
        *" slackware "*)
            if has_pm slackpkg; then printf 'slackpkg'; return 0; fi ;;
    esac
    if [[ -f /var/lib/dpkg/status ]] && has_pm apt-get; then
        printf 'apt-get'
    elif [[ -d /var/lib/pacman ]] && has_pm pacman; then
        printf 'pacman'
    elif [[ -d /var/lib/rpm ]] && has_pm dnf; then
        printf 'dnf'
    elif [[ -d /var/lib/rpm ]] && has_pm zypper; then
        printf 'zypper'
    elif [[ -d /etc/apk ]] && has_pm apk; then
        printf 'apk'
    elif [[ -d /var/db/xbps ]] && has_pm xbps-install; then
        printf 'xbps-install'
    elif [[ -d /var/lib/rpm ]] && has_pm yum; then
        printf 'yum'
    elif [[ -d /var/db/pkg ]] && has_pm emerge; then
        printf 'emerge'
    elif has_pm apt-get; then
        printf 'apt-get'
    elif has_pm dnf; then
        printf 'dnf'
    elif has_pm pacman; then
        printf 'pacman'
    elif has_pm zypper; then
        printf 'zypper'
    elif has_pm xbps-install; then
        printf 'xbps-install'
    elif has_pm apk; then
        printf 'apk'
    elif has_pm yum; then
        printf 'yum'
    elif has_pm emerge; then
        printf 'emerge'
    elif has_pm eopkg; then
        printf 'eopkg'
    elif has_pm swupd; then
        printf 'swupd'
    elif has_pm nix-env; then
        printf 'nix-env'
    elif has_pm slackpkg; then
        printf 'slackpkg'
    else
        return 1
    fi
}

map_distro_package_name() {
    local logical_pkg="$1"
    local pm="$2"
    case "$logical_pkg" in
        efibootmgr)
            case "$pm" in
                emerge) printf 'sys-boot/efibootmgr' ;;
                nix-env) printf 'nixpkgs.efibootmgr' ;;
                *) printf 'efibootmgr' ;;
            esac
            ;;
        mtools)
            case "$pm" in
                emerge) printf 'sys-fs/mtools' ;;
                nix-env) printf 'nixpkgs.mtools' ;;
                *) printf 'mtools' ;;
            esac
            ;;
        python3)
            case "$pm" in
                pacman) printf 'python' ;;
                emerge) printf 'dev-lang/python' ;;
                nix-env) printf 'nixpkgs.python3' ;;
                swupd) printf 'python3-basic' ;;
                *) printf 'python3' ;;
            esac
            ;;
        sudo)
            case "$pm" in
                emerge) printf 'app-admin/sudo' ;;
                nix-env) printf 'nixpkgs.sudo' ;;
                *) printf 'sudo' ;;
            esac
            ;;
        util-linux)
            case "$pm" in
                emerge) printf 'sys-apps/util-linux' ;;
                nix-env) printf 'nixpkgs.util-linux' ;;
                *) printf 'util-linux' ;;
            esac
            ;;
        *)
            printf '%s' "$logical_pkg"
            ;;
    esac
}

package_binaries_ready() {
    local package="$1"
    case "$package" in
        efibootmgr)
            resolve_binary efibootmgr >/dev/null 2>&1
            ;;
        mtools)
            resolve_binary mcopy >/dev/null 2>&1 && resolve_binary mdir >/dev/null 2>&1
            ;;
        python3)
            resolve_binary python3 >/dev/null 2>&1
            ;;
        sudo)
            resolve_binary visudo >/dev/null 2>&1
            ;;
        util-linux)
            resolve_binary lsblk >/dev/null 2>&1 && resolve_binary blkid >/dev/null 2>&1 && resolve_binary findmnt >/dev/null 2>&1
            ;;
        *)
            return 0
            ;;
    esac
}

install_single_package() {
    local logical_pkg="$1"
    local pm="$2"
    local distro_pkg=""
    distro_pkg="$(map_distro_package_name "$logical_pkg" "$pm")"
    if package_binaries_ready "$logical_pkg"; then
        say "${GREEN}[+] ${logical_pkg} is already installed and verified.${RESET}"
        return 0
    fi
    say "${YELLOW}[*] Installing ${logical_pkg} (package: ${distro_pkg}, manager: ${pm})...${RESET}"
    case "$pm" in
        apt-get)
            if ! run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$distro_pkg" >/dev/null 2>&1; then
                if (( APT_UPDATED == 0 )); then
                    run_root apt-get update -qq >/dev/null 2>&1 || true
                    APT_UPDATED=1
                fi
                run_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$distro_pkg" || return 1
            fi
            if ! package_binaries_ready "$logical_pkg"; then
                run_root env DEBIAN_FRONTEND=noninteractive apt-get install --reinstall -y --no-install-recommends "$distro_pkg" || return 1
            fi
            ;;
        pacman)
            run_root pacman -S --needed --noconfirm "$distro_pkg" || return 1
            if ! package_binaries_ready "$logical_pkg"; then
                run_root pacman -S --noconfirm "$distro_pkg" || return 1
            fi
            ;;
        dnf)
            run_root dnf install -y "$distro_pkg" || return 1
            if ! package_binaries_ready "$logical_pkg"; then
                run_root dnf reinstall -y "$distro_pkg" || return 1
            fi
            ;;
        rpm-ostree)
            run_root rpm-ostree install --idempotent --apply-live "$distro_pkg" || run_root rpm-ostree install --idempotent "$distro_pkg" || return 1
            ;;
        zypper)
            run_root zypper --non-interactive install -y "$distro_pkg" || return 1
            if ! package_binaries_ready "$logical_pkg"; then
                run_root zypper --non-interactive install -f -y "$distro_pkg" || return 1
            fi
            ;;
        xbps-install)
            run_root xbps-install -Sy "$distro_pkg" || return 1
            if ! package_binaries_ready "$logical_pkg"; then
                run_root xbps-install -fy "$distro_pkg" || return 1
            fi
            ;;
        apk)
            run_root apk add "$distro_pkg" || return 1
            if ! package_binaries_ready "$logical_pkg"; then
                run_root apk fix "$distro_pkg" || return 1
            fi
            ;;
        yum)
            run_root yum install -y "$distro_pkg" || return 1
            if ! package_binaries_ready "$logical_pkg"; then
                run_root yum reinstall -y "$distro_pkg" || return 1
            fi
            ;;
        emerge)
            run_root emerge --noreplace "$distro_pkg" || return 1
            if ! package_binaries_ready "$logical_pkg"; then
                run_root emerge "$distro_pkg" || return 1
            fi
            ;;
        eopkg)
            run_root eopkg install -y "$distro_pkg" || return 1
            ;;
        swupd)
            run_root swupd bundle-add "$distro_pkg" || return 1
            ;;
        nix-env)
            nix-env -iA "$distro_pkg" || return 1
            ;;
        slackpkg)
            run_root slackpkg -batch=on -default_answer=y install "$distro_pkg" || return 1
            ;;
        *)
            return 1
            ;;
    esac
    BIN_CACHE=()
    package_binaries_ready "$logical_pkg"
}

confirm_yes_default() {
    local prompt="$1"
    local answer=""
    if (( AUTO_YES == 1 )); then
        return 0
    fi
    say "${YELLOW}${prompt} [Y/n]: ${RESET}"
    printf '> '
    read -r answer || return 1
    answer="${answer#"${answer%%[![:space:]]*}"}"
    answer="${answer%"${answer##*[![:space:]]}"}"
    case "${answer,,}" in
        ""|y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

confirm_no_default() {
    local prompt="$1"
    local answer=""
    if (( AUTO_YES == 1 )); then
        return 0
    fi
    say "${YELLOW}${prompt} [y/N]: ${RESET}"
    printf '> '
    read -r answer || return 1
    answer="${answer#"${answer%%[![:space:]]*}"}"
    answer="${answer%"${answer##*[![:space:]]}"}"
    case "${answer,,}" in
        y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

confirm_twice() {
    local first="$1"
    local second="$2"
    if (( AUTO_YES == 1 )); then
        return 0
    fi
    confirm_no_default "$first" || return 1
    say "${RED}${second}${RESET}"
    printf '> '
    local answer=""
    read -r answer || return 1
    answer="${answer#"${answer%%[![:space:]]*}"}"
    answer="${answer%"${answer##*[![:space:]]}"}"
    [[ "${answer,,}" == y || "${answer,,}" == yes ]]
}

ensure_dependencies_ready() {
    local interactive_prompt="${1:-1}"
    local pm="" pkg="" failed=0
    local -a required_pkgs=(efibootmgr mtools python3 sudo util-linux)
    local -a missing_pkgs=()

    for pkg in "${required_pkgs[@]}"; do
        if ! package_binaries_ready "$pkg"; then
            missing_pkgs+=("$pkg")
        fi
    done

    if (( ${#missing_pkgs[@]} > 0 )); then
        pm="$(detect_package_manager 2>/dev/null || true)"
        say "${YELLOW}[!] Missing required dependencies: ${missing_pkgs[*]}${RESET}"
        if [[ -z "$pm" ]]; then
            say "${RED}[!] No supported package manager detected. Please install manually: ${missing_pkgs[*]}${RESET}"
            return 1
        fi
        if (( interactive_prompt == 1 )); then
            if ! confirm_yes_default "Install missing required package(s) (${missing_pkgs[*]}) via ${pm}?"; then
                say "${RED}[!] Cannot proceed without required dependencies.${RESET}"
                return 1
            fi
        fi
        if [[ "$pm" != "nix-env" ]]; then
            authenticate_root || return 1
        fi
        for pkg in "${missing_pkgs[@]}"; do
            if ! install_single_package "$pkg" "$pm"; then
                say "${RED}[!] Failed to install or verify ${pkg}.${RESET}"
                failed=1
            else
                say "${GREEN}[+] Installed and verified ${pkg}.${RESET}"
            fi
        done
        if (( failed != 0 )); then
            return 1
        fi
    fi

    EFI_BIN="$(resolve_binary efibootmgr 2>/dev/null || true)"
    MCOPY_BIN="$(resolve_binary mcopy 2>/dev/null || true)"
    MDIR_BIN="$(resolve_binary mdir 2>/dev/null || true)"
    PYTHON_BIN="$(resolve_binary python3 2>/dev/null || true)"
    VISUDO_BIN="$(resolve_binary visudo 2>/dev/null || true)"
    SYSTEMCTL_BIN="$(resolve_binary systemctl 2>/dev/null || true)"
    [[ -d /run/systemd/system ]] || SYSTEMCTL_BIN=""
    LOGINCTL_BIN="$(resolve_binary loginctl 2>/dev/null || true)"
    BOOTCTL_BIN="$(resolve_binary bootctl 2>/dev/null || true)"
    GRUB_REBOOT_BIN="$(resolve_binary grub-reboot 2>/dev/null || resolve_binary grub2-reboot 2>/dev/null || true)"
    REBOOT_BIN="$(resolve_binary reboot 2>/dev/null || true)"
    NTFSCAT_BIN="$(resolve_binary ntfscat 2>/dev/null || true)"
    DEBUGFS_BIN="$(resolve_binary debugfs 2>/dev/null || true)"

    if [[ -z "$EFI_BIN" || -z "$MCOPY_BIN" || -z "$MDIR_BIN" || -z "$PYTHON_BIN" || -z "$VISUDO_BIN" ]]; then
        say "${RED}[!] One or more required binaries failed verification after setup.${RESET}"
        return 1
    fi
    return 0
}

do_dependencies() {
    local pm="" distro_pretty="" pkg="" distro_pkg="" failed=0 missing_count=0
    local -a required_pkgs=(efibootmgr mtools python3 sudo util-linux)
    local -a missing_pkgs=()

    say "${BOLD}${BLUE}Multi Boot Dependencies Audit${RESET}"
    distro_pretty="$(detect_distro_pretty)"
    pm="$(detect_package_manager 2>/dev/null || true)"
    say "Distribution   : ${CYAN}${distro_pretty}${RESET}"
    say "Package manager: ${CYAN}${pm:-not detected}${RESET}"
    printf '\n'

    for pkg in "${required_pkgs[@]}"; do
        distro_pkg="$(map_distro_package_name "$pkg" "${pm:-unknown}")"
        if package_binaries_ready "$pkg"; then
            say "  ${GREEN}[OK]${RESET}      ${pkg} (${distro_pkg})"
        else
            say "  ${RED}[MISSING]${RESET} ${pkg} (${distro_pkg})"
            missing_pkgs+=("$pkg")
            missing_count=$(( missing_count + 1 ))
        fi
    done

    printf '\n'
    say "${DIM}Optional enhanced tools:${RESET}"
    if resolve_binary ntfscat >/dev/null 2>&1; then
        say "  ${GREEN}[OK]${RESET}      ntfscat (ntfs-3g - direct Windows partition metadata probe)"
    else
        say "  ${YELLOW}[OPT]${RESET}     ntfscat (install ntfs-3g for unmounted Windows version reading)"
    fi
    if resolve_binary debugfs >/dev/null 2>&1; then
        say "  ${GREEN}[OK]${RESET}      debugfs (e2fsprogs - fast ext4 os-release probe)"
    else
        say "  ${YELLOW}[OPT]${RESET}     debugfs (e2fsprogs)"
    fi

    printf '\n'
    if (( missing_count == 0 )); then
        say "${GREEN}[+] All required dependencies are installed and ready.${RESET}"
        return 0
    fi

    if [[ -z "$pm" ]]; then
        say "${RED}[!] No supported package manager found. Install manually: ${missing_pkgs[*]}${RESET}"
        return 1
    fi

    if ! confirm_yes_default "Install ${missing_count} missing package(s) (${missing_pkgs[*]}) using ${pm}?"; then
        say "${YELLOW}Dependency installation cancelled.${RESET}"
        return 0
    fi

    if [[ "$pm" != "nix-env" ]]; then
        authenticate_root || return 1
    fi

    for pkg in "${missing_pkgs[@]}"; do
        if ! install_single_package "$pkg" "$pm"; then
            say "${RED}[!] Failed to install or verify ${pkg}.${RESET}"
            failed=1
        else
            say "${GREEN}[+] Verified ${pkg}.${RESET}"
        fi
    done

    cleanup_active_state
    if (( failed != 0 )); then
        say "${RED}[!] One or more dependencies failed to install.${RESET}"
        return 1
    fi
    say "${GREEN}[+] All required dependencies are now installed and ready.${RESET}"
    return 0
}

validate_source_tree() {
    local f="" py_bin=""
    if [[ ! -f "$SRC_BOOT" || ! -s "$SRC_BOOT" ]]; then
        say "${RED}[!] Main entrypoint script missing: ${SRC_BOOT}${RESET}"
        return 1
    fi
    if head -n 1 "$SRC_BOOT" | grep -q $'\r'; then
        say "${RED}[!] ${SRC_BOOT} contains CRLF line endings. Convert to LF first.${RESET}"
        return 1
    fi
    if [[ "$(head -n 1 "$SRC_BOOT")" != '#!/usr/bin/env bash' ]]; then
        say "${RED}[!] ${SRC_BOOT} has an invalid shebang line.${RESET}"
        return 1
    fi
    if ! bash -n "$SRC_BOOT"; then
        say "${RED}[!] Syntax error in ${SRC_BOOT}.${RESET}"
        return 1
    fi
    if ! grep -Fq -- '--complete' "$SRC_BOOT" 2>/dev/null; then
        say "${RED}[!] ${SRC_BOOT} does not support the required --complete interface.${RESET}"
        return 1
    fi
    if [[ ! -d "$SRC_LIB_DIR" ]]; then
        say "${RED}[!] Library directory missing: ${SRC_LIB_DIR}${RESET}"
        return 1
    fi
    for f in "${LIB_SH_FILES[@]}"; do
        if [[ ! -f "${SRC_LIB_DIR}/${f}" || ! -s "${SRC_LIB_DIR}/${f}" ]]; then
            say "${RED}[!] Missing library script: ${SRC_LIB_DIR}/${f}${RESET}"
            return 1
        fi
        if ! bash -n "${SRC_LIB_DIR}/${f}"; then
            say "${RED}[!] Syntax error in ${SRC_LIB_DIR}/${f}.${RESET}"
            return 1
        fi
    done
    py_bin="$(resolve_binary python3 2>/dev/null || command -v python3 2>/dev/null || true)"
    for f in "${LIB_PY_FILES[@]}"; do
        if [[ ! -f "${SRC_LIB_DIR}/${f}" || ! -s "${SRC_LIB_DIR}/${f}" ]]; then
            say "${RED}[!] Missing Python helper: ${SRC_LIB_DIR}/${f}${RESET}"
            return 1
        fi
        if [[ -n "$py_bin" ]]; then
            if ! "$py_bin" -B -c 'import ast, sys; fp=open(sys.argv[1], "rb"); ast.parse(fp.read(), sys.argv[1]); fp.close()' "${SRC_LIB_DIR}/${f}" 2>/dev/null; then
                say "${RED}[!] Syntax error in ${SRC_LIB_DIR}/${f}.${RESET}"
                return 1
            fi
        fi
    done
    return 0
}

detect_bootloaders_summary() {
    local json_out="" py_bin="" summary=""
    local boot_script="$SRC_BOOT"
    local lib_override="$SRC_LIB_DIR"
    if [[ ! -r "$boot_script" && -r "$BIN_PATH" ]]; then
        boot_script="$BIN_PATH"
        lib_override="$SYS_LIB_DIR"
    fi
    py_bin="$(resolve_binary python3 2>/dev/null || command -v python3 2>/dev/null || true)"
    if [[ -r "$boot_script" && -d "$lib_override" && -n "$py_bin" ]]; then
        json_out="$(env MULTIBOOT_NO_AUTH=1 BOOT_LIB_DIR="$lib_override" MULTIBOOT_LIB_DIR="$lib_override" bash "$boot_script" --json 2>/dev/null || true)"
        if [[ -n "$json_out" ]]; then
            summary="$("$py_bin" -B -c '
import json, sys
try:
    doc = json.load(sys.stdin)
except Exception:
    sys.exit(1)
targets = doc.get("targets", [])
backends = []
families = []
for t in targets:
    b = str(t.get("backend", "")).lower()
    f = str(t.get("family", "")).lower()
    m = {"uefi": "UEFI/EFISTUB", "efi": "UEFI/EFISTUB", "sdboot": "systemd-boot", "grub": "GRUB2", "refind": "rEFInd", "limine": "Limine", "bcd": "Windows BCD", "opencore": "OpenCore", "clover": "Clover", "unix": "Unix/BSD"}.get(b, b.upper())
    if m and m not in backends:
        backends.append(m)
    if f and f not in ("unknown", "") and f not in families:
        families.append(f)
b_str = ", ".join(backends) if backends else "None detected"
f_str = ", ".join(families) if families else "none"
print(f"{len(targets)}|{b_str}|{f_str}")
' <<< "$json_out" 2>/dev/null || true)"
        fi
    fi
    if [[ -n "$summary" ]]; then
        printf '%s' "$summary"
        return 0
    fi
    local -a fallback_bl=()
    [[ -d /sys/firmware/efi ]] && fallback_bl+=("UEFI")
    [[ -d /boot/loader/entries || -d /efi/loader/entries || -d /boot/efi/loader/entries ]] && fallback_bl+=("systemd-boot")
    [[ -f /boot/grub/grub.cfg || -f /boot/grub2/grub.cfg ]] && fallback_bl+=("GRUB2")
    [[ -f /efi/EFI/refind/refind.conf || -f /boot/efi/EFI/refind/refind.conf ]] && fallback_bl+=("rEFInd")
    [[ -f /boot/limine.conf || -f /boot/limine/limine.conf || -f /efi/limine.conf ]] && fallback_bl+=("Limine")
    local joined="None detected"
    if (( ${#fallback_bl[@]} > 0 )); then
        local IFS=", "
        joined="${fallback_bl[*]}"
        joined="${joined//,/, }"
    fi
    printf '0|%s|linux' "$joined"
}

is_installed() {
    local f="" visudo_check="" sudoers_meta=""
    [[ -x "$BIN_PATH" && -s "$BIN_PATH" ]] || return 1
    [[ "$(head -n 1 "$BIN_PATH" 2>/dev/null || true)" == '#!/usr/bin/env bash' ]] || return 1
    bash -n "$BIN_PATH" >/dev/null 2>&1 || return 1
    [[ -d "$SYS_LIB_DIR" ]] || return 1
    for f in "${LIB_SH_FILES[@]}"; do
        [[ -r "${SYS_LIB_DIR}/${f}" && -s "${SYS_LIB_DIR}/${f}" ]] || return 1
        bash -n "${SYS_LIB_DIR}/${f}" >/dev/null 2>&1 || return 1
    done
    for f in "${LIB_PY_FILES[@]}"; do
        [[ -r "${SYS_LIB_DIR}/${f}" && -s "${SYS_LIB_DIR}/${f}" ]] || return 1
    done
    [[ -x "$HELPER_PATH" && -s "$HELPER_PATH" ]] || return 1
    bash -n "$HELPER_PATH" >/dev/null 2>&1 || return 1
    grep -Fq 'read-file' "$HELPER_PATH" 2>/dev/null || return 1
    visudo_check="$(resolve_binary visudo 2>/dev/null || true)"
    if (( EUID == 0 )) || [[ -r "$SUDOERS_PATH" ]]; then
        [[ -f "$SUDOERS_PATH" && -s "$SUDOERS_PATH" ]] || return 1
        grep -Fq "$HELPER_PATH" "$SUDOERS_PATH" 2>/dev/null || return 1
        if [[ -n "$visudo_check" ]]; then
            "$visudo_check" -cf "$SUDOERS_PATH" >/dev/null 2>&1 || return 1
        fi
    elif [[ -x "$SUDOERS_DIR" ]]; then
        [[ -f "$SUDOERS_PATH" ]] || return 1
        sudoers_meta="$(stat -c '%u:%g:%a' -- "$SUDOERS_PATH" 2>/dev/null || true)"
        [[ "$sudoers_meta" == "0:0:440" || "$sudoers_meta" == "0:0:400" ]] || return 1
    else
        [[ -d "$SUDOERS_DIR" && -f "$SYS_MANIFEST" ]] || return 1
    fi
    detect_all_shells
    if has_shell_family fish; then
        [[ -f "$FISH_FUNC_DIR/boot.fish" && -f "$FISH_COMP_DIR/boot.fish" ]] || return 1
    fi
    if has_shell_family zsh; then
        [[ -f "$ZSH_COMP_DIR/_boot" ]] || return 1
    fi
    if has_shell_family bash; then
        [[ -f "$BASH_COMP_DIR/boot" ]] || return 1
    fi
    if has_shell_family nu; then
        [[ -f "$NU_DIR/boot.nu" ]] || return 1
    fi
    if has_shell_family elvish; then
        [[ -f "$ELVISH_LIB_DIR/boot.elv" ]] || return 1
    fi
    if has_shell_family xonsh; then
        [[ -f "$XONSH_RCD_DIR/boot.xsh" ]] || return 1
    fi
    return 0
}

installation_state() {
    if is_installed; then
        printf 'Installed'
    elif [[ -e "$BIN_PATH" || -d "$SYS_LIB_DIR" || -e "$HELPER_PATH" || -e "$SUDOERS_PATH" || -e "$LEGACY_SUDOERS_PATH" || -e "$STATE_FILE" || -e "$SYS_MANIFEST" ]]; then
        printf 'Incomplete'
    else
        printf 'Not installed'
    fi
}

create_efi_reader_helper() {
    local temporary="" bash_bin="" lsblk_bin="" blkid_bin="" findmnt_bin="" efibootmgr_bin="" bootctl_bin="" grub_reboot_bin=""
    bash_bin="$(resolve_binary bash 2>/dev/null || true)"
    if [[ -z "$bash_bin" ]]; then
        say "${RED}[!] No trusted root-owned bash interpreter found.${RESET}"
        return 1
    fi
    lsblk_bin="$(resolve_binary lsblk 2>/dev/null || true)"
    blkid_bin="$(resolve_binary blkid 2>/dev/null || true)"
    findmnt_bin="$(resolve_binary findmnt 2>/dev/null || true)"
    efibootmgr_bin="$(resolve_binary efibootmgr 2>/dev/null || true)"
    bootctl_bin="$(resolve_binary bootctl 2>/dev/null || true)"
    grub_reboot_bin="$(resolve_binary grub-reboot 2>/dev/null || resolve_binary grub2-reboot 2>/dev/null || true)"
    if [[ -z "$lsblk_bin" && -z "$blkid_bin" ]]; then
        say "${RED}[!] Neither lsblk nor blkid is available in trusted system paths.${RESET}"
        return 1
    fi
    temporary="$(mktemp)" || return 1
    printf '#!%s\n' "$bash_bin" > "$temporary"
    cat >> "$temporary" <<EOF_HELPER
set -Eeuo pipefail
PATH=/usr/sbin:/usr/bin:/sbin:/bin
IFS=\$' \\t\\n'
unalias -a 2>/dev/null || true
export PATH
export MTOOLS_SKIP_CHECK=1
MCOPY_BIN=$(printf '%q' "$MCOPY_BIN")
MDIR_BIN=$(printf '%q' "$MDIR_BIN")
LSBLK_BIN=$(printf '%q' "$lsblk_bin")
BLKID_BIN=$(printf '%q' "$blkid_bin")
FINDMNT_BIN=$(printf '%q' "$findmnt_bin")
EFIBOOTMGR_BIN=$(printf '%q' "$efibootmgr_bin")
BOOTCTL_BIN=$(printf '%q' "$bootctl_bin")
GRUB_REBOOT_BIN=$(printf '%q' "$grub_reboot_bin")
TARGET_UID=$(printf '%q' "$TARGET_UID")

resolve_gpt_device() {
    local partuuid="\$1"
    local expected_type="\$2"
    local device="" real_device="" match_count="" parttype="" fstype=""
    [[ "\$partuuid" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\$ ]] || return 1
    device="/dev/disk/by-partuuid/\$partuuid"
    [[ -b "\$device" ]] || return 1
    real_device="\$(readlink -f -- "\$device" 2>/dev/null || true)"
    [[ -n "\$real_device" && -b "\$real_device" ]] || return 1
    case "\$real_device" in
        /dev/loop*|/dev/ram*|/dev/zram*|/dev/nbd*) return 1 ;;
    esac
    if [[ -n "\$BLKID_BIN" && -x "\$BLKID_BIN" ]]; then
        match_count="\$("\$BLKID_BIN" -t "PARTUUID=\$partuuid" -o device 2>/dev/null | sed '/^\$/d' | wc -l | tr -d '[:space:]')"
        if [[ "\$match_count" =~ ^[0-9]+\$ ]] && (( match_count > 1 )); then
            return 1
        fi
    fi
    if [[ -n "\$LSBLK_BIN" && -x "\$LSBLK_BIN" ]]; then
        parttype="\$("\$LSBLK_BIN" -dnro PARTTYPE -- "\$real_device" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]' || true)"
        fstype="\$("\$LSBLK_BIN" -dnro FSTYPE -- "\$real_device" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]' || true)"
    fi
    if [[ -z "\$parttype" && -n "\$BLKID_BIN" && -x "\$BLKID_BIN" ]]; then
        parttype="\$("\$BLKID_BIN" -o value -s PART_ENTRY_TYPE -- "\$real_device" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]' || true)"
    fi
    if [[ -z "\$fstype" && -n "\$BLKID_BIN" && -x "\$BLKID_BIN" ]]; then
        fstype="\$("\$BLKID_BIN" -o value -s TYPE -- "\$real_device" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]' || true)"
    fi
    if [[ "\$expected_type" == "esp" ]]; then
        [[ "\$parttype" == "c12a7328-f81f-11d2-ba4b-00a0c93ec93b" ]] || return 1
        case "\$fstype" in
            vfat|fat|fat32|fat16|msdos) ;;
            *) return 1 ;;
        esac
    else
        return 1
    fi
    printf '%s' "\$real_device"
}

is_authorized_esp() {
    local partuuid="\$1"
    local real_device="\$2"
    local target_mnt=""
    if [[ -n "\$EFIBOOTMGR_BIN" && -x "\$EFIBOOTMGR_BIN" ]]; then
        if "\$EFIBOOTMGR_BIN" -v 2>/dev/null | grep -Eiq "^Boot[0-9A-Fa-f]{4}\\*?[[:space:]].*HD\\([0-9]+,GPT,\${partuuid},"; then
            return 0
        fi
    fi
    if [[ -n "\$FINDMNT_BIN" && -x "\$FINDMNT_BIN" ]]; then
        while IFS= read -r target_mnt; do
            case "\$target_mnt" in
                /efi|/boot/efi|/boot)
                    return 0
                    ;;
            esac
        done < <("\$FINDMNT_BIN" -ln -S "\$real_device" -o TARGET 2>/dev/null || true)
    fi
    return 1
}

normalize_rel_esp_path() {
    local raw="\$1"
    raw="\${raw//\\\\//}"
    while [[ "\$raw" == *"//"* ]]; do
        raw="\${raw//\\/\\//\\/}"
    done
    raw="\${raw#/}"
    local rel_re='^[A-Za-z0-9._/+@ ()-]+\$'
    [[ -n "\$raw" && "\$raw" =~ \$rel_re ]] || return 1
    case "/\$raw/" in
        */../*|*/./*) return 1 ;;
    esac
    local lower_rel="\${raw,,}"
    case "\$lower_rel" in
        *.efi|*.uki|*.img|*.bin|*.cpio|*.gz|*.zst|*.lz4|*.xz|*.conf|*.cfg|*.plist|*.stl|*.nsh|bcd|*/bcd|*.bcd|vmlinuz*|*/vmlinuz*|vmlinux*|*/vmlinux*|bzimage*|*/bzimage*|linux|*/linux|linux-*|*/linux-*|kernel|*/kernel|kernel-*|*/kernel-*|image|*/image|image-*|*/image-*|initramfs*|*/initramfs*|initrd*|*/initrd*|*ucode*|loader*) ;;
        *) return 1 ;;
    esac
    printf '%s' "\$raw"
}

if (( \$# < 1 )); then
    exit 2
fi
operation="\$1"

case "\$operation" in
    set-oneshot)
        (( \$# == 2 )) || exit 2
        entry_id="\$2"
        [[ "\$entry_id" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\$ ]] || exit 2
        [[ -n "\$BOOTCTL_BIN" && -x "\$BOOTCTL_BIN" ]] || exit 1
        exec "\$BOOTCTL_BIN" set-oneshot "\$entry_id"
        ;;
    clear-oneshot)
        (( \$# == 1 )) || exit 2
        [[ -n "\$BOOTCTL_BIN" && -x "\$BOOTCTL_BIN" ]] || exit 1
        exec "\$BOOTCTL_BIN" set-oneshot ""
        ;;
    set-grub-oneshot)
        (( \$# == 2 )) || exit 2
        grub_entry="\$2"
        [[ -n "\$GRUB_REBOOT_BIN" && -x "\$GRUB_REBOOT_BIN" ]] || exit 1
        if [[ -z "\$grub_entry" ]]; then
            exec "\$GRUB_REBOOT_BIN" ""
        fi
        grub_re='^[A-Za-z0-9._:>+/ ()-]{1,256}\$'
        [[ "\$grub_entry" != -* && "\$grub_entry" =~ \$grub_re ]] || exit 2
        exec "\$GRUB_REBOOT_BIN" -- "\$grub_entry"
        ;;
    create-uefi-entry)
        (( \$# == 5 )) || exit 2
        disk_dev="\$2"
        part_num="\$3"
        entry_label="\$4"
        efi_loader="\$5"
        part_re='^[1-9][0-9]{0,2}\$'
        label_re='^[A-Za-z0-9._()+/ -]{1,96}\$'
        loader_re='^\\\\[A-Za-z0-9._\\\\+/-]+\\.[Ee][Ff][Ii]\$'
        [[ -b "\$disk_dev" && "\$disk_dev" == /dev/* ]] || exit 2
        [[ "\$part_num" =~ \$part_re ]] || exit 2
        [[ "\$entry_label" =~ \$label_re ]] || exit 2
        [[ "\$efi_loader" =~ \$loader_re ]] || exit 2
        [[ -n "\$EFIBOOTMGR_BIN" && -x "\$EFIBOOTMGR_BIN" ]] || exit 1
        exec "\$EFIBOOTMGR_BIN" -c -d "\$disk_dev" -p "\$part_num" -L "\$entry_label" -l "\$efi_loader"
        ;;
    remove-uefi-entry)
        (( \$# == 2 )) || exit 2
        boot_id="\${2^^}"
        [[ "\$boot_id" =~ ^[0-9A-F]{4}\$ ]] || exit 2
        [[ -n "\$EFIBOOTMGR_BIN" && -x "\$EFIBOOTMGR_BIN" ]] || exit 1
        exec "\$EFIBOOTMGR_BIN" -b "\$boot_id" -B
        ;;
    clean-win-isolated)
        (( \$# == 1 )) || exit 2
        for base_esp in /efi /boot/efi /boot; do
            for sub_pat in "\$base_esp"/EFI/Microsoft/Boot/iso-* "\$base_esp"/EFI/multiboot-win-*; do
                if [[ -d "\$sub_pat" && ! -L "\$sub_pat" ]]; then
                    rm -rf -- "\$sub_pat" 2>/dev/null || true
                fi
            done
        done
        if [[ -n "\$EFIBOOTMGR_BIN" && -x "\$EFIBOOTMGR_BIN" ]]; then
            while IFS= read -r boot_hex; do
                [[ "\$boot_hex" =~ ^[0-9A-Fa-f]{4}\$ ]] || continue
                "\$EFIBOOTMGR_BIN" -b "\$boot_hex" -B >/dev/null 2>&1 || true
            done < <("\$EFIBOOTMGR_BIN" -v 2>/dev/null | awk 'tolower(\$0) ~ /\\\\efi\\\\(microsoft\\\\boot\\\\iso-[0-9a-f]+|multiboot-win-[0-9a-f]+)\\\\bootmgfw\\.efi/ { if (match(\$0, /^Boot([0-9A-Fa-f]{4})/, m)) print m[1] }')
        fi
        exit 0
        ;;
    exists)
        (( \$# == 3 )) || exit 2
        partuuid="\${2,,}"
        relative="\$(normalize_rel_esp_path "\$3")" || exit 2
        real_device="\$(resolve_gpt_device "\$partuuid" "esp")" || exit 1
        is_authorized_esp "\$partuuid" "\$real_device" || exit 1
        [[ -x "\$MDIR_BIN" ]] || exit 1
        parent="\${relative%/*}"
        basename="\${relative##*/}"
        [[ "\$parent" == "\$relative" ]] && parent=""
        if [[ -n "\$parent" ]]; then
            listing="\$("\$MDIR_BIN" -b -i "\$real_device" "::/\$parent" 2>/dev/null)" || exit 1
        else
            listing="\$("\$MDIR_BIN" -b -i "\$real_device" ::/ 2>/dev/null)" || exit 1
        fi
        printf '%s\n' "\$listing" | sed -E 's#^.*/##' | grep -Fxi -- "\$basename" >/dev/null
        ;;
    read|read-file)
        (( \$# == 3 || \$# == 4 )) || exit 2
        partuuid="\${2,,}"
        relative="\$(normalize_rel_esp_path "\$3")" || exit 2
        real_device="\$(resolve_gpt_device "\$partuuid" "esp")" || exit 1
        is_authorized_esp "\$partuuid" "\$real_device" || exit 1
        [[ -x "\$MCOPY_BIN" ]] || exit 1
        if (( \$# == 4 )); then
            dest_file="\$4"
            [[ -n "\$dest_file" && ! -L "\$dest_file" ]] || exit 2
            dest_dir="\$(dirname -- "\$dest_file")"
            [[ -d "\$dest_dir" ]] || exit 2
            dest_uid="\$(stat -c '%u' -- "\$dest_dir" 2>/dev/null || printf '99999')"
            [[ "\$dest_uid" == "0" || "\$dest_uid" == "\$TARGET_UID" ]] || exit 2
            exec "\$MCOPY_BIN" -n -o -i "\$real_device" "::/\$relative" "\$dest_file"
        else
            exec "\$MCOPY_BIN" -n -i "\$real_device" "::/\$relative" -
        fi
        ;;
    *)
        exit 2
        ;;
esac
EOF_HELPER
    if ! "$bash_bin" -n "$temporary"; then
        rm -f -- "$temporary"
        say "${RED}[!] EFI reader helper failed syntax validation.${RESET}"
        return 1
    fi
    if ! run_root install -d -m 755 -o root -g root "$LIBEXEC_DIR"; then
        rm -f -- "$temporary"
        return 1
    fi
    if ! run_root install -m 755 -o root -g root "$temporary" "$HELPER_PATH"; then
        rm -f -- "$temporary"
        return 1
    fi
    rm -f -- "$temporary"
    return 0
}

create_sudoers_rule() {
    local temporary="" prev_sudoers="" had_prev_sudoers=0 visudo_output="" su_bad_lines="" other_bad_lines=""
    local candidate="" real_candidate="" seen_paths="|" nopass_cmds="" auth_cmds=""
    local -a efi_bins=() systemctl_bins=() reboot_bins=()
    local boot_id_pattern="[0123456789abcdefABCDEF][0123456789abcdefABCDEF][0123456789abcdefABCDEF][0123456789abcdefABCDEF]"

    temporary="$(mktemp)" || return 1

    for candidate in "$EFI_BIN" /usr/bin/efibootmgr /usr/sbin/efibootmgr /bin/efibootmgr /sbin/efibootmgr; do
        [[ -n "$candidate" ]] && is_trusted_root_binary "$candidate" || continue
        if [[ "$seen_paths" != *"|${candidate}|"* ]]; then
            seen_paths+="${candidate}|"
            efi_bins+=("$candidate")
        fi
        real_candidate="$(readlink -f -- "$candidate" 2>/dev/null || true)"
        if [[ -n "$real_candidate" ]] && is_trusted_root_binary "$real_candidate" && [[ "$seen_paths" != *"|${real_candidate}|"* ]]; then
            seen_paths+="${real_candidate}|"
            efi_bins+=("$real_candidate")
        fi
    done
    if (( ${#efi_bins[@]} == 0 )); then
        rm -f -- "$temporary"
        say "${RED}[!] No usable trusted efibootmgr binary found.${RESET}"
        return 1
    fi

    nopass_cmds="${HELPER_PATH} exists *, ${HELPER_PATH} read *, ${HELPER_PATH} read-file *"
    for candidate in "${efi_bins[@]}"; do
        nopass_cmds+=", ${candidate} -v"
    done

    auth_cmds="${HELPER_PATH} set-oneshot [A-Za-z0-9]*, ${HELPER_PATH} clear-oneshot, ${HELPER_PATH} set-grub-oneshot *, ${HELPER_PATH} create-uefi-entry *, ${HELPER_PATH} remove-uefi-entry ${boot_id_pattern}, ${HELPER_PATH} clean-win-isolated"
    for candidate in "${efi_bins[@]}"; do
        auth_cmds+=", ${candidate} -n ${boot_id_pattern}, ${candidate} --bootnext ${boot_id_pattern}, ${candidate} -N, ${candidate} --delete-bootnext, ${candidate} -c *, ${candidate} -o *, ${candidate} -b ${boot_id_pattern} -B"
    done

    if [[ -n "$BOOTCTL_BIN" ]] && is_trusted_root_binary "$BOOTCTL_BIN"; then
        auth_cmds+=", ${BOOTCTL_BIN} set-oneshot *"
    fi
    if [[ -n "$GRUB_REBOOT_BIN" ]] && is_trusted_root_binary "$GRUB_REBOOT_BIN"; then
        auth_cmds+=", ${GRUB_REBOOT_BIN} *"
    fi
    if [[ -n "$PYTHON_BIN" ]] && is_trusted_root_binary "$PYTHON_BIN"; then
        auth_cmds+=", ${PYTHON_BIN} ${SYS_LIB_DIR}/binary_helper.py *, ${PYTHON_BIN} -B ${SYS_LIB_DIR}/binary_helper.py *"
    fi
    if [[ -n "$NTFSCAT_BIN" ]] && is_trusted_root_binary "$NTFSCAT_BIN"; then
        nopass_cmds+=", ${NTFSCAT_BIN} *"
    fi
    if [[ -n "$DEBUGFS_BIN" ]] && is_trusted_root_binary "$DEBUGFS_BIN"; then
        nopass_cmds+=", ${DEBUGFS_BIN} -R *"
    fi

    seen_paths="|"
    if [[ -n "$SYSTEMCTL_BIN" ]]; then
        for candidate in "$SYSTEMCTL_BIN" /usr/bin/systemctl /bin/systemctl /usr/sbin/systemctl /sbin/systemctl; do
            [[ -n "$candidate" ]] && is_trusted_root_binary "$candidate" || continue
            if [[ "$seen_paths" != *"|${candidate}|"* ]]; then
                seen_paths+="${candidate}|"
                systemctl_bins+=("$candidate")
            fi
            real_candidate="$(readlink -f -- "$candidate" 2>/dev/null || true)"
            if [[ -n "$real_candidate" ]] && is_trusted_root_binary "$real_candidate" && [[ "$seen_paths" != *"|${real_candidate}|"* ]]; then
                seen_paths+="${real_candidate}|"
                systemctl_bins+=("$real_candidate")
            fi
        done
        if (( ${#systemctl_bins[@]} > 0 )); then
            for candidate in "${systemctl_bins[@]}"; do
                auth_cmds+=", ${candidate} reboot, ${candidate} reboot -f, ${candidate} reboot --no-block, ${candidate} reboot -f --no-block"
            done
        fi
    fi

    if [[ -n "$LOGINCTL_BIN" ]] && is_trusted_root_binary "$LOGINCTL_BIN"; then
        auth_cmds+=", ${LOGINCTL_BIN} reboot"
    fi

    seen_paths="|"
    if [[ -n "$REBOOT_BIN" ]]; then
        for candidate in "$REBOOT_BIN" /usr/sbin/reboot /sbin/reboot /usr/bin/reboot /bin/reboot; do
            [[ -n "$candidate" ]] && is_trusted_root_binary "$candidate" || continue
            real_candidate="$(readlink -f -- "$candidate" 2>/dev/null || printf '%s' "$candidate")"
            [[ "$(basename -- "$real_candidate")" == "systemctl" ]] && continue
            if [[ "$seen_paths" != *"|${candidate}|"* ]]; then
                seen_paths+="${candidate}|"
                reboot_bins+=("$candidate")
            fi
            if [[ -n "$real_candidate" ]] && is_trusted_root_binary "$real_candidate" && [[ "$seen_paths" != *"|${real_candidate}|"* ]]; then
                seen_paths+="${real_candidate}|"
                reboot_bins+=("$real_candidate")
            fi
        done
        if (( ${#reboot_bins[@]} > 0 )); then
            for candidate in "${reboot_bins[@]}"; do
                auth_cmds+=", ${candidate}, ${candidate} -f"
            done
        fi
    fi

    {
        printf '%s ALL=(root) NOPASSWD: %s\n' "$TARGET_USER" "$nopass_cmds"
        printf '%s ALL=(root) %s\n' "$TARGET_USER" "$auth_cmds"
    } > "$temporary"

    if ! visudo_output="$(run_root "$VISUDO_BIN" -cf "$temporary" 2>&1)"; then
        rm -f -- "$temporary"
        say "${RED}[!] Sudoers rule failed visudo validation: ${visudo_output}${RESET}"
        return 1
    fi

    if run_root test -e "$SUDOERS_PATH" 2>/dev/null; then
        prev_sudoers="$(mktemp)"
        if run_root cat "$SUDOERS_PATH" > "$prev_sudoers" 2>/dev/null; then
            had_prev_sudoers=1
        else
            rm -f -- "$prev_sudoers"
            prev_sudoers=""
        fi
    fi

    if ! run_root install -d -m 755 -o root -g root "$SUDOERS_DIR"; then
        rm -f -- "$temporary"
        [[ -n "$prev_sudoers" ]] && rm -f -- "$prev_sudoers"
        return 1
    fi
    if ! run_root install -m 440 -o root -g root "$temporary" "$SUDOERS_PATH"; then
        rm -f -- "$temporary"
        if (( had_prev_sudoers == 1 )); then
            run_root install -m 440 -o root -g root "$prev_sudoers" "$SUDOERS_PATH" >/dev/null 2>&1 || true
        fi
        [[ -n "$prev_sudoers" ]] && rm -f -- "$prev_sudoers"
        return 1
    fi
    rm -f -- "$temporary"

    if ! visudo_output="$(run_root "$VISUDO_BIN" -cf "$SUDOERS_PATH" 2>&1)"; then
        if (( had_prev_sudoers == 1 )); then
            run_root install -m 440 -o root -g root "$prev_sudoers" "$SUDOERS_PATH" >/dev/null 2>&1 || true
        else
            run_root rm -f -- "$SUDOERS_PATH"
        fi
        [[ -n "$prev_sudoers" ]] && rm -f -- "$prev_sudoers"
        say "${RED}[!] Installed sudoers rule failed validation: ${visudo_output}${RESET}"
        return 1
    fi

    if run_root test -e "$LEGACY_SUDOERS_PATH" 2>/dev/null; then
        run_root rm -f -- "$LEGACY_SUDOERS_PATH" 2>/dev/null || true
    fi

    if ! visudo_output="$(run_root "$VISUDO_BIN" -c 2>&1)"; then
        su_bad_lines="$(printf '%s\n' "$visudo_output" | grep -F "$SUDOERS_PATH" | grep -Fv ': parsed OK' || true)"
        if [[ -n "$su_bad_lines" ]]; then
            if (( had_prev_sudoers == 1 )); then
                run_root install -m 440 -o root -g root "$prev_sudoers" "$SUDOERS_PATH" >/dev/null 2>&1 || true
            else
                run_root rm -f -- "$SUDOERS_PATH"
            fi
            [[ -n "$prev_sudoers" ]] && rm -f -- "$prev_sudoers"
            say "${RED}[!] Active sudoers validation failed: ${su_bad_lines}${RESET}"
            return 1
        fi
        other_bad_lines="$(printf '%s\n' "$visudo_output" | grep -Fv ': parsed OK' | tr '\n' ' ' || true)"
        say "${YELLOW}[!] Warning: Unrelated sudoers diagnostic (${other_bad_lines}), ${SUDOERS_PATH} is valid.${RESET}"
    fi
    [[ -n "$prev_sudoers" ]] && rm -f -- "$prev_sudoers"

    if [[ -f /etc/sudoers ]] && ! run_root grep -Eq '^[#@]includedir[[:space:]]+/etc/sudoers\.d/?([[:space:]]|$)' /etc/sudoers 2>/dev/null; then
        say "${YELLOW}[!] Warning: /etc/sudoers may not include /etc/sudoers.d; verify @includedir /etc/sudoers.d.${RESET}"
    fi
    return 0
}

record_system_manifest() {
    local entry="$1"
    local temporary=""
    run_root install -d -m 755 -o root -g root "$SYS_STATE_DIR" || return 1
    if run_root test -f "$SYS_MANIFEST" 2>/dev/null; then
        if run_root grep -Fqx -- "$entry" "$SYS_MANIFEST" 2>/dev/null; then
            return 0
        fi
    fi
    temporary="$(mktemp)" || return 1
    if run_root test -f "$SYS_MANIFEST" 2>/dev/null; then
        run_root cat "$SYS_MANIFEST" > "$temporary" 2>/dev/null || true
    fi
    printf '%s\n' "$entry" >> "$temporary"
    run_root install -m 644 -o root -g root "$temporary" "$SYS_MANIFEST" || {
        rm -f -- "$temporary"
        return 1
    }
    rm -f -- "$temporary"
    return 0
}

install_system_libraries() {
    local f=""
    run_root install -d -m 755 -o root -g root "$SYS_LIB_DIR" || return 1
    for f in "${LIB_SH_FILES[@]}"; do
        run_root install -m 644 -o root -g root "${SRC_LIB_DIR}/${f}" "${SYS_LIB_DIR}/${f}" || return 1
        record_system_manifest "${SYS_LIB_DIR}/${f}" || return 1
    done
    for f in "${LIB_PY_FILES[@]}"; do
        run_root install -m 755 -o root -g root "${SRC_LIB_DIR}/${f}" "${SYS_LIB_DIR}/${f}" || return 1
        record_system_manifest "${SYS_LIB_DIR}/${f}" || return 1
    done
    return 0
}

install_boot_binary() {
    local temporary=""
    temporary="$(mktemp)" || return 1
    {
        printf '#!/usr/bin/env bash\n'
        printf 'export BOOT_LIB_DIR=%q\n' "$SYS_LIB_DIR"
        printf 'export MULTIBOOT_LIB_DIR=%q\n' "$SYS_LIB_DIR"
        tail -n +2 "$SRC_BOOT"
    } > "$temporary" || {
        rm -f -- "$temporary"
        return 1
    }
    if ! bash -n "$temporary" >/dev/null 2>&1; then
        rm -f -- "$temporary"
        return 1
    fi
    if ! run_root install -d -m 755 -o root -g root "$BIN_DIR"; then
        rm -f -- "$temporary"
        return 1
    fi
    if ! run_root install -m 755 -o root -g root "$temporary" "$BIN_PATH"; then
        rm -f -- "$temporary"
        return 1
    fi
    rm -f -- "$temporary"
    record_system_manifest "$BIN_PATH" || return 1
    return 0
}

write_system_file() {
    local content="$1"
    local dest="$2"
    local mode="${3:-644}"
    local dest_dir="" temporary=""
    dest_dir="$(dirname -- "$dest")"
    temporary="$(mktemp)" || return 1
    printf '%s\n' "$content" > "$temporary"
    if ! run_root install -d -m 755 -o root -g root "$dest_dir"; then
        rm -f -- "$temporary"
        return 1
    fi
    if ! run_root install -m "$mode" -o root -g root "$temporary" "$dest"; then
        rm -f -- "$temporary"
        return 1
    fi
    rm -f -- "$temporary"
    record_system_manifest "$dest"
}

install_system_wide_shell_hooks() {
    local sys_profile_sh="" sys_profile_csh="" sys_bash_comp="" sys_zsh_comp="" sys_fish_func="" sys_fish_comp=""

    sys_profile_sh='case ":$PATH:" in
    *:/usr/local/bin:*) ;;
    *) export PATH="/usr/local/bin:$PATH" ;;
esac'

    sys_profile_csh='if ( "$path" !~ */usr/local/bin* ) then
    set path = ( /usr/local/bin $path )
endif
if ( $?tcsh ) then
    complete boot '\''p/*/`/usr/local/bin/boot --complete`/'\''
endif'

    sys_bash_comp='_boot_complete() {
    local current="${COMP_WORDS[COMP_CWORD]}" word unescaped prefix="" quote_mode="none"
    local index i ch
    local -a options typed
    options=(-h --help -l --list -t --test -f --force -s --split-windows -j --json -n --dry-run -y --yes --no-reboot --allow-same --redact --rescan --color --no-color --max-targets -V --version)
    typed=()
    COMPREPLY=()
    for ((index=1; index<COMP_CWORD; index++)); do
        word="${COMP_WORDS[index]}"
        case "$word" in
            -h|--help|-l|--list|-s|--split-windows|-j|--json|-V|--version)
                return 0
                ;;
            -f|--force|-t|--test|-n|--dry-run|-y|--yes|--no-reboot|--allow-same|--redact|--rescan|--color|--no-color|--max-targets)
                ;;
            *)
                typed+=("$word")
                ;;
        esac
    done
    if (( COMP_CWORD == 1 )) && [[ -z "$current" || "$current" == -* ]]; then
        for word in "${options[@]}"; do
            [[ "$word" == "$current"* ]] && COMPREPLY+=("$word")
        done
        [[ "$current" == -* ]] && return 0
    fi
    if (( ${#typed[@]} > 0 )); then
        prefix="${typed[*]} "
    fi
    prefix+="$current"
    if [[ "$prefix" == \"* ]]; then
        quote_mode="double"
        prefix="${prefix:1}"
    elif [[ "$prefix" == '\''* ]]; then
        quote_mode="single"
        prefix="${prefix:1}"
    fi
    unescaped=""
    if [[ "$quote_mode" == "none" ]]; then
        for ((i=0; i<${#prefix}; i++)); do
            ch="${prefix:i:1}"
            if [[ "$ch" == "\\" && $((i + 1)) -lt ${#prefix} ]]; then
                i=$((i + 1))
                unescaped+="${prefix:i:1}"
            else
                unescaped+="$ch"
            fi
        done
    else
        unescaped="$prefix"
    fi
    local prior_unescaped=""
    if (( ${#typed[@]} > 0 )); then
        local prior_raw="${typed[*]} "
        for ((i=0; i<${#prior_raw}; i++)); do
            ch="${prior_raw:i:1}"
            if [[ "$ch" == "\\" && $((i + 1)) -lt ${#prior_raw} ]]; then
                i=$((i + 1))
                prior_unescaped+="${prior_raw:i:1}"
            else
                prior_unescaped+="$ch"
            fi
        done
    fi
    local candidate escaped_candidate
    while IFS= read -r candidate; do
        [[ "$candidate" == "$unescaped"* ]] || continue
        if [[ -n "$prior_unescaped" ]]; then
            candidate="${candidate#"$prior_unescaped"}"
        fi
        if [[ "$quote_mode" == "none" ]]; then
            printf -v escaped_candidate '\''%q'\'' "$candidate"
            COMPREPLY+=("$escaped_candidate")
        else
            COMPREPLY+=("$candidate")
        fi
    done < <(command /usr/local/bin/boot --complete 2>/dev/null)
}
complete -F _boot_complete boot'

    sys_zsh_comp='#compdef boot
_boot() {
    local -a targets options
    targets=(${(@f)$(command /usr/local/bin/boot --complete 2>/dev/null)})
    options=(
        '\''-h:Show help and detected targets'\''
        '\''-l:List detailed boot targets'\''
        '\''-t:Test target without rebooting'\''
        '\''-f:Force close desktop apps and reboot'\''
        '\''-s:Split merged Windows BCD entries'\''
        '\''-j:Emit targets as JSON'\''
        '\''-n:Dry-run without modifying NVRAM'\''
        '\''-y:Skip confirmation prompt'\''
        '\''--rescan:Force rescan of boot targets'\''
        '\''--color:Force colored output'\''
        '\''--no-color:Disable colored output'\''
        '\''-V:Show version'\''
    )
    _describe '\''boot options'\'' options
    _describe '\''boot targets'\'' targets
}
_boot "$@"'

    sys_fish_func='function boot --wraps=/usr/local/bin/boot --description "Multi Boot UEFI switcher"
    command /usr/local/bin/boot $argv
end'

    sys_fish_comp='complete -c boot -f
complete -c boot -s h -l help -d "Show detected operating systems and commands"
complete -c boot -s l -l list -d "List detailed boot targets"
complete -c boot -s t -l test -d "Test a boot target without rebooting"
complete -c boot -s f -l force -d "Force close desktop applications and reboot"
complete -c boot -s s -l split-windows -d "Split merged Windows BCD entries"
complete -c boot -s j -l json -d "Output detected targets in JSON format"
complete -c boot -s n -l dry-run -d "Dry-run mode (no NVRAM writes or reboot)"
complete -c boot -s y -l yes -d "Assume yes for confirmations"
complete -c boot -l no-reboot -d "Program next boot without rebooting"
complete -c boot -l allow-same -d "Allow targeting currently running OS"
complete -c boot -l redact -d "Redact sensitive kernel parameters"
complete -c boot -l rescan -d "Force rescan of boot targets"
complete -c boot -l color -d "Force colored output"
complete -c boot -l no-color -d "Disable colored output"
complete -c boot -l max-targets -r -d "Maximum targets to detect"
complete -c boot -s V -l version -d "Show boot version"
complete -c boot -a "(/usr/local/bin/boot --complete 2>/dev/null | string escape --no-quoted)"'

    if [[ -d /etc/profile.d ]]; then
        write_system_file "$sys_profile_sh" "$SYS_PROFILE_SH" 644 || return 1
        write_system_file "$sys_profile_csh" "$SYS_PROFILE_CSH" 644 || return 1
    fi
    write_system_file "$sys_bash_comp" "$SYS_BASH_COMP" 644 || return 1
    write_system_file "$sys_zsh_comp" "$SYS_ZSH_COMP" 644 || return 1
    write_system_file "$sys_fish_func" "$SYS_FISH_FUNC" 644 || return 1
    write_system_file "$sys_fish_comp" "$SYS_FISH_COMP" 644 || return 1
}

validate_safe_user_path() {
    local target="$1"
    local expect_kind="${2:-any}"
    local rel="" current="" owner="" resolved_target="" resolved_owner=""
    local -a components=()
    if [[ -z "$TARGET_HOME" || "$TARGET_HOME" != /* || ! -d "$TARGET_HOME" || -L "$TARGET_HOME" ]]; then
        say "${RED}[!] Target home directory is invalid: ${TARGET_HOME:-empty}.${RESET}"
        return 1
    fi
    if [[ "$TARGET_USER" != "root" ]]; then
        owner="$(stat -c '%u' -- "$TARGET_HOME" 2>/dev/null || printf '0')"
        if [[ "$owner" != "$TARGET_UID" ]]; then
            say "${RED}[!] Home directory ${TARGET_HOME} is owned by UID ${owner}, expected UID ${TARGET_UID}.${RESET}"
            return 1
        fi
    fi
    if [[ "$target" == "$TARGET_HOME" ]]; then
        if [[ "$expect_kind" == "file" ]]; then
            say "${RED}[!] Expected regular file at ${target}.${RESET}"
            return 1
        fi
        return 0
    fi
    if [[ "$target" != "$HOME_PREFIX/"* ]]; then
        say "${RED}[!] Refusing path outside target home directory: ${target}.${RESET}"
        return 1
    fi
    rel="${target#"$HOME_PREFIX"/}"
    [[ -n "$rel" ]] || return 1
    IFS='/' read -ra components <<< "$rel"
    (( ${#components[@]} > 0 )) || return 1
    current="$HOME_PREFIX"
    local last_idx=$(( ${#components[@]} - 1 ))
    local idx=0 part=""
    for ((idx = 0; idx <= last_idx; idx++)); do
        part="${components[idx]}"
        if [[ -z "$part" || "$part" == "." || "$part" == ".." ]]; then
            say "${RED}[!] Invalid path component in ${target}.${RESET}"
            return 1
        fi
        current="$current/$part"
        if [[ -L "$current" ]]; then
            if (( idx == last_idx )) && [[ "$expect_kind" == "file" && -f "$current" ]]; then
                resolved_target="$(readlink -f -- "$current" 2>/dev/null || true)"
                if [[ -n "$resolved_target" && -f "$resolved_target" ]]; then
                    [[ "$TARGET_USER" == "root" ]] && return 0
                    resolved_owner="$(stat -c '%u' -- "$resolved_target" 2>/dev/null || printf '0')"
                    [[ "$resolved_owner" == "$TARGET_UID" ]] && return 0
                fi
            fi
            say "${RED}[!] Refusing symbolic link at ${current}.${RESET}"
            return 1
        fi
        if [[ -e "$current" ]]; then
            if (( idx < last_idx )); then
                [[ -d "$current" ]] || return 1
            else
                case "$expect_kind" in
                    dir) [[ -d "$current" ]] || return 1 ;;
                    file) [[ -f "$current" ]] || return 1 ;;
                    any) [[ -d "$current" || -f "$current" ]] || return 1 ;;
                esac
            fi
            if [[ "$TARGET_USER" != "root" ]]; then
                owner="$(stat -c '%u' -- "$current" 2>/dev/null || printf '0')"
                if [[ "$owner" != "$TARGET_UID" ]]; then
                    if [[ "$owner" == "0" ]] && (( EUID == 0 || SUDO_AUTHENTICATED == 1 )); then
                        run_root chown -h "$TARGET_UID:$TARGET_GID" -- "$current" 2>/dev/null || true
                        owner="$(stat -c '%u' -- "$current" 2>/dev/null || printf '0')"
                    fi
                    [[ "$owner" == "$TARGET_UID" ]] || return 1
                fi
            fi
        fi
    done
    return 0
}

ensure_safe_user_dir() {
    local dir="$1"
    local rel="" current="" owner="" part=""
    local -a components=()
    validate_safe_user_path "$dir" "dir" || return 1
    [[ "$dir" == "$TARGET_HOME" ]] && return 0
    rel="${dir#"$HOME_PREFIX"/}"
    IFS='/' read -ra components <<< "$rel"
    current="$HOME_PREFIX"
    if (( ${#components[@]} > 0 )); then
        for part in "${components[@]}"; do
            current="$current/$part"
            [[ -L "$current" ]] && return 1
            if [[ ! -e "$current" ]]; then
                run_as_target_user mkdir -- "$current" || return 1
                [[ -L "$current" ]] && return 1
                if (( EUID == 0 )); then
                    chown -h "$TARGET_UID:$TARGET_GID" -- "$current" 2>/dev/null || true
                fi
            else
                [[ -d "$current" && ! -L "$current" ]] || return 1
                if [[ "$TARGET_USER" != "root" ]]; then
                    owner="$(stat -c '%u' -- "$current" 2>/dev/null || printf '0')"
                    [[ "$owner" == "$TARGET_UID" ]] || return 1
                fi
            fi
        done
    fi
    return 0
}

record_added_directive() {
    local marker="$1"
    local temporary="" file_mode="644"
    ensure_safe_user_dir "$STATE_DIR" || return 1
    validate_safe_user_path "$STATE_FILE" "file" || return 1
    if [[ -f "$STATE_FILE" ]]; then
        file_mode="$(stat -c '%a' -- "$STATE_FILE" 2>/dev/null || printf '644')"
        if grep -Fqx -- "$marker" "$STATE_FILE"; then
            return 0
        fi
    fi
    temporary="$(run_as_target_user mktemp "$STATE_DIR/.multiboot.XXXXXX")" || return 1
    if [[ -f "$STATE_FILE" ]]; then
        if ! run_as_target_user cp -- "$STATE_FILE" "$temporary"; then
            run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
            return 1
        fi
    fi
    if ! printf '%s\n' "$marker" | run_as_target_user tee -a "$temporary" >/dev/null; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! run_as_target_user chmod "$file_mode" -- "$temporary"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! validate_safe_user_path "$STATE_FILE" "file" || ! run_as_target_user mv -Tf -- "$temporary" "$STATE_FILE"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
}

write_user_file() {
    local source="$1"
    local destination="$2"
    local mode="${3:-644}"
    local marker="${4:-}"
    local dest_dir="" temporary="" actual_dest=""
    validate_safe_user_path "$destination" "file" || return 1
    actual_dest="$destination"
    if [[ -L "$destination" ]]; then
        actual_dest="$(readlink -f -- "$destination")"
    fi
    dest_dir="$(dirname -- "$actual_dest")"
    if [[ -n "$marker" && -f "$actual_dest" ]]; then
        if ! grep -Fqx -- "file:$marker" "$STATE_FILE" 2>/dev/null; then
            ensure_safe_user_dir "$STATE_DIR" || return 1
            validate_safe_user_path "$STATE_DIR/backup-$marker" "file" || return 1
            if [[ ! -e "$STATE_DIR/backup-$marker" ]]; then
                run_as_target_user cp -P -- "$actual_dest" "$STATE_DIR/backup-$marker" || return 1
            fi
        fi
    fi
    if [[ "$destination" == "$actual_dest" ]]; then
        ensure_safe_user_dir "$dest_dir" || return 1
        validate_safe_user_path "$destination" "file" || return 1
    fi
    temporary="$(run_as_target_user mktemp "$dest_dir/.multiboot.XXXXXX")" || return 1
    if ! printf '%s\n' "$source" | run_as_target_user tee "$temporary" >/dev/null; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! run_as_target_user chmod "$mode" -- "$temporary"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! validate_safe_user_path "$destination" "file" || ! run_as_target_user mv -Tf -- "$temporary" "$actual_dest"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if [[ -n "$marker" ]]; then
        record_added_directive "file:$marker" || return 1
    fi
}

append_unique_line() {
    local file="$1"
    local line="$2"
    local marker="${3:-}"
    local dest_dir="" temporary="" file_mode="644" existed_before=0 actual_file=""
    validate_safe_user_path "$file" "file" || return 1
    actual_file="$file"
    if [[ -L "$file" ]]; then
        actual_file="$(readlink -f -- "$file")"
    fi
    dest_dir="$(dirname -- "$actual_file")"
    if [[ "$file" == "$actual_file" ]]; then
        ensure_safe_user_dir "$dest_dir" || return 1
        validate_safe_user_path "$file" "file" || return 1
    fi
    if [[ -f "$actual_file" ]]; then
        existed_before=1
        file_mode="$(stat -c '%a' -- "$actual_file" 2>/dev/null || printf '644')"
        if grep -Fqx -- "$line" "$actual_file"; then
            return 0
        fi
    fi
    temporary="$(run_as_target_user mktemp "$dest_dir/.multiboot.XXXXXX")" || return 1
    if (( existed_before == 1 )); then
        if ! run_as_target_user cp -- "$actual_file" "$temporary"; then
            run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
            return 1
        fi
    fi
    if ! printf '%s\n' "$line" | run_as_target_user tee -a "$temporary" >/dev/null; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! run_as_target_user chmod "$file_mode" -- "$temporary"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! validate_safe_user_path "$file" "file" || ! run_as_target_user mv -Tf -- "$temporary" "$actual_file"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if (( existed_before == 0 )); then
        record_added_directive "created:$file" || return 1
    fi
    [[ -n "$marker" ]] && record_added_directive "$marker"
}

prepend_unique_line() {
    local file="$1"
    local line="$2"
    local marker="${3:-}"
    local temporary="" dest_dir="" file_mode="644" existed_before=0 actual_file=""
    validate_safe_user_path "$file" "file" || return 1
    actual_file="$file"
    if [[ -L "$file" ]]; then
        actual_file="$(readlink -f -- "$file")"
    fi
    dest_dir="$(dirname -- "$actual_file")"
    if [[ "$file" == "$actual_file" ]]; then
        ensure_safe_user_dir "$dest_dir" || return 1
        validate_safe_user_path "$file" "file" || return 1
    fi
    if [[ -f "$actual_file" ]]; then
        existed_before=1
        file_mode="$(stat -c '%a' -- "$actual_file" 2>/dev/null || printf '644')"
        if grep -Fqx -- "$line" "$actual_file"; then
            return 0
        fi
    fi
    temporary="$(run_as_target_user mktemp "$dest_dir/.multiboot.XXXXXX")" || return 1
    if ! printf '%s\n' "$line" | run_as_target_user tee "$temporary" >/dev/null; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if (( existed_before == 1 )); then
        if ! run_as_target_user tee -a "$temporary" < "$actual_file" >/dev/null; then
            run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
            return 1
        fi
    fi
    if ! run_as_target_user chmod "$file_mode" -- "$temporary"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! validate_safe_user_path "$file" "file" || ! run_as_target_user mv -Tf -- "$temporary" "$actual_file"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if (( existed_before == 0 )); then
        record_added_directive "created:$file" || return 1
    fi
    [[ -n "$marker" ]] && record_added_directive "$marker"
}

remove_exact_line() {
    local file="$1"
    local line="$2"
    local temporary="" dest_dir="" file_mode="644" actual_file=""
    [[ -e "$file" ]] || return 0
    validate_safe_user_path "$file" "file" || return 1
    actual_file="$file"
    if [[ -L "$file" ]]; then
        actual_file="$(readlink -f -- "$file")"
    fi
    [[ -f "$actual_file" ]] || return 0
    dest_dir="$(dirname -- "$actual_file")"
    file_mode="$(stat -c '%a' -- "$actual_file" 2>/dev/null || printf '644')"
    temporary="$(run_as_target_user mktemp "$dest_dir/.multiboot.XXXXXX")" || return 1
    if ! TARGET_LINE="$line" awk '$0 != ENVIRON["TARGET_LINE"]' "$actual_file" | run_as_target_user tee "$temporary" >/dev/null; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! run_as_target_user chmod "$file_mode" -- "$temporary"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
    if ! validate_safe_user_path "$file" "file" || ! run_as_target_user mv -Tf -- "$temporary" "$actual_file"; then
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 1
    fi
}

cleanup_created_empty_dotfile() {
    local file="$1"
    [[ -f "$file" && ! -L "$file" ]] || return 0
    validate_safe_user_path "$file" "file" || return 0
    if grep -Fqx -- "created:$file" "$STATE_FILE" 2>/dev/null; then
        if [[ -z "$(tr -d '[:space:]' < "$file" 2>/dev/null || true)" ]]; then
            run_as_target_user rm -f -- "$file" 2>/dev/null || true
        fi
    fi
}

scrub_legacy_fish_history() {
    local fish_history="$FISH_DATA_DIR/fish_history"
    local temporary="" file_mode="644"
    [[ -f "$fish_history" && ! -L "$fish_history" ]] || return 0
    validate_safe_user_path "$fish_history" "file" || return 0
    grep -Fq -- "- cmd: boot '" "$fish_history" 2>/dev/null || return 0
    file_mode="$(stat -c '%a' -- "$fish_history" 2>/dev/null || printf '644')"
    temporary="$(run_as_target_user mktemp "$FISH_DATA_DIR/.multiboot.XXXXXX")" || return 0
    awk '
        /^- cmd: boot '\''.*'\''$/ { skip=1; next }
        skip==1 && /^  when: [0-9]+$/ { skip=0; next }
        { skip=0; print }
    ' "$fish_history" | run_as_target_user tee "$temporary" >/dev/null || {
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
        return 0
    }
    run_as_target_user chmod "$file_mode" -- "$temporary" >/dev/null 2>&1 || true
    run_as_target_user mv -Tf -- "$temporary" "$fish_history" >/dev/null 2>&1 || {
        run_as_target_user rm -f -- "$temporary" >/dev/null 2>&1 || true
    }
}

configure_shells() {
    local fish_function="" fish_completion="" zsh_completion="" bash_completion="" nu_completion=""
    local elvish_module="" xonsh_module="" pwsh_block="" tcsh_block="" ksh_block="" oils_block="" ion_block="" murex_block=""
    local profile_file="" bashrc="" zshrc="" nu_config="" elvish_rc="" pwsh_profile="" tcshrc="" cshrc=""
    local kshrc="" mkshrc="" oshrc="" yshrc="" ionrc="" murex_profile="" shrc=""
    local configured_list="" zsh_single_quoted_dir=""

    detect_all_shells
    install_system_wide_shell_hooks || return 1

    if has_shell_family fish; then
        fish_function="function boot --wraps=$BIN_PATH --description 'Multi Boot UEFI switcher'
    command $BIN_PATH \$argv
end"
        fish_completion="complete -c boot -f
complete -c boot -s h -l help -d 'Show detected operating systems and commands'
complete -c boot -s l -l list -d 'List detailed boot targets'
complete -c boot -s t -l test -d 'Test a boot target without rebooting'
complete -c boot -s f -l force -d 'Force close desktop applications and reboot'
complete -c boot -s s -l split-windows -d 'Split merged Windows BCD entries'
complete -c boot -s j -l json -d 'Output detected targets in JSON format'
complete -c boot -s n -l dry-run -d 'Dry-run mode (no NVRAM writes or reboot)'
complete -c boot -s y -l yes -d 'Assume yes for confirmations'
complete -c boot -l no-reboot -d 'Program next boot without rebooting'
complete -c boot -l allow-same -d 'Allow targeting currently running OS'
complete -c boot -l redact -d 'Redact sensitive kernel parameters'
complete -c boot -l rescan -d 'Force rescan of boot targets'
complete -c boot -l color -d 'Force colored output'
complete -c boot -l no-color -d 'Disable colored output'
complete -c boot -l max-targets -r -d 'Maximum targets to detect'
complete -c boot -s V -l version -d 'Show boot version'
complete -c boot -a '($BIN_PATH --complete 2>/dev/null | string escape --no-quoted)'"
        write_user_file "$fish_function" "$FISH_FUNC_DIR/boot.fish" 644 "fish-func" || return 1
        write_user_file "$fish_completion" "$FISH_COMP_DIR/boot.fish" 644 "fish-comp" || return 1
        scrub_legacy_fish_history
        configured_list+="Fish, "
    fi

    if has_shell_family zsh; then
        zsh_completion="#compdef boot
_boot() {
    local -a targets options
    targets=(\${(@f)\$(command $BIN_PATH --complete 2>/dev/null)})
    options=(
        '-h:Show help and detected targets'
        '-l:List detailed boot targets'
        '-t:Test target without rebooting'
        '-f:Force close desktop apps and reboot'
        '-s:Split merged Windows BCD entries'
        '-j:Emit targets as JSON'
        '-n:Dry-run without modifying NVRAM'
        '-y:Skip confirmation prompt'
        '--rescan:Force rescan of boot targets'
        '--color:Force colored output'
        '--no-color:Disable colored output'
        '-V:Show version'
    )
    _describe 'boot options' options
    _describe 'boot targets' targets
}
compdef _boot boot"
        write_user_file "$zsh_completion" "$ZSH_COMP_DIR/_boot" 644 "zsh-comp" || return 1
        zshrc="$HOME_PREFIX/.zshrc"
        zsh_single_quoted_dir="'${ZSH_COMP_DIR//\'/\'\\\'\'}'"
        prepend_unique_line "$zshrc" "fpath=(${zsh_single_quoted_dir} \$fpath)" zsh-fpath || return 1
        append_unique_line "$zshrc" 'autoload -Uz compinit && compinit' zsh-compinit || return 1
        append_unique_line "$zshrc" 'compdef _boot boot' zsh-compdef || return 1
        configured_list+="Zsh, "
    fi

    if has_shell_family bash; then
        bash_completion="_boot_complete() {
    local current=\"\${COMP_WORDS[COMP_CWORD]}\" word unescaped prefix=\"\" quote_mode=\"none\"
    local index i ch
    local -a options typed
    options=(-h --help -l --list -t --test -f --force -s --split-windows -j --json -n --dry-run -y --yes --no-reboot --allow-same --redact --rescan --color --no-color --max-targets -V --version)
    typed=()
    COMPREPLY=()
    for ((index=1; index<COMP_CWORD; index++)); do
        word=\"\${COMP_WORDS[index]}\"
        case \"\$word\" in
            -h|--help|-l|--list|-s|--split-windows|-j|--json|-V|--version)
                return 0
                ;;
            -f|--force|-t|--test|-n|--dry-run|-y|--yes|--no-reboot|--allow-same|--redact|--rescan|--color|--no-color|--max-targets)
                ;;
            *)
                typed+=(\"\$word\")
                ;;
        esac
    done
    if (( COMP_CWORD == 1 )) && [[ -z \"\$current\" || \"\$current\" == -* ]]; then
        for word in \"\${options[@]}\"; do
            [[ \"\$word\" == \"\$current\"* ]] && COMPREPLY+=(\"\$word\")
        done
        [[ \"\$current\" == -* ]] && return 0
    fi
    if (( \${#typed[@]} > 0 )); then
        prefix=\"\${typed[*]} \"
    fi
    prefix+=\"\$current\"
    if [[ \"\$prefix\" == \\\"* ]]; then
        quote_mode=\"double\"
        prefix=\"\${prefix:1}\"
    elif [[ \"\$prefix\" == \\'* ]]; then
        quote_mode=\"single\"
        prefix=\"\${prefix:1}\"
    fi
    unescaped=\"\"
    if [[ \"\$quote_mode\" == \"none\" ]]; then
        for ((i=0; i<\${#prefix}; i++)); do
            ch=\"\${prefix:i:1}\"
            if [[ \"\$ch\" == \"\\\\\" && \$((i + 1)) -lt \${#prefix} ]]; then
                i=\$((i + 1))
                unescaped+=\"\${prefix:i:1}\"
            else
                unescaped+=\"\$ch\"
            fi
        done
    else
        unescaped=\"\$prefix\"
    fi
    local prior_unescaped=\"\"
    if (( \${#typed[@]} > 0 )); then
        local prior_raw=\"\${typed[*]} \"
        for ((i=0; i<\${#prior_raw}; i++)); do
            ch=\"\${prior_raw:i:1}\"
            if [[ \"\$ch\" == \"\\\\\" && \$((i + 1)) -lt \${#prior_raw} ]]; then
                i=\$((i + 1))
                prior_unescaped+=\"\${prior_raw:i:1}\"
            else
                prior_unescaped+=\"\$ch\"
            fi
        done
    fi
    local candidate escaped_candidate
    while IFS= read -r candidate; do
        [[ \"\$candidate\" == \"\$unescaped\"* ]] || continue
        if [[ -n \"\$prior_unescaped\" ]]; then
            candidate=\"\${candidate#\"\$prior_unescaped\"}\"
        fi
        if [[ \"\$quote_mode\" == \"none\" ]]; then
            printf -v escaped_candidate '%q' \"\$candidate\"
            COMPREPLY+=(\"\$escaped_candidate\")
        else
            COMPREPLY+=(\"\$candidate\")
        fi
    done < <(command $BIN_PATH --complete 2>/dev/null)
}
complete -F _boot_complete boot"
        write_user_file "$bash_completion" "$BASH_COMP_DIR/boot" 644 "bash-comp" || return 1
        bashrc="$HOME_PREFIX/.bashrc"
        append_unique_line "$bashrc" '[[ -r "$HOME/.local/share/bash-completion/completions/boot" ]] && source "$HOME/.local/share/bash-completion/completions/boot"' bash-completion || return 1
        configured_list+="Bash, "
    fi

    if has_shell_family nu; then
        nu_completion="def 'nu-complete boot' [] {
    ^$BIN_PATH --complete | lines
}
export extern boot [...args: string@\"nu-complete boot\"]"
        write_user_file "$nu_completion" "$NU_DIR/boot.nu" 644 "nu-comp" || return 1
        nu_config="$NU_DIR/config.nu"
        append_unique_line "$nu_config" 'source ~/.config/nushell/boot.nu' nu-source || return 1
        configured_list+="Nushell, "
    fi

    if has_shell_family elvish; then
        elvish_module="use str
set edit:completion:arg-completer[boot] = {|@args|
    var flags = ['-h' '--help' '-l' '--list' '-t' '--test' '-f' '--force' '-s' '--split-windows' '-j' '--json' '-n' '--dry-run' '-y' '--yes' '--rescan' '--color' '--no-color' '--max-targets' '-V' '--version']
    for f \$flags { put \$f }
    try {
        for line [($BIN_PATH --complete 2>/dev/null | str:split \"\n\" (slurp))] {
            if (not (eq \$line '')) { put \$line }
        }
    } catch _ { }
}"
        write_user_file "$elvish_module" "$ELVISH_LIB_DIR/boot.elv" 644 "elvish-comp" || return 1
        elvish_rc="$ELVISH_DIR/rc.elv"
        append_unique_line "$elvish_rc" 'use boot' elvish-use || return 1
        configured_list+="Elvish, "
    fi

    if has_shell_family xonsh; then
        xonsh_module="import subprocess
from xonsh.completers.tools import contextual_command_completer

@contextual_command_completer
def _multiboot_completer(context):
    if not context.args or context.args[0].value != 'boot':
        return None
    opts = {'-h', '--help', '-l', '--list', '-t', '--test', '-f', '--force', '-s', '--split-windows', '-j', '--json', '-n', '--dry-run', '-y', '--yes', '--rescan', '--color', '--no-color', '--max-targets', '-V', '--version'}
    try:
        out = subprocess.check_output(['$BIN_PATH', '--complete'], text=True, stderr=subprocess.DEVNULL)
        for line in out.splitlines():
            if line.strip():
                opts.add(line.strip())
    except Exception:
        pass
    return {c for c in opts if c.startswith(context.prefix)}

completer add multiboot _multiboot_completer start"
        write_user_file "$xonsh_module" "$XONSH_RCD_DIR/boot.xsh" 644 "xonsh-comp" || return 1
        configured_list+="Xonsh, "
    fi

    if has_shell_family pwsh; then
        pwsh_profile="$PWSH_DIR/Microsoft.PowerShell_profile.ps1"
        pwsh_block="Register-ArgumentCompleter -Native -CommandName boot -ScriptBlock { param(\$wordToComplete, \$commandAst, \$cursorPosition) @('-h','--help','-l','--list','-t','--test','-f','--force','-s','--split-windows','-j','--json','-n','--dry-run','-y','--yes','--rescan','--color','--no-color','--max-targets','-V','--version') + (& '$BIN_PATH' --complete 2>\$null) | Where-Object { \$_ -like \"\$wordToComplete*\" } | ForEach-Object { [System.Management.Automation.CompletionResult]::new(\$_, \$_, 'ParameterValue', \$_) } }"
        append_unique_line "$pwsh_profile" "$pwsh_block" pwsh-comp || return 1
        configured_list+="PowerShell, "
    fi

    if has_shell_family tcsh; then
        tcsh_block="complete boot 'p/*/\`/usr/local/bin/boot --complete\`/'"
        if [[ -f "$HOME_PREFIX/.tcshrc" || -n "${DETECTED_SHELLS[tcsh]+x}" ]]; then
            tcshrc="$HOME_PREFIX/.tcshrc"
            append_unique_line "$tcshrc" 'if ( "$path" !~ */usr/local/bin* ) set path = ( /usr/local/bin $path )' tcsh-path || return 1
            append_unique_line "$tcshrc" "$tcsh_block" tcsh-comp || return 1
        fi
        if [[ -f "$HOME_PREFIX/.cshrc" || -n "${DETECTED_SHELLS[csh]+x}" ]]; then
            cshrc="$HOME_PREFIX/.cshrc"
            append_unique_line "$cshrc" 'if ( "$path" !~ */usr/local/bin* ) set path = ( /usr/local/bin $path )' csh-path || return 1
        fi
        configured_list+="Tcsh/Csh, "
    fi

    if has_shell_family ksh; then
        ksh_block='case ":$PATH:" in *:/usr/local/bin:*) ;; *) export PATH="/usr/local/bin:$PATH" ;; esac'
        if [[ -f "$HOME_PREFIX/.kshrc" || -n "${DETECTED_SHELLS[ksh]+x}" || -n "${DETECTED_SHELLS[ksh93]+x}" ]]; then
            kshrc="$HOME_PREFIX/.kshrc"
            append_unique_line "$kshrc" "$ksh_block" ksh-path || return 1
        fi
        if [[ -f "$HOME_PREFIX/.mkshrc" || -n "${DETECTED_SHELLS[mksh]+x}" ]]; then
            mkshrc="$HOME_PREFIX/.mkshrc"
            append_unique_line "$mkshrc" "$ksh_block" mksh-path || return 1
        fi
        configured_list+="Ksh/Mksh, "
    fi

    if has_shell_family oils; then
        oils_block='case ":$PATH:" in *:/usr/local/bin:*) ;; *) export PATH="/usr/local/bin:$PATH" ;; esac'
        oshrc="$OILS_DIR/oshrc"
        yshrc="$OILS_DIR/yshrc"
        append_unique_line "$oshrc" "$oils_block" osh-path || return 1
        append_unique_line "$yshrc" "$oils_block" ysh-path || return 1
        configured_list+="Oils, "
    fi

    if has_shell_family ion; then
        ion_block='export PATH = "/usr/local/bin:${PATH}"'
        ionrc="$ION_DIR/initrc"
        append_unique_line "$ionrc" "$ion_block" ion-path || return 1
        configured_list+="Ion, "
    fi

    if has_shell_family murex; then
        murex_profile="$HOME_PREFIX/.murex_profile"
        murex_block='autocomplete set boot %[{ Dynamic: ({ /usr/local/bin/boot --complete }) }]'
        append_unique_line "$murex_profile" "$murex_block" murex-comp || return 1
        configured_list+="Murex, "
    fi

    profile_file="$HOME_PREFIX/.profile"
    validate_safe_user_path "$profile_file" "file" || return 1
    if ! grep -Fq '/usr/local/bin' "$profile_file" 2>/dev/null; then
        append_unique_line "$profile_file" 'export PATH="/usr/local/bin:$PATH"' profile-path || return 1
    fi
    if [[ -f "$HOME_PREFIX/.shrc" ]]; then
        shrc="$HOME_PREFIX/.shrc"
        if ! grep -Fq '/usr/local/bin' "$shrc" 2>/dev/null; then
            append_unique_line "$shrc" 'export PATH="/usr/local/bin:$PATH"' shrc-path || return 1
        fi
    fi

    if [[ -n "$configured_list" ]]; then
        say "${GREEN}[+] Configured shells: ${configured_list}and POSIX/TTY PATH.${RESET}"
    else
        say "${GREEN}[+] Configured POSIX/TTY PATH.${RESET}"
    fi
    say "${GREEN}[+] Installed system-wide vendor shell completions and /etc/profile.d hooks.${RESET}"
}

do_sync_shells() {
    if [[ ! -x "$BIN_PATH" ]]; then
        say "${RED}[!] Multi Boot is not installed yet. Run Install first.${RESET}"
        return 1
    fi
    authenticate_root || return 1
    if ! configure_shells; then
        cleanup_active_state
        say "${RED}[!] Failed to synchronize shell integrations.${RESET}"
        return 1
    fi
    cleanup_active_state
    say "${GREEN}[+] All detected shells have been synchronized.${RESET}"
}

remove_empty_user_dirs() {
    local dir=""
    local -a candidate_dirs=(
        "$FISH_FUNC_DIR" "$FISH_COMP_DIR" "$FISH_DIR"
        "$ZSH_COMP_DIR" "$HOME_PREFIX/.zsh"
        "$BASH_COMP_DIR" "$HOME_PREFIX/.local/share/bash-completion"
        "$NU_DIR" "$ELVISH_LIB_DIR" "$ELVISH_DIR"
        "$XONSH_RCD_DIR" "$XONSH_DIR" "$PWSH_DIR" "$OILS_DIR" "$ION_DIR"
    )
    for dir in "${candidate_dirs[@]}"; do
        if [[ -d "$dir" && ! -L "$dir" ]]; then
            validate_safe_user_path "$dir" "dir" 2>/dev/null || continue
            run_as_target_user rmdir -- "$dir" 2>/dev/null || true
        fi
    done
}

cleanup_user_shell_artifacts() {
    local -a user_file_pairs=(
        "$FISH_FUNC_DIR/boot.fish|fish-func"
        "$FISH_COMP_DIR/boot.fish|fish-comp"
        "$ZSH_COMP_DIR/_boot|zsh-comp"
        "$BASH_COMP_DIR/boot|bash-comp"
        "$NU_DIR/boot.nu|nu-comp"
        "$ELVISH_LIB_DIR/boot.elv|elvish-comp"
        "$XONSH_RCD_DIR/boot.xsh|xonsh-comp"
    )
    local pair="" target_file="" marker_name=""
    for pair in "${user_file_pairs[@]}"; do
        target_file="${pair%%|*}"
        marker_name="${pair#*|}"
        if [[ -e "$target_file" || -L "$target_file" ]]; then
            validate_safe_user_path "$target_file" "file" || return 1
            if [[ -f "$STATE_DIR/backup-$marker_name" && ! -L "$STATE_DIR/backup-$marker_name" ]]; then
                validate_safe_user_path "$STATE_DIR/backup-$marker_name" "file" || return 1
                run_as_target_user mv -Tf -- "$STATE_DIR/backup-$marker_name" "$target_file" || return 1
            elif grep -Fqx "file:$marker_name" "$STATE_FILE" 2>/dev/null || grep -Fq "$BIN_PATH" "$target_file" 2>/dev/null; then
                run_as_target_user rm -f -- "$target_file" || return 1
            else
                say "${YELLOW}[!] Preserved pre-existing file: ${target_file}${RESET}"
            fi
        fi
    done

    local zsh_single_quoted_dir="'${ZSH_COMP_DIR//\'/\'\\\'\'}'"
    remove_exact_line "$HOME_PREFIX/.zshrc" "fpath=(${zsh_single_quoted_dir} \$fpath)" || return 1
    remove_exact_line "$HOME_PREFIX/.zshrc" "fpath=(\"$ZSH_COMP_DIR\" \$fpath)" || return 1
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'zsh-compinit' "$STATE_FILE"; then
        remove_exact_line "$HOME_PREFIX/.zshrc" 'autoload -Uz compinit && compinit' || return 1
    fi
    remove_exact_line "$HOME_PREFIX/.zshrc" 'compdef _boot boot' || return 1
    remove_exact_line "$HOME_PREFIX/.bashrc" '[[ -r "$HOME/.local/share/bash-completion/completions/boot" ]] && source "$HOME/.local/share/bash-completion/completions/boot"' || return 1
    remove_exact_line "$NU_DIR/config.nu" 'source ~/.config/nushell/boot.nu' || return 1
    remove_exact_line "$ELVISH_DIR/rc.elv" 'use boot' || return 1
    remove_exact_line "$PWSH_DIR/Microsoft.PowerShell_profile.ps1" "Register-ArgumentCompleter -Native -CommandName boot -ScriptBlock { param(\$wordToComplete, \$commandAst, \$cursorPosition) @('-h','--help','-l','--list','-t','--test','-f','--force','-s','--split-windows','-j','--json','-n','--dry-run','-y','--yes','-V','--version') + (& '$BIN_PATH' --complete 2>\$null) | Where-Object { \$_ -like \"\$wordToComplete*\" } | ForEach-Object { [System.Management.Automation.CompletionResult]::new(\$_, \$_, 'ParameterValue', \$_) } }" || return 1
    remove_exact_line "$PWSH_DIR/Microsoft.PowerShell_profile.ps1" "Register-ArgumentCompleter -Native -CommandName boot -ScriptBlock { param(\$wordToComplete, \$commandAst, \$cursorPosition) @('-h','--help','-l','--list','-t','--test','-f','--force','-s','--split-windows','-j','--json','-n','--dry-run','-y','--yes','--rescan','--color','--no-color','--max-targets','-V','--version') + (& '$BIN_PATH' --complete 2>\$null) | Where-Object { \$_ -like \"\$wordToComplete*\" } | ForEach-Object { [System.Management.Automation.CompletionResult]::new(\$_, \$_, 'ParameterValue', \$_) } }" || return 1
    remove_exact_line "$HOME_PREFIX/.tcshrc" "complete boot 'p/*/\`/usr/local/bin/boot --complete\`/'" || return 1
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'tcsh-path' "$STATE_FILE"; then
        remove_exact_line "$HOME_PREFIX/.tcshrc" 'if ( "$path" !~ */usr/local/bin* ) set path = ( /usr/local/bin $path )' || return 1
    fi
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'csh-path' "$STATE_FILE"; then
        remove_exact_line "$HOME_PREFIX/.cshrc" 'if ( "$path" !~ */usr/local/bin* ) set path = ( /usr/local/bin $path )' || return 1
    fi
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'ksh-path' "$STATE_FILE"; then
        remove_exact_line "$HOME_PREFIX/.kshrc" 'case ":$PATH:" in *:/usr/local/bin:*) ;; *) export PATH="/usr/local/bin:$PATH" ;; esac' || return 1
    fi
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'mksh-path' "$STATE_FILE"; then
        remove_exact_line "$HOME_PREFIX/.mkshrc" 'case ":$PATH:" in *:/usr/local/bin:*) ;; *) export PATH="/usr/local/bin:$PATH" ;; esac' || return 1
    fi
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'osh-path' "$STATE_FILE"; then
        remove_exact_line "$OILS_DIR/oshrc" 'case ":$PATH:" in *:/usr/local/bin:*) ;; *) export PATH="/usr/local/bin:$PATH" ;; esac' || return 1
    fi
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'ysh-path' "$STATE_FILE"; then
        remove_exact_line "$OILS_DIR/yshrc" 'case ":$PATH:" in *:/usr/local/bin:*) ;; *) export PATH="/usr/local/bin:$PATH" ;; esac' || return 1
    fi
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'ion-path' "$STATE_FILE"; then
        remove_exact_line "$ION_DIR/initrc" 'export PATH = "/usr/local/bin:${PATH}"' || return 1
    fi
    remove_exact_line "$HOME_PREFIX/.murex_profile" 'autocomplete set boot %[{ Dynamic: ({ /usr/local/bin/boot --complete }) }]' || return 1
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'profile-path' "$STATE_FILE"; then
        remove_exact_line "$HOME_PREFIX/.profile" 'export PATH="/usr/local/bin:$PATH"' || return 1
    fi
    if [[ -f "$STATE_FILE" ]] && grep -Fqx 'shrc-path' "$STATE_FILE"; then
        remove_exact_line "$HOME_PREFIX/.shrc" 'export PATH="/usr/local/bin:$PATH"' || return 1
    fi

    scrub_legacy_fish_history

    local dotfile=""
    for dotfile in "$HOME_PREFIX/.zshrc" "$HOME_PREFIX/.bashrc" "$NU_DIR/config.nu" "$ELVISH_DIR/rc.elv" "$PWSH_DIR/Microsoft.PowerShell_profile.ps1" "$HOME_PREFIX/.tcshrc" "$HOME_PREFIX/.cshrc" "$HOME_PREFIX/.kshrc" "$HOME_PREFIX/.mkshrc" "$OILS_DIR/oshrc" "$OILS_DIR/yshrc" "$ION_DIR/initrc" "$HOME_PREFIX/.murex_profile" "$HOME_PREFIX/.profile" "$HOME_PREFIX/.shrc"; do
        cleanup_created_empty_dotfile "$dotfile"
    done

    if [[ -e "$STATE_DIR" ]]; then
        validate_safe_user_path "$STATE_DIR" "dir" || return 1
        run_as_target_user rm -rf -- "$STATE_DIR" 2>/dev/null || true
    fi
    if [[ -e "$CACHE_DIR" ]]; then
        validate_safe_user_path "$CACHE_DIR" "dir" || return 1
        run_as_target_user rm -rf -- "$CACHE_DIR" 2>/dev/null || true
    fi
    remove_empty_user_dirs
}

remove_system_wide_files() {
    local sys_file=""
    local -a sys_files=(
        "$SYS_PROFILE_SH"
        "$SYS_PROFILE_CSH"
        "$SYS_BASH_COMP"
        "$SYS_ZSH_COMP"
        "$SYS_FISH_FUNC"
        "$SYS_FISH_COMP"
        "$SYS_MANIFEST"
    )
    if run_root test -f "$SYS_MANIFEST" 2>/dev/null; then
        while IFS= read -r sys_file || [[ -n "$sys_file" ]]; do
            [[ -n "$sys_file" && "$sys_file" == /* ]] || continue
            run_root rm -f -- "$sys_file" 2>/dev/null || true
        done < <(run_root cat "$SYS_MANIFEST" 2>/dev/null || true)
    fi
    for sys_file in "${sys_files[@]}"; do
        run_root rm -f -- "$sys_file" 2>/dev/null || true
    done
    run_root rm -rf -- "$SYS_LIB_DIR" 2>/dev/null || true
    run_root rmdir -- "$SYS_STATE_DIR" 2>/dev/null || true
    run_root rmdir -- "$SYS_BASH_COMP_DIR" 2>/dev/null || true
    run_root rmdir -- "/usr/local/share/bash-completion" 2>/dev/null || true
    run_root rmdir -- "$SYS_ZSH_COMP_DIR" 2>/dev/null || true
    run_root rmdir -- "/usr/local/share/zsh" 2>/dev/null || true
    run_root rmdir -- "$SYS_FISH_FUNC_DIR" 2>/dev/null || true
    run_root rmdir -- "$SYS_FISH_COMP_DIR" 2>/dev/null || true
    run_root rmdir -- "/usr/share/fish" 2>/dev/null || true
    run_root rmdir -- "$LIBEXEC_DIR" 2>/dev/null || true
}

rollback_system_files() {
    local backup_dir="$1"
    local exists_bin="$2" had_bin="$3"
    local exists_lib="$4" had_lib="$5"
    local exists_helper="$6" had_helper="$7"
    local exists_sudoers="$8" had_sudoers="$9"
    if (( had_bin == 1 )); then
        run_root install -d -m 755 -o root -g root "$BIN_DIR" >/dev/null 2>&1 || true
        run_root install -m 755 -o root -g root "$backup_dir/bin" "$BIN_PATH" >/dev/null 2>&1 || true
    elif (( exists_bin == 0 )); then
        run_root rm -f -- "$BIN_PATH" >/dev/null 2>&1 || true
    fi
    if (( had_lib == 1 )); then
        run_root rm -rf -- "$SYS_LIB_DIR" >/dev/null 2>&1 || true
        run_root cp -a -- "$backup_dir/lib" "$SYS_LIB_DIR" >/dev/null 2>&1 || true
    elif (( exists_lib == 0 )); then
        run_root rm -rf -- "$SYS_LIB_DIR" >/dev/null 2>&1 || true
    fi
    if (( had_helper == 1 )); then
        run_root install -d -m 755 -o root -g root "$LIBEXEC_DIR" >/dev/null 2>&1 || true
        run_root install -m 755 -o root -g root "$backup_dir/helper" "$HELPER_PATH" >/dev/null 2>&1 || true
    elif (( exists_helper == 0 )); then
        run_root rm -f -- "$HELPER_PATH" >/dev/null 2>&1 || true
    fi
    if (( had_sudoers == 1 )); then
        run_root install -d -m 755 -o root -g root "$SUDOERS_DIR" >/dev/null 2>&1 || true
        run_root install -m 440 -o root -g root "$backup_dir/sudoers" "$SUDOERS_PATH" >/dev/null 2>&1 || true
    elif (( exists_sudoers == 0 )); then
        run_root rm -f -- "$SUDOERS_PATH" >/dev/null 2>&1 || true
    fi
    if (( had_bin == 0 && had_lib == 0 && had_helper == 0 && had_sudoers == 0 )); then
        remove_system_wide_files
    fi
}

do_install() {
    local action="${1:-install}"
    local confirm_prompt="" backup_dir="" bl_summary="" bl_cnt="0" bl_names="" bl_fams=""
    local exists_bin=0 had_bin=0 exists_lib=0 had_lib=0 exists_helper=0 had_helper=0 exists_sudoers=0 had_sudoers=0

    if [[ ! -d /sys/firmware/efi ]]; then
        say "${RED}[!] UEFI runtime (/sys/firmware/efi) was not detected.${RESET}"
        say "${RED}    multi-boot requires a UEFI system to manage BootNext/BootOrder.${RESET}"
        return 1
    fi

    if ! validate_source_tree; then
        return 1
    fi

    if ! ensure_dependencies_ready 1; then
        cleanup_active_state
        return 1
    fi

    bl_summary="$(detect_bootloaders_summary)"
    IFS='|' read -r bl_cnt bl_names bl_fams <<< "$bl_summary"

    printf '\n'
    say "${BOLD}${BLUE}Multi Boot Installation Summary${RESET}"
    say "  Target User  : ${CYAN}${TARGET_USER}${RESET}"
    say "  Distribution : ${CYAN}$(detect_distro_pretty)${RESET} ($(detect_package_manager 2>/dev/null || printf 'unknown'))"
    say "  Bootloaders  : ${CYAN}${bl_names}${RESET} (${bl_cnt} target(s); families: ${bl_fams})"
    say "  Shells       : ${CYAN}$(format_detected_shells_list)${RESET}"
    say "  Deploy Paths : ${DIM}${BIN_PATH}, ${SYS_LIB_DIR}/, ${HELPER_PATH}, ${SUDOERS_PATH}${RESET}"
    printf '\n'

    if [[ "$action" == "repair" ]]; then
        confirm_prompt="Repair Multi Boot system files, library modules, sudoers policy, and shell completions?"
    else
        confirm_prompt="Proceed with installing Multi Boot system-wide for ${TARGET_USER}?"
    fi

    if ! confirm_yes_default "$confirm_prompt"; then
        cleanup_active_state
        say "${YELLOW}Operation cancelled.${RESET}"
        return 0
    fi

    authenticate_root || return 1

    backup_dir="$(mktemp -d)" || {
        cleanup_active_state
        return 1
    }
    _ACTIVE_CLEANUP_DIR="$backup_dir"

    if run_root test -e "$BIN_PATH" 2>/dev/null; then
        exists_bin=1
        if run_root cat "$BIN_PATH" > "$backup_dir/bin" 2>/dev/null; then
            had_bin=1
        fi
    fi
    if run_root test -d "$SYS_LIB_DIR" 2>/dev/null; then
        exists_lib=1
        if run_root cp -a -- "$SYS_LIB_DIR" "$backup_dir/lib" 2>/dev/null; then
            had_lib=1
        fi
    fi
    if run_root test -e "$HELPER_PATH" 2>/dev/null; then
        exists_helper=1
        if run_root cat "$HELPER_PATH" > "$backup_dir/helper" 2>/dev/null; then
            had_helper=1
        fi
    fi
    if run_root test -e "$SUDOERS_PATH" 2>/dev/null; then
        exists_sudoers=1
        if run_root cat "$SUDOERS_PATH" > "$backup_dir/sudoers" 2>/dev/null; then
            had_sudoers=1
        fi
    fi

    if ! install_system_libraries; then
        rollback_system_files "$backup_dir" "$exists_bin" "$had_bin" "$exists_lib" "$had_lib" "$exists_helper" "$had_helper" "$exists_sudoers" "$had_sudoers"
        cleanup_active_state
        say "${RED}[!] Failed to deploy libraries to ${SYS_LIB_DIR}.${RESET}"
        return 1
    fi
    say "${GREEN}[+] Installed all 9 library modules to ${SYS_LIB_DIR}.${RESET}"

    if ! create_efi_reader_helper; then
        rollback_system_files "$backup_dir" "$exists_bin" "$had_bin" "$exists_lib" "$had_lib" "$exists_helper" "$had_helper" "$exists_sudoers" "$had_sudoers"
        cleanup_active_state
        say "${RED}[!] Failed to install restricted EFI helper.${RESET}"
        return 1
    fi
    record_system_manifest "$HELPER_PATH" || true
    say "${GREEN}[+] Installed restricted helper at ${HELPER_PATH}.${RESET}"

    if ! create_sudoers_rule; then
        rollback_system_files "$backup_dir" "$exists_bin" "$had_bin" "$exists_lib" "$had_lib" "$exists_helper" "$had_helper" "$exists_sudoers" "$had_sudoers"
        cleanup_active_state
        say "${RED}[!] Failed to install sudoers policy.${RESET}"
        return 1
    fi
    record_system_manifest "$SUDOERS_PATH" || true
    say "${GREEN}[+] Validated and installed sudoers policy at ${SUDOERS_PATH}.${RESET}"

    if ! install_boot_binary; then
        rollback_system_files "$backup_dir" "$exists_bin" "$had_bin" "$exists_lib" "$had_lib" "$exists_helper" "$had_helper" "$exists_sudoers" "$had_sudoers"
        cleanup_active_state
        say "${RED}[!] Failed to install ${BIN_PATH}.${RESET}"
        return 1
    fi
    say "${GREEN}[+] Installed ${BIN_PATH}.${RESET}"

    if ! configure_shells; then
        if (( had_bin == 0 && had_lib == 0 && had_helper == 0 && had_sudoers == 0 )); then
            cleanup_user_shell_artifacts >/dev/null 2>&1 || true
        fi
        rollback_system_files "$backup_dir" "$exists_bin" "$had_bin" "$exists_lib" "$had_lib" "$exists_helper" "$had_helper" "$exists_sudoers" "$had_sudoers"
        cleanup_active_state
        say "${RED}[!] Failed to configure shell integrations; rolled back system files.${RESET}"
        return 1
    fi

    cleanup_active_state
    say "${GREEN}Installation completed successfully. Run 'boot -h' or 'boot -l' to test.${RESET}"
    say "${YELLOW}Note: Start a new shell session (or reload config) to activate new tab completions.${RESET}"
    return 0
}

do_remove() {
    local has_sys=0 check_path="" check_dir="" sys_backup_dir=""
    local exists_bin=0 had_bin=0 exists_helper=0 had_helper=0 exists_sudoers=0 had_sudoers=0

    if [[ ! -e "$BIN_PATH" && ! -d "$SYS_LIB_DIR" && ! -e "$SUDOERS_PATH" && ! -e "$LEGACY_SUDOERS_PATH" && ! -e "$HELPER_PATH" \
        && ! -e "$SYS_MANIFEST" && ! -e "$SYS_PROFILE_SH" && ! -e "$SYS_PROFILE_CSH" \
        && ! -e "$SYS_BASH_COMP" && ! -e "$SYS_ZSH_COMP" && ! -e "$SYS_FISH_FUNC" && ! -e "$SYS_FISH_COMP" \
        && ! -e "$FISH_FUNC_DIR/boot.fish" && ! -e "$FISH_COMP_DIR/boot.fish" \
        && ! -e "$ZSH_COMP_DIR/_boot" && ! -e "$BASH_COMP_DIR/boot" \
        && ! -e "$NU_DIR/boot.nu" && ! -e "$ELVISH_LIB_DIR/boot.elv" && ! -e "$XONSH_RCD_DIR/boot.xsh" \
        && ! -e "$STATE_DIR" && ! -e "$CACHE_DIR" ]]; then
        say "${YELLOW}Multi Boot is not installed.${RESET}"
        return 0
    fi

    if ! confirm_twice "Remove Multi Boot completely from this system?" "This will purge /usr/local/bin/boot, /usr/local/lib/multi-boot, helper, sudoers rules, isolated Windows BCD entries, and shell integrations. Continue?"; then
        say "${YELLOW}Removal cancelled.${RESET}"
        return 0
    fi

    if [[ -e "$BIN_PATH" || -d "$SYS_LIB_DIR" || -e "$HELPER_PATH" || -e "$SUDOERS_PATH" || -e "$LEGACY_SUDOERS_PATH" || -e "$SYS_MANIFEST" \
        || -e "$SYS_PROFILE_SH" || -e "$SYS_PROFILE_CSH" || -e "$SYS_BASH_COMP" \
        || -e "$SYS_ZSH_COMP" || -e "$SYS_FISH_FUNC" || -e "$SYS_FISH_COMP" \
        || ( -d "$SUDOERS_DIR" && ! -x "$SUDOERS_DIR" ) ]]; then
        has_sys=1
    fi

    if (( EUID != 0 )); then
        for check_path in "$FISH_FUNC_DIR/boot.fish" "$FISH_COMP_DIR/boot.fish" "$ZSH_COMP_DIR/_boot" "$BASH_COMP_DIR/boot" "$NU_DIR/boot.nu" "$ELVISH_LIB_DIR/boot.elv" "$XONSH_RCD_DIR/boot.xsh" "$STATE_FILE"; do
            if [[ -e "$check_path" || -L "$check_path" ]]; then
                check_dir="$(dirname -- "$check_path")"
                if [[ ! -w "$check_dir" ]]; then
                    say "${RED}[!] Insufficient permissions to modify ${check_dir}.${RESET}"
                    return 1
                fi
            fi
        done
    fi

    if (( has_sys == 1 )); then
        authenticate_root || return 1
        if run_root test -x "$HELPER_PATH" 2>/dev/null; then
            run_root "$HELPER_PATH" clean-win-isolated >/dev/null 2>&1 || true
        fi
        sys_backup_dir="$(mktemp -d)" || {
            cleanup_active_state
            return 1
        }
        _ACTIVE_CLEANUP_DIR="$sys_backup_dir"
        if run_root test -e "$BIN_PATH" 2>/dev/null; then
            exists_bin=1
            run_root cat "$BIN_PATH" > "$sys_backup_dir/bin" 2>/dev/null && had_bin=1 || true
        fi
        if run_root test -e "$HELPER_PATH" 2>/dev/null; then
            exists_helper=1
            run_root cat "$HELPER_PATH" > "$sys_backup_dir/helper" 2>/dev/null && had_helper=1 || true
        fi
        if run_root test -e "$SUDOERS_PATH" 2>/dev/null; then
            exists_sudoers=1
            run_root cat "$SUDOERS_PATH" > "$sys_backup_dir/sudoers" 2>/dev/null && had_sudoers=1 || true
        fi
        if ! run_root rm -f -- "$BIN_PATH" "$HELPER_PATH" "$SUDOERS_PATH" "$LEGACY_SUDOERS_PATH"; then
            (( had_bin == 1 )) && run_root install -m 755 -o root -g root "$sys_backup_dir/bin" "$BIN_PATH" >/dev/null 2>&1 || true
            (( had_helper == 1 )) && run_root install -m 755 -o root -g root "$sys_backup_dir/helper" "$HELPER_PATH" >/dev/null 2>&1 || true
            (( had_sudoers == 1 )) && run_root install -m 440 -o root -g root "$sys_backup_dir/sudoers" "$SUDOERS_PATH" >/dev/null 2>&1 || true
            cleanup_active_state
            say "${RED}[!] Failed to remove system files. User files were left untouched.${RESET}"
            return 1
        fi
        remove_system_wide_files
        cleanup_active_state
    fi

    cleanup_user_shell_artifacts || return 1
    say "${GREEN}Multi Boot was completely removed with zero leftover files.${RESET}"
}

do_status() {
    local state="" pm_detected="" distro_pretty="" shells_summary="" sb_var="" sb_val=""
    local bl_summary="" bl_cnt="0" bl_names="" bl_fams="" f="" missing_libs=0

    say "${BOLD}${BLUE}Multi Boot System & Installation Status${RESET}"
    state="$(installation_state)"
    case "$state" in
        Installed) say "${GREEN}[+] Installation: Complete${RESET}" ;;
        Incomplete) say "${YELLOW}[!] Installation: Incomplete (run Repair or Install)${RESET}" ;;
        *) say "${RED}[-] Installation: Not installed${RESET}" ;;
    esac

    distro_pretty="$(detect_distro_pretty)"
    pm_detected="$(detect_package_manager 2>/dev/null || printf 'unknown')"
    say "${BLUE}[*] Distribution / PM : ${distro_pretty} (${pm_detected})${RESET}"

    if [[ -d /sys/firmware/efi ]]; then
        say "${GREEN}[+] Firmware Mode     : UEFI${RESET}"
    else
        say "${RED}[-] Firmware Mode     : Non-UEFI / BIOS${RESET}"
    fi

    sb_var="/sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"
    if [[ -r "$sb_var" ]]; then
        sb_val="$(od -An -tu1 -j4 -N1 -- "$sb_var" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$sb_val" == "1" ]]; then
            say "${YELLOW}[*] Secure Boot       : Enabled${RESET}"
        elif [[ "$sb_val" == "0" ]]; then
            say "${GREEN}[*] Secure Boot       : Disabled${RESET}"
        fi
    fi

    bl_summary="$(detect_bootloaders_summary)"
    IFS='|' read -r bl_cnt bl_names bl_fams <<< "$bl_summary"
    say "${BLUE}[*] Bootloaders       : ${bl_names} (${bl_cnt} target(s); OS families: ${bl_fams})${RESET}"

    if [[ -x "$BIN_PATH" ]]; then
        if grep -Fq 'sudo -v' "$BIN_PATH" 2>/dev/null; then
            say "${YELLOW}[!] Core Binary       : Legacy version at ${BIN_PATH} (run Install/Repair to upgrade)${RESET}"
        else
            say "${GREEN}[+] Core Binary       : ${BIN_PATH}${RESET}"
        fi
    else
        say "${RED}[-] Core Binary       : Missing (${BIN_PATH})${RESET}"
    fi

    for f in "${LIB_SH_FILES[@]}" "${LIB_PY_FILES[@]}"; do
        [[ -r "${SYS_LIB_DIR}/${f}" ]] || missing_libs=$(( missing_libs + 1 ))
    done
    if (( missing_libs == 0 )); then
        say "${GREEN}[+] Library Modules   : All 9 modules present in ${SYS_LIB_DIR}${RESET}"
    else
        say "${RED}[-] Library Modules   : ${missing_libs}/9 missing in ${SYS_LIB_DIR}${RESET}"
    fi

    [[ -x "$HELPER_PATH" ]] && say "${GREEN}[+] EFI Helper        : ${HELPER_PATH}${RESET}" || say "${RED}[-] EFI Helper        : Missing${RESET}"

    if [[ -z "$VISUDO_BIN" ]]; then
        VISUDO_BIN="$(resolve_binary visudo 2>/dev/null || true)"
    fi
    if (( EUID == 0 )) || [[ -r "$SUDOERS_PATH" ]]; then
        if [[ -f "$SUDOERS_PATH" ]]; then
            if [[ -n "$VISUDO_BIN" ]] && "$VISUDO_BIN" -cf "$SUDOERS_PATH" >/dev/null 2>&1; then
                say "${GREEN}[+] Sudoers Policy    : Valid (${SUDOERS_PATH})${RESET}"
            else
                say "${RED}[-] Sudoers Policy    : Invalid (${SUDOERS_PATH})${RESET}"
            fi
        else
            say "${RED}[-] Sudoers Policy    : Missing${RESET}"
        fi
    elif [[ -d "$SUDOERS_DIR" && -f "$SYS_MANIFEST" ]]; then
        say "${GREEN}[+] Sudoers Policy    : Installed (protected in 0750 /etc/sudoers.d)${RESET}"
    else
        say "${RED}[-] Sudoers Policy    : Not configured${RESET}"
    fi

    for tool_pair in "efibootmgr:efibootmgr" "mtools:mcopy" "python3:python3"; do
        local label="${tool_pair%%:*}" cmd="${tool_pair#*:}"
        if resolve_binary "$cmd" >/dev/null 2>&1; then
            say "${GREEN}[+] Dependency        : ${label} available${RESET}"
        else
            say "${RED}[-] Dependency        : ${label} missing ($(diagnose_binary "$cmd"))${RESET}"
        fi
    done

    say "${BLUE}[*] Detected Shells   : $(format_detected_shells_list)${RESET}"
    [[ -f "$FISH_FUNC_DIR/boot.fish" && -f "$FISH_COMP_DIR/boot.fish" ]] && shells_summary+="Fish, "
    [[ -f "$ZSH_COMP_DIR/_boot" ]] && shells_summary+="Zsh, "
    [[ -f "$BASH_COMP_DIR/boot" ]] && shells_summary+="Bash, "
    [[ -f "$NU_DIR/boot.nu" ]] && shells_summary+="Nushell, "
    [[ -f "$ELVISH_LIB_DIR/boot.elv" ]] && shells_summary+="Elvish, "
    [[ -f "$XONSH_RCD_DIR/boot.xsh" ]] && shells_summary+="Xonsh, "
    [[ -f "$SYS_BASH_COMP" && -f "$SYS_ZSH_COMP" && -f "$SYS_FISH_FUNC" ]] && shells_summary+="System hooks, "
    if [[ -n "$shells_summary" ]]; then
        say "${GREEN}[+] Configured Shells : ${shells_summary%, }${RESET}"
    else
        say "${RED}[-] Configured Shells : None${RESET}"
    fi

    if [[ -r "$SRC_BOOT" && -d "$SRC_LIB_DIR" ]]; then
        printf '\n'
        env MULTIBOOT_NO_AUTH=1 BOOT_LIB_DIR="$SRC_LIB_DIR" MULTIBOOT_LIB_DIR="$SRC_LIB_DIR" bash "$SRC_BOOT" -h || true
    elif [[ -x "$BIN_PATH" ]] && ! grep -Fq 'sudo -v' "$BIN_PATH" 2>/dev/null; then
        printf '\n'
        env MULTIBOOT_NO_AUTH=1 bash "$BIN_PATH" -h || true
    fi
}

pause_menu() {
    printf '\n'
    printf 'Press Enter to return to the menu.'
    read -r _ || true
}

show_menu() {
    local choice="" bl_summary="" bl_cnt="0" bl_names="" bl_fams=""
    while true; do
        bl_summary="$(detect_bootloaders_summary)"
        IFS='|' read -r bl_cnt bl_names bl_fams <<< "$bl_summary"
        printf '\n'
        say "${BOLD}${CYAN}Multi Boot Setup & Management${RESET}"
        say "Status      : ${BOLD}$(installation_state)${RESET}"
        say "User        : ${TARGET_USER} (uid=${TARGET_UID})"
        say "Distro / PM : $(detect_distro_pretty) ($(detect_package_manager 2>/dev/null || printf 'unknown'))"
        say "Bootloaders : ${bl_names} (${bl_cnt} target(s))"
        say "Shells      : $(format_detected_shells_list)"
        printf '\n'
        printf '1) Install / Update (auto-checks dependencies & configures shells)\n'
        printf '2) Status & Diagnostics\n'
        printf '3) Repair Installation\n'
        printf '4) Sync Shell Completions\n'
        printf '5) Check / Install Dependencies\n'
        printf '6) Uninstall / Remove Completely\n'
        printf '7) Exit\n'
        printf '\n'
        printf 'Select an option [1-7]: '
        if ! read -r choice; then
            break
        fi
        case "$choice" in
            1) do_install install || true; pause_menu ;;
            2) do_status || true; pause_menu ;;
            3) do_install repair || true; pause_menu ;;
            4) do_sync_shells || true; pause_menu ;;
            5) do_dependencies || true; pause_menu ;;
            6) do_remove || true; pause_menu ;;
            7|q|Q|exit|EXIT) break ;;
            *) say "${RED}Invalid option.${RESET}" ;;
        esac
    done
}

usage() {
    cat <<'EOF_USAGE'
Usage: ./install.sh [OPTION]

Options:
  --install        Install or update Multi Boot system-wide
  --status         Show installation, distro, shell, and bootloader diagnostics
  --repair         Reinstall and repair all Multi Boot components
  --sync-shells    Re-apply Multi Boot integration to all detected shells
  --deps           Check and install required dependencies
  --remove         Remove Multi Boot completely with zero leftover files
  -y, --yes        Skip confirmation prompts
  -h, --help       Show this help message
EOF_USAGE
}

main() {
    local mode=""
    while (( $# > 0 )); do
        case "$1" in
            --install) mode="install" ;;
            --deps|--dependencies) mode="deps" ;;
            --remove|--uninstall) mode="remove" ;;
            --status) mode="status" ;;
            --repair) mode="repair" ;;
            --sync-shells) mode="sync" ;;
            -y|--yes) AUTO_YES=1 ;;
            -h|--help) usage; return 0 ;;
            *)
                say "${RED}Unknown argument: $1${RESET}"
                usage
                return 1
                ;;
        esac
        shift
    done

    case "$mode" in
        install) do_install install ;;
        deps) do_dependencies ;;
        remove) do_remove ;;
        status) do_status ;;
        repair) do_install repair ;;
        sync) do_sync_shells ;;
        "") show_menu ;;
    esac
}

main "$@"
