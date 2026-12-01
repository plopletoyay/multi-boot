#!/usr/bin/env bash

if [[ -n "${_LIB_UI_RENDER_SH_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3) )); then
    printf '%s\n' "Failed: ui_render.sh requires Bash 4.3 or newer." >&2
    return 1 2>/dev/null || exit 1
fi

readonly _LIB_UI_RENDER_SH_LOADED=1

UI_RENDER_LIB_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || UI_RENDER_LIB_DIR="."

if [[ -z "${__MULTIBOOT_CORE_LOADED:-}" && -r "${UI_RENDER_LIB_DIR}/core.sh" ]]; then
    source "${UI_RENDER_LIB_DIR}/core.sh"
fi

if ! declare -p MAX_TARGETS >/dev/null 2>&1; then
    MAX_TARGETS=64
fi

_ui_ensure_array() {
    local mode="$1"
    local name="$2"
    local decl=""
    decl="$(declare -p "$name" 2>/dev/null || true)"
    if [[ "$mode" == "A" ]]; then
        if [[ ! "$decl" =~ ^declare\ -[[:alpha:]]*A ]]; then
            unset "$name" 2>/dev/null || true
            declare -gA "$name=()"
        fi
    else
        if [[ ! "$decl" =~ ^declare\ -[[:alpha:]]*a ]]; then
            unset "$name" 2>/dev/null || true
            declare -ga "$name=()"
        fi
    fi
}

for _ui_arr in \
    TARGET_BACKENDS TARGET_IDS TARGET_ACTIVE TARGET_DEFAULT TARGET_LABELS \
    TARGET_LOADERS TARGET_PARTUUIDS TARGET_OPTIONS TARGET_FAMILIES \
    TARGET_FLAVORS TARGET_NAMES TARGET_VERSIONS TARGET_RAW_VERSIONS \
    TARGET_DISTROS TARGET_EXTRA; do
    _ui_ensure_array a "$_ui_arr"
done
unset _ui_arr

_ui_ensure_array A _UI_PART_FS_CACHE

declare -g _UI_CURRENT_CACHE_READY="${_UI_CURRENT_CACHE_READY:-0}"
declare -g _UI_CUR_BOOT_ID="${_UI_CUR_BOOT_ID:-}"
declare -g _UI_CUR_SDBOOT_ID="${_UI_CUR_SDBOOT_ID:-}"
declare -g _UI_CUR_UNAME="${_UI_CUR_UNAME:-}"
declare -g _UI_CUR_CMDLINE="${_UI_CUR_CMDLINE:-}"
declare -g _UI_SELECTED_INDEX=-1
declare -g _UI_SANITIZED_OUT=""
declare -g _UI_TITLE_OUT=""
declare -g _UI_BACKEND_OUT=""
declare -g _UI_EXTRA_OUT=""
declare -g _UI_FSTYPE_OUT=""
declare -g _UI_OPTIONS_OUT=""
declare -g _UI_JSON_OUT=""
declare -g _UI_WIDTH_OUT=80

ui_refresh_colors() {
    local use_color=0
    if [[ -n "${BOOT_COLOR:-}" ]]; then
        case "${BOOT_COLOR,,}" in
            1|always|true|yes) use_color=1 ;;
            *) use_color=0 ;;
        esac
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

ui_refresh_colors

ui_terminal_width_into() {
    local cols="${COLUMNS:-}"
    local stty_out=""
    if [[ ! "$cols" =~ ^[0-9]+$ ]] && [[ -t 1 ]]; then
        if command -v stty >/dev/null 2>&1; then
            stty_out="$(stty size </dev/tty 2>/dev/null || true)"
            if [[ "$stty_out" =~ ^[0-9]+[[:space:]]+([0-9]+)$ ]]; then
                cols="${BASH_REMATCH[1]}"
            fi
        fi
        if [[ ! "$cols" =~ ^[0-9]+$ ]] && command -v tput >/dev/null 2>&1; then
            cols="$(tput cols 2>/dev/null || true)"
        fi
    fi
    if [[ "$cols" =~ ^[0-9]+$ ]]; then
        local parsed=$((10#$cols))
        if (( parsed < 40 )); then
            _UI_WIDTH_OUT=40
        elif (( parsed > 240 )); then
            _UI_WIDTH_OUT=240
        else
            _UI_WIDTH_OUT=$parsed
        fi
    else
        _UI_WIDTH_OUT=80
    fi
}

ui_sanitize_into() {
    local val="${1:-}"
    if [[ -z "$val" ]]; then
        _UI_SANITIZED_OUT=""
        return 0
    fi
    local cr=$'\r' lf=$'\n' tab=$'\t'
    val="${val//"$cr"/ }"
    val="${val//"$lf"/ }"
    val="${val//"$tab"/ }"
    if [[ "$val" =~ [[:cntrl:]] ]]; then
        local out="" i=0 ch="" len=${#val}
        for (( i = 0; i < len; i++ )); do
            ch="${val:i:1}"
            if [[ ! "$ch" =~ [[:cntrl:]] ]]; then
                out+="$ch"
            fi
        done
        val="$out"
    fi
    while [[ "$val" == *"  "* ]]; do
        val="${val//  / }"
    done
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    _UI_SANITIZED_OUT="$val"
}

ui_sanitize() {
    ui_sanitize_into "${1:-}"
    printf '%s' "$_UI_SANITIZED_OUT"
}

ui_json_escape_into() {
    local s="${1:-}"
    if [[ -z "$s" ]]; then
        _UI_JSON_OUT=""
        return 0
    fi
    if [[ "$s" != *['\"'$'\b\f\n\r\t']* && ! "$s" =~ [[:cntrl:]] ]]; then
        _UI_JSON_OUT="$s"
        return 0
    fi
    if [[ "$s" != *[$'\x01-\x07\x0b\x0e-\x1f\x7f']* ]]; then
        local bs='\' dq='"'
        local bs_ch=$'\b' ff=$'\f' lf=$'\n' cr=$'\r' tab=$'\t'
        s="${s//"$bs"/\\\\}"
        s="${s//"$dq"/\\\"}"
        s="${s//"$bs_ch"/\\b}"
        s="${s//"$ff"/\\f}"
        s="${s//"$lf"/\\n}"
        s="${s//"$cr"/\\r}"
        s="${s//"$tab"/\\t}"
        _UI_JSON_OUT="$s"
        return 0
    fi
    local out="" i=0 ch="" ord=0 hex="" len=${#s}
    local dq='"' bs='\'
    for (( i = 0; i < len; i++ )); do
        ch="${s:i:1}"
        case "$ch" in
            "$bs") out+='\\' ;;
            "$dq") out+='\"' ;;
            $'\b') out+='\b' ;;
            $'\f') out+='\f' ;;
            $'\n') out+='\n' ;;
            $'\r') out+='\r' ;;
            $'\t') out+='\t' ;;
            *)
                if [[ "$ch" =~ [[:cntrl:]] ]]; then
                    LC_ALL=C printf -v ord '%d' "'$ch"
                    printf -v hex '\\u%04x' "$(( ord & 255 ))"
                    out+="$hex"
                else
                    out+="$ch"
                fi
                ;;
        esac
    done
    _UI_JSON_OUT="$out"
}

print_success() {
    ui_refresh_colors
    ui_sanitize_into "${1:-Operation completed.}"
    printf '%bSuccess:%b %s\n' "$C_GREEN" "$C_RESET" "$_UI_SANITIZED_OUT"
}

print_failed() {
    ui_refresh_colors
    ui_sanitize_into "${1:-Operation failed.}"
    printf '%bFailed:%b %s\n' "$C_RED" "$C_RESET" "$_UI_SANITIZED_OUT" >&2
}

print_warning() {
    ui_refresh_colors
    ui_sanitize_into "${1:-Warning.}"
    printf '%bWarning:%b %s\n' "$C_YELLOW" "$C_RESET" "$_UI_SANITIZED_OUT" >&2
}

print_info() {
    ui_refresh_colors
    ui_sanitize_into "${1:-}"
    printf '%bInfo:%b %s\n' "$C_CYAN" "$C_RESET" "$_UI_SANITIZED_OUT"
}

ui_extra_get_into() {
    local idx="$1"
    local want_key="$2"
    _UI_EXTRA_OUT=""
    local extra="${TARGET_EXTRA[$idx]:-}"
    [[ -n "$extra" && -n "$want_key" ]] || return 1
    local -a pairs=()
    local item="" k="" v=""
    IFS=';' read -r -a pairs <<< "$extra"
    if (( ${#pairs[@]} > 0 )); then
        for item in "${pairs[@]}"; do
            [[ -n "$item" && "$item" == *=* ]] || continue
            k="${item%%=*}"
            if [[ "$k" == "$want_key" ]]; then
                v="${item#*=}"
                ui_sanitize_into "$v"
                _UI_EXTRA_OUT="$_UI_SANITIZED_OUT"
                return 0
            fi
        done
    fi
    return 1
}

ui_format_backend_into() {
    local backend="${1,,}"
    local mode="${2:-short}"
    if [[ "$mode" == "long" ]]; then
        case "$backend" in
            uefi) _UI_BACKEND_OUT="UEFI NVRAM" ;;
            sdboot) _UI_BACKEND_OUT="systemd-boot" ;;
            grub) _UI_BACKEND_OUT="GRUB2" ;;
            refind) _UI_BACKEND_OUT="rEFInd" ;;
            limine) _UI_BACKEND_OUT="Limine" ;;
            bcd) _UI_BACKEND_OUT="Windows BCD" ;;
            opencore) _UI_BACKEND_OUT="OpenCore" ;;
            clover) _UI_BACKEND_OUT="Clover" ;;
            unix) _UI_BACKEND_OUT="Unix/BSD" ;;
            "") _UI_BACKEND_OUT="Unknown" ;;
            *) _UI_BACKEND_OUT="${backend^^}" ;;
        esac
    else
        case "$backend" in
            uefi) _UI_BACKEND_OUT="UEFI" ;;
            sdboot) _UI_BACKEND_OUT="systemd-boot" ;;
            grub) _UI_BACKEND_OUT="GRUB2" ;;
            refind) _UI_BACKEND_OUT="rEFInd" ;;
            limine) _UI_BACKEND_OUT="Limine" ;;
            bcd) _UI_BACKEND_OUT="BCD" ;;
            opencore) _UI_BACKEND_OUT="OpenCore" ;;
            clover) _UI_BACKEND_OUT="Clover" ;;
            unix) _UI_BACKEND_OUT="Unix" ;;
            "") _UI_BACKEND_OUT="Unknown" ;;
            *) _UI_BACKEND_OUT="${backend^^}" ;;
        esac
    fi
}

ui_format_target_title_into() {
    local idx="$1"
    local raw_name="${TARGET_NAMES[$idx]:-}"
    local raw_label="${TARGET_LABELS[$idx]:-}"
    local raw_id="${TARGET_IDS[$idx]:-}"
    local raw_ver="${TARGET_VERSIONS[$idx]:-}"
    if [[ -z "$raw_ver" ]]; then
        raw_ver="${TARGET_RAW_VERSIONS[$idx]:-}"
    fi
    local base="${raw_name:-${raw_label:-${raw_id:-Unknown Target}}}"
    ui_sanitize_into "$base"
    base="$_UI_SANITIZED_OUT"
    ui_sanitize_into "$raw_ver"
    local ver="$_UI_SANITIZED_OUT"
    if [[ -n "$ver" ]]; then
        local base_lc="${base,,}"
        local ver_lc="${ver,,}"
        if [[ "$base_lc" != *"$ver_lc"* ]]; then
            _UI_TITLE_OUT="${base} ${ver}"
            return 0
        fi
    fi
    _UI_TITLE_OUT="$base"
}

ui_format_display_id() {
    local raw_id="${1:-}"
    if [[ "$raw_id" =~ ^[0-9a-fA-F]{4}$ ]]; then
        printf 'Boot%s' "${raw_id^^}"
    else
        ui_sanitize_into "$raw_id"
        printf '%s' "$_UI_SANITIZED_OUT"
    fi
}

ui_reset_runtime_cache() {
    _UI_CURRENT_CACHE_READY=0
    _UI_CUR_BOOT_ID=""
    _UI_CUR_SDBOOT_ID=""
    _UI_CUR_UNAME=""
    _UI_CUR_CMDLINE=""
}

ui_detect_runtime_context() {
    if (( _UI_CURRENT_CACHE_READY == 1 )); then
        return 0
    fi
    _UI_CURRENT_CACHE_READY=1
    if [[ -n "${EFI_CURRENT_ID:-}" && "$EFI_CURRENT_ID" =~ ^[0-9a-fA-F]{4}$ ]]; then
        _UI_CUR_BOOT_ID="${EFI_CURRENT_ID^^}"
    elif [[ -r /sys/firmware/efi/efivars/BootCurrent-8be4df61-93ca-11d2-aa0d-00e098032b8c ]]; then
        local b0="" b1="" extra=""
        read -r b0 b1 extra < <(od -An -tu1 -j4 -N2 /sys/firmware/efi/efivars/BootCurrent-8be4df61-93ca-11d2-aa0d-00e098032b8c 2>/dev/null || true)
        if [[ "$b0" =~ ^[0-9]+$ && "$b1" =~ ^[0-9]+$ && -z "$extra" ]]; then
            printf -v _UI_CUR_BOOT_ID '%04X' $(( (10#$b1 << 8) | 10#$b0 ))
        fi
    fi
    if [[ -n "${SDBOOT_CURRENT_ID:-}" ]]; then
        ui_sanitize_into "$SDBOOT_CURRENT_ID"
        _UI_CUR_SDBOOT_ID="$_UI_SANITIZED_OUT"
    else
        local sd_var="/sys/firmware/efi/efivars/LoaderEntrySelected-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
        if [[ -r "$sd_var" ]]; then
            local raw_sd=""
            if declare -F run_binary_helper >/dev/null 2>&1; then
                raw_sd="$(run_binary_helper efivar-decode --file "$sd_var" --skip-attrs 2>/dev/null || true)"
            fi
            if [[ -z "$raw_sd" ]]; then
                raw_sd="$(tail -c +5 -- "$sd_var" 2>/dev/null | tr -d '\000' || true)"
            fi
            ui_sanitize_into "$raw_sd"
            _UI_CUR_SDBOOT_ID="$_UI_SANITIZED_OUT"
        fi
    fi
    _UI_CUR_UNAME="$(uname -r 2>/dev/null || true)"
    if [[ -r /proc/cmdline ]]; then
        _UI_CUR_CMDLINE="$(cat /proc/cmdline 2>/dev/null || true)"
    fi
}

ui_is_target_current() {
    local idx="$1"
    local extra_cur=""
    if ui_extra_get_into "$idx" "current"; then
        extra_cur="$_UI_EXTRA_OUT"
        [[ "$extra_cur" == "1" ]] && return 0
        [[ "$extra_cur" == "0" ]] && return 1
    fi
    ui_detect_runtime_context
    local backend="${TARGET_BACKENDS[$idx]:-}"
    backend="${backend,,}"
    local tid="${TARGET_IDS[$idx]:-}"
    local loader_lc="${TARGET_LOADERS[$idx]:-}"
    loader_lc="${loader_lc,,}"
    local loader_base="${loader_lc##*/}"
    local family="${TARGET_FAMILIES[$idx]:-}"
    family="${family,,}"
    local flavor="${TARGET_FLAVORS[$idx]:-}"
    flavor="${flavor,,}"
    if [[ "$backend" == "sdboot" && -n "$_UI_CUR_SDBOOT_ID" ]]; then
        if [[ "$tid" == "$_UI_CUR_SDBOOT_ID" || "${tid%.conf}" == "${_UI_CUR_SDBOOT_ID%.conf}" ]]; then
            return 0
        fi
        return 1
    fi
    if [[ "$backend" == "uefi" && -n "$_UI_CUR_BOOT_ID" ]]; then
        local norm_tid="${tid#[Bb][Oo][Oo][Tt]}"
        if [[ "${norm_tid^^}" == "$_UI_CUR_BOOT_ID" ]]; then
            case "$loader_base" in
                systemd-boot*.efi|grub*.efi|refind*.efi|limine*.efi|opencore*.efi|clover*.efi|shim*.efi|bootx64.efi|bootaa64.efi)
                    ;;
                *)
                    return 0
                    ;;
            esac
        fi
    fi
    if [[ "$family" == "linux" && -n "$_UI_CUR_UNAME" ]]; then
        local raw_ver="${TARGET_RAW_VERSIONS[$idx]:-}"
        local ver="${TARGET_VERSIONS[$idx]:-}"
        local matched_uname=0
        if [[ -n "$raw_ver" && "$raw_ver" == "$_UI_CUR_UNAME" ]]; then
            matched_uname=1
        elif [[ -n "$ver" && "$ver" == "$_UI_CUR_UNAME" ]]; then
            matched_uname=1
        fi
        if (( matched_uname == 1 )); then
            local cmd_lc="${_UI_CUR_CMDLINE,,}"
            local opts_lc="${TARGET_OPTIONS[$idx]:-}"
            opts_lc="${opts_lc,,}"
            if [[ "$flavor" == "fallback" ]]; then
                [[ "$cmd_lc" == *"fallback"* ]] && return 0
                return 1
            fi
            if [[ "$flavor" == "rescue" || "$flavor" == "recovery" || "$flavor" == "emergency" ]]; then
                [[ "$cmd_lc" == *"$flavor"* ]] && return 0
                return 1
            fi
            if [[ "$cmd_lc" == *"initramfs-"*"fallback"* && "$opts_lc" != *"fallback"* ]]; then
                return 1
            fi
            return 0
        fi
    fi
    return 1
}

ui_resolve_partuuid_fstype_into() {
    local idx="$1"
    _UI_FSTYPE_OUT=""
    if ui_extra_get_into "$idx" "fstype" && [[ -n "$_UI_EXTRA_OUT" ]]; then
        _UI_FSTYPE_OUT="${_UI_EXTRA_OUT,,}"
        return 0
    fi
    local pu="${TARGET_PARTUUIDS[$idx]:-}"
    [[ -n "$pu" ]] || return 1
    local pu_lc="${pu,,}"
    if [[ -n "${_UI_PART_FS_CACHE[$pu_lc]+x}" ]]; then
        _UI_FSTYPE_OUT="${_UI_PART_FS_CACHE[$pu_lc]}"
        [[ -n "$_UI_FSTYPE_OUT" ]]
        return $?
    fi
    local dev=""
    if [[ -b "/dev/disk/by-partuuid/${pu_lc}" ]]; then
        dev="/dev/disk/by-partuuid/${pu_lc}"
    elif [[ -b "/dev/disk/by-partuuid/${pu^^}" ]]; then
        dev="/dev/disk/by-partuuid/${pu^^}"
    fi
    local fs=""
    if [[ -n "$dev" ]]; then
        if command -v lsblk >/dev/null 2>&1; then
            fs="$(lsblk -dnro FSTYPE -- "$dev" 2>/dev/null | head -n 1 || true)"
        fi
        if [[ -z "$fs" ]] && command -v blkid >/dev/null 2>&1; then
            fs="$(blkid -o value -s TYPE -- "$dev" 2>/dev/null | head -n 1 || true)"
        fi
    fi
    fs="${fs,,}"
    _UI_PART_FS_CACHE["$pu_lc"]="$fs"
    _UI_FSTYPE_OUT="$fs"
    [[ -n "$fs" ]]
}

ui_format_options_into() {
    local idx="$1"
    _UI_OPTIONS_OUT=""
    local raw="${TARGET_OPTIONS[$idx]:-}"
    [[ -n "$raw" ]] || return 1
    local compact="${raw//[[:space:]]/}"
    if [[ "$compact" =~ ^[0-9a-fA-F]{16,}$ ]]; then
        return 1
    fi
    ui_sanitize_into "$raw"
    local clean="$_UI_SANITIZED_OUT"
    [[ -n "$clean" ]] || return 1
    if [[ "${BOOT_REDACT_CMDLINE:-0}" == "1" ]]; then
        local -a tokens=()
        local -a masked=()
        local tok="" key=""
        read -r -a tokens <<< "$clean"
        if (( ${#tokens[@]} > 0 )); then
            for tok in "${tokens[@]}"; do
                if [[ "$tok" == *=* ]]; then
                    key="${tok%%=*}"
                    case "${key,,}" in
                        rd.luks.key|password|passwd|secret|token|apikey|api_key)
                            masked+=("${key}=***")
                            continue
                            ;;
                    esac
                fi
                masked+=("$tok")
            done
        fi
        if (( ${#masked[@]} > 0 )); then
            local IFS=' '
            clean="${masked[*]}"
        else
            clean=""
        fi
    fi
    _UI_OPTIONS_OUT="$clean"
    return 0
}

render_help_view() {
    ui_refresh_colors
    local count=${#TARGET_IDS[@]}
    local max_t="${MAX_TARGETS:-64}"
    printf '%bINSTALLED OS AND KERNELS (%d/%d)%b\n' "$C_BOLD" "$count" "$max_t" "$C_RESET"
    if (( count == 0 )); then
        printf '  %bNo bootable operating systems or kernels detected.%b\n' "$C_DIM" "$C_RESET"
    else
        local i=0 disp_id="" badge=""
        for (( i = 0; i < count; i++ )); do
            ui_format_target_title_into "$i"
            ui_format_backend_into "${TARGET_BACKENDS[$i]:-}" "short"
            disp_id="$(ui_format_display_id "${TARGET_IDS[$i]:-}")"
            badge=""
            if ui_is_target_current "$i"; then
                badge+=" ${C_GREEN}[CURRENT]${C_RESET}"
            fi
            if [[ "${TARGET_DEFAULT[$i]:-0}" == "1" ]]; then
                badge+=" ${C_CYAN}[DEFAULT]${C_RESET}"
            fi
            if [[ "${TARGET_ACTIVE[$i]:-1}" != "1" ]]; then
                badge+=" ${C_YELLOW}[INACTIVE]${C_RESET}"
            fi
            printf '  %s%b %b(%s | %s)%b\n' \
                "$_UI_TITLE_OUT" \
                "$badge" \
                "$C_DIM" \
                "$disp_id" \
                "$_UI_BACKEND_OUT" \
                "$C_RESET"
        done
    fi
    printf '\n%bCOMMANDS%b\n' "$C_BOLD" "$C_RESET"
    printf '  boot <OS_NAME>         Reboot once into the selected OS or kernel\n'
    printf '  boot -f <OS_NAME>      Close open apps immediately and force reboot\n'
    printf '  boot -t <OS_NAME>      Verify boot image, partition, and sudo permissions\n'
    printf '  boot -s                Split merged Windows BCD entries into isolated entries\n'
    printf '  boot -l                Show detailed boot target table and paths\n'
    printf '  boot -h                Show installed targets and available commands\n'
}

render_target_list() {
    ui_refresh_colors
    local count=${#TARGET_IDS[@]}
    local max_t="${MAX_TARGETS:-64}"
    printf '%bDETECTED BOOT TARGETS (%d/%d)%b\n' "$C_BOLD" "$count" "$max_t" "$C_RESET"
    if (( count == 0 )); then
        printf '\n  %bNo bootable operating systems or kernels detected.%b\n' "$C_DIM" "$C_RESET"
        return 0
    fi
    local i=0 num=0 disp_id="" label="" loader="" pu="" dev_extra=""
    for (( i = 0; i < count; i++ )); do
        num=$(( i + 1 ))
        ui_format_target_title_into "$i"
        ui_format_backend_into "${TARGET_BACKENDS[$i]:-}" "long"
        disp_id="$(ui_format_display_id "${TARGET_IDS[$i]:-}")"
        ui_sanitize_into "${TARGET_LABELS[$i]:-}"
        label="$_UI_SANITIZED_OUT"
        ui_sanitize_into "${TARGET_LOADERS[$i]:-}"
        loader="$_UI_SANITIZED_OUT"
        pu="${TARGET_PARTUUIDS[$i]:-}"
        printf '\n  %b[%d]%b %b%s%b ' "$C_CYAN" "$num" "$C_RESET" "$C_BOLD" "$_UI_TITLE_OUT" "$C_RESET"
        if [[ "${TARGET_ACTIVE[$i]:-1}" == "1" ]]; then
            printf ' %b[ACTIVE]%b' "$C_GREEN" "$C_RESET"
        else
            printf ' %b[INACTIVE]%b' "$C_YELLOW" "$C_RESET"
        fi
        if [[ "${TARGET_DEFAULT[$i]:-0}" == "1" ]]; then
            printf ' %b[DEFAULT]%b' "$C_CYAN" "$C_RESET"
        fi
        if ui_is_target_current "$i"; then
            printf ' %b[CURRENT]%b' "$C_BLUE" "$C_RESET"
        fi
        printf '\n'
        if [[ -n "$label" && "$label" != "$_UI_TITLE_OUT" ]]; then
            printf '      Entry   : %s (%s) - %s\n' "$disp_id" "$_UI_BACKEND_OUT" "$label"
        else
            printf '      Entry   : %s (%s)\n' "$disp_id" "$_UI_BACKEND_OUT"
        fi
        if [[ -n "$loader" ]]; then
            printf '      Loader  : %s\n' "$loader"
        fi
        if [[ -n "$pu" ]]; then
            if ui_resolve_partuuid_fstype_into "$i"; then
                printf '      Device  : PARTUUID=%s (%s)\n' "${pu,,}" "$_UI_FSTYPE_OUT"
            else
                printf '      Device  : PARTUUID=%s\n' "${pu,,}"
            fi
        elif ui_extra_get_into "$i" "device" && [[ -n "$_UI_EXTRA_OUT" ]]; then
            dev_extra="$_UI_EXTRA_OUT"
            if ui_resolve_partuuid_fstype_into "$i"; then
                printf '      Device  : %s (%s)\n' "$dev_extra" "$_UI_FSTYPE_OUT"
            else
                printf '      Device  : %s\n' "$dev_extra"
            fi
        fi
        if ui_format_options_into "$i"; then
            printf '      Options : %s\n' "$_UI_OPTIONS_OUT"
        fi
        if ui_extra_get_into "$i" "bcd_guid" && [[ -n "$_UI_EXTRA_OUT" ]]; then
            printf '      BCD ID  : %s\n' "$_UI_EXTRA_OUT"
        fi
    done
}

render_verification_result() {
    local idx="$1"
    local has_initrd="${2:-0}"
    ui_refresh_colors
    ui_format_target_title_into "$idx"
    local title="$_UI_TITLE_OUT"
    ui_sanitize_into "${TARGET_LABELS[$idx]:-}"
    local label="$_UI_SANITIZED_OUT"
    local subject=""
    if [[ -n "$label" && "$label" != "$title" ]]; then
        subject="'${label}' (${title})"
    else
        subject="'${title}'"
    fi
    if [[ "$has_initrd" == "1" ]]; then
        printf '%bSuccess:%b %s passed UEFI, NVRAM, PARTUUID, boot image, initramfs, and privilege checks.\n' \
            "$C_GREEN" "$C_RESET" "$subject"
    else
        printf '%bSuccess:%b %s passed UEFI, NVRAM, PARTUUID, boot image, and privilege checks.\n' \
            "$C_GREEN" "$C_RESET" "$subject"
    fi
}

render_ambiguity_error() {
    local query="$1"
    shift
    ui_refresh_colors
    ui_sanitize_into "$query"
    local clean_q="$_UI_SANITIZED_OUT"
    local list_str="" idx="" disp_id="" item=""
    for idx in "$@"; do
        [[ "$idx" =~ ^[0-9]+$ ]] || continue
        (( idx >= 0 && idx < ${#TARGET_IDS[@]} )) || continue
        ui_format_target_title_into "$idx"
        disp_id="$(ui_format_display_id "${TARGET_IDS[$idx]:-}")"
        item="${_UI_TITLE_OUT} (${disp_id})"
        if [[ -z "$list_str" ]]; then
            list_str="$item"
        else
            list_str+=", ${item}"
        fi
    done
    printf '%bFailed:%b More than one entry matches '\''%s'\'': %s. Specify the full name, kernel version, or boot entry ID.\n' \
        "$C_RED" "$C_RESET" "$clean_q" "$list_str" >&2
}

render_already_running() {
    local idx="$1"
    ui_refresh_colors
    ui_sanitize_into "${TARGET_NAMES[$idx]:-${TARGET_LABELS[$idx]:-Unknown}}"
    local name="$_UI_SANITIZED_OUT"
    ui_sanitize_into "${TARGET_VERSIONS[$idx]:-${TARGET_RAW_VERSIONS[$idx]:-}}"
    local ver="$_UI_SANITIZED_OUT"
    if [[ -n "$ver" && "${name,,}" != *"${ver,,}"* ]]; then
        printf 'You are already running %s (%s).\n' "$name" "$ver"
    else
        printf 'You are already running %s.\n' "$name"
    fi
}

prompt_boot_confirmation() {
    local idx="$1"
    local force_mode="${2:-0}"
    ui_refresh_colors
    ui_sanitize_into "${TARGET_NAMES[$idx]:-${TARGET_LABELS[$idx]:-Unknown}}"
    local name="$_UI_SANITIZED_OUT"
    ui_sanitize_into "${TARGET_VERSIONS[$idx]:-${TARGET_RAW_VERSIONS[$idx]:-}}"
    local ver="$_UI_SANITIZED_OUT"
    local disp_id=""
    disp_id="$(ui_format_display_id "${TARGET_IDS[$idx]:-}")"
    if [[ "${BOOT_ASSUME_YES:-0}" == "1" ]]; then
        return 0
    fi
    if [[ ! -t 0 ]]; then
        print_failed "Interactive confirmation requires a terminal."
        return 1
    fi
    local target_desc="$name"
    if [[ -n "$ver" && "${name,,}" != *"${ver,,}"* ]]; then
        target_desc="${name} (${ver})"
    fi
    if [[ "$force_mode" == "1" ]]; then
        printf '%bForce close desktop applications and boot into %s [%s]? (y/n): %b' \
            "$C_YELLOW" "$target_desc" "$disp_id" "$C_RESET"
    else
        printf 'Boot into %s [%s]? (y/n): ' "$target_desc" "$disp_id"
    fi
    local ans=""
    if ! IFS= read -r ans; then
        printf '\n'
        return 1
    fi
    ans="${ans#"${ans%%[![:space:]]*}"}"
    ans="${ans%"${ans##*[![:space:]]}"}"
    case "${ans,,}" in
        y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

prompt_interactive_target() {
    _UI_SELECTED_INDEX=-1
    local count=${#TARGET_IDS[@]}
    if (( count == 0 )); then
        print_failed "No bootable operating systems or kernels detected."
        return 1
    fi
    if [[ ! -t 0 || ! -t 1 ]]; then
        print_failed "Interactive target selection requires a terminal."
        return 1
    fi
    render_help_view
    printf '\nSelect a boot target [1-%d] or '\''q'\'' to cancel: ' "$count"
    local choice=""
    if ! IFS= read -r choice; then
        printf '\n'
        return 1
    fi
    choice="${choice#"${choice%%[![:space:]]*}"}"
    choice="${choice%"${choice##*[![:space:]]}"}"
    case "${choice,,}" in
        ""|q|quit|exit) return 1 ;;
    esac
    if [[ "$choice" =~ ^[0-9]+$ ]]; then
        local stripped="${choice#"${choice%%[!0]*}"}"
        if [[ -n "$stripped" && ${#stripped} -le 4 ]]; then
            local num=$((10#$stripped))
            if (( num >= 1 && num <= count )); then
                _UI_SELECTED_INDEX=$(( num - 1 ))
                return 0
            fi
        fi
    fi
    print_failed "Invalid target selection: ${choice}"
    return 1
}

render_completions() {
    local count=${#TARGET_IDS[@]}
    (( count > 0 )) || return 0
    local -A seen=()
    local -A name_counts=()
    local -A alias_counts=()
    local i=0 name_lc="" fam_lc="" flav_lc=""
    for (( i = 0; i < count; i++ )); do
        ui_sanitize_into "${TARGET_NAMES[$i]:-}"
        name_lc="${_UI_SANITIZED_OUT,,}"
        if [[ -n "$name_lc" ]]; then
            name_counts["$name_lc"]=$(( ${name_counts[$name_lc]:-0} + 1 ))
        fi
        fam_lc="${TARGET_FAMILIES[$i]:-}"
        fam_lc="${fam_lc,,}"
        flav_lc="${TARGET_FLAVORS[$i]:-}"
        flav_lc="${flav_lc,,}"
        if [[ -n "$flav_lc" && "$flav_lc" != "standard" && "$flav_lc" != "desktop" ]]; then
            alias_counts["$flav_lc"]=$(( ${alias_counts[$flav_lc]:-0} + 1 ))
        fi
        if [[ "$fam_lc" == "windows" ]]; then
            if [[ "$name_lc" == *"windows 11"* ]]; then
                alias_counts["win11"]=$(( ${alias_counts["win11"]:-0} + 1 ))
            elif [[ "$name_lc" == *"windows 10"* ]]; then
                alias_counts["win10"]=$(( ${alias_counts["win10"]:-0} + 1 ))
            fi
        fi
    done
    local cand="" tid="" ver=""
    for (( i = 0; i < count; i++ )); do
        ui_sanitize_into "${TARGET_NAMES[$i]:-}"
        cand="$_UI_SANITIZED_OUT"
        if [[ -n "$cand" && -z "${seen[$cand]+x}" ]]; then
            seen["$cand"]=1
            printf '%s\n' "$cand"
        fi
        ui_format_target_title_into "$i"
        cand="$_UI_TITLE_OUT"
        if [[ -n "$cand" && -z "${seen[$cand]+x}" ]]; then
            seen["$cand"]=1
            printf '%s\n' "$cand"
        fi
        name_lc="${TARGET_NAMES[$i]:-}"
        name_lc="${name_lc,,}"
        if [[ -n "$name_lc" && ${name_counts[$name_lc]:-0} -gt 1 ]]; then
            ui_sanitize_into "${TARGET_VERSIONS[$i]:-${TARGET_RAW_VERSIONS[$i]:-}}"
            ver="$_UI_SANITIZED_OUT"
            if [[ -n "$ver" ]]; then
                cand="${TARGET_NAMES[$i]:-} ${ver}"
                ui_sanitize_into "$cand"
                cand="$_UI_SANITIZED_OUT"
                if [[ -n "$cand" && -z "${seen[$cand]+x}" ]]; then
                    seen["$cand"]=1
                    printf '%s\n' "$cand"
                fi
            fi
        fi
        flav_lc="${TARGET_FLAVORS[$i]:-}"
        flav_lc="${flav_lc,,}"
        if [[ -n "$flav_lc" && ${alias_counts[$flav_lc]:-0} -eq 1 && -z "${seen[$flav_lc]+x}" ]]; then
            seen["$flav_lc"]=1
            printf '%s\n' "$flav_lc"
        fi
        fam_lc="${TARGET_FAMILIES[$i]:-}"
        if [[ "${fam_lc,,}" == "windows" ]]; then
            if [[ "$name_lc" == *"windows 11"* && ${alias_counts["win11"]:-0} -eq 1 && -z "${seen["win11"]+x}" ]]; then
                seen["win11"]=1
                printf 'win11\n'
            elif [[ "$name_lc" == *"windows 10"* && ${alias_counts["win10"]:-0} -eq 1 && -z "${seen["win10"]+x}" ]]; then
                seen["win10"]=1
                printf 'win10\n'
            fi
        fi
        ui_sanitize_into "${TARGET_IDS[$i]:-}"
        tid="$_UI_SANITIZED_OUT"
        if [[ -n "$tid" && -z "${seen[$tid]+x}" ]]; then
            seen["$tid"]=1
            printf '%s\n' "$tid"
        fi
        if [[ "$tid" =~ ^[0-9a-fA-F]{4}$ ]]; then
            cand="Boot${tid^^}"
            if [[ -z "${seen[$cand]+x}" ]]; then
                seen["$cand"]=1
                printf '%s\n' "$cand"
            fi
        fi
    done
    for (( i = 1; i <= count; i++ )); do
        printf '%d\n' "$i"
    done
}

render_targets_json() {
    local count=${#TARGET_IDS[@]}
    local max_t="${MAX_TARGETS:-64}"
    printf '{\n  "max_targets": %d,\n  "count": %d,\n  "targets": [' "$max_t" "$count"
    local i=0 is_cur="false" is_act="false" is_def="false"
    local j_backend="" j_id="" j_label="" j_loader="" j_pu="" j_opts=""
    local j_fam="" j_flav="" j_name="" j_ver="" j_rver="" j_dist="" j_extra="" j_title=""
    for (( i = 0; i < count; i++ )); do
        (( i > 0 )) && printf ','
        printf '\n    {\n'
        [[ "${TARGET_ACTIVE[$i]:-1}" == "1" ]] && is_act="true" || is_act="false"
        [[ "${TARGET_DEFAULT[$i]:-0}" == "1" ]] && is_def="true" || is_def="false"
        if ui_is_target_current "$i"; then
            is_cur="true"
        else
            is_cur="false"
        fi
        ui_format_target_title_into "$i"
        ui_json_escape_into "$_UI_TITLE_OUT"; j_title="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_BACKENDS[$i]:-}"; j_backend="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_IDS[$i]:-}"; j_id="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_LABELS[$i]:-}"; j_label="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_LOADERS[$i]:-}"; j_loader="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_PARTUUIDS[$i]:-}"; j_pu="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_OPTIONS[$i]:-}"; j_opts="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_FAMILIES[$i]:-}"; j_fam="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_FLAVORS[$i]:-}"; j_flav="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_NAMES[$i]:-}"; j_name="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_VERSIONS[$i]:-}"; j_ver="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_RAW_VERSIONS[$i]:-}"; j_rver="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_DISTROS[$i]:-}"; j_dist="$_UI_JSON_OUT"
        ui_json_escape_into "${TARGET_EXTRA[$i]:-}"; j_extra="$_UI_JSON_OUT"
        printf '      "index": %d,\n' $(( i + 1 ))
        printf '      "backend": "%s",\n' "$j_backend"
        printf '      "id": "%s",\n' "$j_id"
        printf '      "active": %s,\n' "$is_act"
        printf '      "default": %s,\n' "$is_def"
        printf '      "current": %s,\n' "$is_cur"
        printf '      "display_title": "%s",\n' "$j_title"
        printf '      "label": "%s",\n' "$j_label"
        printf '      "loader": "%s",\n' "$j_loader"
        printf '      "partuuid": "%s",\n' "$j_pu"
        printf '      "options": "%s",\n' "$j_opts"
        printf '      "family": "%s",\n' "$j_fam"
        printf '      "flavor": "%s",\n' "$j_flav"
        printf '      "name": "%s",\n' "$j_name"
        printf '      "version": "%s",\n' "$j_ver"
        printf '      "raw_version": "%s",\n' "$j_rver"
        printf '      "distro": "%s",\n' "$j_dist"
        printf '      "extra": "%s"\n' "$j_extra"
        printf '    }'
    done
    if (( count > 0 )); then
        printf '\n  ]\n}\n'
    else
        printf ']\n}\n'
    fi
}
