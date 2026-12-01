#!/usr/bin/env bash
if [[ -n "${__MULTIBOOT_CORE_LOADED:-}" ]]; then
    if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" || -z "${BASH_SOURCE[0]:-}" ]]; then
        exit 0
    fi
    return 0
fi
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3) )); then
    printf '%s\n' "Failed: Bash 4.3 or newer is required." >&2
    if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" || -z "${BASH_SOURCE[0]:-}" ]]; then
        exit 1
    fi
    return 1
fi
__MULTIBOOT_CORE_LOADED=1

__multiboot_append_path() {
    local dir="${1:-}"
    [[ -n "$dir" ]] || return 0
    if [[ -z "${PATH:-}" ]]; then
        PATH="$dir"
    elif [[ ":${PATH}:" != *":${dir}:"* ]]; then
        PATH="${PATH}:${dir}"
    fi
}

__multiboot_append_path "/usr/local/sbin"
__multiboot_append_path "/usr/sbin"
__multiboot_append_path "/sbin"
export PATH
export MTOOLS_SKIP_CHECK=1

BOOT_SCRIPT_VERSION="3.0.0"
EFI_READ_HELPER="${BOOT_EFI_READ_HELPER:-/usr/local/libexec/multiboot-efi-read}"

__multiboot_valid_var_name() {
    [[ "${1:-}" =~ ^[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_][ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_]*$ ]]
}

init_color_palette() {
    local use_color=0
    if [[ -n "${BOOT_COLOR:-}" ]]; then
        if [[ "${BOOT_COLOR}" == "1" || "${BOOT_COLOR,,}" == "always" || "${BOOT_COLOR,,}" == "true" ]]; then
            use_color=1
        fi
    elif [[ -z "${NO_COLOR:-}" && -t 1 && "${TERM:-dumb}" != "dumb" ]]; then
        use_color=1
    fi
    if (( use_color == 1 )); then
        C_RESET=$'\033[0m'
        C_BOLD=$'\033[1m'
        C_DIM=$'\033[2m'
        C_RED=$'\033[1;31m'
        C_GREEN=$'\033[1;32m'
        C_YELLOW=$'\033[1;33m'
        C_BLUE=$'\033[1;34m'
        C_CYAN=$'\033[1;36m'
    else
        C_RESET=""
        C_BOLD=""
        C_DIM=""
        C_RED=""
        C_GREEN=""
        C_YELLOW=""
        C_BLUE=""
        C_CYAN=""
    fi
}

init_max_targets() {
    local raw="${BOOT_MAX_TARGETS:-64}"
    if [[ "$raw" =~ ^[0123456789]+$ ]]; then
        local stripped="${raw#"${raw%%[!0]*}"}"
        if [[ -n "$stripped" && ${#stripped} -le 4 ]]; then
            local parsed=$((10#$stripped))
            if (( parsed >= 1 && parsed <= 4096 )); then
                MAX_TARGETS="$parsed"
                return 0
            fi
        fi
    fi
    MAX_TARGETS=64
}

init_color_palette
init_max_targets

resolve_tool_path_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_rtp_* ]] || return 1
    local -n __mb_rtp_ref="$1"
    local __mb_rtp_name="${2:-}"
    local __mb_rtp_dir="" __mb_rtp_cand=""
    local -a __mb_rtp_dirs=()
    __mb_rtp_ref=""
    [[ -n "$__mb_rtp_name" && "$__mb_rtp_name" != */* && "$__mb_rtp_name" != "." && "$__mb_rtp_name" != ".." && "$__mb_rtp_name" != *[[:cntrl:]]* ]] || return 1
    if [[ -n "${PATH:-}" ]]; then
        IFS=':' read -r -a __mb_rtp_dirs <<< "$PATH"
        if (( ${#__mb_rtp_dirs[@]} > 0 )); then
            for __mb_rtp_dir in "${__mb_rtp_dirs[@]}"; do
                [[ -n "$__mb_rtp_dir" ]] || continue
                __mb_rtp_cand="${__mb_rtp_dir%/}/$__mb_rtp_name"
                if [[ -f "$__mb_rtp_cand" && -x "$__mb_rtp_cand" ]]; then
                    __mb_rtp_ref="$__mb_rtp_cand"
                    return 0
                fi
            done
        fi
    fi
    for __mb_rtp_dir in \
        "/usr/bin" \
        "/usr/sbin" \
        "/bin" \
        "/sbin" \
        "/usr/local/bin" \
        "/usr/local/sbin" \
        "/run/current-system/sw/bin"; do
        __mb_rtp_cand="${__mb_rtp_dir}/$__mb_rtp_name"
        if [[ -f "$__mb_rtp_cand" && -x "$__mb_rtp_cand" ]]; then
            __mb_rtp_ref="$__mb_rtp_cand"
            return 0
        fi
    done
    return 1
}

resolve_tool_path() {
    local __mb_rtp_out=""
    if resolve_tool_path_into __mb_rtp_out "${1:-}"; then
        printf '%s' "$__mb_rtp_out"
        return 0
    fi
    return 1
}

init_tool_paths() {
    resolve_tool_path_into EFI_BIN efibootmgr || true
    resolve_tool_path_into BOOTCTL_BIN bootctl || true
    resolve_tool_path_into GRUB_REBOOT_BIN grub-reboot || resolve_tool_path_into GRUB_REBOOT_BIN grub2-reboot || true
    resolve_tool_path_into GRUB_EDITENV_BIN grub-editenv || resolve_tool_path_into GRUB_EDITENV_BIN grub2-editenv || true
    resolve_tool_path_into PYTHON_BIN python3 || true
    resolve_tool_path_into SYSTEMCTL_BIN systemctl || true
    resolve_tool_path_into NTFSCAT_BIN ntfscat || true
    resolve_tool_path_into DEBUGFS_BIN debugfs || true
    resolve_tool_path_into FINDMNT_BIN findmnt || true
    resolve_tool_path_into BLKID_BIN blkid || true
    resolve_tool_path_into LSBLK_BIN lsblk || true
    resolve_tool_path_into CHATTR_BIN chattr || true
    resolve_tool_path_into MCOPY_BIN mcopy || true
    resolve_tool_path_into MDIR_BIN mdir || true
    resolve_tool_path_into SUDO_BIN sudo || true
    resolve_tool_path_into MOUNT_BIN mount || true
    resolve_tool_path_into UMOUNT_BIN umount || true
    resolve_tool_path_into MOUNTPOINT_BIN mountpoint || true
    resolve_tool_path_into DF_BIN df || true
    [[ -d /run/systemd/system ]] || SYSTEMCTL_BIN=""
    PY_HELPER_BIN=""
    if [[ -n "${MULTIBOOT_LIB_DIR:-}" && -f "${MULTIBOOT_LIB_DIR}/binary_helper.py" && -r "${MULTIBOOT_LIB_DIR}/binary_helper.py" ]]; then
        PY_HELPER_BIN="${MULTIBOOT_LIB_DIR}/binary_helper.py"
    else
        local self_src="${BASH_SOURCE[0]:-}"
        if [[ -n "$self_src" ]]; then
            local self_dir
            self_dir="$(dirname -- "$(readlink -f -- "$self_src" 2>/dev/null || printf '%s' "$self_src")")"
            if [[ -f "${self_dir}/binary_helper.py" && -r "${self_dir}/binary_helper.py" ]]; then
                PY_HELPER_BIN="${self_dir}/binary_helper.py"
            fi
        fi
    fi
}

__multiboot_ensure_array() {
    local mode="${1:-}"
    local name="${2:-}"
    local decl=""
    __multiboot_valid_var_name "$name" || return 1
    if ! declare -p "$name" >/dev/null 2>&1; then
        if [[ "$mode" == "A" ]]; then
            declare -gA "$name"
        else
            declare -ga "$name"
        fi
        return 0
    fi
    decl="$(declare -p "$name" 2>/dev/null || true)"
    if [[ "$mode" == "A" ]]; then
        if [[ ! "$decl" =~ ^declare\ -[[:alpha:]]*A ]]; then
            unset "$name" 2>/dev/null || true
            declare -gA "$name"
        fi
    else
        if [[ ! "$decl" =~ ^declare\ -[[:alpha:]]*a ]]; then
            unset "$name" 2>/dev/null || true
            declare -ga "$name"
        fi
    fi
}

for _mb_arr_name in \
    TARGET_BACKENDS TARGET_IDS TARGET_ACTIVE TARGET_DEFAULT TARGET_LABELS \
    TARGET_LOADERS TARGET_PARTUUIDS TARGET_OPTIONS TARGET_FAMILIES \
    TARGET_FLAVORS TARGET_NAMES TARGET_VERSIONS TARGET_RAW_VERSIONS \
    TARGET_DISTROS TARGET_EXTRA ESP_MOUNTS_CACHE \
    TEMP_CLEANUP_FILES TEMP_CLEANUP_DIRS TEMP_CLEANUP_MOUNTS; do
    __multiboot_ensure_array a "$_mb_arr_name"
done
for _mb_arr_name in \
    ROOT_OS_CACHE WINDOWS_OS_CACHE WINDOWS_BCD_CACHE UKI_META_CACHE \
    TEMP_RO_MOUNT_CACHE PARTUUID_DEV_CACHE DEV_PARTUUID_CACHE \
    DEV_FSTYPE_CACHE DEV_LABEL_CACHE DEV_MOUNT_CACHE PATH_RESOLVE_CACHE \
    TARGET_ID_INDEX TARGET_LOADER_INDEX; do
    __multiboot_ensure_array A "$_mb_arr_name"
done
unset _mb_arr_name

declare -g SDBOOT_MANAGER_ID="${SDBOOT_MANAGER_ID:-}"
declare -g SDBOOT_MANAGER_ACTIVE="${SDBOOT_MANAGER_ACTIVE:-0}"
declare -g SDBOOT_MANAGER_PARTUUID="${SDBOOT_MANAGER_PARTUUID:-}"
declare -g GRUB_MANAGER_ID="${GRUB_MANAGER_ID:-}"
declare -g GRUB_MANAGER_ACTIVE="${GRUB_MANAGER_ACTIVE:-0}"
declare -g GRUB_MANAGER_PARTUUID="${GRUB_MANAGER_PARTUUID:-}"
declare -g GRUB_MANAGER_LOADER="${GRUB_MANAGER_LOADER:-}"
declare -g REFIND_MANAGER_ID="${REFIND_MANAGER_ID:-}"
declare -g REFIND_MANAGER_ACTIVE="${REFIND_MANAGER_ACTIVE:-0}"
declare -g REFIND_MANAGER_PARTUUID="${REFIND_MANAGER_PARTUUID:-}"
declare -g REFIND_MANAGER_LOADER="${REFIND_MANAGER_LOADER:-}"
declare -g LIMINE_MANAGER_ID="${LIMINE_MANAGER_ID:-}"
declare -g LIMINE_MANAGER_ACTIVE="${LIMINE_MANAGER_ACTIVE:-0}"
declare -g BOOT_CURRENT_ID="${BOOT_CURRENT_ID:-}"
declare -g EFI_CURRENT_ID="${EFI_CURRENT_ID:-}"
declare -g BOOT_NEXT_ID="${BOOT_NEXT_ID:-}"
declare -g BOOT_ORDER_STR="${BOOT_ORDER_STR:-}"
declare -g SDBOOT_CURRENT_ID="${SDBOOT_CURRENT_ID:-}"
declare -g EFI_OUTPUT="${EFI_OUTPUT:-}"
declare -g EFI_OUTPUT_LOADED="${EFI_OUTPUT_LOADED:-0}"
declare -g ESP_MOUNTS_SCANNED="${ESP_MOUNTS_SCANNED:-0}"
declare -g __MULTIBOOT_CLEANUP_DONE="${__MULTIBOOT_CLEANUP_DONE:-0}"
declare -g __MULTIBOOT_IN_CLEANUP="${__MULTIBOOT_IN_CLEANUP:-0}"

init_tool_paths

reset_scan_state() {
    TARGET_BACKENDS=()
    TARGET_IDS=()
    TARGET_ACTIVE=()
    TARGET_DEFAULT=()
    TARGET_LABELS=()
    TARGET_LOADERS=()
    TARGET_PARTUUIDS=()
    TARGET_OPTIONS=()
    TARGET_FAMILIES=()
    TARGET_FLAVORS=()
    TARGET_NAMES=()
    TARGET_VERSIONS=()
    TARGET_RAW_VERSIONS=()
    TARGET_DISTROS=()
    TARGET_EXTRA=()
    __multiboot_ensure_array A TARGET_ID_INDEX
    __multiboot_ensure_array A TARGET_LOADER_INDEX
    __multiboot_ensure_array A WINDOWS_BCD_CACHE
    __multiboot_ensure_array A DEV_MOUNT_CACHE
    __multiboot_ensure_array A PATH_RESOLVE_CACHE
    __multiboot_ensure_array a ESP_MOUNTS_CACHE
    TARGET_ID_INDEX=()
    TARGET_LOADER_INDEX=()
    WINDOWS_BCD_CACHE=()
    SDBOOT_MANAGER_ID=""
    SDBOOT_MANAGER_ACTIVE="0"
    SDBOOT_MANAGER_PARTUUID=""
    GRUB_MANAGER_ID=""
    GRUB_MANAGER_ACTIVE="0"
    GRUB_MANAGER_PARTUUID=""
    GRUB_MANAGER_LOADER=""
    REFIND_MANAGER_ID=""
    REFIND_MANAGER_ACTIVE="0"
    REFIND_MANAGER_PARTUUID=""
    REFIND_MANAGER_LOADER=""
    LIMINE_MANAGER_ID=""
    LIMINE_MANAGER_ACTIVE="0"
    BOOT_CURRENT_ID=""
    EFI_CURRENT_ID=""
    BOOT_NEXT_ID=""
    BOOT_ORDER_STR=""
    SDBOOT_CURRENT_ID=""
    EFI_OUTPUT=""
    EFI_OUTPUT_LOADED=0
    ESP_MOUNTS_CACHE=()
    ESP_MOUNTS_SCANNED=0
    DEV_MOUNT_CACHE=()
    PATH_RESOLVE_CACHE=()
}

is_active_mountpoint() {
    local target="${1:-}"
    local canon="" mnt="" unesc=""
    [[ -n "$target" && -d "$target" ]] || return 1
    if [[ "$target" != "/" ]]; then
        while [[ "$target" == */ ]]; do
            target="${target%/}"
        done
        [[ -n "$target" ]] || target="/"
    fi
    if [[ -n "${MOUNTPOINT_BIN:-}" ]]; then
        "$MOUNTPOINT_BIN" -q -- "$target" 2>/dev/null && return 0
        return 1
    fi
    if [[ -n "${FINDMNT_BIN:-}" ]]; then
        "$FINDMNT_BIN" -M "$target" >/dev/null 2>&1 && return 0
        return 1
    fi
    if [[ -r /proc/mounts ]]; then
        canon="$(readlink -f -- "$target" 2>/dev/null || printf '%s' "$target")"
        while IFS=' ' read -r _ mnt _; do
            unescape_proc_mount_path_into unesc "$mnt"
            if [[ "$unesc" == "$target" || "$unesc" == "$canon" ]]; then
                return 0
            fi
        done < /proc/mounts
    fi
    return 1
}

invalidate_mount_caches() {
    local target="${1:-}"
    local k=""
    [[ -n "$target" ]] || return 0
    if [[ "$target" != "/" ]]; then
        while [[ "$target" == */ ]]; do
            target="${target%/}"
        done
        [[ -n "$target" ]] || target="/"
    fi
    if (( ${#TEMP_RO_MOUNT_CACHE[@]} > 0 )); then
        for k in "${!TEMP_RO_MOUNT_CACHE[@]}"; do
            if [[ "${TEMP_RO_MOUNT_CACHE[$k]}" == "$target" ]]; then
                unset 'TEMP_RO_MOUNT_CACHE[$k]'
            fi
        done
    fi
    if (( ${#DEV_MOUNT_CACHE[@]} > 0 )); then
        for k in "${!DEV_MOUNT_CACHE[@]}"; do
            if [[ "${DEV_MOUNT_CACHE[$k]}" == "$target" ]]; then
                unset 'DEV_MOUNT_CACHE[$k]'
            fi
        done
    fi
    if (( ${#PATH_RESOLVE_CACHE[@]} > 0 )); then
        for k in "${!PATH_RESOLVE_CACHE[@]}"; do
            if [[ "$k" == "${target}|"* || "${PATH_RESOLVE_CACHE[$k]}" == "${target}"/* || "${PATH_RESOLVE_CACHE[$k]}" == "$target" ]]; then
                unset 'PATH_RESOLVE_CACHE[$k]'
            fi
        done
    fi
}

register_temp_file() {
    local path="${1:-}"
    [[ -n "$path" ]] && TEMP_CLEANUP_FILES+=("$path")
}

register_temp_dir() {
    local path="${1:-}"
    [[ -n "$path" ]] && TEMP_CLEANUP_DIRS+=("$path")
}

register_temp_mount() {
    local path="${1:-}"
    [[ -n "$path" ]] && TEMP_CLEANUP_MOUNTS+=("$path")
}

make_temp_file() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_tmpf_* ]] || return 1
    local -n __mb_tmpf_ref="$1"
    local __mb_tmpf_root="${TMPDIR:-/tmp}"
    local __mb_tmpf_created=""
    if [[ "$__mb_tmpf_root" != "/" ]]; then
        __mb_tmpf_root="${__mb_tmpf_root%/}"
        [[ -n "$__mb_tmpf_root" ]] || __mb_tmpf_root="/"
    fi
    __mb_tmpf_created="$(mktemp "${__mb_tmpf_root%/}/multiboot.XXXXXX")" || return 1
    TEMP_CLEANUP_FILES+=("$__mb_tmpf_created")
    __mb_tmpf_ref="$__mb_tmpf_created"
}

make_temp_dir() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_tmpd_* ]] || return 1
    local -n __mb_tmpd_ref="$1"
    local __mb_tmpd_root="${TMPDIR:-/tmp}"
    local __mb_tmpd_created=""
    if [[ "$__mb_tmpd_root" != "/" ]]; then
        __mb_tmpd_root="${__mb_tmpd_root%/}"
        [[ -n "$__mb_tmpd_root" ]] || __mb_tmpd_root="/"
    fi
    __mb_tmpd_created="$(mktemp -d "${__mb_tmpd_root%/}/multiboot.XXXXXX")" || return 1
    TEMP_CLEANUP_DIRS+=("$__mb_tmpd_created")
    __mb_tmpd_ref="$__mb_tmpd_created"
}

release_temp_path() {
    local target="${1:-}"
    local i=""
    [[ -n "$target" && "$target" != "/" && "$target" != "." && "$target" != ".." && "$target" != */. && "$target" != */.. ]] || return 0
    if [[ -f "$target" || -L "$target" ]]; then
        rm -f -- "$target" 2>/dev/null || true
    elif [[ -d "$target" ]]; then
        if is_active_mountpoint "$target"; then
            return 1
        fi
        rm -rf -- "$target" 2>/dev/null || true
    fi
    if (( ${#TEMP_CLEANUP_FILES[@]} > 0 )); then
        for i in "${!TEMP_CLEANUP_FILES[@]}"; do
            if [[ "${TEMP_CLEANUP_FILES[$i]}" == "$target" ]]; then
                unset 'TEMP_CLEANUP_FILES[$i]'
            fi
        done
    fi
    if (( ${#TEMP_CLEANUP_DIRS[@]} > 0 )); then
        for i in "${!TEMP_CLEANUP_DIRS[@]}"; do
            if [[ "${TEMP_CLEANUP_DIRS[$i]}" == "$target" ]]; then
                unset 'TEMP_CLEANUP_DIRS[$i]'
            fi
        done
    fi
}

unmount_and_release_temp() {
    local target="${1:-}"
    local umount_cmd="${UMOUNT_BIN:-umount}"
    local i=""
    [[ -n "$target" && "$target" != "/" ]] || return 0
    if is_active_mountpoint "$target"; then
        if ! run_priv_noninteractive "$umount_cmd" -- "$target" >/dev/null 2>&1; then
            run_priv_noninteractive "$umount_cmd" -l -- "$target" >/dev/null 2>&1 || true
        fi
    fi
    if is_active_mountpoint "$target"; then
        return 1
    fi
    invalidate_mount_caches "$target"
    if (( ${#TEMP_CLEANUP_MOUNTS[@]} > 0 )); then
        for i in "${!TEMP_CLEANUP_MOUNTS[@]}"; do
            if [[ "${TEMP_CLEANUP_MOUNTS[$i]}" == "$target" ]]; then
                unset 'TEMP_CLEANUP_MOUNTS[$i]'
            fi
        done
    fi
    if (( ${#TEMP_CLEANUP_DIRS[@]} > 0 )); then
        for i in "${!TEMP_CLEANUP_DIRS[@]}"; do
            if [[ "${TEMP_CLEANUP_DIRS[$i]}" == "$target" ]]; then
                unset 'TEMP_CLEANUP_DIRS[$i]'
            fi
        done
    fi
    if [[ -d "$target" && ! -L "$target" ]]; then
        rmdir -- "$target" 2>/dev/null || true
    fi
}

cleanup_boot_temp() {
    if (( __MULTIBOOT_IN_CLEANUP == 1 )); then
        return 0
    fi
    __MULTIBOOT_IN_CLEANUP=1
    __MULTIBOOT_CLEANUP_DONE=1
    local umount_cmd="${UMOUNT_BIN:-umount}"
    local i=0 idx="" m="" f="" d=""
    local -a idxs=()
    if (( ${#TEMP_CLEANUP_MOUNTS[@]} > 0 )); then
        idxs=("${!TEMP_CLEANUP_MOUNTS[@]}")
        for ((i = ${#idxs[@]} - 1; i >= 0; i--)); do
            idx="${idxs[i]}"
            m="${TEMP_CLEANUP_MOUNTS[$idx]}"
            if [[ -z "$m" || "$m" == "/" ]]; then
                unset 'TEMP_CLEANUP_MOUNTS[$idx]'
                continue
            fi
            if is_active_mountpoint "$m"; then
                if (( EUID == 0 )); then
                    "$umount_cmd" -- "$m" 2>/dev/null || "$umount_cmd" -l -- "$m" 2>/dev/null || true
                elif [[ -n "${SUDO_BIN:-}" ]]; then
                    "$SUDO_BIN" -n -- "$umount_cmd" -- "$m" 2>/dev/null || "$SUDO_BIN" -n -- "$umount_cmd" -l -- "$m" 2>/dev/null || true
                fi
            fi
            if ! is_active_mountpoint "$m"; then
                invalidate_mount_caches "$m"
                if [[ -d "$m" && ! -L "$m" ]]; then
                    rmdir -- "$m" 2>/dev/null || true
                fi
                unset 'TEMP_CLEANUP_MOUNTS[$idx]'
            fi
        done
    fi
    if (( ${#TEMP_CLEANUP_FILES[@]} > 0 )); then
        idxs=("${!TEMP_CLEANUP_FILES[@]}")
        for ((i = ${#idxs[@]} - 1; i >= 0; i--)); do
            idx="${idxs[i]}"
            f="${TEMP_CLEANUP_FILES[$idx]}"
            if [[ -n "$f" && "$f" != "/" ]]; then
                rm -f -- "$f" 2>/dev/null || true
            fi
            unset 'TEMP_CLEANUP_FILES[$idx]'
        done
    fi
    if (( ${#TEMP_CLEANUP_DIRS[@]} > 0 )); then
        idxs=("${!TEMP_CLEANUP_DIRS[@]}")
        for ((i = ${#idxs[@]} - 1; i >= 0; i--)); do
            idx="${idxs[i]}"
            d="${TEMP_CLEANUP_DIRS[$idx]}"
            if [[ -n "$d" && "$d" != "/" && "$d" != "." && "$d" != ".." && "$d" != */. && "$d" != */.. ]]; then
                if [[ -L "$d" ]]; then
                    rm -f -- "$d" 2>/dev/null || true
                    unset 'TEMP_CLEANUP_DIRS[$idx]'
                elif [[ -d "$d" ]] && ! is_active_mountpoint "$d"; then
                    rm -rf -- "$d" 2>/dev/null || true
                    unset 'TEMP_CLEANUP_DIRS[$idx]'
                elif [[ ! -e "$d" ]]; then
                    unset 'TEMP_CLEANUP_DIRS[$idx]'
                fi
            else
                unset 'TEMP_CLEANUP_DIRS[$idx]'
            fi
        done
    fi
    __MULTIBOOT_IN_CLEANUP=0
}

__multiboot_handle_signal() {
    local code="${1:-1}"
    cleanup_boot_temp
    exit "$code"
}

install_cleanup_traps() {
    trap cleanup_boot_temp EXIT
    trap '__multiboot_handle_signal 130' INT
    trap '__multiboot_handle_signal 143' TERM
    trap '__multiboot_handle_signal 129' HUP
}

print_success() {
    printf '%s\n' "${C_GREEN}Success:${C_RESET} $*"
}

print_failed() {
    printf '%s\n' "${C_RED}Failed:${C_RESET} $*" >&2
}

print_info() {
    printf '%s\n' "${C_CYAN}Info:${C_RESET} $*"
}

print_warn() {
    printf '%s\n' "${C_YELLOW}Warning:${C_RESET} $*" >&2
}

trim_whitespace_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_trim_* ]] || return 1
    local -n __mb_trim_ref="$1"
    local __mb_trim_val="${2:-}"
    __mb_trim_val="${__mb_trim_val#"${__mb_trim_val%%[![:space:]]*}"}"
    __mb_trim_val="${__mb_trim_val%"${__mb_trim_val##*[![:space:]]}"}"
    __mb_trim_ref="$__mb_trim_val"
}

sanitize_field_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_san_* ]] || return 1
    local -n __mb_san_ref="$1"
    local __mb_san_val="${2:-}"
    __mb_san_val="${__mb_san_val//$'\r'/ }"
    __mb_san_val="${__mb_san_val//$'\n'/ }"
    __mb_san_val="${__mb_san_val//$'\t'/ }"
    __mb_san_val="${__mb_san_val//$'\x1f'/ }"
    __mb_san_ref="$__mb_san_val"
}

kv_get_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_kv_* ]] || return 1
    local -n __mb_kv_ref="$1"
    local __mb_kv_blob="${2:-}"
    local __mb_kv_key="${3:-}"
    local __mb_kv_line=""
    __mb_kv_ref=""
    [[ -n "$__mb_kv_key" ]] || return 1
    while IFS= read -r __mb_kv_line; do
        __mb_kv_line="${__mb_kv_line%$'\r'}"
        if [[ "$__mb_kv_line" == "${__mb_kv_key}="* ]]; then
            __mb_kv_ref="${__mb_kv_line#*=}"
            return 0
        fi
    done <<< "$__mb_kv_blob"
    return 1
}

kv_get() {
    local __mb_out_kv=""
    if kv_get_into __mb_out_kv "${1:-}" "${2:-}"; then
        printf '%s' "$__mb_out_kv"
        return 0
    fi
    return 1
}

run_priv_noninteractive() {
    (( $# > 0 )) && [[ -n "${1:-}" ]] || return 1
    if (( EUID == 0 )); then
        "$@"
    elif [[ -n "${SUDO_BIN:-}" ]]; then
        "$SUDO_BIN" -n -- "$@"
    else
        return 1
    fi
}

run_priv_interactive() {
    (( $# > 0 )) && [[ -n "${1:-}" ]] || return 1
    if (( EUID == 0 )); then
        "$@"
    elif [[ -n "${SUDO_BIN:-}" ]]; then
        "$SUDO_BIN" -- "$@"
    else
        return 1
    fi
}

run_efi_reader() {
    if [[ -z "${EFI_READ_HELPER:-}" || ! -f "$EFI_READ_HELPER" || ! -x "$EFI_READ_HELPER" ]]; then
        return 1
    fi
    run_priv_noninteractive "$EFI_READ_HELPER" ${@+"$@"}
}

normalize_efi_relpath_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_norm_* ]] || return 1
    local -n __mb_norm_ref="$1"
    local __mb_norm_rel="${2:-}"
    local __mb_norm_comp=""
    local __mb_norm_out=""
    local -a __mb_norm_parts=()
    __mb_norm_ref=""
    __mb_norm_rel="${__mb_norm_rel//\\//}"
    __mb_norm_rel="${__mb_norm_rel#"${__mb_norm_rel%%[![:space:]]*}"}"
    __mb_norm_rel="${__mb_norm_rel%"${__mb_norm_rel##*[![:space:]]}"}"
    [[ -n "$__mb_norm_rel" ]] || return 1
    [[ "$__mb_norm_rel" != *[[:cntrl:]]* ]] || return 1
    IFS='/' read -r -a __mb_norm_parts <<< "$__mb_norm_rel"
    if (( ${#__mb_norm_parts[@]} > 0 )); then
        for __mb_norm_comp in "${__mb_norm_parts[@]}"; do
            [[ -n "$__mb_norm_comp" && "$__mb_norm_comp" != "." ]] || continue
            if [[ "$__mb_norm_comp" == ".." ]]; then
                return 1
            fi
            __mb_norm_out+="/$__mb_norm_comp"
        done
    fi
    if [[ -z "$__mb_norm_out" ]]; then
        __mb_norm_out="/"
    fi
    __mb_norm_ref="$__mb_norm_out"
}

normalize_efi_relpath() {
    local __mb_out_norm=""
    if normalize_efi_relpath_into __mb_out_norm "${1:-}"; then
        printf '%s' "$__mb_out_norm"
        return 0
    fi
    return 1
}

efi_relpath_to_win() {
    local rel=""
    normalize_efi_relpath_into rel "${1:-}" || return 1
    printf '%s' "${rel//\//\\}"
}

unescape_proc_mount_path_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_unesc_* ]] || return 1
    local -n __mb_unesc_ref="$1"
    local __mb_unesc_raw="${2:-}"
    __mb_unesc_raw="${__mb_unesc_raw//\\040/ }"
    __mb_unesc_raw="${__mb_unesc_raw//\\011/$'\t'}"
    __mb_unesc_raw="${__mb_unesc_raw//\\012/$'\n'}"
    __mb_unesc_raw="${__mb_unesc_raw//\\043/#}"
    __mb_unesc_raw="${__mb_unesc_raw//\\134/\\}"
    __mb_unesc_ref="$__mb_unesc_raw"
}

atomic_copy_file() {
    local src="${1:-}"
    local dst="${2:-}"
    local dst_dir="." dst_base="" tmp_dst="" tmp_prefix=""
    [[ -f "$src" && -r "$src" && -n "$dst" && ! -d "$dst" ]] || return 1
    if [[ "$dst" == */* ]]; then
        dst_dir="${dst%/*}"
        dst_base="${dst##*/}"
        [[ -n "$dst_dir" ]] || dst_dir="/"
    else
        dst_dir="."
        dst_base="$dst"
    fi
    [[ -n "$dst_base" && "$dst_base" != "." && "$dst_base" != ".." ]] || return 1
    tmp_prefix="${dst_dir%/}/.multiboot.tmp.XXXXXX"
    if (( EUID == 0 )); then
        mkdir -p -- "$dst_dir" || return 1
        tmp_dst="$(mktemp "$tmp_prefix")" || return 1
        if cp -f -- "$src" "$tmp_dst"; then
            if [[ -e "$dst" && ! -L "$dst" ]]; then
                chmod --reference="$dst" -- "$tmp_dst" 2>/dev/null || true
            fi
            if mv -f -- "$tmp_dst" "$dst"; then
                return 0
            fi
        fi
        rm -f -- "$tmp_dst" 2>/dev/null || true
        return 1
    fi
    if mkdir -p -- "$dst_dir" 2>/dev/null; then
        tmp_dst="$(mktemp "$tmp_prefix" 2>/dev/null || true)"
        if [[ -n "$tmp_dst" ]]; then
            if cp -f -- "$src" "$tmp_dst" 2>/dev/null; then
                if [[ -e "$dst" && ! -L "$dst" ]]; then
                    chmod --reference="$dst" -- "$tmp_dst" 2>/dev/null || true
                fi
                if mv -f -- "$tmp_dst" "$dst" 2>/dev/null; then
                    return 0
                fi
            fi
            rm -f -- "$tmp_dst" 2>/dev/null || true
        fi
    fi
    if [[ -n "${SUDO_BIN:-}" ]]; then
        if "$SUDO_BIN" -n -- mkdir -p -- "$dst_dir" 2>/dev/null; then
            tmp_dst="$("$SUDO_BIN" -n -- mktemp "$tmp_prefix" 2>/dev/null || true)"
            if [[ -n "$tmp_dst" ]]; then
                if "$SUDO_BIN" -n -- cp -f -- "$src" "$tmp_dst" 2>/dev/null; then
                    if [[ -e "$dst" && ! -L "$dst" ]]; then
                        "$SUDO_BIN" -n -- chmod --reference="$dst" -- "$tmp_dst" 2>/dev/null || true
                    fi
                    if "$SUDO_BIN" -n -- mv -f -- "$tmp_dst" "$dst" 2>/dev/null; then
                        return 0
                    fi
                fi
                "$SUDO_BIN" -n -- rm -f -- "$tmp_dst" 2>/dev/null || true
            fi
        fi
    fi
    return 1
}

get_partuuid_device_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_pdev_* ]] || return 1
    local -n __mb_pdev_ref="$1"
    local __mb_pdev_uuid="${2:-}"
    local __mb_pdev_dev=""
    __mb_pdev_ref=""
    __mb_pdev_uuid="${__mb_pdev_uuid,,}"
    if [[ ! "$__mb_pdev_uuid" =~ ^([[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}|[[:xdigit:]]{8}-[[:xdigit:]]{2})$ ]]; then
        return 1
    fi
    if [[ -n "${PARTUUID_DEV_CACHE[$__mb_pdev_uuid]+x}" ]]; then
        __mb_pdev_dev="${PARTUUID_DEV_CACHE[$__mb_pdev_uuid]}"
        [[ -n "$__mb_pdev_dev" && -b "$__mb_pdev_dev" ]] || return 1
        __mb_pdev_ref="$__mb_pdev_dev"
        return 0
    fi
    if [[ -b "/dev/disk/by-partuuid/$__mb_pdev_uuid" ]]; then
        __mb_pdev_dev="/dev/disk/by-partuuid/$__mb_pdev_uuid"
    elif [[ -b "/dev/disk/by-partuuid/${__mb_pdev_uuid^^}" ]]; then
        __mb_pdev_dev="/dev/disk/by-partuuid/${__mb_pdev_uuid^^}"
    elif [[ -n "${BLKID_BIN:-}" ]]; then
        __mb_pdev_dev="$("$BLKID_BIN" -t "PARTUUID=$__mb_pdev_uuid" -o device 2>/dev/null || true)"
        __mb_pdev_dev="${__mb_pdev_dev%%$'\n'*}"
        if [[ -z "$__mb_pdev_dev" ]]; then
            __mb_pdev_dev="$("$BLKID_BIN" -t "PARTUUID=${__mb_pdev_uuid^^}" -o device 2>/dev/null || true)"
            __mb_pdev_dev="${__mb_pdev_dev%%$'\n'*}"
        fi
        if [[ -z "$__mb_pdev_dev" && $EUID -ne 0 && -n "${SUDO_BIN:-}" ]]; then
            __mb_pdev_dev="$("$SUDO_BIN" -n -- "$BLKID_BIN" -t "PARTUUID=$__mb_pdev_uuid" -o device 2>/dev/null || true)"
            __mb_pdev_dev="${__mb_pdev_dev%%$'\n'*}"
            if [[ -z "$__mb_pdev_dev" ]]; then
                __mb_pdev_dev="$("$SUDO_BIN" -n -- "$BLKID_BIN" -t "PARTUUID=${__mb_pdev_uuid^^}" -o device 2>/dev/null || true)"
                __mb_pdev_dev="${__mb_pdev_dev%%$'\n'*}"
            fi
        fi
        [[ -b "$__mb_pdev_dev" ]] || __mb_pdev_dev=""
    fi
    PARTUUID_DEV_CACHE["$__mb_pdev_uuid"]="$__mb_pdev_dev"
    [[ -n "$__mb_pdev_dev" ]] || return 1
    __mb_pdev_ref="$__mb_pdev_dev"
}

get_partuuid_device() {
    local __mb_out_pdev=""
    if get_partuuid_device_into __mb_out_pdev "${1:-}"; then
        printf '%s' "$__mb_out_pdev"
        return 0
    fi
    return 1
}

get_device_partuuid_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_dpu_* ]] || return 1
    local -n __mb_dpu_ref="$1"
    local __mb_dpu_dev="${2:-}"
    local __mb_dpu_real="" __mb_dpu_pu=""
    __mb_dpu_ref=""
    [[ -n "$__mb_dpu_dev" ]] || return 1
    __mb_dpu_real="$(readlink -f -- "$__mb_dpu_dev" 2>/dev/null || printf '%s' "$__mb_dpu_dev")"
    [[ -b "$__mb_dpu_real" ]] || return 1
    if [[ -n "${DEV_PARTUUID_CACHE[$__mb_dpu_real]+x}" ]]; then
        __mb_dpu_pu="${DEV_PARTUUID_CACHE[$__mb_dpu_real]}"
        [[ -n "$__mb_dpu_pu" ]] || return 1
        __mb_dpu_ref="$__mb_dpu_pu"
        return 0
    fi
    if [[ -n "${LSBLK_BIN:-}" ]]; then
        __mb_dpu_pu="$("$LSBLK_BIN" -dnro PARTUUID -- "$__mb_dpu_real" 2>/dev/null || true)"
        __mb_dpu_pu="${__mb_dpu_pu%%$'\n'*}"
    fi
    if [[ -z "$__mb_dpu_pu" && -n "${BLKID_BIN:-}" ]]; then
        __mb_dpu_pu="$("$BLKID_BIN" -s PARTUUID -o value -- "$__mb_dpu_real" 2>/dev/null || true)"
        __mb_dpu_pu="${__mb_dpu_pu%%$'\n'*}"
        if [[ -z "$__mb_dpu_pu" && $EUID -ne 0 && -n "${SUDO_BIN:-}" ]]; then
            __mb_dpu_pu="$("$SUDO_BIN" -n -- "$BLKID_BIN" -s PARTUUID -o value -- "$__mb_dpu_real" 2>/dev/null || true)"
            __mb_dpu_pu="${__mb_dpu_pu%%$'\n'*}"
        fi
    fi
    __mb_dpu_pu="${__mb_dpu_pu,,}"
    DEV_PARTUUID_CACHE["$__mb_dpu_real"]="$__mb_dpu_pu"
    [[ -n "$__mb_dpu_pu" ]] || return 1
    __mb_dpu_ref="$__mb_dpu_pu"
}

get_mount_partuuid_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_mpu_* ]] || return 1
    local -n __mb_mpu_ref="$1"
    local __mb_mpu_path="${2:-}"
    local __mb_mpu_src="" __mb_mpu_line="" __mb_mpu_val=""
    __mb_mpu_ref=""
    [[ -n "$__mb_mpu_path" && -e "$__mb_mpu_path" ]] || return 1
    if [[ -n "${FINDMNT_BIN:-}" ]]; then
        __mb_mpu_src="$("$FINDMNT_BIN" -lnf -t noautofs -T "$__mb_mpu_path" -o SOURCE 2>/dev/null || true)"
        if [[ -z "$__mb_mpu_src" ]]; then
            __mb_mpu_src="$("$FINDMNT_BIN" -lnf -T "$__mb_mpu_path" -o SOURCE 2>/dev/null || true)"
        fi
        __mb_mpu_src="${__mb_mpu_src%%$'\n'*}"
        __mb_mpu_src="${__mb_mpu_src%%\[*}"
    elif [[ -n "${DF_BIN:-}" ]]; then
        __mb_mpu_line="$("$DF_BIN" -P -- "$__mb_mpu_path" 2>/dev/null | sed -n '2p' || true)"
        __mb_mpu_src="${__mb_mpu_line%%[[:space:]]*}"
    fi
    [[ -n "$__mb_mpu_src" ]] || return 1
    get_device_partuuid_into __mb_mpu_val "$__mb_mpu_src" || return 1
    __mb_mpu_ref="$__mb_mpu_val"
}

resolve_root_spec_device_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_rdev_* ]] || return 1
    local -n __mb_rdev_ref="$1"
    local __mb_rdev_spec="${2:-}"
    local __mb_rdev_dev="" __mb_rdev_val="" __mb_rdev_tag=""
    __mb_rdev_ref=""
    __mb_rdev_spec="${__mb_rdev_spec%\"}"
    __mb_rdev_spec="${__mb_rdev_spec#\"}"
    __mb_rdev_spec="${__mb_rdev_spec%\'}"
    __mb_rdev_spec="${__mb_rdev_spec#\'}"
    [[ -n "$__mb_rdev_spec" ]] || return 1
    case "$__mb_rdev_spec" in
        UUID=*)
            __mb_rdev_val="${__mb_rdev_spec#UUID=}"
            [[ -n "$__mb_rdev_val" ]] || return 1
            if [[ -b "/dev/disk/by-uuid/$__mb_rdev_val" ]]; then
                __mb_rdev_ref="/dev/disk/by-uuid/$__mb_rdev_val"
                return 0
            elif [[ -b "/dev/disk/by-uuid/${__mb_rdev_val,,}" ]]; then
                __mb_rdev_ref="/dev/disk/by-uuid/${__mb_rdev_val,,}"
                return 0
            elif [[ -b "/dev/disk/by-uuid/${__mb_rdev_val^^}" ]]; then
                __mb_rdev_ref="/dev/disk/by-uuid/${__mb_rdev_val^^}"
                return 0
            fi
            __mb_rdev_tag="UUID"
            ;;
        PARTUUID=*)
            __mb_rdev_val="${__mb_rdev_spec#PARTUUID=}"
            get_partuuid_device_into __mb_rdev_dev "$__mb_rdev_val" || return 1
            __mb_rdev_ref="$__mb_rdev_dev"
            return 0
            ;;
        LABEL=*)
            __mb_rdev_val="${__mb_rdev_spec#LABEL=}"
            [[ -n "$__mb_rdev_val" ]] || return 1
            if [[ -b "/dev/disk/by-label/$__mb_rdev_val" ]]; then
                __mb_rdev_ref="/dev/disk/by-label/$__mb_rdev_val"
                return 0
            fi
            __mb_rdev_tag="LABEL"
            ;;
        PARTLABEL=*)
            __mb_rdev_val="${__mb_rdev_spec#PARTLABEL=}"
            [[ -n "$__mb_rdev_val" ]] || return 1
            if [[ -b "/dev/disk/by-partlabel/$__mb_rdev_val" ]]; then
                __mb_rdev_ref="/dev/disk/by-partlabel/$__mb_rdev_val"
                return 0
            fi
            __mb_rdev_tag="PARTLABEL"
            ;;
        /dev/*)
            if [[ -b "$__mb_rdev_spec" ]]; then
                __mb_rdev_ref="$__mb_rdev_spec"
                return 0
            fi
            return 1
            ;;
        *)
            return 1
            ;;
    esac
    if [[ -n "$__mb_rdev_tag" && -n "${BLKID_BIN:-}" ]]; then
        __mb_rdev_dev="$("$BLKID_BIN" -t "${__mb_rdev_tag}=${__mb_rdev_val}" -o device 2>/dev/null || true)"
        __mb_rdev_dev="${__mb_rdev_dev%%$'\n'*}"
        if [[ -z "$__mb_rdev_dev" && "$__mb_rdev_tag" == "UUID" ]]; then
            __mb_rdev_dev="$("$BLKID_BIN" -t "UUID=${__mb_rdev_val,,}" -o device 2>/dev/null || true)"
            __mb_rdev_dev="${__mb_rdev_dev%%$'\n'*}"
            if [[ -z "$__mb_rdev_dev" ]]; then
                __mb_rdev_dev="$("$BLKID_BIN" -t "UUID=${__mb_rdev_val^^}" -o device 2>/dev/null || true)"
                __mb_rdev_dev="${__mb_rdev_dev%%$'\n'*}"
            fi
        fi
        if [[ -z "$__mb_rdev_dev" && $EUID -ne 0 && -n "${SUDO_BIN:-}" ]]; then
            __mb_rdev_dev="$("$SUDO_BIN" -n -- "$BLKID_BIN" -t "${__mb_rdev_tag}=${__mb_rdev_val}" -o device 2>/dev/null || true)"
            __mb_rdev_dev="${__mb_rdev_dev%%$'\n'*}"
            if [[ -z "$__mb_rdev_dev" && "$__mb_rdev_tag" == "UUID" ]]; then
                __mb_rdev_dev="$("$SUDO_BIN" -n -- "$BLKID_BIN" -t "UUID=${__mb_rdev_val,,}" -o device 2>/dev/null || true)"
                __mb_rdev_dev="${__mb_rdev_dev%%$'\n'*}"
                if [[ -z "$__mb_rdev_dev" ]]; then
                    __mb_rdev_dev="$("$SUDO_BIN" -n -- "$BLKID_BIN" -t "UUID=${__mb_rdev_val^^}" -o device 2>/dev/null || true)"
                    __mb_rdev_dev="${__mb_rdev_dev%%$'\n'*}"
                fi
            fi
        fi
        if [[ -b "$__mb_rdev_dev" ]]; then
            __mb_rdev_ref="$__mb_rdev_dev"
            return 0
        fi
    fi
    return 1
}

resolve_root_spec_device() {
    local __mb_out_rdev=""
    if resolve_root_spec_device_into __mb_out_rdev "${1:-}"; then
        printf '%s' "$__mb_out_rdev"
        return 0
    fi
    return 1
}

get_partition_type_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_fst_* ]] || return 1
    local -n __mb_fst_ref="$1"
    local __mb_fst_dev="${2:-}"
    local __mb_fst_real="" __mb_fst_type="" __mb_fst_ptype=""
    __mb_fst_ref=""
    [[ -n "$__mb_fst_dev" ]] || return 1
    __mb_fst_real="$(readlink -f -- "$__mb_fst_dev" 2>/dev/null || printf '%s' "$__mb_fst_dev")"
    [[ -b "$__mb_fst_real" ]] || return 1
    if [[ -n "${DEV_FSTYPE_CACHE[$__mb_fst_real]+x}" ]]; then
        __mb_fst_type="${DEV_FSTYPE_CACHE[$__mb_fst_real]}"
        __mb_fst_ref="$__mb_fst_type"
        [[ -n "$__mb_fst_type" ]]
        return $?
    fi
    if [[ -n "${LSBLK_BIN:-}" ]]; then
        __mb_fst_type="$("$LSBLK_BIN" -dnro FSTYPE -- "$__mb_fst_real" 2>/dev/null || true)"
        __mb_fst_type="${__mb_fst_type%%$'\n'*}"
    fi
    if [[ -z "$__mb_fst_type" && -n "${BLKID_BIN:-}" ]]; then
        __mb_fst_type="$("$BLKID_BIN" -o value -s TYPE -- "$__mb_fst_real" 2>/dev/null || true)"
        __mb_fst_type="${__mb_fst_type%%$'\n'*}"
        if [[ -z "$__mb_fst_type" && $EUID -ne 0 && -n "${SUDO_BIN:-}" ]]; then
            __mb_fst_type="$("$SUDO_BIN" -n -- "$BLKID_BIN" -o value -s TYPE -- "$__mb_fst_real" 2>/dev/null || true)"
            __mb_fst_type="${__mb_fst_type%%$'\n'*}"
        fi
    fi
    if [[ -z "$__mb_fst_type" && -n "${LSBLK_BIN:-}" ]]; then
        __mb_fst_ptype="$("$LSBLK_BIN" -dnro PARTTYPE -- "$__mb_fst_real" 2>/dev/null || true)"
        __mb_fst_ptype="${__mb_fst_ptype%%$'\n'*}"
        case "${__mb_fst_ptype,,}" in
            7c3457ef-0000-11aa-aa11-00306543ecac) __mb_fst_type="apfs" ;;
            48465300-0000-11aa-aa11-00306543ecac) __mb_fst_type="hfsplus" ;;
        esac
    fi
    __mb_fst_type="${__mb_fst_type,,}"
    DEV_FSTYPE_CACHE["$__mb_fst_real"]="$__mb_fst_type"
    __mb_fst_ref="$__mb_fst_type"
    [[ -n "$__mb_fst_type" ]]
}

get_partition_type() {
    local __mb_out_fst=""
    get_partition_type_into __mb_out_fst "${1:-}" || true
    printf '%s' "$__mb_out_fst"
}

get_partition_label_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_lbl_* ]] || return 1
    local -n __mb_lbl_ref="$1"
    local __mb_lbl_dev="${2:-}"
    local __mb_lbl_real="" __mb_lbl_val=""
    __mb_lbl_ref=""
    [[ -n "$__mb_lbl_dev" ]] || return 1
    __mb_lbl_real="$(readlink -f -- "$__mb_lbl_dev" 2>/dev/null || printf '%s' "$__mb_lbl_dev")"
    [[ -b "$__mb_lbl_real" ]] || return 1
    if [[ -n "${DEV_LABEL_CACHE[$__mb_lbl_real]+x}" ]]; then
        __mb_lbl_val="${DEV_LABEL_CACHE[$__mb_lbl_real]}"
        __mb_lbl_ref="$__mb_lbl_val"
        [[ -n "$__mb_lbl_val" ]]
        return $?
    fi
    if [[ -n "${LSBLK_BIN:-}" ]]; then
        __mb_lbl_val="$("$LSBLK_BIN" -dnro LABEL -- "$__mb_lbl_real" 2>/dev/null || true)"
        __mb_lbl_val="${__mb_lbl_val%%$'\n'*}"
        if [[ -z "$__mb_lbl_val" ]]; then
            __mb_lbl_val="$("$LSBLK_BIN" -dnro PARTLABEL -- "$__mb_lbl_real" 2>/dev/null || true)"
            __mb_lbl_val="${__mb_lbl_val%%$'\n'*}"
        fi
    fi
    if [[ -z "$__mb_lbl_val" && -n "${BLKID_BIN:-}" ]]; then
        __mb_lbl_val="$("$BLKID_BIN" -o value -s LABEL -- "$__mb_lbl_real" 2>/dev/null || true)"
        __mb_lbl_val="${__mb_lbl_val%%$'\n'*}"
        if [[ -z "$__mb_lbl_val" ]]; then
            __mb_lbl_val="$("$BLKID_BIN" -o value -s PARTLABEL -- "$__mb_lbl_real" 2>/dev/null || true)"
            __mb_lbl_val="${__mb_lbl_val%%$'\n'*}"
        fi
        if [[ -z "$__mb_lbl_val" && $EUID -ne 0 && -n "${SUDO_BIN:-}" ]]; then
            __mb_lbl_val="$("$SUDO_BIN" -n -- "$BLKID_BIN" -o value -s LABEL -- "$__mb_lbl_real" 2>/dev/null || true)"
            __mb_lbl_val="${__mb_lbl_val%%$'\n'*}"
            if [[ -z "$__mb_lbl_val" ]]; then
                __mb_lbl_val="$("$SUDO_BIN" -n -- "$BLKID_BIN" -o value -s PARTLABEL -- "$__mb_lbl_real" 2>/dev/null || true)"
                __mb_lbl_val="${__mb_lbl_val%%$'\n'*}"
            fi
        fi
    fi
    DEV_LABEL_CACHE["$__mb_lbl_real"]="$__mb_lbl_val"
    __mb_lbl_ref="$__mb_lbl_val"
    [[ -n "$__mb_lbl_val" ]]
}

get_partition_label() {
    local __mb_out_lbl=""
    get_partition_label_into __mb_out_lbl "${1:-}" || true
    printf '%s' "$__mb_out_lbl"
}

get_disk_and_partnum_into() {
    __multiboot_valid_var_name "${1:-}" && __multiboot_valid_var_name "${2:-}" && [[ "$1" != __mb_dp_* && "$2" != __mb_dp_* && "$1" != "$2" ]] || return 1
    local -n __mb_dp_disk_ref="$1"
    local -n __mb_dp_pnum_ref="$2"
    local __mb_dp_dev="${3:-}"
    local __mb_dp_real="" __mb_dp_base="" __mb_dp_pkname="" __mb_dp_pnum="" __mb_dp_sys="" __mb_dp_parent="" __mb_dp_disk_dev=""
    __mb_dp_disk_ref=""
    __mb_dp_pnum_ref=""
    [[ -n "$__mb_dp_dev" ]] || return 1
    __mb_dp_real="$(readlink -f -- "$__mb_dp_dev" 2>/dev/null || printf '%s' "$__mb_dp_dev")"
    [[ -b "$__mb_dp_real" ]] || return 1
    __mb_dp_base="${__mb_dp_real##*/}"
    if [[ -r "/sys/class/block/${__mb_dp_base}/partition" ]]; then
        IFS= read -r __mb_dp_pnum < "/sys/class/block/${__mb_dp_base}/partition" || true
        __mb_dp_sys="$(readlink -f -- "/sys/class/block/${__mb_dp_base}" 2>/dev/null || true)"
        if [[ -n "$__mb_dp_sys" ]]; then
            __mb_dp_parent="${__mb_dp_sys%/*}"
            __mb_dp_parent="${__mb_dp_parent##*/}"
            if [[ -n "$__mb_dp_parent" ]]; then
                if [[ -b "/dev/${__mb_dp_parent}" ]]; then
                    __mb_dp_pkname="$__mb_dp_parent"
                elif [[ -b "/dev/${__mb_dp_parent//!//}" ]]; then
                    __mb_dp_pkname="${__mb_dp_parent//!//}"
                fi
            fi
        fi
    fi
    if [[ -z "$__mb_dp_pkname" && -n "${LSBLK_BIN:-}" ]]; then
        __mb_dp_pkname="$("$LSBLK_BIN" -dnro PKNAME -- "$__mb_dp_real" 2>/dev/null || true)"
        __mb_dp_pkname="${__mb_dp_pkname%%$'\n'*}"
        if [[ -n "$__mb_dp_pkname" && ! -b "/dev/${__mb_dp_pkname}" && -b "/dev/${__mb_dp_pkname//!//}" ]]; then
            __mb_dp_pkname="${__mb_dp_pkname//!//}"
        fi
    fi
    if [[ -z "$__mb_dp_pnum" && -n "$__mb_dp_pkname" && "$__mb_dp_real" =~ ([0123456789]+)$ ]]; then
        __mb_dp_pnum="${BASH_REMATCH[1]}"
    fi
    __mb_dp_disk_dev="/dev/${__mb_dp_pkname}"
    [[ -n "$__mb_dp_pkname" && -b "$__mb_dp_disk_dev" && "$__mb_dp_pnum" =~ ^[0123456789]+$ ]] || return 1
    __mb_dp_disk_ref="$__mb_dp_disk_dev"
    __mb_dp_pnum_ref="$__mb_dp_pnum"
}

find_esp_mounts_populate() {
    if (( ESP_MOUNTS_SCANNED == 1 )); then
        return 0
    fi
    ESP_MOUNTS_CACHE=()
    local mountpoint="" fstype="" canon="" unesc=""
    local -A seen=()
    for mountpoint in /efi /boot/efi /boot; do
        if [[ -d "$mountpoint" ]]; then
            canon="$(readlink -f -- "$mountpoint" 2>/dev/null || printf '%s' "$mountpoint")"
            if [[ -n "$canon" && -z "${seen[$canon]+x}" ]]; then
                seen["$canon"]=1
                ESP_MOUNTS_CACHE+=("$mountpoint")
            fi
        fi
    done
    if [[ -n "${FINDMNT_BIN:-}" ]]; then
        while IFS= read -r mountpoint; do
            [[ -n "$mountpoint" && -d "$mountpoint" ]] || continue
            canon="$(readlink -f -- "$mountpoint" 2>/dev/null || printf '%s' "$mountpoint")"
            if [[ -n "$canon" && -z "${seen[$canon]+x}" ]]; then
                seen["$canon"]=1
                ESP_MOUNTS_CACHE+=("$mountpoint")
            fi
        done < <("$FINDMNT_BIN" -ln -t vfat,fat,msdos -o TARGET 2>/dev/null || true)
    elif [[ -r /proc/mounts ]]; then
        while IFS=' ' read -r _ mountpoint fstype _; do
            case "${fstype,,}" in
                vfat|fat|msdos)
                    unescape_proc_mount_path_into unesc "$mountpoint"
                    if [[ -d "$unesc" ]]; then
                        canon="$(readlink -f -- "$unesc" 2>/dev/null || printf '%s' "$unesc")"
                        if [[ -n "$canon" && -z "${seen[$canon]+x}" ]]; then
                            seen["$canon"]=1
                            ESP_MOUNTS_CACHE+=("$unesc")
                        fi
                    fi
                    ;;
            esac
        done < /proc/mounts
    fi
    ESP_MOUNTS_SCANNED=1
}

find_esp_mounts() {
    find_esp_mounts_populate
    if (( ${#ESP_MOUNTS_CACHE[@]} > 0 )); then
        printf '%s\n' "${ESP_MOUNTS_CACHE[@]}"
    fi
}

find_partition_mount_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_mnt_* ]] || return 1
    local -n __mb_mnt_ref="$1"
    local __mb_mnt_dev="${2:-}"
    local __mb_mnt_rdev="" __mb_mnt_tgt="" __mb_mnt_src="" __mb_mnt_unesc="" __mb_mnt_rsrc="" __mb_mnt_usrc=""
    __mb_mnt_ref=""
    [[ -n "$__mb_mnt_dev" ]] || return 1
    __mb_mnt_rdev="$(readlink -f -- "$__mb_mnt_dev" 2>/dev/null || printf '%s' "$__mb_mnt_dev")"
    [[ -n "$__mb_mnt_rdev" ]] || return 1
    if [[ -n "${TEMP_RO_MOUNT_CACHE[$__mb_mnt_rdev]+x}" && -n "${TEMP_RO_MOUNT_CACHE[$__mb_mnt_rdev]}" && -d "${TEMP_RO_MOUNT_CACHE[$__mb_mnt_rdev]}" ]]; then
        __mb_mnt_ref="${TEMP_RO_MOUNT_CACHE[$__mb_mnt_rdev]}"
        return 0
    fi
    if [[ -n "${DEV_MOUNT_CACHE[$__mb_mnt_rdev]+x}" ]]; then
        __mb_mnt_tgt="${DEV_MOUNT_CACHE[$__mb_mnt_rdev]}"
        if [[ -n "$__mb_mnt_tgt" && -d "$__mb_mnt_tgt" ]]; then
            __mb_mnt_ref="$__mb_mnt_tgt"
            return 0
        fi
        return 1
    fi
    if [[ -n "${FINDMNT_BIN:-}" ]]; then
        __mb_mnt_tgt="$("$FINDMNT_BIN" -lnf -S "$__mb_mnt_rdev" -o TARGET 2>/dev/null || true)"
        __mb_mnt_tgt="${__mb_mnt_tgt%%$'\n'*}"
    fi
    if [[ -z "$__mb_mnt_tgt" && -r /proc/mounts ]]; then
        while IFS=' ' read -r __mb_mnt_src __mb_mnt_unesc _; do
            [[ "$__mb_mnt_src" == /* ]] || continue
            unescape_proc_mount_path_into __mb_mnt_usrc "$__mb_mnt_src"
            if [[ "$__mb_mnt_usrc" == "$__mb_mnt_rdev" ]]; then
                unescape_proc_mount_path_into __mb_mnt_tgt "$__mb_mnt_unesc"
                break
            fi
            if [[ -L "$__mb_mnt_usrc" ]]; then
                __mb_mnt_rsrc="$(readlink -f -- "$__mb_mnt_usrc" 2>/dev/null || true)"
                if [[ "$__mb_mnt_rsrc" == "$__mb_mnt_rdev" ]]; then
                    unescape_proc_mount_path_into __mb_mnt_tgt "$__mb_mnt_unesc"
                    break
                fi
            fi
        done < /proc/mounts
    fi
    DEV_MOUNT_CACHE["$__mb_mnt_rdev"]="$__mb_mnt_tgt"
    [[ -n "$__mb_mnt_tgt" && -d "$__mb_mnt_tgt" ]] || return 1
    __mb_mnt_ref="$__mb_mnt_tgt"
}

find_partition_mount() {
    local __mb_out_mnt=""
    find_partition_mount_into __mb_out_mnt "${1:-}" || true
    printf '%s' "$__mb_out_mnt"
}

mount_readonly_temp_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_romnt_* ]] || return 1
    local -n __mb_romnt_ref="$1"
    local __mb_romnt_dev="${2:-}"
    local __mb_romnt_fs="${3:-}"
    local __mb_romnt_rdev="" __mb_romnt_tmp="" __mb_romnt_ok=0
    local __mb_romnt_cmd="${MOUNT_BIN:-mount}"
    __mb_romnt_ref=""
    [[ -n "$__mb_romnt_dev" ]] || return 1
    __mb_romnt_rdev="$(readlink -f -- "$__mb_romnt_dev" 2>/dev/null || printf '%s' "$__mb_romnt_dev")"
    [[ -b "$__mb_romnt_rdev" ]] || return 1
    if [[ -n "${TEMP_RO_MOUNT_CACHE[$__mb_romnt_rdev]+x}" ]]; then
        if [[ -n "${TEMP_RO_MOUNT_CACHE[$__mb_romnt_rdev]}" && -d "${TEMP_RO_MOUNT_CACHE[$__mb_romnt_rdev]}" ]]; then
            __mb_romnt_ref="${TEMP_RO_MOUNT_CACHE[$__mb_romnt_rdev]}"
            return 0
        fi
        return 1
    fi
    if [[ -z "$__mb_romnt_fs" ]]; then
        get_partition_type_into __mb_romnt_fs "$__mb_romnt_rdev" || true
    fi
    __mb_romnt_fs="${__mb_romnt_fs,,}"
    make_temp_dir __mb_romnt_tmp || return 1
    case "$__mb_romnt_fs" in
        ntfs)
            if run_priv_noninteractive "$__mb_romnt_cmd" -t ntfs3 -o ro,norecover,nosuid,nodev,noexec -- "$__mb_romnt_rdev" "$__mb_romnt_tmp" 2>/dev/null; then
                __mb_romnt_ok=1
            elif run_priv_noninteractive "$__mb_romnt_cmd" -t ntfs-3g -o ro,nosuid,nodev,noexec -- "$__mb_romnt_rdev" "$__mb_romnt_tmp" 2>/dev/null; then
                __mb_romnt_ok=1
            fi
            ;;
        ext3|ext4)
            if run_priv_noninteractive "$__mb_romnt_cmd" -t "$__mb_romnt_fs" -o ro,noload,nosuid,nodev,noexec -- "$__mb_romnt_rdev" "$__mb_romnt_tmp" 2>/dev/null; then
                __mb_romnt_ok=1
            fi
            ;;
        xfs)
            if run_priv_noninteractive "$__mb_romnt_cmd" -t xfs -o ro,norecovery,nosuid,nodev,noexec -- "$__mb_romnt_rdev" "$__mb_romnt_tmp" 2>/dev/null; then
                __mb_romnt_ok=1
            fi
            ;;
    esac
    if (( __mb_romnt_ok == 0 )); then
        if run_priv_noninteractive "$__mb_romnt_cmd" -o ro,nosuid,nodev,noexec -- "$__mb_romnt_rdev" "$__mb_romnt_tmp" 2>/dev/null; then
            __mb_romnt_ok=1
        fi
    fi
    if (( __mb_romnt_ok == 1 )); then
        register_temp_mount "$__mb_romnt_tmp"
        TEMP_RO_MOUNT_CACHE["$__mb_romnt_rdev"]="$__mb_romnt_tmp"
        DEV_MOUNT_CACHE["$__mb_romnt_rdev"]="$__mb_romnt_tmp"
        __mb_romnt_ref="$__mb_romnt_tmp"
        return 0
    fi
    release_temp_path "$__mb_romnt_tmp"
    TEMP_RO_MOUNT_CACHE["$__mb_romnt_rdev"]=""
    return 1
}

mount_readonly_temp() {
    local __mb_out_romnt=""
    if mount_readonly_temp_into __mb_out_romnt "${1:-}" "${2:-}"; then
        printf '%s' "$__mb_out_romnt"
        return 0
    fi
    return 1
}

__multiboot_restore_glob_opts() {
    local restore_null="${1:-0}"
    local restore_dot="${2:-0}"
    local restore_fail="${3:-0}"
    if (( restore_null == 1 )); then
        shopt -s nullglob
    else
        shopt -u nullglob
    fi
    if (( restore_dot == 1 )); then
        shopt -s dotglob
    else
        shopt -u dotglob
    fi
    if (( restore_fail == 1 )); then
        shopt -s failglob
    else
        shopt -u failglob
    fi
}

resolve_case_insensitive_file_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_cif_* ]] || return 1
    local -n __mb_cif_ref="$1"
    local __mb_cif_root="${2:-}"
    local __mb_cif_rel="${3:-}"
    __mb_cif_ref=""
    [[ -n "$__mb_cif_root" && -d "$__mb_cif_root" ]] || return 1
    if [[ "$__mb_cif_root" != "/" ]]; then
        while [[ "$__mb_cif_root" == */ ]]; do
            __mb_cif_root="${__mb_cif_root%/}"
        done
        [[ -n "$__mb_cif_root" ]] || __mb_cif_root="/"
    fi
    __mb_cif_rel="${__mb_cif_rel//\\//}"
    while [[ "$__mb_cif_rel" == /* ]]; do
        __mb_cif_rel="${__mb_cif_rel#/}"
    done
    [[ -n "$__mb_cif_rel" && "$__mb_cif_rel" != *[[:cntrl:]]* ]] || return 1
    local __mb_cif_key="${__mb_cif_root}|${__mb_cif_rel,,}"
    if [[ -n "${PATH_RESOLVE_CACHE[$__mb_cif_key]+x}" ]]; then
        local __mb_cif_cached="${PATH_RESOLVE_CACHE[$__mb_cif_key]}"
        [[ -n "$__mb_cif_cached" && -f "$__mb_cif_cached" && -s "$__mb_cif_cached" ]] || return 1
        __mb_cif_ref="$__mb_cif_cached"
        return 0
    fi
    local __mb_cif_cur="$__mb_cif_root" __mb_cif_prefix=""
    local __mb_cif_comp="" __mb_cif_comp_lc="" __mb_cif_entry="" __mb_cif_base="" __mb_cif_matched=""
    local -a __mb_cif_parts=()
    local __mb_cif_nullglob=0 __mb_cif_dotglob=0 __mb_cif_failglob=0
    if shopt -q nullglob; then __mb_cif_nullglob=1; fi
    if shopt -q dotglob; then __mb_cif_dotglob=1; fi
    if shopt -q failglob; then __mb_cif_failglob=1; fi
    shopt -s nullglob
    shopt -u dotglob failglob
    IFS='/' read -r -a __mb_cif_parts <<< "$__mb_cif_rel"
    if (( ${#__mb_cif_parts[@]} > 0 )); then
        for __mb_cif_comp in "${__mb_cif_parts[@]}"; do
            [[ -n "$__mb_cif_comp" && "$__mb_cif_comp" != "." ]] || continue
            if [[ "$__mb_cif_comp" == ".." || ! -d "$__mb_cif_cur" ]]; then
                __multiboot_restore_glob_opts "$__mb_cif_nullglob" "$__mb_cif_dotglob" "$__mb_cif_failglob"
                PATH_RESOLVE_CACHE["$__mb_cif_key"]=""
                return 1
            fi
            __mb_cif_prefix="${__mb_cif_cur%/}"
            __mb_cif_matched=""
            if [[ -e "${__mb_cif_prefix}/${__mb_cif_comp}" ]]; then
                __mb_cif_matched="${__mb_cif_prefix}/${__mb_cif_comp}"
            else
                __mb_cif_comp_lc="${__mb_cif_comp,,}"
                if [[ "$__mb_cif_comp" == .* ]]; then
                    for __mb_cif_entry in "${__mb_cif_prefix}"/.*; do
                        __mb_cif_base="${__mb_cif_entry##*/}"
                        [[ "$__mb_cif_base" == "." || "$__mb_cif_base" == ".." ]] && continue
                        if [[ "${__mb_cif_base,,}" == "$__mb_cif_comp_lc" ]]; then
                            __mb_cif_matched="$__mb_cif_entry"
                            break
                        fi
                    done
                else
                    for __mb_cif_entry in "${__mb_cif_prefix}"/*; do
                        __mb_cif_base="${__mb_cif_entry##*/}"
                        if [[ "${__mb_cif_base,,}" == "$__mb_cif_comp_lc" ]]; then
                            __mb_cif_matched="$__mb_cif_entry"
                            break
                        fi
                    done
                fi
            fi
            if [[ -z "$__mb_cif_matched" ]]; then
                __multiboot_restore_glob_opts "$__mb_cif_nullglob" "$__mb_cif_dotglob" "$__mb_cif_failglob"
                PATH_RESOLVE_CACHE["$__mb_cif_key"]=""
                return 1
            fi
            __mb_cif_cur="$__mb_cif_matched"
        done
    fi
    __multiboot_restore_glob_opts "$__mb_cif_nullglob" "$__mb_cif_dotglob" "$__mb_cif_failglob"
    if [[ -f "$__mb_cif_cur" && -s "$__mb_cif_cur" ]]; then
        PATH_RESOLVE_CACHE["$__mb_cif_key"]="$__mb_cif_cur"
        __mb_cif_ref="$__mb_cif_cur"
        return 0
    fi
    PATH_RESOLVE_CACHE["$__mb_cif_key"]=""
    return 1
}

resolve_case_insensitive_file() {
    local __mb_out_cif=""
    if resolve_case_insensitive_file_into __mb_out_cif "${1:-}" "${2:-}"; then
        printf '%s' "$__mb_out_cif"
        return 0
    fi
    return 1
}

resolve_esp_file_into() {
    __multiboot_valid_var_name "${1:-}" && [[ "$1" != __mb_espf_* ]] || return 1
    local -n __mb_espf_ref="$1"
    local __mb_espf_pu="${2:-}"
    local __mb_espf_rel="${3:-}"
    local __mb_espf_dev="" __mb_espf_mnt="" __mb_espf_res=""
    __mb_espf_ref=""
    normalize_efi_relpath_into __mb_espf_rel "$__mb_espf_rel" || return 1
    if [[ -n "$__mb_espf_pu" ]]; then
        get_partuuid_device_into __mb_espf_dev "$__mb_espf_pu" || return 1
        if ! find_partition_mount_into __mb_espf_mnt "$__mb_espf_dev"; then
            mount_readonly_temp_into __mb_espf_mnt "$__mb_espf_dev" || return 1
        fi
        if resolve_case_insensitive_file_into __mb_espf_res "$__mb_espf_mnt" "$__mb_espf_rel" && [[ -r "$__mb_espf_res" ]]; then
            __mb_espf_ref="$__mb_espf_res"
            return 0
        fi
        return 1
    fi
    find_esp_mounts_populate
    if (( ${#ESP_MOUNTS_CACHE[@]} > 0 )); then
        for __mb_espf_mnt in "${ESP_MOUNTS_CACHE[@]}"; do
            if resolve_case_insensitive_file_into __mb_espf_res "$__mb_espf_mnt" "$__mb_espf_rel" && [[ -r "$__mb_espf_res" ]]; then
                __mb_espf_ref="$__mb_espf_res"
                return 0
            fi
        done
    fi
    return 1
}
