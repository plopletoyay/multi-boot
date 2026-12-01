#!/usr/bin/env bash

if [[ -n "${_MULTIBOOT_SCANNERS_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi
if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3) )); then
    printf '%s\n' "Failed: Bash 4.3 or newer is required." >&2
    return 1 2>/dev/null || exit 1
fi
_MULTIBOOT_SCANNERS_LOADED=1

SCANNERS_LIB_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || SCANNERS_LIB_DIR="."
MULTIBOOT_LIB_DIR="${MULTIBOOT_LIB_DIR:-$SCANNERS_LIB_DIR}"

if ! declare -F reset_scan_state >/dev/null 2>&1; then
    if [[ -r "${SCANNERS_LIB_DIR}/core.sh" ]]; then
        source "${SCANNERS_LIB_DIR}/core.sh"
    fi
fi
if ! declare -F discover_windows_bcd_targets >/dev/null 2>&1; then
    if [[ -r "${SCANNERS_LIB_DIR}/windows_detect.sh" ]]; then
        source "${SCANNERS_LIB_DIR}/windows_detect.sh"
    fi
fi
if ! declare -F discover_macos_targets >/dev/null 2>&1; then
    if [[ -r "${SCANNERS_LIB_DIR}/macos_detect.sh" ]]; then
        source "${SCANNERS_LIB_DIR}/macos_detect.sh"
    fi
fi
if ! declare -F detect_linux_target_into >/dev/null 2>&1; then
    if [[ -r "${SCANNERS_LIB_DIR}/linux_detect.sh" ]]; then
        source "${SCANNERS_LIB_DIR}/linux_detect.sh"
    fi
fi
if ! declare -F unix_detect_esp_loaders >/dev/null 2>&1; then
    if [[ -r "${SCANNERS_LIB_DIR}/unix_detect.sh" ]]; then
        source "${SCANNERS_LIB_DIR}/unix_detect.sh"
    fi
fi

_sc_ensure_array() {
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

for _sc_arr in \
    TARGET_BACKENDS TARGET_IDS TARGET_ACTIVE TARGET_DEFAULT TARGET_LABELS \
    TARGET_LOADERS TARGET_PARTUUIDS TARGET_OPTIONS TARGET_FAMILIES \
    TARGET_FLAVORS TARGET_NAMES TARGET_VERSIONS TARGET_RAW_VERSIONS \
    TARGET_DISTROS TARGET_EXTRA SCAN_WARNINGS; do
    _sc_ensure_array a "$_sc_arr"
done
unset _sc_arr

_sc_ensure_array A TARGET_ID_INDEX
_sc_ensure_array A TARGET_LOADER_INDEX

declare -g SDBOOT_MANAGER_PARTUUID="${SDBOOT_MANAGER_PARTUUID:-}"
declare -g SCANNERS_US=$'\x1f'
declare -g SCANNERS_LAST_SCAN_DONE="${SCANNERS_LAST_SCAN_DONE:-0}"

run_binary_helper() {
    local helper_py="${PY_HELPER_BIN:-${BINARY_HELPER_PY:-${MB_BINARY_HELPER:-${SCANNERS_LIB_DIR}/binary_helper.py}}}"
    local py_bin="${PYTHON_BIN:-}"
    if [[ -z "$py_bin" || ! -x "$py_bin" ]]; then
        py_bin="$(command -v python3 2>/dev/null || true)"
        [[ -n "$py_bin" ]] && PYTHON_BIN="$py_bin"
    fi
    [[ -n "$py_bin" && -x "$py_bin" && -n "$helper_py" && -r "$helper_py" ]] || return 1
    "$py_bin" -B "$helper_py" "$@"
}

extract_pe_details() {
    local file_path="${1:-}"
    [[ -n "$file_path" && -f "$file_path" && -r "$file_path" ]] || return 1
    run_binary_helper pe-details "$file_path"
}

binary_helper_kernel_version() {
    local file_path="${1:-}"
    [[ -n "$file_path" && -f "$file_path" && -r "$file_path" ]] || return 1
    run_binary_helper kernel-version "$file_path"
}

resolve_esp_file() {
    local esp_partuuid="${1:-}"
    local relpath="${2:-}"
    local resolved=""
    if declare -F resolve_esp_file_into >/dev/null 2>&1; then
        if resolve_esp_file_into resolved "$esp_partuuid" "$relpath" && [[ -n "$resolved" ]]; then
            printf '%s' "$resolved"
            return 0
        fi
        return 1
    fi
    return 1
}

copy_entry_file() {
    local esp_partuuid="${1:-}"
    local relpath="${2:-}"
    local dest_path="${3:-}"
    local norm_rel="" resolved="" dev="" ro_mnt=""
    [[ -n "$relpath" && -n "$dest_path" ]] || return 1
    if declare -F normalize_efi_relpath_into >/dev/null 2>&1; then
        normalize_efi_relpath_into norm_rel "$relpath" || return 1
    else
        norm_rel="${relpath//\\//}"
        [[ "$norm_rel" != *".."* ]] || return 1
        [[ "$norm_rel" == /* ]] || norm_rel="/$norm_rel"
    fi
    resolved="$(resolve_esp_file "$esp_partuuid" "$norm_rel" 2>/dev/null || true)"
    if [[ -n "$resolved" && -f "$resolved" && -r "$resolved" ]]; then
        if cp -f -- "$resolved" "$dest_path" 2>/dev/null && [[ -s "$dest_path" ]]; then
            return 0
        fi
        rm -f -- "$dest_path" 2>/dev/null || true
    fi
    if [[ -n "$esp_partuuid" ]] && declare -F run_efi_reader >/dev/null 2>&1; then
        if run_efi_reader read-file "$esp_partuuid" "$norm_rel" "$dest_path" >/dev/null 2>&1 && [[ -s "$dest_path" ]]; then
            return 0
        fi
        rm -f -- "$dest_path" 2>/dev/null || true
        if run_efi_reader read-file "$esp_partuuid" "$norm_rel" > "$dest_path" 2>/dev/null && [[ -s "$dest_path" ]]; then
            return 0
        fi
        rm -f -- "$dest_path" 2>/dev/null || true
    fi
    if [[ -n "$esp_partuuid" ]] && declare -F get_partuuid_device_into >/dev/null 2>&1; then
        if get_partuuid_device_into dev "$esp_partuuid" && [[ -n "$dev" && -b "$dev" ]]; then
            local mcopy_cmd="${MCOPY_BIN:-}"
            if [[ -z "$mcopy_cmd" ]]; then
                mcopy_cmd="$(command -v mcopy 2>/dev/null || true)"
            fi
            if [[ -n "$mcopy_cmd" && -x "$mcopy_cmd" ]]; then
                if MTOOLS_SKIP_CHECK=1 "$mcopy_cmd" -n -o -i "$dev" "::${norm_rel}" "$dest_path" >/dev/null 2>&1 && [[ -s "$dest_path" ]]; then
                    return 0
                fi
                rm -f -- "$dest_path" 2>/dev/null || true
                if declare -F run_priv_noninteractive >/dev/null 2>&1; then
                    if run_priv_noninteractive env MTOOLS_SKIP_CHECK=1 "$mcopy_cmd" -n -o -i "$dev" "::${norm_rel}" "$dest_path" >/dev/null 2>&1 && [[ -s "$dest_path" ]]; then
                        return 0
                    fi
                    rm -f -- "$dest_path" 2>/dev/null || true
                fi
            fi
            if declare -F mount_readonly_temp_into >/dev/null 2>&1 && declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
                if mount_readonly_temp_into ro_mnt "$dev" "vfat"; then
                    if resolve_case_insensitive_file_into resolved "$ro_mnt" "$norm_rel" && [[ -r "$resolved" ]]; then
                        if cp -f -- "$resolved" "$dest_path" 2>/dev/null && [[ -s "$dest_path" ]]; then
                            return 0
                        fi
                    fi
                fi
            fi
        fi
    fi
    rm -f -- "$dest_path" 2>/dev/null || true
    return 1
}

_sc_sanitize_into() {
    local -n _sc_out="$1"
    local _sc_val="${2:-}"
    if declare -F sanitize_field_into >/dev/null 2>&1; then
        sanitize_field_into _sc_out "$_sc_val"
        return 0
    fi
    _sc_val="${_sc_val//$'\r'/ }"
    _sc_val="${_sc_val//$'\n'/ }"
    _sc_val="${_sc_val//$'\t'/ }"
    _sc_val="${_sc_val//$'\x1f'/ }"
    _sc_out="$_sc_val"
}

_sc_trim_into() {
    local -n _sc_out="$1"
    local _sc_val="${2:-}"
    _sc_val="${_sc_val#"${_sc_val%%[![:space:]]*}"}"
    _sc_val="${_sc_val%"${_sc_val##*[![:space:]]}"}"
    _sc_out="$_sc_val"
}

_sc_norm_uuid() {
    local raw="${1:-}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="${raw,,}"
    raw="${raw#\{}"
    raw="${raw%\}}"
    if [[ "$raw" =~ ^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9a-f]{8}-[0-9]{2})$ ]]; then
        printf '%s' "$raw"
        return 0
    fi
    return 1
}

_sc_norm_loader() {
    local raw="${1:-}"
    local out=""
    if declare -F normalize_efi_relpath_into >/dev/null 2>&1; then
        if normalize_efi_relpath_into out "$raw"; then
            printf '%s' "$out"
            return 0
        fi
    fi
    raw="${raw//\\//}"
    while [[ "$raw" == *"//"* ]]; do
        raw="${raw//\/\//\/}"
    done
    [[ -n "$raw" ]] || return 1
    [[ "$raw" == /* ]] || raw="/$raw"
    printf '%s' "$raw"
}

_sc_kv_get() {
    local blob="${1:-}"
    local key="${2:-}"
    local val=""
    if declare -F kv_get_into >/dev/null 2>&1; then
        if kv_get_into val "$blob" "$key"; then
            printf '%s' "$val"
            return 0
        fi
        return 1
    fi
    local line=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "${key}="* ]]; then
            printf '%s' "${line#*=}"
            return 0
        fi
    done <<< "$blob"
    return 1
}

scanners_sync_parallel_arrays() {
    local count="${#TARGET_IDS[@]}"
    local i=0 backend="" tid="" pu="" ldr="" norm_ldr=""
    _sc_ensure_array A TARGET_ID_INDEX
    _sc_ensure_array A TARGET_LOADER_INDEX
    TARGET_ID_INDEX=()
    TARGET_LOADER_INDEX=()
    for (( i = 0; i < count; i++ )); do
        [[ -n "${TARGET_BACKENDS[$i]+x}" ]] || TARGET_BACKENDS[$i]="uefi"
        [[ -n "${TARGET_ACTIVE[$i]+x}" ]] || TARGET_ACTIVE[$i]="1"
        [[ -n "${TARGET_DEFAULT[$i]+x}" ]] || TARGET_DEFAULT[$i]="0"
        [[ -n "${TARGET_LABELS[$i]+x}" ]] || TARGET_LABELS[$i]="${TARGET_IDS[$i]}"
        [[ -n "${TARGET_LOADERS[$i]+x}" ]] || TARGET_LOADERS[$i]=""
        [[ -n "${TARGET_PARTUUIDS[$i]+x}" ]] || TARGET_PARTUUIDS[$i]=""
        [[ -n "${TARGET_OPTIONS[$i]+x}" ]] || TARGET_OPTIONS[$i]=""
        [[ -n "${TARGET_FAMILIES[$i]+x}" ]] || TARGET_FAMILIES[$i]="unknown"
        [[ -n "${TARGET_FLAVORS[$i]+x}" ]] || TARGET_FLAVORS[$i]="standard"
        [[ -n "${TARGET_NAMES[$i]+x}" ]] || TARGET_NAMES[$i]="${TARGET_LABELS[$i]}"
        [[ -n "${TARGET_VERSIONS[$i]+x}" ]] || TARGET_VERSIONS[$i]=""
        [[ -n "${TARGET_RAW_VERSIONS[$i]+x}" ]] || TARGET_RAW_VERSIONS[$i]="${TARGET_VERSIONS[$i]}"
        [[ -n "${TARGET_DISTROS[$i]+x}" ]] || TARGET_DISTROS[$i]="${TARGET_FAMILIES[$i]}"
        [[ -n "${TARGET_EXTRA[$i]+x}" ]] || TARGET_EXTRA[$i]=""

        backend="${TARGET_BACKENDS[$i]}"
        tid="${TARGET_IDS[$i]}"
        TARGET_ID_INDEX["${backend}|${tid}"]="$i"
        if [[ -z "${TARGET_ID_INDEX[$tid]+x}" ]]; then
            TARGET_ID_INDEX["$tid"]="$i"
        fi
        pu="${TARGET_PARTUUIDS[$i],,}"
        ldr="${TARGET_LOADERS[$i]}"
        if [[ -n "$pu" && -n "$ldr" ]]; then
            norm_ldr="$(_sc_norm_loader "$ldr" 2>/dev/null || printf '%s' "$ldr")"
            if [[ -z "${TARGET_LOADER_INDEX["${pu}|${norm_ldr,,}"]+x}" ]]; then
                TARGET_LOADER_INDEX["${pu}|${norm_ldr,,}"]="$i"
            fi
        fi
    done
}

scanners_register_target() {
    local backend="${1:-uefi}"
    local raw_id="${2:-}"
    local active="${3:-1}"
    local is_default="${4:-0}"
    local raw_label="${5:-}"
    local raw_loader="${6:-}"
    local raw_partuuid="${7:-}"
    local raw_options="${8:-}"
    local raw_family="${9:-unknown}"
    local raw_flavor="${10:-standard}"
    local raw_name="${11:-}"
    local raw_version="${12:-}"
    local raw_raw_ver="${13:-}"
    local raw_distro="${14:-}"
    local raw_extra="${15:-}"

    local max_t="${MAX_TARGETS:-64}"
    (( ${#TARGET_IDS[@]} < max_t )) || return 1

    local id="" label="" loader="" partuuid="" options="" family="" flavor="" name="" version="" raw_ver="" distro="" extra=""
    _sc_sanitize_into id "$raw_id"
    [[ -n "$id" ]] || return 1

    if [[ -n "${TARGET_ID_INDEX["${backend}|${id}"]+x}" ]]; then
        return 0
    fi

    _sc_sanitize_into label "${raw_label:-$id}"
    _sc_sanitize_into loader "$raw_loader"
    partuuid="$(_sc_norm_uuid "$raw_partuuid" 2>/dev/null || printf '%s' "${raw_partuuid,,}")"
    _sc_sanitize_into options "$raw_options"
    _sc_sanitize_into family "${raw_family:-unknown}"
    _sc_sanitize_into flavor "${raw_flavor:-standard}"
    _sc_sanitize_into name "${raw_name:-$label}"
    _sc_sanitize_into version "$raw_version"
    _sc_sanitize_into raw_ver "${raw_raw_ver:-$version}"
    _sc_sanitize_into distro "${raw_distro:-$family}"
    _sc_sanitize_into extra "$raw_extra"

    [[ "$active" == "1" ]] || active="0"
    [[ "$is_default" == "1" ]] || is_default="0"

    local idx="${#TARGET_IDS[@]}"
    TARGET_BACKENDS+=("$backend")
    TARGET_IDS+=("$id")
    TARGET_ACTIVE+=("$active")
    TARGET_DEFAULT+=("$is_default")
    TARGET_LABELS+=("$label")
    TARGET_LOADERS+=("$loader")
    TARGET_PARTUUIDS+=("$partuuid")
    TARGET_OPTIONS+=("$options")
    TARGET_FAMILIES+=("$family")
    TARGET_FLAVORS+=("$flavor")
    TARGET_NAMES+=("$name")
    TARGET_VERSIONS+=("$version")
    TARGET_RAW_VERSIONS+=("$raw_ver")
    TARGET_DISTROS+=("$distro")
    TARGET_EXTRA+=("$extra")

    TARGET_ID_INDEX["${backend}|${id}"]="$idx"
    if [[ -z "${TARGET_ID_INDEX[$id]+x}" ]]; then
        TARGET_ID_INDEX["$id"]="$idx"
    fi
    if [[ -n "$partuuid" && -n "$loader" ]]; then
        local norm_ldr=""
        norm_ldr="$(_sc_norm_loader "$loader" 2>/dev/null || printf '%s' "$loader")"
        if [[ -z "${TARGET_LOADER_INDEX["${partuuid}|${norm_ldr,,}"]+x}" ]]; then
            TARGET_LOADER_INDEX["${partuuid}|${norm_ldr,,}"]="$idx"
        fi
    fi
    return 0
}

_sc_decode_efi_optional_data() {
    local raw="${1:-}"
    _sc_trim_into raw "$raw"
    [[ -n "$raw" ]] || return 0
    if [[ "$raw" == "rc" ]]; then
        return 0
    fi
    local re_rc='^(.*[^0-9a-fA-F])rc$'
    if [[ "$raw" =~ $re_rc ]]; then
        raw="${BASH_REMATCH[1]}"
        _sc_trim_into raw "$raw"
    fi
    [[ -n "$raw" ]] || return 0
    local re_hex1='^([0-9a-fA-F]{2})+0000$'
    local re_hex2='^(([0-9a-fA-F]{2}00)+)([0-9a-fA-F]{2})?$'
    if [[ "$raw" =~ $re_hex1 || "$raw" =~ $re_hex2 ]]; then
        local decoded=""
        decoded="$(run_binary_helper efivar-decode --hex "$raw" 2>/dev/null || true)"
        if [[ -n "$decoded" ]]; then
            printf '%s' "$decoded"
            return 0
        fi
        local hex_clean="${raw,,}"
        local idx=0 byte_hex="" byte_val=0 ch="" out=""
        for (( idx = 0; idx + 3 < ${#hex_clean}; idx += 4 )); do
            byte_hex="${hex_clean:idx:2}"
            [[ "$byte_hex" == "00" ]] && continue
            byte_val=$(( 16#$byte_hex ))
            if (( byte_val >= 32 && byte_val <= 126 )); then
                printf -v ch "\\x${byte_hex}"
                out+="$ch"
            elif (( byte_val == 9 || byte_val == 10 || byte_val == 13 )); then
                out+=" "
            fi
        done
        _sc_trim_into out "$out"
        printf '%s' "$out"
        return 0
    fi
    local clean=""
    _sc_sanitize_into clean "$raw"
    _sc_trim_into clean "$clean"
    printf '%s' "$clean"
}

_sc_classify_efi_manager() {
    local loader_lc="${1,,}"
    local label_lc="${2,,}"
    local pe_sig="${3,,}"
    if [[ "$pe_sig" == "systemd-boot" || "$loader_lc" == *"systemd-boot"* ]]; then
        printf 'sdboot'
        return 0
    fi
    if [[ "$pe_sig" == "refind" || "$loader_lc" == *"refind"* || "$label_lc" == *"refind"* ]]; then
        printf 'refind'
        return 0
    fi
    if [[ "$pe_sig" == "limine" || "$loader_lc" == *"limine"* || "$label_lc" == *"limine"* ]]; then
        printf 'limine'
        return 0
    fi
    if [[ "$pe_sig" == "grub" || "$loader_lc" == *"grub"* || "$loader_lc" == *"/shim"* || "$loader_lc" == *"/mmx64.efi"* || "$loader_lc" == *"/mmaa64.efi"* ]]; then
        printf 'grub'
        return 0
    fi
    return 1
}

_sc_is_windows_efi() {
    local loader_lc="${1,,}"
    local label_lc="${2,,}"
    if [[ "$loader_lc" == *"/efi/microsoft/boot/"* || "$loader_lc" == *"bootmgfw.efi"* || "$loader_lc" == *"bootmgr.efi"* ]]; then
        return 0
    fi
    if [[ "$label_lc" == *"windows boot manager"* ]]; then
        return 0
    fi
    return 1
}

_sc_detect_unix_efi_family() {
    local loader_lc="${1,,}"
    local label_lc="${2,,}"
    local hay="${loader_lc} ${label_lc}"
    if [[ "$hay" == *ghostbsd* ]]; then printf 'freebsd|GhostBSD'; return 0; fi
    if [[ "$hay" == *nomadbsd* ]]; then printf 'freebsd|NomadBSD'; return 0; fi
    if [[ "$hay" == *midnightbsd* ]]; then printf 'freebsd|MidnightBSD'; return 0; fi
    if [[ "$hay" == *hardenedbsd* ]]; then printf 'freebsd|HardenedBSD'; return 0; fi
    if [[ "$hay" == *opnsense* ]]; then printf 'freebsd|OPNsense'; return 0; fi
    if [[ "$hay" == *pfsense* ]]; then printf 'freebsd|pfSense'; return 0; fi
    if [[ "$hay" == *truenas* ]]; then printf 'freebsd|TrueNAS CORE'; return 0; fi
    if [[ "$hay" == *freebsd* ]]; then printf 'freebsd|FreeBSD'; return 0; fi
    if [[ "$hay" == *openbsd* ]]; then printf 'openbsd|OpenBSD'; return 0; fi
    if [[ "$hay" == *netbsd* ]]; then printf 'netbsd|NetBSD'; return 0; fi
    if [[ "$hay" == *dragonfly* ]]; then printf 'dragonfly|DragonFly BSD'; return 0; fi
    if [[ "$hay" == *openindiana* ]]; then printf 'illumos|OpenIndiana'; return 0; fi
    if [[ "$hay" == *omnios* ]]; then printf 'illumos|OmniOS'; return 0; fi
    if [[ "$hay" == *tribblix* ]]; then printf 'illumos|Tribblix'; return 0; fi
    if [[ "$hay" == *illumos* ]]; then printf 'illumos|illumos'; return 0; fi
    if [[ "$hay" == *solaris* ]]; then printf 'solaris|Oracle Solaris'; return 0; fi
    if [[ "$hay" == *haiku* ]]; then printf 'haiku|Haiku OS'; return 0; fi
    if [[ "$hay" == *redox* ]]; then printf 'redox|Redox OS'; return 0; fi
    if [[ "$hay" == *9front* ]]; then printf 'plan9|9front'; return 0; fi
    if [[ "$hay" == *plan9* || "$hay" == *"plan 9"* ]]; then printf 'plan9|Plan 9'; return 0; fi
    if [[ "$hay" == *minix* ]]; then printf 'minix|MINIX 3'; return 0; fi
    return 1
}

scan_efi_nvram_entries() {
    if [[ ! -d /sys/firmware/efi ]]; then
        EFI_OUTPUT_LOADED=1
        return 0
    fi
    local efi_cmd="${EFI_BIN:-}"
    if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
        efi_cmd="$(command -v efibootmgr 2>/dev/null || true)"
        [[ -n "$efi_cmd" ]] && EFI_BIN="$efi_cmd"
    fi
    if [[ -z "$efi_cmd" || ! -x "$efi_cmd" ]]; then
        EFI_OUTPUT_LOADED=1
        return 0
    fi

    local raw_out=""
    raw_out="$("$efi_cmd" -v 2>/dev/null || true)"
    if [[ -z "$raw_out" && $EUID -ne 0 ]] && declare -F run_priv_noninteractive >/dev/null 2>&1; then
        raw_out="$(run_priv_noninteractive "$efi_cmd" -v 2>/dev/null || true)"
    fi
    EFI_OUTPUT="$raw_out"
    EFI_OUTPUT_LOADED=1
    [[ -n "$raw_out" ]] || return 0

    local line="" first_order_id=""
    local -a boot_lines=()
    local re_cur='^BootCurrent:[[:space:]]*([0-9A-Fa-f]{4})'
    local re_nxt='^BootNext:[[:space:]]*([0-9A-Fa-f]{4})'
    local re_ord='^BootOrder:[[:space:]]*([0-9A-Fa-f,]+)'
    local re_ent='^Boot([0-9A-Fa-f]{4})(\*?)[[:space:]]+(.+)$'

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        if [[ "$line" =~ $re_cur ]]; then
            BOOT_CURRENT_ID="${BASH_REMATCH[1]^^}"
            EFI_CURRENT_ID="$BOOT_CURRENT_ID"
        elif [[ "$line" =~ $re_nxt ]]; then
            BOOT_NEXT_ID="${BASH_REMATCH[1]^^}"
        elif [[ "$line" =~ $re_ord ]]; then
            BOOT_ORDER_STR="${BASH_REMATCH[1]^^}"
            first_order_id="${BOOT_ORDER_STR%%,*}"
        elif [[ "$line" =~ $re_ent ]]; then
            boot_lines+=("$line")
        fi
    done <<< "$raw_out"

    (( ${#boot_lines[@]} > 0 )) || return 0

    local re_dp='[[:space:]]+(HD|PciRoot|Acpi|FvFile|VenHw|VenMedia|BBS|File|MemoryMapped|USB)\('
    local re_gpt='HD\(([0-9]+),GPT,([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}),'
    local re_mbr='HD\(([0-9]+),MBR,(0x[0-9A-Fa-f]+|[0-9A-Fa-f]+),'
    local re_file='File\(([^)]+)\)(.*)$'

    local boot_id="" active="" is_default="" rest="" label="" dp_part="" partuuid="" loader="" raw_tail="" options=""
    local resolved_efi="" pe_blob="" pe_sig="" pe_os_id="" pe_uname="" mgr_type="" unix_spec="" unix_fam="" unix_name=""
    local linux_blob="" l_distro="" l_name="" l_ver="" l_kern="" l_flav="" l_extra=""

    for line in "${boot_lines[@]}"; do
        [[ "$line" =~ $re_ent ]] || continue
        boot_id="${BASH_REMATCH[1]^^}"
        active="0"
        [[ "${BASH_REMATCH[2]}" == "*" ]] && active="1"
        is_default="0"
        [[ -n "$first_order_id" && "$boot_id" == "$first_order_id" ]] && is_default="1"
        rest="${BASH_REMATCH[3]}"

        if [[ "$rest" == *$'\t'* ]]; then
            label="${rest%%$'\t'*}"
            dp_part="${rest#*$'\t'}"
        elif [[ "$rest" =~ $re_dp ]]; then
            label="${rest%%"${BASH_REMATCH[0]}"*}"
            dp_part="${rest:${#label}}"
        else
            label="$rest"
            dp_part=""
        fi
        _sc_trim_into label "$label"

        partuuid=""
        if [[ "$dp_part" =~ $re_gpt ]]; then
            partuuid="${BASH_REMATCH[2],,}"
        elif [[ "$dp_part" =~ $re_mbr ]]; then
            local pnum="${BASH_REMATCH[1]}"
            local msig="${BASH_REMATCH[2],,}"
            msig="${msig#0x}"
            if [[ "$msig" =~ ^[0-9a-f]+$ && "$pnum" =~ ^[0-9]+$ ]]; then
                printf -v partuuid '%08x-%02d' "$(( 16#$msig ))" "$(( 10#$pnum ))"
            fi
        fi

        loader=""
        raw_tail=""
        options=""
        if [[ "$dp_part" =~ $re_file ]]; then
            loader="$(_sc_norm_loader "${BASH_REMATCH[1]}" 2>/dev/null || printf '%s' "${BASH_REMATCH[1]}")"
            raw_tail="${BASH_REMATCH[2]:-}"
            options="$(_sc_decode_efi_optional_data "$raw_tail")"
        fi

        pe_blob=""
        pe_sig=""
        pe_os_id=""
        pe_uname=""
        if [[ -n "$loader" && "${loader,,}" == *.efi ]]; then
            resolved_efi="$(resolve_esp_file "$partuuid" "$loader" 2>/dev/null || true)"
            if [[ -n "$resolved_efi" && -r "$resolved_efi" ]]; then
                pe_blob="$(extract_pe_details "$resolved_efi" 2>/dev/null || true)"
                if [[ -n "$pe_blob" ]]; then
                    pe_sig="$(_sc_kv_get "$pe_blob" "LOADER_SIG" 2>/dev/null || true)"
                    pe_os_id="$(_sc_kv_get "$pe_blob" "OS_ID" 2>/dev/null || true)"
                    pe_uname="$(_sc_kv_get "$pe_blob" "UNAME" 2>/dev/null || true)"
                fi
            fi
        fi

        mgr_type="$(_sc_classify_efi_manager "$loader" "$label" "$pe_sig" 2>/dev/null || true)"
        if [[ -n "$mgr_type" ]]; then
            case "$mgr_type" in
                sdboot)
                    if [[ -z "${SDBOOT_MANAGER_ID:-}" || "$is_default" == "1" ]]; then
                        SDBOOT_MANAGER_ID="$boot_id"
                        SDBOOT_MANAGER_PARTUUID="$partuuid"
                    fi
                    [[ "$active" == "1" ]] && SDBOOT_MANAGER_ACTIVE="1"
                    scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                        "linux" "bootmgr" "${label:-systemd-boot}" "" "" "systemd-boot" "manager=sdboot;efi_id=${boot_id}"
                    ;;
                grub)
                    if [[ -z "${GRUB_MANAGER_ID:-}" || "$is_default" == "1" ]]; then
                        GRUB_MANAGER_ID="$boot_id"
                        GRUB_MANAGER_ACTIVE="$active"
                        GRUB_MANAGER_PARTUUID="$partuuid"
                        GRUB_MANAGER_LOADER="$loader"
                    fi
                    scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                        "linux" "bootmgr" "${label:-GRUB Boot Manager}" "" "" "grub" "manager=grub;efi_id=${boot_id}"
                    ;;
                refind)
                    if [[ -z "${REFIND_MANAGER_ID:-}" || "$is_default" == "1" ]]; then
                        REFIND_MANAGER_ID="$boot_id"
                        REFIND_MANAGER_ACTIVE="$active"
                        REFIND_MANAGER_PARTUUID="$partuuid"
                        REFIND_MANAGER_LOADER="$loader"
                    fi
                    scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                        "linux" "bootmgr" "${label:-rEFInd Boot Manager}" "" "" "refind" "manager=refind;efi_id=${boot_id}"
                    ;;
                limine)
                    [[ -z "${LIMINE_MANAGER_ID:-}" || "$is_default" == "1" ]] && LIMINE_MANAGER_ID="$boot_id"
                    [[ "$active" == "1" ]] && LIMINE_MANAGER_ACTIVE="1"
                    scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                        "linux" "bootmgr" "${label:-Limine Boot Manager}" "" "" "limine" "manager=limine;efi_id=${boot_id}"
                    ;;
            esac
            continue
        fi

        if _sc_is_windows_efi "$loader" "$label"; then
            local win_registered=0
            local loader_lc="${loader,,}"
            if [[ ! "$loader_lc" =~ /iso-[0-9a-f]{8}/ ]] && declare -F discover_windows_bcd_targets >/dev/null 2>&1; then
                if discover_windows_bcd_targets --register "$partuuid" "$boot_id" "$active" "$is_default" "$label" "$loader"; then
                    win_registered=1
                    scanners_sync_parallel_arrays
                    if [[ -n "$partuuid" && -n "$loader" ]]; then
                        TARGET_LOADER_INDEX["${partuuid}|${loader,,}"]="$(( ${#TARGET_IDS[@]} - 1 ))"
                    fi
                fi
            fi
            if (( win_registered == 0 )); then
                local win_info="" w_name="$label" w_ver="" w_os="windows" w_extra="efi_id=${boot_id}" w_guid="" w_flav="desktop"
                if declare -F enrich_windows_efi_entry >/dev/null 2>&1; then
                    win_info="$(enrich_windows_efi_entry "$partuuid" "$loader" "$label" 2>/dev/null || true)"
                    if [[ -n "$win_info" ]]; then
                        w_name="$(_sc_kv_get "$win_info" "DISPLAY_NAME" 2>/dev/null || printf '%s' "$label")"
                        w_ver="$(_sc_kv_get "$win_info" "VERSION" 2>/dev/null || true)"
                        w_os="$(_sc_kv_get "$win_info" "OS_NAME" 2>/dev/null || printf 'windows')"
                        w_guid="$(_sc_kv_get "$win_info" "BCD_GUID" 2>/dev/null || true)"
                        w_extra="$(_sc_kv_get "$win_info" "EXTRA" 2>/dev/null || printf 'efi_id=%s' "$boot_id")"
                        [[ "${w_os,,}" == *server* ]] && w_flav="server"
                        if [[ "$loader_lc" =~ /iso-[0-9a-f]{8}/ ]]; then
                            w_extra="isolated_win=1;efi_id=${boot_id}${w_guid:+;bcd_guid=${w_guid}}${w_extra:+;${w_extra}}"
                        elif [[ "$w_extra" != *"efi_id="* ]]; then
                            w_extra="efi_id=${boot_id};${w_extra}"
                        fi
                    fi
                fi
                scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                    "windows" "$w_flav" "${w_name:-Windows}" "$w_ver" "$w_ver" "$w_os" "$w_extra"
            fi
            continue
        fi

        if declare -F is_macos_efi_loader >/dev/null 2>&1 && is_macos_efi_loader "$loader" "$label"; then
            local mac_registered=0
            if declare -F discover_macos_targets >/dev/null 2>&1; then
                if discover_macos_targets --register "$partuuid" "$boot_id" "$active" "$is_default" "$label" "$loader"; then
                    mac_registered=1
                    scanners_sync_parallel_arrays
                    if [[ -n "$partuuid" && -n "$loader" ]]; then
                        TARGET_LOADER_INDEX["${partuuid}|${loader,,}"]="$(( ${#TARGET_IDS[@]} - 1 ))"
                    fi
                fi
            fi
            if (( mac_registered == 0 )); then
                local mac_info="" m_name="$label" m_ver="" m_os="macos" m_flav="desktop" m_extra="efi_id=${boot_id}"
                if declare -F enrich_macos_efi_entry >/dev/null 2>&1; then
                    mac_info="$(enrich_macos_efi_entry "$partuuid" "$loader" "$label" "" 2>/dev/null || true)"
                    if [[ -n "$mac_info" ]]; then
                        m_name="$(_sc_kv_get "$mac_info" "DISPLAY_NAME" 2>/dev/null || printf '%s' "$label")"
                        m_ver="$(_sc_kv_get "$mac_info" "VERSION" 2>/dev/null || true)"
                        m_os="$(_sc_kv_get "$mac_info" "OS_NAME" 2>/dev/null || printf 'macos')"
                        m_flav="$(_sc_kv_get "$mac_info" "FLAVOR" 2>/dev/null || printf 'desktop')"
                        m_extra="$(_sc_kv_get "$mac_info" "EXTRA" 2>/dev/null || printf 'efi_id=%s' "$boot_id")"
                    fi
                fi
                scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                    "macos" "$m_flav" "${m_name:-macOS}" "$m_ver" "$m_ver" "$m_os" "$m_extra"
            fi
            continue
        fi

        unix_spec="$(_sc_detect_unix_efi_family "$loader" "$label" 2>/dev/null || true)"
        if [[ -n "$unix_spec" ]]; then
            unix_fam="${unix_spec%%|*}"
            unix_name="${unix_spec#*|}"
            scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                "unix" "standard" "$unix_name" "" "" "$unix_fam" "efi_id=${boot_id}"
            continue
        fi

        local lbl_lc="${label,,}"
        local ldr_lc="${loader,,}"
        if [[ "$lbl_lc" == *"uefi firmware"* || "$lbl_lc" == *"bios setup"* || "$lbl_lc" == *"system setup"* || "$ldr_lc" == *"uiapp"* ]]; then
            scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                "firmware" "firmware" "${label:-UEFI Firmware Settings}" "" "" "uefi" "efi_id=${boot_id}"
            continue
        fi
        if [[ "$lbl_lc" == *"efi shell"* || "$lbl_lc" == *"uefi shell"* || "$ldr_lc" == *"shellx64.efi"* || "$ldr_lc" == *"shellaa64.efi"* || "$ldr_lc" == *"/shell.efi"* ]]; then
            scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                "tool" "shell" "${label:-UEFI Shell}" "" "" "uefi-shell" "efi_id=${boot_id}"
            continue
        fi
        if [[ "$lbl_lc" == *"memtest"* || "$ldr_lc" == *"memtest"* ]]; then
            scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                "tool" "diagnostic" "${label:-Memtest86+}" "" "" "memtest" "efi_id=${boot_id}"
            continue
        fi

        if [[ -n "$pe_os_id" || -n "$pe_uname" ]] || { declare -F is_linux_boot_entry >/dev/null 2>&1 && is_linux_boot_entry "$label" "$loader" "$partuuid" "$options"; }; then
            linux_blob=""
            if declare -F detect_linux_target_into >/dev/null 2>&1 && detect_linux_target_into "$label" "$loader" "$partuuid" "$options" "" linux_blob; then
                l_distro="$(_sc_kv_get "$linux_blob" "DISTRO" 2>/dev/null || printf 'linux')"
                l_name="$(_sc_kv_get "$linux_blob" "NAME" 2>/dev/null || printf '%s' "$label")"
                l_ver="$(_sc_kv_get "$linux_blob" "VERSION" 2>/dev/null || true)"
                l_kern="$(_sc_kv_get "$linux_blob" "KERNEL" 2>/dev/null || true)"
                l_flav="$(_sc_kv_get "$linux_blob" "FLAVOR" 2>/dev/null || printf 'standard')"
                l_extra="$(_sc_kv_get "$linux_blob" "EXTRA" 2>/dev/null || true)"
                scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
                    "linux" "$l_flav" "${l_name:-$label}" "$l_ver" "${l_kern:-$l_ver}" "$l_distro" "efi_id=${boot_id}${l_extra:+;${l_extra}}"
                continue
            fi
        fi

        scanners_register_target "uefi" "$boot_id" "$active" "$is_default" "$label" "$loader" "$partuuid" "$options" \
            "unknown" "efi" "${label:-Boot${boot_id}}" "" "" "efi" "efi_id=${boot_id}"
    done
}

_sc_read_sdboot_efivar() {
    local var_name="$1"
    local path="/sys/firmware/efi/efivars/${var_name}-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
    [[ -r "$path" ]] || return 1
    local val=""
    val="$(run_binary_helper efivar-decode --file "$path" --skip-attrs 2>/dev/null || true)"
    if [[ -z "$val" ]]; then
        val="$(tail -c +5 -- "$path" 2>/dev/null | tr -d '\0' | tr -d '\r\n' || true)"
    fi
    _sc_trim_into val "$val"
    [[ -n "$val" ]] || return 1
    printf '%s' "$val"
}

scan_systemd_boot_entries() {
    if [[ -z "${SDBOOT_CURRENT_ID:-}" ]]; then
        SDBOOT_CURRENT_ID="$(_sc_read_sdboot_efivar "LoaderEntrySelected" 2>/dev/null || true)"
    fi

    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi
    (( ${#ESP_MOUNTS_CACHE[@]} > 0 )) || return 0

    local -a ordered_esps=()
    local -A seen_esp=()
    local esp="" esp_pu=""
    if [[ -n "${SDBOOT_MANAGER_PARTUUID:-}" ]] && declare -F get_partuuid_device_into >/dev/null 2>&1; then
        local mgr_dev="" mgr_mnt=""
        if get_partuuid_device_into mgr_dev "$SDBOOT_MANAGER_PARTUUID" && declare -F find_partition_mount_into >/dev/null 2>&1; then
            if find_partition_mount_into mgr_mnt "$mgr_dev" && [[ -d "$mgr_mnt" ]]; then
                ordered_esps+=("$mgr_mnt")
                seen_esp["$mgr_mnt"]=1
            fi
        fi
    fi
    for esp in "${ESP_MOUNTS_CACHE[@]}"; do
        if [[ -d "$esp" && -z "${seen_esp[$esp]+x}" ]]; then
            seen_esp["$esp"]=1
            ordered_esps+=("$esp")
        fi
    done
    (( ${#ordered_esps[@]} > 0 )) || return 0

    local loader_conf="" entries_dir="" line="" key="" val="" default_pat=""
    local entry_file="" entry_id="" title="" version="" linux_rel="" efi_rel="" options="" initrds=""
    local is_def="0" resolved_kernel="" linux_blob="" l_distro="" l_name="" l_ver="" l_kern="" l_flav="" l_extra=""
    local mgr_extra=""
    [[ -n "${SDBOOT_MANAGER_ID:-}" ]] && mgr_extra=";uefi_id=${SDBOOT_MANAGER_ID}"
    local -A registered_ukis=()

    for esp in "${ordered_esps[@]}"; do
        esp_pu=""
        if declare -F get_mount_partuuid_into >/dev/null 2>&1; then
            get_mount_partuuid_into esp_pu "$esp" || true
        fi

        loader_conf=""
        if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
            resolve_case_insensitive_file_into loader_conf "$esp" "loader/loader.conf" || true
        elif [[ -r "${esp}/loader/loader.conf" ]]; then
            loader_conf="${esp}/loader/loader.conf"
        fi

        entries_dir=""
        if [[ -d "${esp}/loader/entries" ]]; then
            entries_dir="${esp}/loader/entries"
        elif [[ -d "${esp}/LOADER/ENTRIES" ]]; then
            entries_dir="${esp}/LOADER/ENTRIES"
        fi

        [[ -n "$loader_conf" || -n "$entries_dir" || -n "${SDBOOT_MANAGER_ID:-}" ]] || continue

        default_pat=""
        if [[ -n "$loader_conf" && -r "$loader_conf" ]]; then
            while IFS= read -r line || [[ -n "$line" ]]; do
                line="${line%%#*}"
                _sc_trim_into line "$line"
                [[ -n "$line" ]] || continue
                key="${line%%[[:space:]]*}"
                val="${line#"$key"}"
                _sc_trim_into val "$val"
                val="${val%\"}"
                val="${val#\"}"
                if [[ "${key,,}" == "default" && -n "$val" ]]; then
                    default_pat="$val"
                fi
            done < "$loader_conf"
        fi
        if [[ "$default_pat" == "@saved" ]]; then
            default_pat="$(_sc_read_sdboot_efivar "LoaderEntryDefault" 2>/dev/null || true)"
        fi

        if [[ -n "$entries_dir" && -d "$entries_dir" ]]; then
            local -a conf_files=()
            while IFS= read -r entry_file; do
                [[ -n "$entry_file" ]] && conf_files+=("$entry_file")
            done < <(find "$entries_dir" -maxdepth 1 -type f \( -iname '*.conf' \) 2>/dev/null | LC_ALL=C sort)

            if (( ${#conf_files[@]} > 0 )); then
                for entry_file in "${conf_files[@]}"; do
                    entry_id="${entry_file##*/}"
                    title=""
                    version=""
                    linux_rel=""
                    efi_rel=""
                    options=""
                    initrds=""
                    while IFS= read -r line || [[ -n "$line" ]]; do
                        line="${line%%#*}"
                        _sc_trim_into line "$line"
                        [[ -n "$line" ]] || continue
                        key="${line%%[[:space:]]*}"
                        val="${line#"$key"}"
                        _sc_trim_into val "$val"
                        case "${key,,}" in
                            title) title="$val" ;;
                            version) version="$val" ;;
                            linux) linux_rel="$val" ;;
                            efi) efi_rel="$val" ;;
                            initrd)
                                val="${val%\"}"
                                val="${val#\"}"
                                val="${val//\\//}"
                                if [[ -n "$val" ]]; then
                                    [[ "$val" == /* ]] || val="/${val}"
                                    if [[ -n "$initrds" ]]; then
                                        initrds="${initrds},${val}"
                                    else
                                        initrds="$val"
                                    fi
                                fi
                                ;;
                            options)
                                if [[ -n "$options" ]]; then
                                    options="${options} ${val}"
                                else
                                    options="$val"
                                fi
                                ;;
                        esac
                    done < "$entry_file"

                    [[ -n "$linux_rel" || -n "$efi_rel" ]] || continue
                    local active_loader="${efi_rel:-$linux_rel}"
                    active_loader="$(_sc_norm_loader "$active_loader" 2>/dev/null || printf '%s' "$active_loader")"
                    registered_ukis["${esp_pu}|${active_loader,,}"]=1

                    is_def="0"
                    if [[ -n "$default_pat" ]]; then
                        if [[ "$entry_id" == "$default_pat" || "${entry_id%.conf}" == "$default_pat" || "$entry_id" == $default_pat || "${entry_id%.conf}" == $default_pat ]]; then
                            is_def="1"
                        fi
                    fi

                    resolved_kernel=""
                    if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
                        resolve_case_insensitive_file_into resolved_kernel "$esp" "$active_loader" || true
                    fi

                    local initrd_extra=""
                    [[ -n "$initrds" ]] && initrd_extra=";initrd=${initrds}"

                    linux_blob=""
                    if declare -F detect_linux_target_into >/dev/null 2>&1 && detect_linux_target_into "${title:-$entry_id}" "$active_loader" "$esp_pu" "$options" "$resolved_kernel" linux_blob; then
                        l_distro="$(_sc_kv_get "$linux_blob" "DISTRO" 2>/dev/null || printf 'linux')"
                        l_name="$(_sc_kv_get "$linux_blob" "NAME" 2>/dev/null || printf '%s' "${title:-$entry_id}")"
                        l_ver="$(_sc_kv_get "$linux_blob" "VERSION" 2>/dev/null || printf '%s' "$version")"
                        l_kern="$(_sc_kv_get "$linux_blob" "KERNEL" 2>/dev/null || printf '%s' "$version")"
                        l_flav="$(_sc_kv_get "$linux_blob" "FLAVOR" 2>/dev/null || printf 'standard')"
                        l_extra="$(_sc_kv_get "$linux_blob" "EXTRA" 2>/dev/null || true)"
                        scanners_register_target "sdboot" "$entry_id" "1" "$is_def" "${title:-$entry_id}" "$active_loader" "$esp_pu" "$options" \
                            "linux" "$l_flav" "${l_name:-${title:-$entry_id}}" "${l_ver:-$version}" "${l_kern:-$version}" "$l_distro" "esp_partuuid=${esp_pu}${mgr_extra}${initrd_extra}${l_extra:+;${l_extra}}"
                    else
                        scanners_register_target "sdboot" "$entry_id" "1" "$is_def" "${title:-$entry_id}" "$active_loader" "$esp_pu" "$options" \
                            "linux" "standard" "${title:-$entry_id}" "$version" "$version" "linux" "esp_partuuid=${esp_pu}${mgr_extra}${initrd_extra}"
                    fi
                done
            fi
        fi

        local uki_dir=""
        if [[ -d "${esp}/EFI/Linux" ]]; then
            uki_dir="${esp}/EFI/Linux"
        elif [[ -d "${esp}/efi/linux" ]]; then
            uki_dir="${esp}/efi/linux"
        fi
        if [[ -n "$uki_dir" && -d "$uki_dir" ]]; then
            local uki_file="" uki_rel="" uki_id=""
            while IFS= read -r uki_file; do
                [[ -n "$uki_file" ]] || continue
                uki_id="${uki_file##*/}"
                uki_rel="/EFI/Linux/${uki_id}"
                [[ -z "${registered_ukis["${esp_pu}|${uki_rel,,}"]+x}" ]] || continue
                registered_ukis["${esp_pu}|${uki_rel,,}"]=1
                is_def="0"
                if [[ -n "$default_pat" && ( "$uki_id" == "$default_pat" || "${uki_id%.efi}" == "$default_pat" || "$uki_id" == $default_pat ) ]]; then
                    is_def="1"
                fi
                linux_blob=""
                if declare -F detect_linux_target_into >/dev/null 2>&1 && detect_linux_target_into "$uki_id" "$uki_rel" "$esp_pu" "" "$uki_file" linux_blob; then
                    l_distro="$(_sc_kv_get "$linux_blob" "DISTRO" 2>/dev/null || printf 'linux')"
                    l_name="$(_sc_kv_get "$linux_blob" "NAME" 2>/dev/null || printf '%s' "$uki_id")"
                    l_ver="$(_sc_kv_get "$linux_blob" "VERSION" 2>/dev/null || true)"
                    l_kern="$(_sc_kv_get "$linux_blob" "KERNEL" 2>/dev/null || true)"
                    l_flav="$(_sc_kv_get "$linux_blob" "FLAVOR" 2>/dev/null || printf 'standard')"
                    l_extra="$(_sc_kv_get "$linux_blob" "EXTRA" 2>/dev/null || true)"
                    scanners_register_target "sdboot" "$uki_id" "1" "$is_def" "${l_name:-$uki_id}" "$uki_rel" "$esp_pu" "" \
                        "linux" "$l_flav" "${l_name:-$uki_id}" "$l_ver" "${l_kern:-$l_ver}" "$l_distro" "auto_uki=1;esp_partuuid=${esp_pu}${mgr_extra}${l_extra:+;${l_extra}}"
                fi
            done < <(find "$uki_dir" -maxdepth 1 -type f \( -iname '*.efi' -o -iname '*.uki' \) 2>/dev/null | LC_ALL=C sort)
        fi
    done
}

_sc_read_grubenv_default() {
    local env_file="$1"
    [[ -f "$env_file" && -r "$env_file" ]] || return 1
    local line="" saved="" next=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ "${line:0:1}" == "#" ]] && continue
        if [[ "$line" == saved_entry=* ]]; then
            saved="${line#saved_entry=}"
        elif [[ "$line" == next_entry=* ]]; then
            next="${line#next_entry=}"
        fi
    done < "$env_file"
    if [[ -n "$next" ]]; then
        printf '%s' "$next"
        return 0
    fi
    if [[ -n "$saved" ]]; then
        printf '%s' "$saved"
        return 0
    fi
    return 1
}

scan_grub_entries() {
    local -a cand_cfgs=(
        "/boot/grub/grub.cfg"
        "/boot/grub2/grub.cfg"
    )
    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi
    local esp="" rel="" resolved=""
    local -a esp_grub_rels=(
        "EFI/grub/grub.cfg"
        "EFI/BOOT/grub.cfg"
        "EFI/ubuntu/grub.cfg"
        "EFI/debian/grub.cfg"
        "EFI/fedora/grub.cfg"
        "EFI/arch/grub.cfg"
        "EFI/manjaro/grub.cfg"
        "EFI/opensuse/grub.cfg"
        "EFI/linuxmint/grub.cfg"
        "EFI/pop/grub.cfg"
        "EFI/centos/grub.cfg"
        "EFI/rocky/grub.cfg"
        "EFI/almalinux/grub.cfg"
        "EFI/endeavouros/grub.cfg"
        "EFI/cachyos/grub.cfg"
        "grub/grub.cfg"
        "grub2/grub.cfg"
    )
    if (( ${#ESP_MOUNTS_CACHE[@]} > 0 )); then
        for esp in "${ESP_MOUNTS_CACHE[@]}"; do
            [[ -d "$esp" ]] || continue
            for rel in "${esp_grub_rels[@]}"; do
                resolved=""
                if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
                    resolve_case_insensitive_file_into resolved "$esp" "$rel" || true
                elif [[ -r "${esp}/${rel}" ]]; then
                    resolved="${esp}/${rel}"
                fi
                [[ -n "$resolved" ]] && cand_cfgs+=("$resolved")
            done
        done
    fi

    local -A seen_cfgs=()
    local cfg="" real_cfg="" cfg_dir="" cfg_pu="" saved_def="" parsed_rows="" row=""
    local full_id="" title="" kernel="" kernel_clean="" options="" chainloader="" s_uuid="" s_partuuid="" sub_prefix=""
    local entry_idx=0 target_pu="" resolved_dev="" is_def="0"
    local linux_blob="" l_distro="" l_name="" l_ver="" l_kern="" l_flav="" l_extra=""
    local mgr_extra=""
    [[ -n "${GRUB_MANAGER_ID:-}" ]] && mgr_extra=";uefi_id=${GRUB_MANAGER_ID}"
    local re_grub_dev='^\([^)]*\)(/.*)$'

    for cfg in "${cand_cfgs[@]}"; do
        [[ -f "$cfg" && -r "$cfg" && -s "$cfg" ]] || continue
        real_cfg="$(readlink -f -- "$cfg" 2>/dev/null || printf '%s' "$cfg")"
        [[ -z "${seen_cfgs[$real_cfg]+x}" ]] || continue
        seen_cfgs["$real_cfg"]=1

        cfg_pu=""
        if declare -F get_mount_partuuid_into >/dev/null 2>&1; then
            get_mount_partuuid_into cfg_pu "$real_cfg" || true
        fi

        cfg_dir="${real_cfg%/*}"
        saved_def="$(_sc_read_grubenv_default "${cfg_dir}/grubenv" 2>/dev/null || true)"
        if [[ -z "$saved_def" && -r "/boot/grub/grubenv" ]]; then
            saved_def="$(_sc_read_grubenv_default "/boot/grub/grubenv" 2>/dev/null || true)"
        fi
        if [[ -z "$saved_def" && -r "/boot/grub2/grubenv" ]]; then
            saved_def="$(_sc_read_grubenv_default "/boot/grub2/grubenv" 2>/dev/null || true)"
        fi

        parsed_rows="$(run_binary_helper grub-parse "$real_cfg" 2>/dev/null || true)"
        [[ -n "$parsed_rows" ]] || continue

        entry_idx=0
        while IFS= read -r row || [[ -n "$row" ]]; do
            [[ -n "$row" ]] || continue
            full_id="" title="" kernel="" options="" chainloader="" s_uuid="" s_partuuid="" sub_prefix=""
            IFS="$SCANNERS_US" read -r full_id title kernel options chainloader s_uuid s_partuuid sub_prefix <<< "$row"
            [[ -n "$full_id" || -n "$title" ]] || continue
            [[ -n "$full_id" ]] || full_id="$title"

            is_def="0"
            if [[ -n "$saved_def" ]]; then
                if [[ "$saved_def" == "$full_id" || "$saved_def" == "$title" || "$saved_def" == "$entry_idx" ]]; then
                    is_def="1"
                fi
            elif (( entry_idx == 0 )); then
                is_def="1"
            fi
            entry_idx=$(( entry_idx + 1 ))

            target_pu=""
            if [[ -n "$s_partuuid" ]]; then
                target_pu="$(_sc_norm_uuid "$s_partuuid" 2>/dev/null || printf '%s' "${s_partuuid,,}")"
            fi
            if [[ -z "$target_pu" && -n "$s_uuid" ]] && declare -F resolve_root_spec_device_into >/dev/null 2>&1; then
                resolved_dev=""
                if resolve_root_spec_device_into resolved_dev "UUID=${s_uuid}" && [[ -n "$resolved_dev" ]]; then
                    if declare -F get_device_partuuid_into >/dev/null 2>&1; then
                        get_device_partuuid_into target_pu "$resolved_dev" || true
                    fi
                fi
            fi
            [[ -n "$target_pu" ]] || target_pu="$cfg_pu"

            local title_lc="${title,,}"
            local chain_lc="${chainloader,,}"
            if [[ "$title_lc" == *"uefi firmware"* || "$title_lc" == *"system setup"* ]]; then
                scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "$chainloader" "$target_pu" "$options" \
                    "firmware" "firmware" "$title" "" "" "uefi" "grub_cfg=${real_cfg}${mgr_extra}"
                continue
            fi
            if [[ "$title_lc" == *"memtest"* || "$kernel" == *memtest* ]]; then
                scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "${chainloader:-$kernel}" "$target_pu" "$options" \
                    "tool" "diagnostic" "$title" "" "" "memtest" "grub_cfg=${real_cfg}${mgr_extra}"
                continue
            fi

            if [[ -n "$chainloader" ]]; then
                if _sc_is_windows_efi "$chain_lc" "$title_lc" || [[ "$title_lc" == *windows* ]]; then
                    scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "$chainloader" "$target_pu" "$options" \
                        "windows" "desktop" "${title:-Windows}" "" "" "windows" "grub_cfg=${real_cfg}${mgr_extra}"
                elif declare -F is_macos_efi_loader >/dev/null 2>&1 && is_macos_efi_loader "$chainloader" "$title"; then
                    scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "$chainloader" "$target_pu" "$options" \
                        "macos" "desktop" "${title:-macOS}" "" "" "macos" "grub_cfg=${real_cfg}${mgr_extra}"
                else
                    local u_spec=""
                    u_spec="$(_sc_detect_unix_efi_family "$chainloader" "$title" 2>/dev/null || true)"
                    if [[ -n "$u_spec" ]]; then
                        scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "$chainloader" "$target_pu" "$options" \
                            "unix" "standard" "${u_spec#*|}" "" "" "${u_spec%%|*}" "grub_cfg=${real_cfg}${mgr_extra}"
                    else
                        scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "$chainloader" "$target_pu" "$options" \
                            "unknown" "chainload" "$title" "" "" "efi" "grub_cfg=${real_cfg}${mgr_extra}"
                    fi
                fi
                continue
            fi

            if [[ -n "$kernel" ]]; then
                kernel_clean="$kernel"
                if [[ "$kernel_clean" =~ $re_grub_dev ]]; then
                    kernel_clean="${BASH_REMATCH[1]}"
                fi
                if [[ "$kernel_clean" == /@/* ]]; then
                    kernel_clean="/${kernel_clean#/@/}"
                elif [[ "$kernel_clean" == /@boot/* ]]; then
                    kernel_clean="/boot/${kernel_clean#/@boot/}"
                fi
                local local_kernel=""
                if [[ -f "$kernel_clean" && -r "$kernel_clean" ]]; then
                    local_kernel="$kernel_clean"
                elif [[ -f "/boot/${kernel_clean#/}" && -r "/boot/${kernel_clean#/}" ]]; then
                    local_kernel="/boot/${kernel_clean#/}"
                fi
                linux_blob=""
                if declare -F detect_linux_target_into >/dev/null 2>&1 && detect_linux_target_into "$title" "$kernel_clean" "$target_pu" "$options" "$local_kernel" linux_blob; then
                    l_distro="$(_sc_kv_get "$linux_blob" "DISTRO" 2>/dev/null || printf 'linux')"
                    l_name="$(_sc_kv_get "$linux_blob" "NAME" 2>/dev/null || printf '%s' "$title")"
                    l_ver="$(_sc_kv_get "$linux_blob" "VERSION" 2>/dev/null || true)"
                    l_kern="$(_sc_kv_get "$linux_blob" "KERNEL" 2>/dev/null || true)"
                    l_flav="$(_sc_kv_get "$linux_blob" "FLAVOR" 2>/dev/null || printf 'standard')"
                    l_extra="$(_sc_kv_get "$linux_blob" "EXTRA" 2>/dev/null || true)"
                    scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "$kernel_clean" "$target_pu" "$options" \
                        "linux" "$l_flav" "${title:-$l_name}" "$l_ver" "${l_kern:-$l_ver}" "$l_distro" "grub_cfg=${real_cfg}${mgr_extra}${l_extra:+;${l_extra}}"
                else
                    scanners_register_target "grub" "$full_id" "1" "$is_def" "$title" "$kernel_clean" "$target_pu" "$options" \
                        "linux" "standard" "$title" "" "" "linux" "grub_cfg=${real_cfg}${mgr_extra}"
                fi
            fi
        done <<< "$parsed_rows"
    done
}

scan_refind_entries() {
    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi
    (( ${#ESP_MOUNTS_CACHE[@]} > 0 )) || return 0

    local -a cand_confs=()
    local esp="" rel="" resolved=""
    for esp in "${ESP_MOUNTS_CACHE[@]}"; do
        [[ -d "$esp" ]] || continue
        for rel in "EFI/refind/refind.conf" "EFI/BOOT/refind.conf"; do
            resolved=""
            if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
                resolve_case_insensitive_file_into resolved "$esp" "$rel" || true
            elif [[ -r "${esp}/${rel}" ]]; then
                resolved="${esp}/${rel}"
            fi
            [[ -n "$resolved" ]] && cand_confs+=("$resolved")
        done
    done
    (( ${#cand_confs[@]} > 0 )) || return 0

    local -A seen_confs=()
    local conf="" real_conf="" esp_pu="" parsed_rows="" row=""
    local title="" loader="" options="" volume="" ostype="" disabled=""
    local target_pu="" resolved_dev="" entry_id="" idx=0
    local linux_blob="" l_distro="" l_name="" l_ver="" l_kern="" l_flav="" l_extra=""
    local mgr_extra=""
    [[ -n "${REFIND_MANAGER_ID:-}" ]] && mgr_extra=";efi_id=${REFIND_MANAGER_ID}"

    for conf in "${cand_confs[@]}"; do
        [[ -f "$conf" && -r "$conf" && -s "$conf" ]] || continue
        real_conf="$(readlink -f -- "$conf" 2>/dev/null || printf '%s' "$conf")"
        [[ -z "${seen_confs[$real_conf]+x}" ]] || continue
        seen_confs["$real_conf"]=1

        esp_pu=""
        if declare -F get_mount_partuuid_into >/dev/null 2>&1; then
            get_mount_partuuid_into esp_pu "$real_conf" || true
        fi

        parsed_rows="$(run_binary_helper refind-parse "$real_conf" 2>/dev/null || true)"
        [[ -n "$parsed_rows" ]] || continue

        while IFS= read -r row || [[ -n "$row" ]]; do
            [[ -n "$row" ]] || continue
            title="" loader="" options="" volume="" ostype="" disabled=""
            IFS="$SCANNERS_US" read -r title loader options volume ostype disabled <<< "$row"
            [[ "$disabled" == "1" ]] && continue
            [[ -n "$title" || -n "$loader" ]] || continue

            idx=$(( idx + 1 ))
            entry_id="${title:-refind-${idx}}"
            target_pu="$esp_pu"
            if [[ -n "$volume" ]]; then
                local norm_v=""
                norm_v="$(_sc_norm_uuid "$volume" 2>/dev/null || true)"
                if [[ -n "$norm_v" ]]; then
                    target_pu="$norm_v"
                elif declare -F resolve_root_spec_device_into >/dev/null 2>&1; then
                    resolved_dev=""
                    if resolve_root_spec_device_into resolved_dev "PARTLABEL=${volume}" || \
                       resolve_root_spec_device_into resolved_dev "LABEL=${volume}" || \
                       resolve_root_spec_device_into resolved_dev "UUID=${volume}"; then
                        if declare -F get_device_partuuid_into >/dev/null 2>&1; then
                            get_device_partuuid_into target_pu "$resolved_dev" || true
                        fi
                    fi
                fi
            fi

            local os_lc="${ostype,,}"
            local ldr_norm=""
            ldr_norm="$(_sc_norm_loader "$loader" 2>/dev/null || printf '%s' "$loader")"

            if [[ "$os_lc" == "windows" ]] || _sc_is_windows_efi "$ldr_norm" "$title"; then
                scanners_register_target "refind" "$entry_id" "1" "0" "${title:-Windows}" "$ldr_norm" "$target_pu" "$options" \
                    "windows" "desktop" "${title:-Windows}" "" "" "windows" "refind_conf=${real_conf}${mgr_extra}"
            elif [[ "$os_lc" == "macos" ]] || { declare -F is_macos_efi_loader >/dev/null 2>&1 && is_macos_efi_loader "$ldr_norm" "$title"; }; then
                scanners_register_target "refind" "$entry_id" "1" "0" "${title:-macOS}" "$ldr_norm" "$target_pu" "$options" \
                    "macos" "desktop" "${title:-macOS}" "" "" "macos" "refind_conf=${real_conf}${mgr_extra}"
            else
                local u_spec=""
                u_spec="$(_sc_detect_unix_efi_family "$ldr_norm" "$title" 2>/dev/null || true)"
                if [[ -n "$u_spec" ]]; then
                    scanners_register_target "refind" "$entry_id" "1" "0" "${title:-${u_spec#*|}}" "$ldr_norm" "$target_pu" "$options" \
                        "unix" "standard" "${u_spec#*|}" "" "" "${u_spec%%|*}" "refind_conf=${real_conf}${mgr_extra}"
                elif declare -F detect_linux_target_into >/dev/null 2>&1 && detect_linux_target_into "$title" "$ldr_norm" "$target_pu" "$options" "" linux_blob; then
                    l_distro="$(_sc_kv_get "$linux_blob" "DISTRO" 2>/dev/null || printf 'linux')"
                    l_name="$(_sc_kv_get "$linux_blob" "NAME" 2>/dev/null || printf '%s' "$title")"
                    l_ver="$(_sc_kv_get "$linux_blob" "VERSION" 2>/dev/null || true)"
                    l_kern="$(_sc_kv_get "$linux_blob" "KERNEL" 2>/dev/null || true)"
                    l_flav="$(_sc_kv_get "$linux_blob" "FLAVOR" 2>/dev/null || printf 'standard')"
                    l_extra="$(_sc_kv_get "$linux_blob" "EXTRA" 2>/dev/null || true)"
                    scanners_register_target "refind" "$entry_id" "1" "0" "${title:-$l_name}" "$ldr_norm" "$target_pu" "$options" \
                        "linux" "$l_flav" "${title:-$l_name}" "$l_ver" "${l_kern:-$l_ver}" "$l_distro" "refind_conf=${real_conf}${mgr_extra}${l_extra:+;${l_extra}}"
                else
                    scanners_register_target "refind" "$entry_id" "1" "0" "${title:-rEFInd Entry}" "$ldr_norm" "$target_pu" "$options" \
                        "linux" "standard" "${title:-rEFInd Entry}" "" "" "linux" "refind_conf=${real_conf}${mgr_extra}"
                fi
            fi
        done <<< "$parsed_rows"
    done
}

scan_limine_entries() {
    local -a cand_confs=(
        "/boot/limine.conf"
        "/boot/limine/limine.conf"
        "/boot/limine.cfg"
        "/boot/limine/limine.cfg"
    )
    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi
    local esp="" rel="" resolved=""
    local -a esp_limine_rels=(
        "limine.conf"
        "limine/limine.conf"
        "EFI/limine/limine.conf"
        "EFI/BOOT/limine.conf"
        "limine.cfg"
        "limine/limine.cfg"
        "EFI/limine/limine.cfg"
        "EFI/BOOT/limine.cfg"
    )
    if (( ${#ESP_MOUNTS_CACHE[@]} > 0 )); then
        for esp in "${ESP_MOUNTS_CACHE[@]}"; do
            [[ -d "$esp" ]] || continue
            for rel in "${esp_limine_rels[@]}"; do
                resolved=""
                if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
                    resolve_case_insensitive_file_into resolved "$esp" "$rel" || true
                elif [[ -r "${esp}/${rel}" ]]; then
                    resolved="${esp}/${rel}"
                fi
                [[ -n "$resolved" ]] && cand_confs+=("$resolved")
            done
        done
    fi

    local -A seen_confs=()
    local conf="" real_conf="" esp_pu="" target_pu="" parsed_rows="" row=""
    local idx="" title="" protocol="" path="" cmdline="" clean_path="" entry_id="" is_def="0"
    local linux_blob="" l_distro="" l_name="" l_ver="" l_kern="" l_flav="" l_extra=""
    local mgr_extra=""
    [[ -n "${LIMINE_MANAGER_ID:-}" ]] && mgr_extra=";efi_id=${LIMINE_MANAGER_ID}"
    local re_lim_guid='^guid\(([^)]+)\):(.*)$'
    local re_lim_uuid='^uuid\(([^)]+)\):(.*)$'
    local re_lim_func='^[A-Za-z0-9_-]+\([^)]*\):(.*)$'
    local re_lim_scheme='^[A-Za-z0-9_-]+://[^/]*(/.*)$'

    for conf in "${cand_confs[@]}"; do
        [[ -f "$conf" && -r "$conf" && -s "$conf" ]] || continue
        real_conf="$(readlink -f -- "$conf" 2>/dev/null || printf '%s' "$conf")"
        [[ -z "${seen_confs[$real_conf]+x}" ]] || continue
        seen_confs["$real_conf"]=1

        esp_pu=""
        if declare -F get_mount_partuuid_into >/dev/null 2>&1; then
            get_mount_partuuid_into esp_pu "$real_conf" || true
        fi

        parsed_rows="$(run_binary_helper limine-parse "$real_conf" 2>/dev/null || true)"
        [[ -n "$parsed_rows" ]] || continue

        while IFS= read -r row || [[ -n "$row" ]]; do
            [[ -n "$row" ]] || continue
            idx="" title="" protocol="" path="" cmdline=""
            IFS="$SCANNERS_US" read -r idx title protocol path cmdline <<< "$row"
            [[ -n "$title" ]] || continue

            target_pu="$esp_pu"
            clean_path="$path"
            if [[ "$clean_path" =~ $re_lim_guid ]]; then
                local g_pu=""
                g_pu="$(_sc_norm_uuid "${BASH_REMATCH[1]}" 2>/dev/null || true)"
                [[ -n "$g_pu" ]] && target_pu="$g_pu"
                clean_path="${BASH_REMATCH[2]}"
            elif [[ "$clean_path" =~ $re_lim_uuid ]]; then
                local u_val="${BASH_REMATCH[1]}" u_dev=""
                clean_path="${BASH_REMATCH[2]}"
                if declare -F resolve_root_spec_device_into >/dev/null 2>&1 && resolve_root_spec_device_into u_dev "UUID=${u_val}"; then
                    if declare -F get_device_partuuid_into >/dev/null 2>&1; then
                        get_device_partuuid_into target_pu "$u_dev" || true
                    fi
                fi
            elif [[ "$clean_path" =~ $re_lim_func ]]; then
                clean_path="${BASH_REMATCH[1]}"
            elif [[ "$clean_path" =~ $re_lim_scheme ]]; then
                clean_path="${BASH_REMATCH[1]}"
            elif [[ "$clean_path" == *"://"* ]]; then
                clean_path="/${clean_path#*://}"
                clean_path="${clean_path#*/}"
            fi
            if [[ -n "$clean_path" && "$clean_path" != /* ]]; then
                clean_path="/$clean_path"
            fi

            entry_id="${idx}:${title}"
            is_def="0"
            [[ "$idx" == "1" ]] && is_def="1"

            case "${protocol,,}" in
                efi|chainload)
                    if _sc_is_windows_efi "$clean_path" "$title"; then
                        scanners_register_target "limine" "$entry_id" "1" "$is_def" "$title" "$clean_path" "$target_pu" "$cmdline" \
                            "windows" "desktop" "$title" "" "" "windows" "limine_conf=${real_conf}${mgr_extra}"
                    elif declare -F is_macos_efi_loader >/dev/null 2>&1 && is_macos_efi_loader "$clean_path" "$title"; then
                        scanners_register_target "limine" "$entry_id" "1" "$is_def" "$title" "$clean_path" "$target_pu" "$cmdline" \
                            "macos" "desktop" "$title" "" "" "macos" "limine_conf=${real_conf}${mgr_extra}"
                    else
                        scanners_register_target "limine" "$entry_id" "1" "$is_def" "$title" "$clean_path" "$target_pu" "$cmdline" \
                            "unknown" "chainload" "$title" "" "" "efi" "limine_conf=${real_conf}${mgr_extra}"
                    fi
                    ;;
                *)
                    linux_blob=""
                    if declare -F detect_linux_target_into >/dev/null 2>&1 && detect_linux_target_into "$title" "$clean_path" "$target_pu" "$cmdline" "" linux_blob; then
                        l_distro="$(_sc_kv_get "$linux_blob" "DISTRO" 2>/dev/null || printf 'linux')"
                        l_name="$(_sc_kv_get "$linux_blob" "NAME" 2>/dev/null || printf '%s' "$title")"
                        l_ver="$(_sc_kv_get "$linux_blob" "VERSION" 2>/dev/null || true)"
                        l_kern="$(_sc_kv_get "$linux_blob" "KERNEL" 2>/dev/null || true)"
                        l_flav="$(_sc_kv_get "$linux_blob" "FLAVOR" 2>/dev/null || printf 'standard')"
                        l_extra="$(_sc_kv_get "$linux_blob" "EXTRA" 2>/dev/null || true)"
                        scanners_register_target "limine" "$entry_id" "1" "$is_def" "$title" "$clean_path" "$target_pu" "$cmdline" \
                            "linux" "$l_flav" "${title:-$l_name}" "$l_ver" "${l_kern:-$l_ver}" "$l_distro" "limine_conf=${real_conf}${mgr_extra}${l_extra:+;${l_extra}}"
                    else
                        scanners_register_target "limine" "$entry_id" "1" "$is_def" "$title" "$clean_path" "$target_pu" "$cmdline" \
                            "linux" "standard" "$title" "" "" "linux" "limine_conf=${real_conf}${mgr_extra}"
                    fi
                    ;;
            esac
        done <<< "$parsed_rows"
    done
}

scan_unregistered_windows_esps() {
    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi
    (( ${#ESP_MOUNTS_CACHE[@]} > 0 )) || return 0

    local esp="" esp_pu="" resolved="" key=""
    for esp in "${ESP_MOUNTS_CACHE[@]}"; do
        [[ -d "$esp" ]] || continue
        esp_pu=""
        if declare -F get_mount_partuuid_into >/dev/null 2>&1; then
            get_mount_partuuid_into esp_pu "$esp" || true
        fi
        [[ -n "$esp_pu" ]] || continue
        key="${esp_pu,,}|/efi/microsoft/boot/bootmgfw.efi"
        [[ -z "${TARGET_LOADER_INDEX[$key]+x}" ]] || continue

        resolved=""
        if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
            resolve_case_insensitive_file_into resolved "$esp" "EFI/Microsoft/Boot/bootmgfw.efi" || true
        elif [[ -r "${esp}/EFI/Microsoft/Boot/bootmgfw.efi" ]]; then
            resolved="${esp}/EFI/Microsoft/Boot/bootmgfw.efi"
        fi
        [[ -n "$resolved" ]] || continue

        if declare -F discover_windows_bcd_targets >/dev/null 2>&1; then
            if discover_windows_bcd_targets --register "$esp_pu" "" "1" "0" "Windows Boot Manager" "/EFI/Microsoft/Boot/bootmgfw.efi"; then
                scanners_sync_parallel_arrays
                TARGET_LOADER_INDEX["$key"]="$(( ${#TARGET_IDS[@]} - 1 ))"
                continue
            fi
        fi
        scanners_register_target "uefi" "windows:${esp_pu}" "1" "0" "Windows Boot Manager" "/EFI/Microsoft/Boot/bootmgfw.efi" "$esp_pu" "" \
            "windows" "desktop" "Windows" "" "" "windows" "discovered=esp;esp_partuuid=${esp_pu}"
    done
}

scan_unregistered_macos_esps() {
    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi
    (( ${#ESP_MOUNTS_CACHE[@]} > 0 )) || return 0

    local esp="" esp_pu="" rel="" resolved="" key=""
    local -a mac_rels=(
        "EFI/OC/OpenCore.efi"
        "EFI/CLOVER/CLOVERX64.efi"
    )
    for esp in "${ESP_MOUNTS_CACHE[@]}"; do
        [[ -d "$esp" ]] || continue
        esp_pu=""
        if declare -F get_mount_partuuid_into >/dev/null 2>&1; then
            get_mount_partuuid_into esp_pu "$esp" || true
        fi
        [[ -n "$esp_pu" ]] || continue
        for rel in "${mac_rels[@]}"; do
            key="${esp_pu,,}|/${rel,,}"
            [[ -z "${TARGET_LOADER_INDEX[$key]+x}" ]] || continue
            resolved=""
            if declare -F resolve_case_insensitive_file_into >/dev/null 2>&1; then
                resolve_case_insensitive_file_into resolved "$esp" "$rel" || true
            elif [[ -r "${esp}/${rel}" ]]; then
                resolved="${esp}/${rel}"
            fi
            [[ -n "$resolved" ]] || continue
            if declare -F discover_macos_targets >/dev/null 2>&1; then
                if discover_macos_targets --register "$esp_pu" "" "1" "0" "macOS" "/$rel"; then
                    scanners_sync_parallel_arrays
                    TARGET_LOADER_INDEX["$key"]="$(( ${#TARGET_IDS[@]} - 1 ))"
                fi
            fi
        done
    done
}

scan_unix_targets() {
    if declare -F unix_detect_scan >/dev/null 2>&1; then
        unix_detect_scan >/dev/null 2>&1 || true
    elif declare -F unix_detect_all >/dev/null 2>&1; then
        unix_detect_all >/dev/null 2>&1 || true
    fi

    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi
    if declare -F unix_detect_esp_loaders >/dev/null 2>&1 && (( ${#ESP_MOUNTS_CACHE[@]} > 0 )); then
        local esp="" esp_pu="" esp_dev=""
        for esp in "${ESP_MOUNTS_CACHE[@]}"; do
            [[ -d "$esp" ]] || continue
            esp_pu=""
            esp_dev=""
            if declare -F get_mount_partuuid_into >/dev/null 2>&1; then
                get_mount_partuuid_into esp_pu "$esp" || true
            fi
            if [[ -n "$esp_pu" ]] && declare -F get_partuuid_device_into >/dev/null 2>&1; then
                get_partuuid_device_into esp_dev "$esp_pu" || true
            fi
            unix_detect_esp_loaders "$esp" "$esp_dev" "$esp_pu" 2>/dev/null || true
        done
    fi

    if (( ${#UNIX_DETECTED_ENTRIES[@]} > 0 )); then
        local rec="" u_id="" u_cat="" u_fam="" u_name="" u_ver="" u_mode="" u_dev="" u_efi="" u_conf="" u_meta=""
        local u_pu="" norm_efi="" lookup_key="" existing_idx="" nv_hex="" nv_act="" u_active="" u_extra=""
        local re_esp_pu='esp_partuuid=([0-9a-fA-F-]+)'
        local re_part_pu='partuuid=([0-9a-fA-F-]+)'
        local re_nv='nvram=[Bb][Oo][Oo][Tt]([0-9A-Fa-f]{4})'
        local re_nvact='nvram_active=([01])'
        for rec in "${UNIX_DETECTED_ENTRIES[@]}"; do
            u_id="" u_cat="" u_fam="" u_name="" u_ver="" u_mode="" u_dev="" u_efi="" u_conf="" u_meta=""
            IFS='|' read -r u_id u_cat u_fam u_name u_ver u_mode u_dev u_efi u_conf u_meta <<< "$rec"
            [[ -n "$u_id" ]] || continue

            u_pu=""
            if [[ "$u_meta" =~ $re_esp_pu ]]; then
                u_pu="${BASH_REMATCH[1],,}"
            elif [[ "$u_meta" =~ $re_part_pu ]]; then
                u_pu="${BASH_REMATCH[1],,}"
            fi
            if [[ -z "$u_pu" && -n "$u_dev" && -b "$u_dev" ]] && declare -F get_device_partuuid_into >/dev/null 2>&1; then
                get_device_partuuid_into u_pu "$u_dev" || true
            fi

            nv_hex=""
            if [[ "$u_meta" =~ $re_nv ]]; then
                nv_hex="${BASH_REMATCH[1]^^}"
            fi
            u_active="1"
            if [[ "$u_meta" =~ $re_nvact ]]; then
                u_active="${BASH_REMATCH[1]}"
            fi

            norm_efi=""
            if [[ -n "$u_efi" ]]; then
                norm_efi="$(_sc_norm_loader "$u_efi" 2>/dev/null || printf '%s' "$u_efi")"
            fi

            if [[ -n "$u_pu" && -n "$norm_efi" ]]; then
                lookup_key="${u_pu,,}|${norm_efi,,}"
                existing_idx="${TARGET_LOADER_INDEX[$lookup_key]:-}"
                if [[ -n "$existing_idx" ]]; then
                    [[ -n "$u_name" ]] && TARGET_NAMES[$existing_idx]="$u_name"
                    if [[ -n "$u_ver" ]]; then
                        TARGET_VERSIONS[$existing_idx]="$u_ver"
                        TARGET_RAW_VERSIONS[$existing_idx]="$u_ver"
                    fi
                    [[ -n "$u_fam" ]] && TARGET_DISTROS[$existing_idx]="$u_fam"
                    if [[ -n "$u_meta" ]]; then
                        if [[ -n "${TARGET_EXTRA[$existing_idx]}" ]]; then
                            TARGET_EXTRA[$existing_idx]="${TARGET_EXTRA[$existing_idx]};${u_meta}"
                        else
                            TARGET_EXTRA[$existing_idx]="$u_meta"
                        fi
                    fi
                    continue
                fi
            fi

            u_extra="device=${u_dev}"
            [[ -n "$nv_hex" ]] && u_extra+=";efi_id=${nv_hex}"
            [[ -n "$u_meta" ]] && u_extra+=";${u_meta}"

            scanners_register_target "unix" "$u_id" "$u_active" "0" "${u_name:-Unix}" "$norm_efi" "$u_pu" "" \
                "unix" "${u_mode:-standard}" "${u_name:-Unix}" "$u_ver" "$u_ver" "${u_fam:-unix}" "$u_extra"
        done
    fi

    if declare -F unix_detect_cleanup >/dev/null 2>&1; then
        unix_detect_cleanup 2>/dev/null || true
    fi
}

scan_all_boot_targets() {
    local force_rescan=0
    if [[ "${1:-}" == "--force" || "${1:-}" == "-f" ]]; then
        force_rescan=1
    fi
    if (( SCANNERS_LAST_SCAN_DONE == 1 && force_rescan == 0 && ${#TARGET_IDS[@]} > 0 )); then
        return 0
    fi
    if declare -F reset_scan_state >/dev/null 2>&1; then
        reset_scan_state
    else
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
        TARGET_ID_INDEX=()
        TARGET_LOADER_INDEX=()
    fi
    SCAN_WARNINGS=()
    UNIX_DETECTED_ENTRIES=()

    if declare -F find_esp_mounts_populate >/dev/null 2>&1; then
        find_esp_mounts_populate
    fi

    scan_efi_nvram_entries
    scan_systemd_boot_entries
    scan_grub_entries
    scan_refind_entries
    scan_limine_entries
    scan_unregistered_windows_esps
    scan_unregistered_macos_esps
    scan_unix_targets

    scanners_sync_parallel_arrays
    SCANNERS_LAST_SCAN_DONE=1
    return 0
}

scanners_target_count() {
    printf '%d' "${#TARGET_IDS[@]}"
}

scanners_find_target_index() {
    local query="${1:-}"
    _sc_trim_into query "$query"
    [[ -n "$query" ]] || return 1

    local count="${#TARGET_IDS[@]}"
    (( count > 0 )) || return 1

    if [[ "$query" =~ ^[0-9]+$ ]]; then
        local num=$(( 10#$query ))
        if (( num >= 1 && num <= count )); then
            printf '%d' "$(( num - 1 ))"
            return 0
        fi
    fi

    local re_boot_hex='^[Bb][Oo][Oo][Tt]([0-9a-fA-F]{4})$'
    if [[ "$query" =~ $re_boot_hex ]]; then
        local hex_q="${BASH_REMATCH[1]^^}"
        if [[ -n "${TARGET_ID_INDEX[$hex_q]+x}" ]]; then
            printf '%s' "${TARGET_ID_INDEX[$hex_q]}"
            return 0
        fi
    fi

    if [[ "$query" == *:* ]]; then
        local q_be="${query%%:*}"
        local q_id="${query#*:}"
        if [[ -n "${TARGET_ID_INDEX["${q_be}|${q_id}"]+x}" ]]; then
            printf '%s' "${TARGET_ID_INDEX["${q_be}|${q_id}"]}"
            return 0
        fi
    fi

    if [[ -n "${TARGET_ID_INDEX[$query]+x}" ]]; then
        printf '%s' "${TARGET_ID_INDEX[$query]}"
        return 0
    fi
    if [[ -n "${TARGET_ID_INDEX[${query^^}]+x}" ]]; then
        printf '%s' "${TARGET_ID_INDEX[${query^^}]}"
        return 0
    fi

    local i=0 q_lc="${query,,}"
    for (( i = 0; i < count; i++ )); do
        if [[ "${TARGET_IDS[$i],,}" == "$q_lc" || "${TARGET_NAMES[$i],,}" == "$q_lc" || "${TARGET_LABELS[$i],,}" == "$q_lc" ]]; then
            printf '%d' "$i"
            return 0
        fi
    done

    local fuzzy_input="" fuzzy_out="" best_line="" best_idx=""
    for (( i = 0; i < count; i++ )); do
        fuzzy_input+="${i}${SCANNERS_US}${TARGET_IDS[$i]}${SCANNERS_US}${TARGET_NAMES[$i]}${SCANNERS_US}${TARGET_LABELS[$i]} ${TARGET_DISTROS[$i]} ${TARGET_VERSIONS[$i]}"$'\n'
    done
    fuzzy_out="$(printf '%s' "$fuzzy_input" | run_binary_helper fuzzy-match "$query" --limit 1 --threshold 0.45 2>/dev/null || true)"
    if [[ -n "$fuzzy_out" ]]; then
        best_line="${fuzzy_out%%$'\n'*}"
        best_idx="${best_line%%"$SCANNERS_US"*}"
        if [[ "$best_idx" =~ ^[0-9]+$ ]] && (( best_idx >= 0 && best_idx < count )); then
            printf '%d' "$best_idx"
            return 0
        fi
    fi
    return 1
}

scanners_emit_json() {
    local count="${#TARGET_IDS[@]}"
    local default_id="" current_flag="0" i=0 rows="" be=""
    for (( i = 0; i < count; i++ )); do
        if [[ "${TARGET_DEFAULT[$i]}" == "1" && -z "$default_id" ]]; then
            default_id="${TARGET_IDS[$i]}"
        fi
        current_flag="0"
        be="${TARGET_BACKENDS[$i],,}"
        if [[ ( "$be" == "uefi" || "$be" == "efi" ) && -n "${BOOT_CURRENT_ID:-}" && "${TARGET_IDS[$i]^^}" == "${BOOT_CURRENT_ID^^}" ]]; then
            current_flag="1"
        elif [[ "$be" == "sdboot" && -n "${SDBOOT_CURRENT_ID:-}" && "${TARGET_IDS[$i]}" == "$SDBOOT_CURRENT_ID" ]]; then
            current_flag="1"
        fi
        rows+="$(( i + 1 ))${SCANNERS_US}${TARGET_BACKENDS[$i]}${SCANNERS_US}${TARGET_IDS[$i]}${SCANNERS_US}${TARGET_ACTIVE[$i]}${SCANNERS_US}${TARGET_DEFAULT[$i]}${SCANNERS_US}${current_flag}${SCANNERS_US}${TARGET_NAMES[$i]}${SCANNERS_US}${TARGET_VERSIONS[$i]}${SCANNERS_US}${TARGET_DISTROS[$i]}${SCANNERS_US}${TARGET_FAMILIES[$i]}${SCANNERS_US}${TARGET_FLAVORS[$i]}${SCANNERS_US}${TARGET_LABELS[$i]}${SCANNERS_US}${TARGET_LOADERS[$i]}${SCANNERS_US}${TARGET_PARTUUIDS[$i]}${SCANNERS_US}${TARGET_OPTIONS[$i]}"$'\n'
    done
    printf '%s' "$rows" | run_binary_helper json-emit \
        --version "${BOOT_SCRIPT_VERSION:-3.0.0}" \
        --current "${BOOT_CURRENT_ID:-}" \
        --next "${BOOT_NEXT_ID:-}" \
        --default "$default_id"
}
