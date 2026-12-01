#!/usr/bin/env bash

if [[ -n "${_LIB_BOOT_ACTIONS_SH_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3) )); then
    printf '%s\n' "Failed: boot_actions.sh requires Bash 4.3 or newer." >&2
    return 1 2>/dev/null || exit 1
fi

readonly _LIB_BOOT_ACTIONS_SH_LOADED=1

BOOT_ACTIONS_LIB_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || BOOT_ACTIONS_LIB_DIR="."

if [[ -z "${__MULTIBOOT_CORE_LOADED:-}" && -r "${BOOT_ACTIONS_LIB_DIR}/core.sh" ]]; then
    source "${BOOT_ACTIONS_LIB_DIR}/core.sh"
fi

if [[ -z "${_MULTIBOOT_SCANNERS_LOADED:-}" && -r "${BOOT_ACTIONS_LIB_DIR}/scanners.sh" ]]; then
    source "${BOOT_ACTIONS_LIB_DIR}/scanners.sh"
fi

if [[ -z "${_LIB_UI_RENDER_SH_LOADED:-}" && -r "${BOOT_ACTIONS_LIB_DIR}/ui_render.sh" ]]; then
    source "${BOOT_ACTIONS_LIB_DIR}/ui_render.sh"
fi

if [[ -z "${_LIB_WINDOWS_DETECT_SH_LOADED:-}" && -r "${BOOT_ACTIONS_LIB_DIR}/windows_detect.sh" ]]; then
    source "${BOOT_ACTIONS_LIB_DIR}/windows_detect.sh"
fi

_act_ensure_array() {
    local name="$1"
    local decl=""
    decl="$(declare -p "$name" 2>/dev/null || true)"
    if [[ ! "$decl" =~ ^declare\ -[[:alpha:]]*a ]]; then
        unset "$name" 2>/dev/null || true
        declare -ga "$name=()"
    fi
}

for _act_arr in \
    TARGET_BACKENDS TARGET_IDS TARGET_ACTIVE TARGET_DEFAULT TARGET_LABELS \
    TARGET_LOADERS TARGET_PARTUUIDS TARGET_OPTIONS TARGET_FAMILIES \
    TARGET_FLAVORS TARGET_NAMES TARGET_VERSIONS TARGET_RAW_VERSIONS \
    TARGET_DISTROS TARGET_EXTRA; do
    _act_ensure_array "$_act_arr"
done
unset _act_arr

if ! declare -F print_success >/dev/null 2>&1; then
    print_success() { printf 'Success: %s\n' "${1:-Operation completed.}"; }
fi
if ! declare -F print_failed >/dev/null 2>&1; then
    print_failed() { printf 'Failed: %s\n' "${1:-Operation failed.}" >&2; }
fi
if ! declare -F print_warning >/dev/null 2>&1; then
    print_warning() { printf 'Warning: %s\n' "${1:-Warning.}" >&2; }
fi
if ! declare -F print_info >/dev/null 2>&1; then
    print_info() { printf 'Info: %s\n' "${1:-}"; }
fi

declare -g _ACTION_RESOLVED_INDEX=-1
declare -g _ACTION_MOUNT_OUT=""
declare -g _ACTION_HEX_OUT=""

action_run_priv() {
    if (( EUID == 0 )); then
        "$@"
        return $?
    fi
    if declare -F run_privileged >/dev/null 2>&1; then
        run_privileged "$@"
        return $?
    fi
    if command -v sudo >/dev/null 2>&1; then
        sudo -- "$@"
        return $?
    fi
    print_failed "Root privileges or sudo are required for this operation."
    return 1
}

action_check_privileges() {
    if (( EUID == 0 )); then
        return 0
    fi
    if ! command -v sudo >/dev/null 2>&1; then
        print_failed "sudo is not installed and current user is not root."
        return 1
    fi
    if sudo -n true >/dev/null 2>&1; then
        return 0
    fi
    if [[ -t 0 ]]; then
        if sudo -v; then
            return 0
        fi
        print_failed "sudo authentication failed."
        return 1
    fi
    print_failed "sudo authentication requires an interactive terminal."
    return 1
}

action_normalize_hex_id() {
    local raw="${1:-}"
    _ACTION_HEX_OUT=""
    raw="${raw#[Bb][Oo][Oo][Tt]}"
    if [[ "$raw" =~ ^[0-9a-fA-F]{4}$ ]]; then
        _ACTION_HEX_OUT="${raw^^}"
        return 0
    fi
    return 1
}

action_resolve_partuuid_mount_into() {
    local idx="$1"
    _ACTION_MOUNT_OUT=""
    if declare -F ui_extra_get_into >/dev/null 2>&1; then
        if ui_extra_get_into "$idx" "mountpoint" && [[ -n "$_UI_EXTRA_OUT" && -d "$_UI_EXTRA_OUT" ]]; then
            _ACTION_MOUNT_OUT="$_UI_EXTRA_OUT"
            return 0
        fi
    fi
    local pu="${TARGET_PARTUUIDS[$idx]:-}"
    [[ -n "$pu" ]] || return 1
    local pu_lc="${pu,,}"
    local mnt=""
    if command -v findmnt >/dev/null 2>&1; then
        mnt="$(findmnt -lnf -o TARGET -S "PARTUUID=${pu_lc}" 2>/dev/null | head -n 1 || true)"
        if [[ -z "$mnt" ]]; then
            mnt="$(findmnt -lnf -o TARGET -S "PARTUUID=${pu^^}" 2>/dev/null | head -n 1 || true)"
        fi
    fi
    if [[ -n "$mnt" && -d "$mnt" ]]; then
        _ACTION_MOUNT_OUT="$mnt"
        return 0
    fi
    local cand="" dev_target=""
    if [[ -b "/dev/disk/by-partuuid/${pu_lc}" ]]; then
        dev_target="$(readlink -f -- "/dev/disk/by-partuuid/${pu_lc}" 2>/dev/null || true)"
    elif [[ -b "/dev/disk/by-partuuid/${pu^^}" ]]; then
        dev_target="$(readlink -f -- "/dev/disk/by-partuuid/${pu^^}" 2>/dev/null || true)"
    fi
    if [[ -n "$dev_target" && -r /proc/mounts ]]; then
        local m_dev="" m_dir="" m_rest="" bs='\'
        while read -r m_dev m_dir m_rest; do
            if [[ "$m_dev" == "$dev_target" ]]; then
                cand="${m_dir//\\040/ }"
                cand="${cand//\\011/$'\t'}"
                cand="${cand//\\134/"$bs"}"
                if [[ -d "$cand" ]]; then
                    _ACTION_MOUNT_OUT="$cand"
                    return 0
                fi
            fi
        done < /proc/mounts
    fi
    return 1
}

_act_resolve_manager_hex_into() {
    local -n _act_out="$1"
    local idx="$2"
    local backend="$3"
    _act_out=""
    local cand=""
    if declare -F ui_extra_get_into >/dev/null 2>&1; then
        if ui_extra_get_into "$idx" "efi_id" && [[ -n "$_UI_EXTRA_OUT" ]]; then
            cand="$_UI_EXTRA_OUT"
        elif ui_extra_get_into "$idx" "uefi_id" && [[ -n "$_UI_EXTRA_OUT" ]]; then
            cand="$_UI_EXTRA_OUT"
        elif ui_extra_get_into "$idx" "nvram" && [[ -n "$_UI_EXTRA_OUT" ]]; then
            cand="$_UI_EXTRA_OUT"
        fi
    fi
    if [[ -z "$cand" && ( "$backend" == "opencore" || "$backend" == "bcd" ) ]]; then
        local tid="${TARGET_IDS[$idx]:-}"
        if [[ "$tid" == *:* ]]; then
            cand="${tid%%:*}"
        else
            cand="$tid"
        fi
    elif [[ -z "$cand" && ( "$backend" == "uefi" || "$backend" == "efi" || "$backend" == "clover" || "$backend" == "unix" ) ]]; then
        cand="${TARGET_IDS[$idx]:-}"
    fi
    if [[ -n "$cand" ]] && action_normalize_hex_id "$cand"; then
        _act_out="$_ACTION_HEX_OUT"
        return 0
    fi
    case "$backend" in
        refind) cand="${REFIND_MANAGER_ID:-}" ;;
        limine) cand="${LIMINE_MANAGER_ID:-}" ;;
        grub) cand="${GRUB_MANAGER_ID:-}" ;;
        sdboot) cand="${SDBOOT_MANAGER_ID:-}" ;;
        *) cand="" ;;
    esac
    if [[ -n "$cand" ]] && action_normalize_hex_id "$cand"; then
        _act_out="$_ACTION_HEX_OUT"
        return 0
    fi
    return 1
}

_act_read_efibootmgr_v() {
    local efi_cmd="${EFI_BIN:-}"
    if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
        efi_cmd="$(command -v efibootmgr 2>/dev/null || true)"
    fi
    [[ -n "$efi_cmd" && -x "$efi_cmd" ]] || return 1
    local out=""
    out="$("$efi_cmd" -v 2>/dev/null || true)"
    if [[ -z "$out" && EUID -ne 0 ]] && declare -F run_priv_noninteractive >/dev/null 2>&1; then
        out="$(run_priv_noninteractive "$efi_cmd" -v 2>/dev/null || true)"
    fi
    printf '%s' "$out"
}

_act_get_efiboot_order() {
    local raw="${1:-}"
    local line=""
    local re_ord='^BootOrder:[[:space:]]*([0-9A-Fa-f,]+)'
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" =~ $re_ord ]]; then
            printf '%s' "${BASH_REMATCH[1]^^}"
            return 0
        fi
    done <<< "$raw"
    return 1
}

_act_find_efi_entry_by_loader() {
    local raw="${1:-}"
    local esp_pu="${2,,}"
    local loader_rel="${3:-}"
    [[ -n "$raw" && -n "$loader_rel" ]] || return 1
    local loader_win="${loader_rel//\//\\}"
    [[ "$loader_win" == \\* ]] || loader_win="\\${loader_win}"
    local loader_win_lc="${loader_win,,}"
    local loader_slash_lc="${loader_win_lc//\\//}"
    local line="" line_lc=""
    local re_boot='^boot([0-9a-f]{4})'
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        line_lc="${line,,}"
        [[ "$line_lc" =~ $re_boot ]] || continue
        local found_id="${BASH_REMATCH[1]^^}"
        if [[ -n "$esp_pu" && "$line_lc" != *"$esp_pu"* ]]; then
            continue
        fi
        if [[ "$line_lc" == *"file(${loader_win_lc})"* || "$line_lc" == *"file(${loader_slash_lc})"* ]]; then
            printf '%s' "$found_id"
            return 0
        fi
    done <<< "$raw"
    return 1
}

_act_check_esp_file_state() {
    local idx="$1"
    local pu="$2"
    local mnt="$3"
    local part_dev="$4"
    local rel="$5"
    local backend="$6"
    local norm_rel="${rel//\\//}"
    norm_rel="${norm_rel#/}"
    [[ -n "$norm_rel" ]] || return 0
    if [[ -n "$mnt" ]]; then
        local full_path="${mnt%/}/${norm_rel}"
        local resolved_path=""
        if [[ -e "$full_path" ]]; then
            [[ -s "$full_path" ]] && return 0
            return 2
        fi
        if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
            resolve_case_insensitive_file_into resolved_path "$mnt" "$norm_rel" || true
            if [[ -n "$resolved_path" ]]; then
                [[ -s "$resolved_path" ]] && return 0
                return 2
            fi
        fi
        if [[ "$backend" == "grub" && "$mnt" == "/" && -e "/boot/${norm_rel}" ]]; then
            [[ -s "/boot/${norm_rel}" ]] && return 0
            return 2
        fi
        if [[ ! -r "$mnt" || ! -x "$mnt" ]]; then
            if [[ -n "$pu" ]] && declare -F run_efi_reader >/dev/null 2>&1; then
                run_efi_reader exists "$pu" "$norm_rel" >/dev/null 2>&1 && return 0
            fi
            if (( EUID != 0 )) && command -v sudo >/dev/null 2>&1; then
                if sudo -n test -e "$full_path" 2>/dev/null; then
                    sudo -n test -s "$full_path" 2>/dev/null && return 0
                    return 2
                fi
                if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                    return 3
                fi
                if action_check_privileges >/dev/null 2>&1; then
                    if action_run_priv test -e "$full_path" 2>/dev/null; then
                        action_run_priv test -s "$full_path" 2>/dev/null && return 0
                        return 2
                    fi
                fi
            fi
        fi
        return 1
    fi
    if [[ -n "$pu" ]] && declare -F run_efi_reader >/dev/null 2>&1; then
        run_efi_reader exists "$pu" "$norm_rel" >/dev/null 2>&1 && return 0
    fi
    if [[ -n "$part_dev" ]] && command -v mdir >/dev/null 2>&1; then
        local fs_type=""
        if declare -F ui_resolve_partuuid_fstype_into >/dev/null 2>&1 && ui_resolve_partuuid_fstype_into "$idx"; then
            fs_type="$_UI_FSTYPE_OUT"
        fi
        if [[ "$fs_type" == "vfat" || "$fs_type" == "fat32" || "$fs_type" == "fat16" || "$fs_type" == "fat" || "$fs_type" == "msdos" ]]; then
            if [[ -r "$part_dev" ]]; then
                MTOOLS_SKIP_CHECK=1 mdir -i "$part_dev" "::/${norm_rel}" >/dev/null 2>&1 && return 0
                return 1
            fi
            if (( EUID != 0 )) && command -v sudo >/dev/null 2>&1; then
                if sudo -n true >/dev/null 2>&1; then
                    sudo -n env MTOOLS_SKIP_CHECK=1 mdir -i "$part_dev" "::/${norm_rel}" >/dev/null 2>&1 && return 0
                    return 1
                fi
                if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                    return 3
                fi
                if action_check_privileges >/dev/null 2>&1; then
                    action_run_priv env MTOOLS_SKIP_CHECK=1 mdir -i "$part_dev" "::/${norm_rel}" >/dev/null 2>&1 && return 0
                    return 1
                fi
            fi
        fi
    fi
    return 0
}

action_verify_target() {
    local idx="$1"
    local quiet="${2:-0}"
    local count=${#TARGET_IDS[@]}
    if [[ ! "$idx" =~ ^[0-9]+$ ]] || (( idx < 0 || idx >= count )); then
        print_failed "Invalid boot target index: ${idx}"
        return 1
    fi
    local backend="${TARGET_BACKENDS[$idx]:-}"
    backend="${backend,,}"
    local tid="${TARGET_IDS[$idx]:-}"
    local active="${TARGET_ACTIVE[$idx]:-1}"
    local loader="${TARGET_LOADERS[$idx]:-}"
    local pu="${TARGET_PARTUUIDS[$idx]:-}"
    local opts="${TARGET_OPTIONS[$idx]:-}"
    local family="${TARGET_FAMILIES[$idx]:-}"
    family="${family,,}"
    if [[ ! -d /sys/firmware/efi && "${BOOT_DRY_RUN:-0}" != "1" ]]; then
        print_failed "UEFI runtime variables are unavailable (/sys/firmware/efi not found)."
        return 1
    fi
    if [[ "$active" == "0" ]]; then
        print_warning "Boot target '${TARGET_NAMES[$idx]:-$tid}' is marked inactive in firmware."
    fi
    local eff_hex=""
    case "$backend" in
        uefi|efi)
            if ! action_normalize_hex_id "$tid" && ! _act_resolve_manager_hex_into eff_hex "$idx" "$backend"; then
                print_failed "Invalid UEFI boot entry ID '${tid}' for target '${TARGET_NAMES[$idx]:-Unknown}'."
                return 1
            fi
            if ! command -v efibootmgr >/dev/null 2>&1; then
                print_failed "efibootmgr is required to configure UEFI BootNext."
                return 1
            fi
            ;;
        clover|unix)
            if ! _act_resolve_manager_hex_into eff_hex "$idx" "$backend"; then
                print_failed "No UEFI NVRAM boot entry ID found for ${backend} target '${TARGET_NAMES[$idx]:-$tid}'."
                return 1
            fi
            if ! command -v efibootmgr >/dev/null 2>&1; then
                print_failed "efibootmgr is required to configure UEFI BootNext."
                return 1
            fi
            ;;
        opencore|refind|limine)
            if ! _act_resolve_manager_hex_into eff_hex "$idx" "$backend"; then
                print_failed "No UEFI NVRAM boot entry ID found for ${backend} target '${TARGET_NAMES[$idx]:-$tid}'."
                return 1
            fi
            if ! command -v efibootmgr >/dev/null 2>&1; then
                print_failed "efibootmgr is required to configure UEFI BootNext."
                return 1
            fi
            ;;
        bcd)
            if ! _act_resolve_manager_hex_into eff_hex "$idx" "bcd"; then
                print_failed "Invalid Windows UEFI boot entry ID '${tid}'."
                return 1
            fi
            if ! command -v efibootmgr >/dev/null 2>&1; then
                print_failed "efibootmgr is required to configure Windows BootNext."
                return 1
            fi
            ;;
        sdboot)
            if ! command -v bootctl >/dev/null 2>&1 && [[ ! -d /sys/firmware/efi/efivars ]]; then
                print_failed "bootctl or writable EFI variables are required for systemd-boot."
                return 1
            fi
            ;;
        grub)
            if ! command -v grub-reboot >/dev/null 2>&1 && ! command -v grub2-reboot >/dev/null 2>&1; then
                print_failed "grub-reboot is required to set a one-shot GRUB target."
                return 1
            fi
            ;;
        *)
            print_failed "Unsupported boot backend '${backend}' for target '${TARGET_NAMES[$idx]:-$tid}'."
            return 1
            ;;
    esac
    local part_dev=""
    if [[ -n "$pu" ]]; then
        local pu_lc="${pu,,}"
        if declare -F get_partuuid_device_into >/dev/null 2>&1; then
            get_partuuid_device_into part_dev "$pu_lc" || true
        fi
        if [[ -z "$part_dev" ]]; then
            if [[ -b "/dev/disk/by-partuuid/${pu_lc}" ]]; then
                part_dev="/dev/disk/by-partuuid/${pu_lc}"
            elif [[ -b "/dev/disk/by-partuuid/${pu^^}" ]]; then
                part_dev="/dev/disk/by-partuuid/${pu^^}"
            fi
        fi
        if [[ -z "$part_dev" || ! -b "$part_dev" ]]; then
            print_failed "Target partition PARTUUID=${pu_lc} was not found on this system."
            return 1
        fi
    fi
    local has_initrd=0 perm_skip=0 rc_chk=0
    local mnt=""
    if action_resolve_partuuid_mount_into "$idx"; then
        mnt="$_ACTION_MOUNT_OUT"
    fi
    if [[ -n "$loader" ]]; then
        local norm_loader="${loader//\\//}"
        norm_loader="${norm_loader#/}"
        _act_check_esp_file_state "$idx" "$pu" "$mnt" "$part_dev" "$norm_loader" "$backend" || rc_chk=$?
        case "$rc_chk" in
            0) ;;
            2)
                print_failed "Boot image '${loader}' is empty."
                return 1
                ;;
            3)
                perm_skip=1
                print_warning "ESP requires root privileges to inspect '${loader}' (skipped in dry-run)."
                ;;
            *)
                print_failed "Boot image '${loader}' was not found on target partition."
                return 1
                ;;
        esac
    fi
    if [[ "$family" == "linux" ]]; then
        local -a initrd_list=()
        local -a opt_tokens=()
        local -a extra_initrds=()
        local tok="" raw_initrd=""
        if [[ -n "$opts" ]]; then
            read -r -a opt_tokens <<< "$opts"
            if (( ${#opt_tokens[@]} > 0 )); then
                for tok in "${opt_tokens[@]}"; do
                    case "${tok,,}" in
                        initrd=*)
                            raw_initrd="${tok#*=}"
                            raw_initrd="${raw_initrd//\\//}"
                            raw_initrd="${raw_initrd#/}"
                            [[ -n "$raw_initrd" ]] && initrd_list+=("$raw_initrd")
                            ;;
                    esac
                done
            fi
        fi
        if (( ${#initrd_list[@]} == 0 )) && declare -F ui_extra_get_into >/dev/null 2>&1; then
            if ui_extra_get_into "$idx" "initrd" && [[ -n "$_UI_EXTRA_OUT" ]]; then
                IFS=',' read -r -a extra_initrds <<< "$_UI_EXTRA_OUT"
                if (( ${#extra_initrds[@]} > 0 )); then
                    for raw_initrd in "${extra_initrds[@]}"; do
                        raw_initrd="${raw_initrd//\\//}"
                        raw_initrd="${raw_initrd#/}"
                        [[ -n "$raw_initrd" ]] && initrd_list+=("$raw_initrd")
                    done
                fi
            fi
        fi
        if (( ${#initrd_list[@]} > 0 )); then
            has_initrd=1
            local ird_rel=""
            for ird_rel in "${initrd_list[@]}"; do
                rc_chk=0
                _act_check_esp_file_state "$idx" "$pu" "$mnt" "$part_dev" "$ird_rel" "$backend" || rc_chk=$?
                case "$rc_chk" in
                    0) ;;
                    3)
                        (( perm_skip == 0 )) && print_warning "ESP requires root privileges to inspect initramfs '${ird_rel}' (skipped in dry-run)."
                        perm_skip=1
                        ;;
                    *)
                        print_failed "Initramfs image not found or empty: '${ird_rel}'."
                        return 1
                        ;;
                esac
            done
        fi
    fi
    if [[ "${BOOT_DRY_RUN:-0}" != "1" ]]; then
        if ! action_check_privileges; then
            return 1
        fi
    fi
    if [[ "$quiet" != "1" ]]; then
        if declare -F render_verification_result >/dev/null 2>&1; then
            render_verification_result "$idx" "$has_initrd"
        else
            print_success "Boot target '${TARGET_NAMES[$idx]:-$tid}' passed all pre-flight checks."
        fi
    fi
    return 0
}

action_resolve_target() {
    local query="${1:-}"
    _ACTION_RESOLVED_INDEX=-1
    query="${query#"${query%%[![:space:]]*}"}"
    query="${query%"${query##*[![:space:]]}"}"
    if [[ -z "$query" ]]; then
        print_failed "No target OS or kernel specified."
        return 1
    fi
    local count=${#TARGET_IDS[@]}
    if (( count == 0 )); then
        print_failed "No bootable operating systems or kernels detected."
        return 1
    fi
    local q_lc="${query,,}"
    local q_hex=""
    if action_normalize_hex_id "$query"; then
        q_hex="$_ACTION_HEX_OUT"
    fi
    local -a matches=()
    local i=0 tid="" tid_lc=""
    for (( i = 0; i < count; i++ )); do
        tid="${TARGET_IDS[$i]:-}"
        tid_lc="${tid,,}"
        if [[ "$tid_lc" == "$q_lc" ]]; then
            matches+=("$i")
        elif [[ -n "$q_hex" && ( "${tid^^}" == "$q_hex" || "${tid^^}" == "BOOT${q_hex}" || "${tid^^}" == "${q_hex}:"* ) ]]; then
            matches+=("$i")
        fi
    done
    if (( ${#matches[@]} == 0 )) && [[ "$query" =~ ^[1-9][0-9]{0,3}$ ]]; then
        local idx_num=$(( 10#$query - 1 ))
        if (( idx_num >= 0 && idx_num < count )); then
            _ACTION_RESOLVED_INDEX=$idx_num
            return 0
        fi
    fi
    if (( ${#matches[@]} == 1 )); then
        _ACTION_RESOLVED_INDEX=${matches[0]}
        return 0
    elif (( ${#matches[@]} > 1 )); then
        if declare -F render_ambiguity_error >/dev/null 2>&1; then
            render_ambiguity_error "$query" "${matches[@]}"
        else
            print_failed "More than one entry matches '${query}'."
        fi
        return 2
    fi
    matches=()
    local name_lc="" label_lc="" title_lc=""
    for (( i = 0; i < count; i++ )); do
        name_lc="${TARGET_NAMES[$i]:-}"
        name_lc="${name_lc,,}"
        label_lc="${TARGET_LABELS[$i]:-}"
        label_lc="${label_lc,,}"
        title_lc=""
        if declare -F ui_format_target_title_into >/dev/null 2>&1; then
            ui_format_target_title_into "$i"
            title_lc="${_UI_TITLE_OUT,,}"
        fi
        if [[ "$name_lc" == "$q_lc" || "$label_lc" == "$q_lc" || ( -n "$title_lc" && "$title_lc" == "$q_lc" ) ]]; then
            matches+=("$i")
        fi
    done
    if (( ${#matches[@]} == 1 )); then
        _ACTION_RESOLVED_INDEX=${matches[0]}
        return 0
    elif (( ${#matches[@]} > 1 )); then
        if declare -F render_ambiguity_error >/dev/null 2>&1; then
            render_ambiguity_error "$query" "${matches[@]}"
        else
            print_failed "More than one entry matches '${query}'."
        fi
        return 2
    fi
    matches=()
    local ver_lc="" rver_lc="" flav_lc="" fam_lc="" dist_lc=""
    for (( i = 0; i < count; i++ )); do
        ver_lc="${TARGET_VERSIONS[$i]:-}"
        ver_lc="${ver_lc,,}"
        rver_lc="${TARGET_RAW_VERSIONS[$i]:-}"
        rver_lc="${rver_lc,,}"
        flav_lc="${TARGET_FLAVORS[$i]:-}"
        flav_lc="${flav_lc,,}"
        fam_lc="${TARGET_FAMILIES[$i]:-}"
        fam_lc="${fam_lc,,}"
        dist_lc="${TARGET_DISTROS[$i]:-}"
        dist_lc="${dist_lc,,}"
        name_lc="${TARGET_NAMES[$i]:-}"
        name_lc="${name_lc,,}"
        if [[ ( -n "$ver_lc" && "$ver_lc" == "$q_lc" ) || ( -n "$rver_lc" && "$rver_lc" == "$q_lc" ) || ( -n "$flav_lc" && "$flav_lc" == "$q_lc" ) ]]; then
            matches+=("$i")
            continue
        fi
        case "$q_lc" in
            win11|windows11|"windows 11")
                if [[ "$fam_lc" == "windows" && ( "$name_lc" == *"windows 11"* || "$dist_lc" == *"11"* ) ]]; then
                    matches+=("$i")
                fi
                ;;
            win10|windows10|"windows 10")
                if [[ "$fam_lc" == "windows" && ( "$name_lc" == *"windows 10"* || "$dist_lc" == *"10"* ) ]]; then
                    matches+=("$i")
                fi
                ;;
            win|windows)
                [[ "$fam_lc" == "windows" ]] && matches+=("$i")
                ;;
            mac|macos|osx)
                [[ "$fam_lc" == "macos" ]] && matches+=("$i")
                ;;
            bsd|unix)
                [[ "$fam_lc" == "unix" ]] && matches+=("$i")
                ;;
        esac
    done
    if (( ${#matches[@]} == 1 )); then
        _ACTION_RESOLVED_INDEX=${matches[0]}
        return 0
    elif (( ${#matches[@]} > 1 )); then
        if declare -F render_ambiguity_error >/dev/null 2>&1; then
            render_ambiguity_error "$query" "${matches[@]}"
        else
            print_failed "More than one entry matches '${query}'."
        fi
        return 2
    fi
    matches=()
    for (( i = 0; i < count; i++ )); do
        name_lc="${TARGET_NAMES[$i]:-}"
        name_lc="${name_lc,,}"
        label_lc="${TARGET_LABELS[$i]:-}"
        label_lc="${label_lc,,}"
        ver_lc="${TARGET_VERSIONS[$i]:-}"
        ver_lc="${ver_lc,,}"
        rver_lc="${TARGET_RAW_VERSIONS[$i]:-}"
        rver_lc="${rver_lc,,}"
        dist_lc="${TARGET_DISTROS[$i]:-}"
        dist_lc="${dist_lc,,}"
        flav_lc="${TARGET_FLAVORS[$i]:-}"
        flav_lc="${flav_lc,,}"
        title_lc=""
        if declare -F ui_format_target_title_into >/dev/null 2>&1; then
            ui_format_target_title_into "$i"
            title_lc="${_UI_TITLE_OUT,,}"
        fi
        if [[ "$name_lc" == *"$q_lc"* || "$label_lc" == *"$q_lc"* || "$title_lc" == *"$q_lc"* || "$ver_lc" == *"$q_lc"* || "$rver_lc" == *"$q_lc"* || "$dist_lc" == *"$q_lc"* || "$flav_lc" == *"$q_lc"* ]]; then
            matches+=("$i")
        fi
    done
    if (( ${#matches[@]} == 1 )); then
        _ACTION_RESOLVED_INDEX=${matches[0]}
        return 0
    elif (( ${#matches[@]} > 1 )); then
        if declare -F render_ambiguity_error >/dev/null 2>&1; then
            render_ambiguity_error "$query" "${matches[@]}"
        else
            print_failed "More than one entry matches '${query}'."
        fi
        return 2
    fi
    print_failed "No boot target matches '${query}'. Run 'boot -l' to list available targets."
    return 1
}

action_guard_already_running() {
    local idx="$1"
    if [[ "${BOOT_ALLOW_SAME_TARGET:-0}" == "1" ]]; then
        return 0
    fi
    if declare -F ui_is_target_current >/dev/null 2>&1; then
        if ui_is_target_current "$idx"; then
            if declare -F render_already_running >/dev/null 2>&1; then
                render_already_running "$idx"
            else
                printf 'You are already running %s.\n' "${TARGET_NAMES[$idx]:-this OS}"
            fi
            return 1
        fi
    fi
    return 0
}

action_set_next_boot() {
    local idx="$1"
    local backend="${TARGET_BACKENDS[$idx]:-}"
    backend="${backend,,}"
    local tid="${TARGET_IDS[$idx]:-}"
    local title="${TARGET_NAMES[$idx]:-$tid}"
    if declare -F ui_format_target_title_into >/dev/null 2>&1; then
        ui_format_target_title_into "$idx"
        title="$_UI_TITLE_OUT"
    fi
    local efi_cmd="${EFI_BIN:-}"
    if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
        efi_cmd="$(command -v efibootmgr 2>/dev/null || true)"
    fi
    case "$backend" in
        uefi|efi)
            local hex_id=""
            if action_normalize_hex_id "$tid"; then
                hex_id="$_ACTION_HEX_OUT"
            elif _act_resolve_manager_hex_into hex_id "$idx" "$backend"; then
                :
            else
                print_failed "Invalid UEFI boot entry ID '${tid}'."
                return 1
            fi
            if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                print_info "[DRY-RUN] Would set UEFI BootNext to Boot${hex_id} (${title})."
                return 0
            fi
            if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
                print_failed "efibootmgr is required to set UEFI BootNext."
                return 1
            fi
            if ! action_run_priv "$efi_cmd" -n "$hex_id" >/dev/null; then
                print_failed "Failed to set UEFI BootNext to Boot${hex_id}."
                return 1
            fi
            print_success "Next boot set to ${title} (Boot${hex_id})."
            return 0
            ;;
        clover|unix)
            local hex_id=""
            if ! _act_resolve_manager_hex_into hex_id "$idx" "$backend"; then
                print_failed "No UEFI NVRAM boot entry ID found for ${backend} target '${title}'."
                return 1
            fi
            if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                print_info "[DRY-RUN] Would set UEFI BootNext to Boot${hex_id} (${title})."
                return 0
            fi
            if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
                print_failed "efibootmgr is required to set UEFI BootNext."
                return 1
            fi
            if ! action_run_priv "$efi_cmd" -n "$hex_id" >/dev/null; then
                print_failed "Failed to set UEFI BootNext to Boot${hex_id}."
                return 1
            fi
            print_success "Next boot set to ${title} (Boot${hex_id})."
            return 0
            ;;
        opencore|refind|limine)
            local hex_id=""
            if ! _act_resolve_manager_hex_into hex_id "$idx" "$backend"; then
                print_failed "No UEFI NVRAM boot entry ID found for ${backend} target '${title}'."
                return 1
            fi
            if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                print_info "[DRY-RUN] Would set UEFI BootNext to Boot${hex_id} (${title} via ${backend})."
                return 0
            fi
            if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
                print_failed "efibootmgr is required to set UEFI BootNext."
                return 1
            fi
            if ! action_run_priv "$efi_cmd" -n "$hex_id" >/dev/null; then
                print_failed "Failed to set UEFI BootNext to Boot${hex_id}."
                return 1
            fi
            print_success "Next boot set to ${title} (Boot${hex_id})."
            return 0
            ;;
        bcd)
            local hex_id=""
            if ! _act_resolve_manager_hex_into hex_id "$idx" "bcd"; then
                print_failed "Invalid Windows UEFI boot entry ID '${tid}'."
                return 1
            fi
            local bcd_guid=""
            if [[ "$tid" == *:* ]]; then
                bcd_guid="${tid#*:}"
            elif declare -F ui_extra_get_into >/dev/null 2>&1 && ui_extra_get_into "$idx" "bcd_guid"; then
                bcd_guid="$_UI_EXTRA_OUT"
            fi
            if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                if [[ -n "$bcd_guid" ]]; then
                    print_info "[DRY-RUN] Would select BCD GUID ${bcd_guid} and set BootNext to Boot${hex_id} (${title})."
                else
                    print_info "[DRY-RUN] Would set Windows BootNext to Boot${hex_id} (${title})."
                fi
                return 0
            fi
            if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
                print_failed "efibootmgr is required to set Windows BootNext."
                return 1
            fi
            local pu="${TARGET_PARTUUIDS[$idx]:-}"
            local loader="${TARGET_LOADERS[$idx]:-/EFI/Microsoft/Boot/bootmgfw.efi}"
            local same_esp_count=0 i=0 count="${#TARGET_IDS[@]}"
            for (( i = 0; i < count; i++ )); do
                if [[ "${TARGET_BACKENDS[$i],,}" == "bcd" && "${TARGET_PARTUUIDS[$i],,}" == "${pu,,}" ]]; then
                    same_esp_count=$(( same_esp_count + 1 ))
                fi
            done
            local bcd_is_def=""
            if declare -F ui_extra_get_into >/dev/null 2>&1 && ui_extra_get_into "$idx" "bcd_default"; then
                bcd_is_def="$_UI_EXTRA_OUT"
            fi
            if (( same_esp_count > 1 )) && [[ "$bcd_is_def" != "1" && -n "$bcd_guid" && -n "$pu" ]] && declare -F create_isolated_windows_boot >/dev/null 2>&1; then
                local iso_loader="" efi_raw="" iso_id="" orig_order="" esp_dev="" esp_disk="" esp_part=""
                if iso_loader="$(create_isolated_windows_boot "$pu" "$bcd_guid" "$loader" 0)"; then
                    efi_raw="$(_act_read_efibootmgr_v)"
                    iso_id="$(_act_find_efi_entry_by_loader "$efi_raw" "$pu" "$iso_loader" || true)"
                    if [[ -z "$iso_id" ]]; then
                        orig_order="$(_act_get_efiboot_order "$efi_raw" || true)"
                        if declare -F get_partuuid_device_into >/dev/null 2>&1 && declare -F get_disk_and_partnum_into >/dev/null 2>&1; then
                            if get_partuuid_device_into esp_dev "$pu" && get_disk_and_partnum_into esp_disk esp_part "$esp_dev"; then
                                if action_run_priv "$efi_cmd" -c -d "$esp_disk" -p "$esp_part" -L "$title" -l "$iso_loader" >/dev/null; then
                                    efi_raw="$(_act_read_efibootmgr_v)"
                                    iso_id="$(_act_find_efi_entry_by_loader "$efi_raw" "$pu" "$iso_loader" || true)"
                                    if [[ -n "$orig_order" ]]; then
                                        action_run_priv "$efi_cmd" -o "$orig_order" >/dev/null 2>&1 || true
                                    fi
                                fi
                            fi
                        fi
                    fi
                    if [[ -n "$iso_id" ]] && action_normalize_hex_id "$iso_id"; then
                        hex_id="$_ACTION_HEX_OUT"
                    else
                        print_failed "Failed to allocate isolated UEFI entry for Windows GUID ${bcd_guid}."
                        return 1
                    fi
                else
                    print_failed "Failed to isolate Windows BCD entry ${bcd_guid}."
                    return 1
                fi
            fi
            if ! action_run_priv "$efi_cmd" -n "$hex_id" >/dev/null; then
                print_failed "Failed to set Windows BootNext to Boot${hex_id}."
                return 1
            fi
            print_success "Next boot set to ${title} (Boot${hex_id})."
            return 0
            ;;
        sdboot)
            local uefi_id=""
            if declare -F ui_extra_get_into >/dev/null 2>&1 && ui_extra_get_into "$idx" "uefi_id"; then
                if action_normalize_hex_id "$_UI_EXTRA_OUT"; then
                    uefi_id="$_ACTION_HEX_OUT"
                fi
            fi
            if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                print_info "[DRY-RUN] Would set systemd-boot one-shot entry '${tid}' (${title})."
                return 0
            fi
            if [[ -n "$uefi_id" && -n "$efi_cmd" && -x "$efi_cmd" ]]; then
                action_run_priv "$efi_cmd" -n "$uefi_id" >/dev/null 2>&1 || true
            fi
            local bootctl_cmd="${BOOTCTL_BIN:-}"
            if [[ -z "$bootctl_cmd" || ! -x "$bootctl_cmd" ]]; then
                bootctl_cmd="$(command -v bootctl 2>/dev/null || true)"
            fi
            if [[ -n "$bootctl_cmd" && -x "$bootctl_cmd" ]]; then
                if ! action_run_priv "$bootctl_cmd" set-oneshot "$tid" >/dev/null; then
                    print_failed "Failed to set systemd-boot one-shot entry '${tid}'."
                    return 1
                fi
            else
                print_failed "bootctl is not available to configure systemd-boot one-shot."
                return 1
            fi
            print_success "Next boot set to ${title} (${tid})."
            return 0
            ;;
        grub)
            local uefi_id=""
            if declare -F ui_extra_get_into >/dev/null 2>&1 && ui_extra_get_into "$idx" "uefi_id"; then
                if action_normalize_hex_id "$_UI_EXTRA_OUT"; then
                    uefi_id="$_ACTION_HEX_OUT"
                fi
            fi
            local grub_cmd="${GRUB_REBOOT_BIN:-}"
            if [[ -z "$grub_cmd" || ! -x "$grub_cmd" ]]; then
                if command -v grub-reboot >/dev/null 2>&1; then
                    grub_cmd="$(command -v grub-reboot)"
                elif command -v grub2-reboot >/dev/null 2>&1; then
                    grub_cmd="$(command -v grub2-reboot)"
                fi
            fi
            if [[ -z "$grub_cmd" ]]; then
                print_failed "grub-reboot command not found."
                return 1
            fi
            if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
                print_info "[DRY-RUN] Would run ${grub_cmd} '${tid}' (${title})."
                return 0
            fi
            if [[ -n "$uefi_id" && -n "$efi_cmd" && -x "$efi_cmd" ]]; then
                action_run_priv "$efi_cmd" -n "$uefi_id" >/dev/null 2>&1 || true
            fi
            if ! action_run_priv "$grub_cmd" "$tid" >/dev/null; then
                print_failed "Failed to set GRUB one-shot entry '${tid}'."
                return 1
            fi
            print_success "Next boot set to ${title} (${tid})."
            return 0
            ;;
        *)
            print_failed "Unsupported boot backend '${backend}' for target '${title}'."
            return 1
            ;;
    esac
}

action_close_desktop_apps() {
    if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
        print_info "[DRY-RUN] Would close desktop applications gracefully, then force-close remaining user GUI apps."
        return 0
    fi
    local target_uid="${SUDO_UID:-${UID:-}}"
    if [[ ! "$target_uid" =~ ^[0-9]+$ ]] || (( target_uid == 0 )); then
        return 0
    fi
    local -A skip_pids=()
    local cur_pid="" stat_line="" stat_tail="" _st="" next_ppid="" hops=0
    for cur_pid in "$$" "$BASHPID" "$PPID"; do
        hops=0
        while [[ "$cur_pid" =~ ^[0-9]+$ ]] && (( cur_pid > 1 && hops < 64 )); do
            skip_pids["$cur_pid"]=1
            [[ -r "/proc/${cur_pid}/stat" ]] || break
            IFS= read -r stat_line < "/proc/${cur_pid}/stat" 2>/dev/null || break
            stat_tail="${stat_line##*) }"
            IFS=' ' read -r _st next_ppid _ <<< "$stat_tail"
            [[ "$next_ppid" =~ ^[0-9]+$ && "$next_ppid" != "$cur_pid" ]] || break
            cur_pid="$next_ppid"
            hops=$(( hops + 1 ))
        done
    done
    local -a victims=()
    local -A victim_uids=()
    local proc_dir="" pid="" status_line="" proc_uid="" comm="" cmd_probe=""
    for proc_dir in /proc/[0-9]*; do
        pid="${proc_dir#/proc/}"
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        [[ -z "${skip_pids[$pid]+x}" ]] || continue
        [[ -r "${proc_dir}/status" && -r "${proc_dir}/comm" ]] || continue
        proc_uid=""
        while IFS= read -r status_line; do
            if [[ "$status_line" == Uid:* ]]; then
                IFS=$' \t' read -r _ proc_uid _ <<< "$status_line"
                break
            fi
        done < "${proc_dir}/status" 2>/dev/null || continue
        [[ "$proc_uid" == "$target_uid" ]] || continue
        cmd_probe=""
        if [[ -r "${proc_dir}/cmdline" ]]; then
            IFS= read -r -d '' cmd_probe < "${proc_dir}/cmdline" 2>/dev/null || true
        fi
        [[ -n "$cmd_probe" ]] || continue
        read -r comm < "${proc_dir}/comm" 2>/dev/null || continue
        case "$comm" in
            systemd|systemd-*|init|dbus-daemon|dbus-broker|pipewire|pipewire-*|wireplumber|pulseaudio|\
            Xorg|Xwayland|Hyprland|sway|kwin_wayland|kwin_x11|gnome-shell|plasmashell|kded*|\
            xfwm4|xfce4-session|i3|river|wayfire|labwc|openbox|bspwm|dwm|awesome|\
            sddm|gdm|gdm-*|lightdm|ly|greetd|polkitd|polkit-*|gnome-keyring-*|\
            xdg-desktop-por*|gvfs*|at-spi*|ssh-agent|gpg-agent|sshd|\
            bash|fish|zsh|sh|dash|nu|elvish|xonsh|pwsh|tcsh|csh|ksh|mksh|osh|ysh|ion|murex|\
            tmux|tmux:*|screen|sudo|su|doas|pkexec|login|agetty|\
            kitty|alacritty|foot|wezterm*|gnome-terminal-*|konsole|xfce4-terminal|tilix|xterm|urxvt|st|\
            ghostty|ptyxis|terminator|sakura|guake|yakuake|lxterminal|mate-terminal|qterminal|rio|warp|hyper|tabby|contour|zutty)
                continue
                ;;
        esac
        if kill -0 "$pid" 2>/dev/null; then
            victims+=("$pid")
            victim_uids["$pid"]="$proc_uid"
        fi
    done
    if (( ${#victims[@]} > 0 )); then
        print_info "Closing ${#victims[@]} open desktop application(s) for UID ${target_uid}..."
        kill -TERM "${victims[@]}" 2>/dev/null || true
        sleep 0.6 2>/dev/null || sleep 1
        local vpid="" recheck_uid=""
        for vpid in "${victims[@]}"; do
            kill -0 "$vpid" 2>/dev/null || continue
            recheck_uid=""
            if [[ -r "/proc/${vpid}/status" ]]; then
                while IFS= read -r status_line; do
                    if [[ "$status_line" == Uid:* ]]; then
                        IFS=$' \t' read -r _ recheck_uid _ <<< "$status_line"
                        break
                    fi
                done < "/proc/${vpid}/status" 2>/dev/null || true
            fi
            if [[ "$recheck_uid" == "${victim_uids[$vpid]}" ]]; then
                kill -KILL "$vpid" 2>/dev/null || true
            fi
        done
    fi
    return 0
}

action_trigger_reboot() {
    if [[ "${BOOT_DRY_RUN:-0}" == "1" || "${BOOT_NO_REBOOT:-0}" == "1" ]]; then
        print_info "[DRY-RUN] Reboot skipped."
        return 0
    fi
    sync
    print_info "Rebooting system now..."
    local sysctl_cmd="${SYSTEMCTL_BIN:-}"
    if [[ -z "$sysctl_cmd" || ! -x "$sysctl_cmd" ]]; then
        sysctl_cmd="$(command -v systemctl 2>/dev/null || true)"
    fi
    if [[ -n "$sysctl_cmd" && -x "$sysctl_cmd" ]]; then
        action_run_priv "$sysctl_cmd" reboot && return 0
    fi
    local loginctl_cmd="${LOGINCTL_BIN:-}"
    if [[ -z "$loginctl_cmd" || ! -x "$loginctl_cmd" ]]; then
        loginctl_cmd="$(command -v loginctl 2>/dev/null || true)"
    fi
    if [[ -n "$loginctl_cmd" && -x "$loginctl_cmd" ]]; then
        "$loginctl_cmd" reboot && return 0
    fi
    local reboot_cmd="${REBOOT_BIN:-}"
    if [[ -z "$reboot_cmd" || ! -x "$reboot_cmd" ]]; then
        reboot_cmd="$(command -v reboot 2>/dev/null || true)"
    fi
    if [[ -n "$reboot_cmd" && -x "$reboot_cmd" ]]; then
        action_run_priv "$reboot_cmd" && return 0
    fi
    print_failed "Unable to trigger system reboot."
    return 1
}

split_windows_bcd_entries() {
    if (( ${#TARGET_IDS[@]} == 0 )) && declare -F scan_all_boot_targets >/dev/null 2>&1; then
        scan_all_boot_targets >/dev/null 2>&1 || true
    fi
    local count="${#TARGET_IDS[@]}"
    local -a bcd_idxs=()
    local i=0
    for (( i = 0; i < count; i++ )); do
        if [[ "${TARGET_BACKENDS[$i],,}" == "bcd" ]]; then
            bcd_idxs+=("$i")
        fi
    done
    if (( ${#bcd_idxs[@]} == 0 )); then
        print_info "No Windows BCD entries found to split."
        return 0
    fi
    if (( ${#bcd_idxs[@]} < 2 )); then
        print_info "Only one Windows BCD entry found; no merged entries to split."
        return 0
    fi
    if ! declare -F create_isolated_windows_boot >/dev/null 2>&1; then
        print_failed "Windows BCD isolation module is unavailable."
        return 1
    fi
    local efi_cmd="${EFI_BIN:-}"
    if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
        efi_cmd="$(command -v efibootmgr 2>/dev/null || true)"
    fi
    if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
        print_failed "efibootmgr is required to register isolated Windows entries."
        return 1
    fi
    local efi_raw="" orig_order=""
    efi_raw="$(_act_read_efibootmgr_v)"
    orig_order="$(_act_get_efiboot_order "$efi_raw" || true)"
    local created_any=0 ok_count=0
    local idx=0 esp_pu="" loader="" bcd_guid="" title="" iso_loader="" existing_id="" esp_dev="" esp_disk="" esp_part=""
    for idx in "${bcd_idxs[@]}"; do
        esp_pu="${TARGET_PARTUUIDS[$idx]:-}"
        loader="${TARGET_LOADERS[$idx]:-/EFI/Microsoft/Boot/bootmgfw.efi}"
        title="${TARGET_NAMES[$idx]:-Windows}"
        bcd_guid=""
        if declare -F ui_extra_get_into >/dev/null 2>&1 && ui_extra_get_into "$idx" "bcd_guid" && [[ -n "$_UI_EXTRA_OUT" ]]; then
            bcd_guid="$_UI_EXTRA_OUT"
        elif [[ "${TARGET_IDS[$idx]:-}" == *:* ]]; then
            bcd_guid="${TARGET_IDS[$idx]#*:}"
        else
            bcd_guid="${TARGET_OPTIONS[$idx]:-}"
        fi
        if [[ -z "$esp_pu" || -z "$bcd_guid" ]]; then
            print_warning "Skipping incomplete Windows BCD target '${title}'."
            continue
        fi
        iso_loader="$(create_isolated_windows_boot "$esp_pu" "$bcd_guid" "$loader" 0)" || continue
        existing_id="$(_act_find_efi_entry_by_loader "$efi_raw" "$esp_pu" "$iso_loader" || true)"
        if [[ -n "$existing_id" ]]; then
            ok_count=$(( ok_count + 1 ))
            continue
        fi
        if ! get_partuuid_device_into esp_dev "$esp_pu"; then
            print_failed "Unable to resolve ESP device for PARTUUID ${esp_pu}."
            continue
        fi
        if ! get_disk_and_partnum_into esp_disk esp_part "$esp_dev"; then
            print_failed "Unable to determine disk and partition number for ${esp_dev}."
            continue
        fi
        if action_run_priv "$efi_cmd" -c -d "$esp_disk" -p "$esp_part" -L "$title" -l "$iso_loader" >/dev/null; then
            created_any=1
            ok_count=$(( ok_count + 1 ))
            efi_raw="$(_act_read_efibootmgr_v)"
        else
            print_warning "Failed to register NVRAM entry for ${title} (${iso_loader})."
        fi
    done
    if (( created_any == 1 )) && [[ -n "$orig_order" ]]; then
        action_run_priv "$efi_cmd" -o "$orig_order" >/dev/null 2>&1 || true
    fi
    SCANNERS_LAST_SCAN_DONE=0
    if (( ok_count > 0 )); then
        return 0
    fi
    return 1
}

action_split_windows() {
    if [[ "${BOOT_DRY_RUN:-0}" == "1" ]]; then
        print_info "[DRY-RUN] Would split merged Windows BCD entries into isolated entries."
        return 0
    fi
    if ! action_check_privileges; then
        return 1
    fi
    local split_rc=1
    if declare -F split_windows_bcd_entries >/dev/null 2>&1; then
        split_windows_bcd_entries
        split_rc=$?
    elif declare -F windows_split_bcd_entries >/dev/null 2>&1; then
        windows_split_bcd_entries
        split_rc=$?
    elif declare -F windows_split_entries >/dev/null 2>&1; then
        windows_split_entries
        split_rc=$?
    else
        print_failed "Windows BCD splitting module is unavailable."
        return 1
    fi
    if (( split_rc != 0 )); then
        print_failed "Failed to split Windows BCD entries."
        return 1
    fi
    if declare -F scan_all_boot_targets >/dev/null 2>&1; then
        scan_all_boot_targets --force >/dev/null 2>&1 || true
    fi
    print_success "Windows BCD entries split into isolated boot entries."
    return 0
}

action_execute_test() {
    local query="${1:-}"
    local rc=0
    action_resolve_target "$query" || rc=$?
    if (( rc != 0 )); then
        return "$rc"
    fi
    action_verify_target "$_ACTION_RESOLVED_INDEX" 0
}

action_execute_boot() {
    local query="${1:-}"
    local force_mode="${2:-0}"
    local rc=0
    action_resolve_target "$query" || rc=$?
    if (( rc != 0 )); then
        return "$rc"
    fi
    local idx="$_ACTION_RESOLVED_INDEX"
    if ! action_guard_already_running "$idx"; then
        return 1
    fi
    if ! action_verify_target "$idx" 1; then
        return 1
    fi
    if declare -F prompt_boot_confirmation >/dev/null 2>&1; then
        if ! prompt_boot_confirmation "$idx" "$force_mode"; then
            print_info "Boot cancelled."
            return 1
        fi
    fi
    if ! action_set_next_boot "$idx"; then
        return 1
    fi
    if [[ "$force_mode" == "1" ]]; then
        action_close_desktop_apps
    fi
    action_trigger_reboot
}

action_execute_interactive() {
    local force_mode="${1:-0}"
    if ! declare -F prompt_interactive_target >/dev/null 2>&1; then
        print_failed "Interactive UI module (ui_render.sh) is not loaded."
        return 1
    fi
    if ! prompt_interactive_target; then
        return 1
    fi
    local idx="$_UI_SELECTED_INDEX"
    if ! action_guard_already_running "$idx"; then
        return 1
    fi
    if ! action_verify_target "$idx" 1; then
        return 1
    fi
    if declare -F prompt_boot_confirmation >/dev/null 2>&1; then
        if ! prompt_boot_confirmation "$idx" "$force_mode"; then
            print_info "Boot cancelled."
            return 1
        fi
    fi
    if ! action_set_next_boot "$idx"; then
        return 1
    fi
    if [[ "$force_mode" == "1" ]]; then
        action_close_desktop_apps
    fi
    action_trigger_reboot
}
