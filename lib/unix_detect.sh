#!/usr/bin/env bash

if [[ -n "${_MB_UNIX_DETECT_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 2) )); then
    printf 'ERROR: unix_detect.sh requires Bash 4.2 or newer.\n' >&2
    return 1 2>/dev/null || exit 1
fi

readonly _MB_UNIX_DETECT_LOADED=1

UNIX_DETECT_LIB_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || UNIX_DETECT_LIB_DIR="."
UNIX_DETECT_BINARY_HELPER="${MB_BINARY_HELPER:-${PY_HELPER_BIN:-${UNIX_DETECT_LIB_DIR}/binary_helper.py}}"

MB_UNIX_ALLOW_MOUNT="${MB_UNIX_ALLOW_MOUNT:-1}"
MB_UNIX_SCAN_ZFS="${MB_UNIX_SCAN_ZFS:-1}"
MB_UNIX_SCAN_NVRAM="${MB_UNIX_SCAN_NVRAM:-1}"
MB_UNIX_DEBUG="${MB_UNIX_DEBUG:-${MB_DEBUG:-0}}"

_unix_ensure_array() {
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

_unix_ensure_array a UNIX_DETECTED_ENTRIES
_unix_ensure_array a _UNIX_TEMP_MOUNTS
_unix_ensure_array A _UNIX_ENTRY_INDEX_MAP
_unix_ensure_array A _UNIX_HINT_NOEFI_MAP
_unix_ensure_array A _UNIX_NVRAM_BY_UUID
_unix_ensure_array A _UNIX_NVRAM_BY_PATH
_unix_ensure_array A _UNIX_NVRAM_ENTRIES
_unix_ensure_array A _UNIX_FS_SUPPORT_CACHE

declare -g _UNIX_KV_VAL="${_UNIX_KV_VAL:-}"
declare -g _UNIX_SANITIZED="${_UNIX_SANITIZED:-}"
declare -g _UNIX_UNESCAPED="${_UNIX_UNESCAPED:-}"
declare -g _UNIX_LAST_MOUNT_TAG="${_UNIX_LAST_MOUNT_TAG:-}"
declare -g _UNIX_NVRAM_LOADED="${_UNIX_NVRAM_LOADED:-0}"
declare -g _UNIX_MOUNT_STATE_FILE="${_UNIX_MOUNT_STATE_FILE:-}"

declare -gA UNIX_GPT_TYPE_MAP=(
    ["516e7cb6-6ecf-11d6-8ff8-00022d09712b"]="freebsd|FreeBSD|ufs2|85"
    ["516e7cba-6ecf-11d6-8ff8-00022d09712b"]="freebsd|FreeBSD|zfs|86"
    ["83bd6b9d-7f41-11dc-be0b-001560b84f0f"]="freebsd|FreeBSD Boot|raw|72"
    ["516e7cb4-6ecf-11d6-8ff8-00022d09712b"]="freebsd|FreeBSD|bsdlabel|76"
    ["824cc7a0-36a8-11e3-890a-952519ad3f61"]="openbsd|OpenBSD|ffs|90"
    ["49f48d5a-b10e-11dc-b99b-0019d1879648"]="netbsd|NetBSD|ffs|90"
    ["49f48d82-b10e-11dc-b99b-0019d1879648"]="netbsd|NetBSD|lfs|86"
    ["49f48daa-b10e-11dc-b99b-0019d1879648"]="netbsd|NetBSD|raid|76"
    ["3d48ce54-1d16-11dc-8696-01301bb8a9f5"]="dragonfly|DragonFly BSD|bsdlabel64|86"
    ["61dc63ac-6e38-11dc-8513-01301bb8a9f5"]="dragonfly|DragonFly BSD|hammer|90"
    ["5cbb9ad1-862d-11dc-a94d-01301bb8a9f5"]="dragonfly|DragonFly BSD|hammer2|92"
    ["9d087404-1ca5-11dc-8817-01301bb8a9f5"]="dragonfly|DragonFly BSD|ufs|86"
    ["6a85cf4d-1dd2-11b2-99a6-080020736631"]="solaris|Solaris / illumos|ufs|86"
    ["6a898cc3-1dd2-11b2-99a6-080020736631"]="illumos|illumos / Solaris|zfs|82"
    ["6a82cb45-1dd2-11b2-99a6-080020736631"]="solaris|Solaris Boot|raw|74"
    ["42465331-3ba3-10f1-802a-4861696b7521"]="haiku|Haiku OS|befs|92"
    ["c91818f9-8025-47af-89d2-f030d7000c2c"]="plan9|Plan 9 / 9front|9fs|90"
    ["cef5a9ad-73bc-4601-89f3-cdeeeee321a1"]="qnx|QNX Neutrino|qnx6|90"
    ["81632804-815c-4484-b16d-401809090323"]="minix|MINIX 3|minix|85"
)

declare -gA UNIX_MBR_TYPE_MAP=(
    ["a5"]="freebsd|FreeBSD / DragonFly BSD|ufs2|78"
    ["a6"]="openbsd|OpenBSD|ffs|85"
    ["a9"]="netbsd|NetBSD|ffs|85"
    ["bf"]="illumos|Solaris / illumos|zfs|82"
    ["eb"]="haiku|Haiku OS|befs|88"
    ["39"]="plan9|Plan 9 / 9front|9fs|85"
    ["81"]="minix|MINIX 3|minix|80"
    ["b1"]="qnx|QNX Neutrino|qnx6|82"
    ["b2"]="qnx|QNX Neutrino|qnx6|82"
    ["b3"]="qnx|QNX Neutrino|qnx6|82"
)

declare -gA UNIX_EFI_VENDOR_MAP=(
    ["freebsd"]="freebsd|FreeBSD|loader.efi:boot1.efi:loader_lua.efi:loader_4th.efi|95"
    ["ghostbsd"]="freebsd|GhostBSD|loader.efi:boot1.efi|96"
    ["nomadbsd"]="freebsd|NomadBSD|loader.efi:boot1.efi|96"
    ["midnightbsd"]="freebsd|MidnightBSD|loader.efi:boot1.efi|96"
    ["hardenedbsd"]="freebsd|HardenedBSD|loader.efi:boot1.efi|96"
    ["pfsense"]="freebsd|pfSense|loader.efi:boot1.efi|96"
    ["opnsense"]="freebsd|OPNsense|loader.efi:boot1.efi|96"
    ["truenas"]="freebsd|TrueNAS CORE|loader.efi:boot1.efi|94"
    ["openbsd"]="openbsd|OpenBSD|bootx64.efi:bootaa64.efi:bootia32.efi:bootriscv64.efi|95"
    ["netbsd"]="netbsd|NetBSD|bootx64.efi:bootaa64.efi:bootia32.efi|95"
    ["dragonfly"]="dragonfly|DragonFly BSD|loader.efi:boot1.efi|95"
    ["illumos"]="illumos|illumos|loader64.efi:loader32.efi:bootx64.efi|95"
    ["openindiana"]="illumos|OpenIndiana|loader64.efi:bootx64.efi|96"
    ["omnios"]="illumos|OmniOS|loader64.efi:bootx64.efi|96"
    ["tribblix"]="illumos|Tribblix|loader64.efi:bootx64.efi|96"
    ["solaris"]="solaris|Oracle Solaris|grubx64.efi:loader64.efi:bootx64.efi|95"
    ["haiku"]="haiku|Haiku OS|haiku_loader.efi:bootx64.efi:bootaa64.efi|95"
    ["redox"]="redox|Redox OS|bootloader.efi:bootx64.efi|92"
    ["9front"]="plan9|9front|bootx64.efi:bootia32.efi|94"
    ["plan9"]="plan9|Plan 9|bootx64.efi|92"
    ["minix"]="minix|MINIX 3|bootx64.efi|90"
)

_unix_log() {
    local level="${1:-INFO}"
    local msg="${2:-}"
    if declare -F mb_log >/dev/null 2>&1; then
        mb_log "$level" "unix_detect: $msg"
        return 0
    fi
    if declare -F log_msg >/dev/null 2>&1; then
        log_msg "$level" "unix_detect: $msg"
        return 0
    fi
    if [[ "$level" == "ERROR" || "$level" == "WARN" || "$MB_UNIX_DEBUG" == "1" ]]; then
        printf '[%s] [unix_detect] %s\n' "$level" "$msg" >&2
    fi
}

_unix_sanitize_into() {
    local val="${1:-}"
    if [[ -z "$val" ]]; then
        _UNIX_SANITIZED=""
        return 0
    fi
    if declare -F mb_sanitize_field >/dev/null 2>&1; then
        _UNIX_SANITIZED="$(mb_sanitize_field "$val")"
        return 0
    fi
    local cr=$'\r' lf=$'\n' tab=$'\t' slash='/'
    val="${val//"$cr"/ }"
    val="${val//"$lf"/ }"
    val="${val//"$tab"/ }"
    val="${val//|/"$slash"}"
    if [[ "$val" =~ [[:cntrl:]] ]]; then
        local out="" i ch len=${#val}
        for (( i = 0; i < len; i++ )); do
            ch="${val:i:1}"
            if [[ "$ch" =~ [[:cntrl:]] ]]; then
                out+=" "
            else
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
    _UNIX_SANITIZED="$val"
}

_unix_sanitize() {
    _unix_sanitize_into "${1:-}"
    printf '%s' "$_UNIX_SANITIZED"
}

_unix_json_escape() {
    local s="${1:-}"
    if [[ "$s" == *'\'* ]]; then
        local out=""
        while [[ "$s" == *'\'* ]]; do
            out+="${s%%\\*}\\\\"
            s="${s#*\\}"
        done
        s="${out}${s}"
    fi
    local dq='"' esc_dq='\"'
    local bs_ch=$'\b' ff=$'\f' tab=$'\t' cr=$'\r' lf=$'\n'
    local esc_b='\b' esc_f='\f' esc_t='\t' esc_r='\r' esc_n='\n'
    s="${s//"$dq"/"$esc_dq"}"
    s="${s//"$bs_ch"/"$esc_b"}"
    s="${s//"$ff"/"$esc_f"}"
    s="${s//"$tab"/"$esc_t"}"
    s="${s//"$cr"/"$esc_r"}"
    s="${s//"$lf"/"$esc_n"}"
    if [[ "$s" =~ [[:cntrl:]] ]]; then
        local ctrl_out="" i ch ord len=${#s}
        for (( i = 0; i < len; i++ )); do
            ch="${s:i:1}"
            if [[ "$ch" =~ [[:cntrl:]] ]]; then
                LC_ALL=C printf -v ord '%d' "'$ch"
                printf -v ch '\\u%04x' "$(( ord & 255 ))"
            fi
            ctrl_out+="$ch"
        done
        s="$ctrl_out"
    fi
    printf '%s' "$s"
}

_unix_has_cmd() {
    [[ -n "${1:-}" ]] && command -v -- "$1" >/dev/null 2>&1
}

_unix_run_timeout() {
    (( $# >= 2 )) || return 1
    local secs="$1"
    shift
    if [[ "$secs" =~ ^[0-9]+([.][0-9]+)?$ ]] && _unix_has_cmd timeout; then
        timeout "$secs" "$@"
    else
        "$@"
    fi
}

_unix_unescape_lsblk_into() {
    local s="${1:-}"
    if [[ "$s" != *'\x'* ]]; then
        _UNIX_UNESCAPED="$s"
        return 0
    fi
    local out="" head="" hex="" ch=""
    while [[ "$s" == *'\x'* ]]; do
        head="${s%%\\x*}"
        out+="$head"
        s="${s#*\\x}"
        hex="${s:0:2}"
        if [[ "$hex" =~ ^[0-9a-fA-F]{2}$ ]]; then
            if [[ "${hex,,}" != "00" ]]; then
                printf -v ch '%b' "\\x${hex}"
                out+="$ch"
            fi
            s="${s:2}"
        else
            out+='\x'
        fi
    done
    _UNIX_UNESCAPED="${out}${s}"
}

_unix_unescape_lsblk() {
    _unix_unescape_lsblk_into "${1:-}"
    printf '%s' "$_UNIX_UNESCAPED"
}

_unix_get_kv() {
    local line="${1:-}"
    local key="${2:-}"
    _UNIX_KV_VAL=""
    [[ -n "$key" ]] || return 1
    local regex="(^|[[:space:]])${key}=\"([^\"]*)\""
    if [[ "$line" =~ $regex ]]; then
        _unix_unescape_lsblk_into "${BASH_REMATCH[2]}"
        _UNIX_KV_VAL="$_UNIX_UNESCAPED"
        return 0
    fi
    return 1
}

_unix_normalize_efi_path() {
    local p="${1:-}"
    [[ -n "$p" ]] || return 0
    if [[ "$p" == */* ]]; then
        local out=""
        while [[ "$p" == */* ]]; do
            out+="${p%%/*}\\"
            p="${p#*/}"
        done
        p="${out}${p}"
    fi
    while [[ "$p" == *'\\'* ]]; do
        p="${p%%\\\\*}\\${p#*\\\\}"
    done
    if [[ "$p" == "\\" ]]; then
        printf ''
        return 0
    fi
    if [[ "${p:0:1}" != "\\" ]]; then
        p="\\${p}"
    fi
    printf '%s' "$p"
}

_unix_merge_metadata() {
    local existing="${1:-}"
    local incoming="${2:-}"
    local -A kv_map=()
    local -a keys_order=()
    local -a parts=()
    local chunk k v item merged=""

    for chunk in "$existing" "$incoming"; do
        [[ -z "$chunk" ]] && continue
        parts=()
        IFS=';' read -ra parts <<< "$chunk"
        if (( ${#parts[@]} > 0 )); then
            for item in "${parts[@]}"; do
                [[ -z "$item" ]] && continue
                if [[ "$item" == *=* ]]; then
                    k="${item%%=*}"
                    v="${item#*=}"
                    k="${k#"${k%%[![:space:]]*}"}"
                    k="${k%"${k##*[![:space:]]}"}"
                    [[ -z "$k" ]] && continue
                    if [[ -z "${kv_map["$k"]+x}" ]]; then
                        keys_order+=("$k")
                    fi
                    if [[ -n "$v" ]]; then
                        kv_map["$k"]="$v"
                    fi
                fi
            done
        fi
    done

    if (( ${#keys_order[@]} > 0 )); then
        for k in "${keys_order[@]}"; do
            v="${kv_map["$k"]:-}"
            [[ -z "$v" ]] && continue
            if [[ -n "$merged" ]]; then
                merged="${merged};${k}=${v}"
            else
                merged="${k}=${v}"
            fi
        done
    fi
    printf '%s' "$merged"
}

_unix_short_hash() {
    local s="${1:-}"
    local h=5381 i ord len=${#s}
    for (( i = 0; i < len; i++ )); do
        LC_ALL=C printf -v ord '%d' "'${s:i:1}"
        h=$(( ((h * 33) + (ord & 255)) & 0xFFFFFFFF ))
    done
    printf '%08x' "$h"
}

_unix_make_entry_id() {
    local family="${1:-unix}"
    local device="${2:-}"
    local efi_path="${3:-}"
    local orig="${family}_${device}_${efi_path}"
    local raw="${orig,,}"
    raw="${raw//[^a-z0-9]/_}"
    while [[ "$raw" == *"__"* ]]; do
        raw="${raw//__/_}"
    done
    raw="${raw#_}"
    raw="${raw%_}"
    if [[ -z "$raw" ]]; then
        raw="entry"
    fi
    if (( ${#raw} > 48 )); then
        local h
        h="$(_unix_short_hash "$orig")"
        local prefix="${raw:0:39}"
        prefix="${prefix%_}"
        raw="${prefix}_${h}"
    fi
    printf 'unix_%s' "$raw"
}

_unix_add_or_merge_entry() {
    local family name version boot_mode device efi_path confidence metadata merge_hint

    _unix_sanitize_into "${1:-unix}"; family="$_UNIX_SANITIZED"
    _unix_sanitize_into "${2:-Unknown Unix}"; name="$_UNIX_SANITIZED"
    _unix_sanitize_into "${3:-}"; version="$_UNIX_SANITIZED"
    _unix_sanitize_into "${4:-unknown}"; boot_mode="$_UNIX_SANITIZED"
    _unix_sanitize_into "${5:-}"; device="$_UNIX_SANITIZED"
    _unix_sanitize_into "${6:-}"; efi_path="$_UNIX_SANITIZED"
    confidence="${7:-50}"
    _unix_sanitize_into "${8:-}"; metadata="$_UNIX_SANITIZED"
    merge_hint="${9:-}"

    [[ -n "$family" ]] || family="unix"
    [[ -n "$name" ]] || name="Unknown Unix"
    [[ -n "$boot_mode" ]] || boot_mode="unknown"

    if [[ "$confidence" =~ ^[0-9]+$ ]]; then
        confidence=$(( 10#$confidence ))
    else
        confidence=50
    fi
    (( confidence > 100 )) && confidence=100
    (( confidence < 0 )) && confidence=0

    if [[ -n "$efi_path" ]]; then
        efi_path="$(_unix_normalize_efi_path "$efi_path")"
    fi

    local key_part="${merge_hint:-${device}}"
    local fam_lc="${family,,}"
    local hint_lc="${merge_hint,,}"
    local key_lc="${key_part,,}"
    local efi_lc="${efi_path,,}"
    local dedup_key="${fam_lc}|${key_lc}|${efi_lc}"
    local hint_base="${fam_lc}|${hint_lc}"

    local existing_idx="${_UNIX_ENTRY_INDEX_MAP["$dedup_key"]:-}"
    local matched_noefi=0

    if [[ -z "$existing_idx" && -n "$hint_lc" ]]; then
        if [[ -z "$efi_lc" ]]; then
            existing_idx="${_UNIX_HINT_NOEFI_MAP["$hint_base"]:-}"
            if [[ -z "$existing_idx" ]] && (( ${#_UNIX_ENTRY_INDEX_MAP[@]} > 0 )); then
                local k_iter
                for k_iter in "${!_UNIX_ENTRY_INDEX_MAP[@]}"; do
                    if [[ "$k_iter" == "${hint_base}|"* && -n "${_UNIX_ENTRY_INDEX_MAP["$k_iter"]:-}" ]]; then
                        existing_idx="${_UNIX_ENTRY_INDEX_MAP["$k_iter"]}"
                        break
                    fi
                done
            fi
        else
            existing_idx="${_UNIX_HINT_NOEFI_MAP["$hint_base"]:-}"
            if [[ -n "$existing_idx" ]]; then
                matched_noefi=1
            fi
        fi
    fi

    if [[ -n "$existing_idx" ]]; then
        local old_rec="${UNIX_DETECTED_ENTRIES[$existing_idx]}"
        local o_id o_cat o_fam o_name o_ver o_mode o_dev o_efi o_conf o_meta
        IFS='|' read -r o_id o_cat o_fam o_name o_ver o_mode o_dev o_efi o_conf o_meta <<< "$old_rec"

        if [[ "$o_conf" =~ ^[0-9]+$ ]]; then
            o_conf=$(( 10#$o_conf ))
        else
            o_conf=50
        fi

        if [[ -n "$name" && "$name" != "Unknown Unix" ]]; then
            if [[ "$o_name" == *"/"* || "$o_name" == "Unknown Unix" ]]; then
                if [[ "$name" != *"/"* || ${#name} -ge ${#o_name} ]]; then
                    o_name="$name"
                fi
            elif [[ "$o_name" == "FreeBSD" || "$o_name" == "illumos" ]]; then
                if [[ "$name" != *"/"* && "$name" != "$o_name" ]]; then
                    o_name="$name"
                fi
            fi
        fi

        [[ -z "$o_ver" && -n "$version" ]] && o_ver="$version"
        if [[ "$o_mode" != "uefi" && "$boot_mode" == "uefi" ]]; then
            o_mode="uefi"
        elif [[ "$o_mode" == "unknown" && -n "$boot_mode" ]]; then
            o_mode="$boot_mode"
        fi
        [[ -z "$o_dev" && -n "$device" ]] && o_dev="$device"
        [[ -z "$o_efi" && -n "$efi_path" ]] && o_efi="$efi_path"

        if (( confidence > o_conf )); then
            o_conf="$confidence"
        elif (( o_conf < 99 )); then
            o_conf=$(( o_conf + 2 ))
            (( o_conf > 99 )) && o_conf=99
        fi
        o_meta="$(_unix_merge_metadata "$o_meta" "$metadata")"

        UNIX_DETECTED_ENTRIES[$existing_idx]="${o_id}|unix|${o_fam}|${o_name}|${o_ver}|${o_mode}|${o_dev}|${o_efi}|${o_conf}|${o_meta}"
        _UNIX_ENTRY_INDEX_MAP["$dedup_key"]="$existing_idx"
        if (( matched_noefi == 1 )); then
            _UNIX_HINT_NOEFI_MAP["$hint_base"]=""
            _UNIX_ENTRY_INDEX_MAP["${hint_base}|"]=""
        fi
        return 0
    fi

    local entry_id
    entry_id="$(_unix_make_entry_id "$family" "${device:-${merge_hint:-disk}}" "$efi_path")"
    local new_idx="${#UNIX_DETECTED_ENTRIES[@]}"
    UNIX_DETECTED_ENTRIES+=("${entry_id}|unix|${family}|${name}|${version}|${boot_mode}|${device}|${efi_path}|${confidence}|${metadata}")
    _UNIX_ENTRY_INDEX_MAP["$dedup_key"]="$new_idx"
    if [[ -n "$hint_lc" && -z "$efi_lc" ]]; then
        _UNIX_HINT_NOEFI_MAP["$hint_base"]="$new_idx"
    fi
    return 0
}

_unix_proc_has_fs() {
    local fs="$1"
    [[ -r /proc/filesystems ]] || return 1
    local line=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == *$'\t'"$fs" || "$line" == "$fs" ]]; then
            return 0
        fi
    done < /proc/filesystems
    return 1
}

_unix_kernel_supports_fs() {
    local fs="${1:-}"
    [[ -n "$fs" ]] || return 1
    if [[ -n "${_UNIX_FS_SUPPORT_CACHE["$fs"]+x}" ]]; then
        return "${_UNIX_FS_SUPPORT_CACHE["$fs"]}"
    fi
    if _unix_proc_has_fs "$fs"; then
        _UNIX_FS_SUPPORT_CACHE["$fs"]=0
        return 0
    fi
    if (( EUID == 0 )) && _unix_has_cmd modprobe; then
        if modprobe -n -- "$fs" >/dev/null 2>&1; then
            modprobe -- "$fs" >/dev/null 2>&1 || true
            if _unix_proc_has_fs "$fs"; then
                _UNIX_FS_SUPPORT_CACHE["$fs"]=0
                return 0
            fi
        fi
    fi
    _UNIX_FS_SUPPORT_CACHE["$fs"]=1
    return 1
}

_unix_unescape_proc_mount() {
    local s="${1:-}"
    local bs='\'
    s="${s//\\040/ }"
    s="${s//\\011/$'\t'}"
    s="${s//\\012/$'\n'}"
    s="${s//\\134/"$bs"}"
    printf '%s' "$s"
}

_unix_find_existing_mount() {
    local dev="${1:-}"
    [[ -n "$dev" ]] || return 1
    local real_dev="$dev"
    if _unix_has_cmd readlink; then
        local resolved=""
        resolved="$(readlink -f -- "$dev" 2>/dev/null || true)"
        [[ -n "$resolved" ]] && real_dev="$resolved"
    fi

    local mp=""
    if _unix_has_cmd findmnt; then
        mp="$(findmnt -nr -o TARGET --first-only --source "$real_dev" 2>/dev/null || true)"
        if [[ -z "$mp" && "$real_dev" != "$dev" ]]; then
            mp="$(findmnt -nr -o TARGET --first-only --source "$dev" 2>/dev/null || true)"
        fi
        if [[ -n "$mp" ]]; then
            _unix_unescape_lsblk_into "$mp"
            mp="$_UNIX_UNESCAPED"
        fi
    elif [[ -r /proc/mounts ]]; then
        local m_dev m_target m_rest
        while IFS=' ' read -r m_dev m_target m_rest; do
            if [[ "$m_dev" == "$real_dev" || "$m_dev" == "$dev" ]]; then
                mp="$(_unix_unescape_proc_mount "$m_target")"
                break
            fi
        done < /proc/mounts
    fi
    if [[ -n "$mp" && -d "$mp" ]]; then
        printf '%s' "$mp"
        return 0
    fi
    return 1
}

_unix_record_temp_mount() {
    local mp="$1"
    _UNIX_TEMP_MOUNTS+=("$mp")
    if [[ -z "$_UNIX_MOUNT_STATE_FILE" ]]; then
        _UNIX_MOUNT_STATE_FILE="$(mktemp "${TMPDIR:-/tmp}/.mb_unix_mounts.XXXXXX" 2>/dev/null || true)"
    fi
    if [[ -n "$_UNIX_MOUNT_STATE_FILE" && -f "$_UNIX_MOUNT_STATE_FILE" ]]; then
        (
            umask 077
            printf '%s\n' "$mp" >> "$_UNIX_MOUNT_STATE_FILE"
        ) 2>/dev/null || true
    fi
}

_unix_unrecord_temp_mount() {
    local mp="$1"
    local -a remaining=()
    local m
    if (( ${#_UNIX_TEMP_MOUNTS[@]} > 0 )); then
        for m in "${_UNIX_TEMP_MOUNTS[@]}"; do
            [[ "$m" != "$mp" ]] && remaining+=("$m")
        done
    fi
    if (( ${#remaining[@]} > 0 )); then
        _UNIX_TEMP_MOUNTS=("${remaining[@]}")
    else
        _UNIX_TEMP_MOUNTS=()
    fi
    if [[ -n "$_UNIX_MOUNT_STATE_FILE" && -f "$_UNIX_MOUNT_STATE_FILE" && -w "$_UNIX_MOUNT_STATE_FILE" ]]; then
        local -a file_rem=()
        while IFS= read -r m || [[ -n "$m" ]]; do
            [[ -n "$m" && "$m" != "$mp" ]] && file_rem+=("$m")
        done < "$_UNIX_MOUNT_STATE_FILE"
        if (( ${#file_rem[@]} > 0 )); then
            (
                umask 077
                printf '%s\n' "${file_rem[@]}" > "$_UNIX_MOUNT_STATE_FILE"
            ) 2>/dev/null || true
        else
            rm -f -- "$_UNIX_MOUNT_STATE_FILE" 2>/dev/null || true
            _UNIX_MOUNT_STATE_FILE=""
        fi
    fi
}

_unix_is_mounted() {
    local mp="${1:-}"
    [[ -n "$mp" ]] || return 1
    if _unix_has_cmd mountpoint; then
        mountpoint -q -- "$mp" 2>/dev/null
        return $?
    fi
    if [[ -r /proc/mounts ]]; then
        local m_dev m_target m_rest dec
        while IFS=' ' read -r m_dev m_target m_rest; do
            dec="$(_unix_unescape_proc_mount "$m_target")"
            [[ "$dec" == "$mp" ]] && return 0
        done < /proc/mounts
    fi
    return 1
}

_unix_safe_mount() {
    local dev="${1:-}"
    local fstype="${2:-}"
    local family="${3:-}"
    local fstype_lc="${fstype,,}"
    local family_lc="${family,,}"
    local existing_mp=""
    _UNIX_LAST_MOUNT_TAG=""

    [[ -n "$dev" ]] || return 1

    if existing_mp="$(_unix_find_existing_mount "$dev")"; then
        _UNIX_LAST_MOUNT_TAG="EXISTING|${existing_mp}"
        printf '%s' "$_UNIX_LAST_MOUNT_TAG"
        return 0
    fi

    if [[ "$MB_UNIX_ALLOW_MOUNT" != "1" ]] || (( EUID != 0 )); then
        return 1
    fi

    if [[ ! -b "$dev" ]]; then
        return 1
    fi

    if declare -F mb_safe_mount >/dev/null 2>&1; then
        local core_mp=""
        if core_mp="$(mb_safe_mount "$dev" "$fstype_lc" 2>/dev/null)" && [[ -n "$core_mp" && -d "$core_mp" ]]; then
            _UNIX_LAST_MOUNT_TAG="CORE|${core_mp}"
            printf '%s' "$_UNIX_LAST_MOUNT_TAG"
            return 0
        fi
    fi

    local tmp_base="${TMPDIR:-/tmp}"
    local tmp_mp=""
    tmp_mp="$(mktemp -d "${tmp_base%/}/mb_unix_mnt.XXXXXX" 2>/dev/null)" || return 1
    chmod 700 -- "$tmp_mp" 2>/dev/null || true

    local -a mount_attempts=()
    case "$fstype_lc" in
        ufs|ufs2|ffs)
            if ! _unix_kernel_supports_fs ufs; then
                rmdir -- "$tmp_mp" 2>/dev/null || true
                return 1
            fi
            case "$family_lc" in
                openbsd|netbsd)
                    mount_attempts=("ufs:ro,noexec,nosuid,nodev,ufstype=44bsd" "ufs:ro,noexec,nosuid,nodev,ufstype=ufs2")
                    ;;
                solaris|illumos)
                    mount_attempts=("ufs:ro,noexec,nosuid,nodev,ufstype=sunx86" "ufs:ro,noexec,nosuid,nodev,ufstype=sun" "ufs:ro,noexec,nosuid,nodev,ufstype=ufs2")
                    ;;
                *)
                    mount_attempts=("ufs:ro,noexec,nosuid,nodev,ufstype=ufs2" "ufs:ro,noexec,nosuid,nodev,ufstype=44bsd" "ufs:ro,noexec,nosuid,nodev,ufstype=5xbsd")
                    ;;
            esac
            ;;
        befs)
            if ! _unix_kernel_supports_fs befs; then
                rmdir -- "$tmp_mp" 2>/dev/null || true
                return 1
            fi
            mount_attempts=("befs:ro,noexec,nosuid,nodev")
            ;;
        minix)
            if ! _unix_kernel_supports_fs minix; then
                rmdir -- "$tmp_mp" 2>/dev/null || true
                return 1
            fi
            mount_attempts=("minix:ro,noexec,nosuid,nodev")
            ;;
        vfat|fat32|fat16)
            mount_attempts=("vfat:ro,noexec,nosuid,nodev,iocharset=utf8" "vfat:ro,noexec,nosuid,nodev")
            ;;
        *)
            rmdir -- "$tmp_mp" 2>/dev/null || true
            return 1
            ;;
    esac

    local spec t opts
    for spec in "${mount_attempts[@]}"; do
        t="${spec%%:*}"
        opts="${spec#*:}"
        if _unix_run_timeout 8 mount -t "$t" -o "$opts" -- "$dev" "$tmp_mp" >/dev/null 2>&1; then
            _unix_record_temp_mount "$tmp_mp"
            _UNIX_LAST_MOUNT_TAG="TEMP|${tmp_mp}"
            printf '%s' "$_UNIX_LAST_MOUNT_TAG"
            return 0
        fi
    done

    rmdir -- "$tmp_mp" 2>/dev/null || true
    return 1
}

_unix_safe_umount() {
    local mount_tag="${1:-}"
    local kind="${mount_tag%%|*}"
    local mp="${mount_tag#*|}"

    [[ -n "$mp" && "$mp" != "$mount_tag" ]] || return 0

    if [[ "$kind" == "EXISTING" ]]; then
        return 0
    fi

    if [[ "$kind" == "CORE" ]] && declare -F mb_safe_umount >/dev/null 2>&1; then
        mb_safe_umount "$mp" >/dev/null 2>&1 || true
        return 0
    fi

    if [[ "$kind" == "TEMP" ]]; then
        if _unix_is_mounted "$mp"; then
            _unix_run_timeout 8 umount -- "$mp" >/dev/null 2>&1 || _unix_run_timeout 8 umount -l -- "$mp" >/dev/null 2>&1 || true
        fi
        rmdir -- "$mp" 2>/dev/null || true
        _unix_unrecord_temp_mount "$mp"
    fi
    return 0
}

unix_detect_cleanup() {
    local -A seen_mp=()
    local -a all_mps=()
    local mp

    if (( ${#_UNIX_TEMP_MOUNTS[@]} > 0 )); then
        for mp in "${_UNIX_TEMP_MOUNTS[@]}"; do
            [[ -n "$mp" && -z "${seen_mp["$mp"]+x}" ]] || continue
            seen_mp["$mp"]=1
            all_mps+=("$mp")
        done
    fi

    if [[ -n "$_UNIX_MOUNT_STATE_FILE" && -f "$_UNIX_MOUNT_STATE_FILE" && -r "$_UNIX_MOUNT_STATE_FILE" ]]; then
        while IFS= read -r mp || [[ -n "$mp" ]]; do
            [[ -n "$mp" && -z "${seen_mp["$mp"]+x}" ]] || continue
            seen_mp["$mp"]=1
            all_mps+=("$mp")
        done < "$_UNIX_MOUNT_STATE_FILE"
    fi

    if (( ${#all_mps[@]} > 0 )); then
        for mp in "${all_mps[@]}"; do
            if _unix_is_mounted "$mp"; then
                _unix_run_timeout 8 umount -- "$mp" >/dev/null 2>&1 || _unix_run_timeout 8 umount -l -- "$mp" >/dev/null 2>&1 || true
            fi
            rmdir -- "$mp" 2>/dev/null || true
        done
    fi

    _UNIX_TEMP_MOUNTS=()
    if [[ -n "$_UNIX_MOUNT_STATE_FILE" && -f "$_UNIX_MOUNT_STATE_FILE" ]]; then
        rm -f -- "$_UNIX_MOUNT_STATE_FILE" 2>/dev/null || true
    fi
    _UNIX_MOUNT_STATE_FILE=""
    return 0
}

_unix_inspect_pe_header() {
    local file="${1:-}"
    [[ -f "$file" && -r "$file" && ! -L "$file" ]] || return 1

    local raw=""
    raw="$(od -An -v -tx1 -N 512 -- "$file" 2>/dev/null || true)"
    [[ -n "$raw" ]] || return 1

    local lf=$'\n'
    raw="${raw//"$lf"/ }"
    local -a hdr=()
    IFS=$' \t' read -ra hdr <<< "$raw"
    (( ${#hdr[@]} >= 64 )) || return 1

    [[ "${hdr[0],,}${hdr[1],,}" == "4d5a" ]] || return 1

    local off_hex="${hdr[63]}${hdr[62]}${hdr[61]}${hdr[60]}"
    [[ "$off_hex" =~ ^[0-9a-fA-F]{8}$ ]] || return 1

    local pe_off=$(( 16#${off_hex} ))
    if (( pe_off < 64 || pe_off > 65536 )); then
        return 1
    fi

    local p0="" p1="" p2="" p3="" m0="" m1=""
    if (( pe_off + 6 <= ${#hdr[@]} )); then
        p0="${hdr[pe_off]}"
        p1="${hdr[pe_off+1]}"
        p2="${hdr[pe_off+2]}"
        p3="${hdr[pe_off+3]}"
        m0="${hdr[pe_off+4]}"
        m1="${hdr[pe_off+5]}"
    else
        local pe_raw=""
        pe_raw="$(od -An -v -tx1 -j "$pe_off" -N 6 -- "$file" 2>/dev/null || true)"
        pe_raw="${pe_raw//"$lf"/ }"
        IFS=$' \t' read -r p0 p1 p2 p3 m0 m1 <<< "$pe_raw"
    fi

    [[ "${p0}${p1}${p2}${p3}${m0}${m1}" =~ ^[0-9a-fA-F]{12}$ ]] || return 1
    [[ "${p0,,}${p1,,}${p2,,}${p3,,}" == "50450000" ]] || return 1

    local machine="${m1,,}${m0,,}"
    case "$machine" in
        8664) printf 'x86_64' ;;
        aa64) printf 'aarch64' ;;
        014c) printf 'i386' ;;
        5064) printf 'riscv64' ;;
        5032) printf 'riscv32' ;;
        01c2|01c4) printf 'arm' ;;
        6264) printf 'loongarch64' ;;
        *) printf 'unknown' ;;
    esac
    return 0
}

_unix_extract_printable_stream() {
    local file="$1"
    if _unix_has_cmd strings; then
        head -c 1048576 -- "$file" 2>/dev/null | LC_ALL=C strings -n 6 2>/dev/null
    else
        head -c 1048576 -- "$file" 2>/dev/null | LC_ALL=C tr -cs '[:print:]\n' '\n' 2>/dev/null
    fi
}

_unix_signature_from_efi() {
    local file="${1:-}"
    local strict_mode="${2:-0}"

    [[ -f "$file" && -r "$file" && ! -L "$file" ]] || return 1

    if [[ -r "$UNIX_DETECT_BINARY_HELPER" ]] && _unix_has_cmd python3; then
        local py_out=""
        py_out="$(_unix_run_timeout 3 python3 -B "$UNIX_DETECT_BINARY_HELPER" --inspect-efi "$file" 2>/dev/null || true)"
        py_out="${py_out%%$'\n'*}"
        if [[ "$py_out" =~ ^(freebsd|openbsd|netbsd|dragonfly|illumos|solaris|haiku|redox|plan9|minix|qnx)\|[^[:cntrl:]]+$ ]]; then
            printf '%s' "$py_out"
            return 0
        fi
    fi

    local awk_prog='
    length($0) >= 6 {
        s = tolower($0)
        if (s ~ /ghostbsd/) { found = "freebsd|GhostBSD"; exit }
        if (s ~ /nomadbsd/) { found = "freebsd|NomadBSD"; exit }
        if (s ~ /midnightbsd/) { found = "freebsd|MidnightBSD"; exit }
        if (s ~ /hardenedbsd/) { found = "freebsd|HardenedBSD"; exit }
        if (s ~ /opnsense/) { found = "freebsd|OPNsense"; exit }
        if (s ~ /pfsense/) { found = "freebsd|pfSense"; exit }
        if (s ~ /truenas/) { found = "freebsd|TrueNAS CORE"; exit }
        if (s ~ /openindiana/) { found = "illumos|OpenIndiana"; exit }
        if (s ~ /omnios/) { found = "illumos|OmniOS"; exit }
        if (s ~ /tribblix/) { found = "illumos|Tribblix"; exit }
        if (s ~ /dragonfly\/x86|dragonfly bsd|dragonfly efi/) { found = "dragonfly|DragonFly BSD"; exit }
        if (s ~ /freebsd\/x86|freebsd\/amd64|freebsd\/arm64|freebsd\/efi|freebsd efi|freebsd loader/) { if (found == "") found = "freebsd|FreeBSD" }
        else if (s ~ /openbsd\/amd64|openbsd\/arm64|openbsd\/i386|openbsd\/riscv64|>> openbsd|openbsd boot/) { if (found == "") found = "openbsd|OpenBSD" }
        else if (s ~ /netbsd\/x86|netbsd\/amd64|netbsd\/evbarm|netbsd\/efi|netbsd efi/) { if (found == "") found = "netbsd|NetBSD" }
        else if (s ~ /illumos\/x86|illumos loader|illumos\/efi/) { if (found == "") found = "illumos|illumos" }
        else if (s ~ /oracle solaris|solaris efi|sunos/) { if (found == "") found = "solaris|Oracle Solaris" }
        else if (s ~ /haiku_loader|haiku boot loader|haiku_kernel/) { if (found == "") found = "haiku|Haiku OS" }
        else if (s ~ /redox os|redox bootloader/) { if (found == "") found = "redox|Redox OS" }
        else if (s ~ /9front|plan 9 from bell labs/) { if (found == "") found = "plan9|9front" }
        else if (s ~ /qnx neutrino|qnx6|qnx ifs/) { if (found == "") found = "qnx|QNX Neutrino" }
        else if (s ~ /minix 3/) { if (found == "") found = "minix|MINIX 3" }
        else if (strict == 0) {
            if (s ~ /freebsd/ && found == "") found = "freebsd|FreeBSD"
            else if (s ~ /openbsd/ && found == "") found = "openbsd|OpenBSD"
            else if (s ~ /netbsd/ && found == "") found = "netbsd|NetBSD"
            else if (s ~ /dragonfly/ && found == "") found = "dragonfly|DragonFly BSD"
            else if (s ~ /illumos/ && found == "") found = "illumos|illumos"
            else if (s ~ /haiku/ && found == "") found = "haiku|Haiku OS"
        }
    }
    END {
        if (found != "") print found
    }'

    local matched=""
    matched="$(_unix_extract_printable_stream "$file" | LC_ALL=C awk -v strict="$strict_mode" "$awk_prog" || true)"

    if [[ -n "$matched" ]]; then
        printf '%s' "$matched"
        return 0
    fi
    return 1
}

_unix_read_kv_from_file() {
    local file="${1:-}"
    local key="${2:-}"
    [[ -n "$key" && -f "$file" && -r "$file" && ! -L "$file" ]] || return 1

    local line="" k="" val="" count=0
    local cr=$'\r'
    while IFS= read -r line || [[ -n "$line" ]]; do
        (( ++count > 64 )) && break
        line="${line%"$cr"}"
        line="${line#"${line%%[![:space:]]*}"}"
        [[ -z "$line" || "${line:0:1}" == "#" ]] && continue
        [[ "$line" == *=* ]] || continue
        k="${line%%=*}"
        k="${k%"${k##*[![:space:]]}"}"
        [[ "$k" == "$key" ]] || continue
        val="${line#*=}"
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%"${val##*[![:space:]]}"}"
        if (( ${#val} >= 2 )); then
            if [[ "${val:0:1}" == '"' && "${val: -1}" == '"' ]]; then
                val="${val:1:${#val}-2}"
            elif [[ "${val:0:1}" == "'" && "${val: -1}" == "'" ]]; then
                val="${val:1:${#val}-2}"
            fi
        fi
        _unix_sanitize "$val"
        return 0
    done < "$file"
    return 1
}

unix_detect_efi_nvram() {
    if [[ "$MB_UNIX_SCAN_NVRAM" != "1" ]] || (( _UNIX_NVRAM_LOADED == 1 )); then
        return 0
    fi
    _UNIX_NVRAM_LOADED=1

    [[ -d /sys/firmware/efi ]] || return 0
    _unix_has_cmd efibootmgr || return 0

    local raw_out=""
    raw_out="$(_unix_run_timeout 4 efibootmgr -v 2>/dev/null || true)"
    [[ -n "$raw_out" ]] || return 0

    local line bootnum active label rest part_uuid efi_file family name
    local cr=$'\r'
    local re_line='^Boot([0-9A-Fa-f]{4})(\*?)[[:space:]]+(.+)$'
    local re_gpt='GPT,([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}),'
    local re_mbr='HD\(([0-9]+),MBR,(0x[0-9A-Fa-f]+|[0-9A-Fa-f]+),'
    local re_file='File\(([^)]+)\)'
    local re_dp='[[:space:]]+(HD|PciRoot|Acpi|FvFile|VenHw|VenMedia|BBS|File|MemoryMapped|USB)\('

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%"$cr"}"
        [[ "$line" =~ $re_line ]] || continue
        bootnum="Boot${BASH_REMATCH[1]^^}"
        active=0
        [[ "${BASH_REMATCH[2]}" == "*" ]] && active=1
        rest="${BASH_REMATCH[3]}"

        if [[ "$rest" == *$'\t'* ]]; then
            label="${rest%%$'\t'*}"
        elif [[ "$rest" == *"  "* ]]; then
            label="${rest%%  *}"
        elif [[ "$rest" =~ $re_dp ]]; then
            label="${rest%%"${BASH_REMATCH[0]}"*}"
        else
            label="$rest"
        fi
        _unix_sanitize_into "$label"
        label="$_UNIX_SANITIZED"

        part_uuid=""
        if [[ "$rest" =~ $re_gpt ]]; then
            part_uuid="${BASH_REMATCH[1],,}"
        elif [[ "$rest" =~ $re_mbr ]]; then
            local pnum="${BASH_REMATCH[1]}"
            local msig="${BASH_REMATCH[2],,}"
            msig="${msig#0x}"
            if [[ "$msig" =~ ^[0-9a-f]+$ && "$pnum" =~ ^[0-9]+$ ]]; then
                printf -v part_uuid '%08x-%02d' "$(( 16#$msig ))" "$(( 10#$pnum ))"
            fi
        fi

        efi_file=""
        if [[ "$rest" =~ $re_file ]]; then
            efi_file="$(_unix_normalize_efi_path "${BASH_REMATCH[1]}")"
        fi

        local probe="${label,,} ${efi_file,,}"
        family=""
        name=""
        if [[ "$probe" == *ghostbsd* ]]; then family="freebsd"; name="GhostBSD"
        elif [[ "$probe" == *nomadbsd* ]]; then family="freebsd"; name="NomadBSD"
        elif [[ "$probe" == *midnightbsd* ]]; then family="freebsd"; name="MidnightBSD"
        elif [[ "$probe" == *hardenedbsd* ]]; then family="freebsd"; name="HardenedBSD"
        elif [[ "$probe" == *opnsense* ]]; then family="freebsd"; name="OPNsense"
        elif [[ "$probe" == *pfsense* ]]; then family="freebsd"; name="pfSense"
        elif [[ "$probe" == *truenas* ]]; then family="freebsd"; name="TrueNAS CORE"
        elif [[ "$probe" == *freebsd* ]]; then family="freebsd"; name="FreeBSD"
        elif [[ "$probe" == *openbsd* ]]; then family="openbsd"; name="OpenBSD"
        elif [[ "$probe" == *netbsd* ]]; then family="netbsd"; name="NetBSD"
        elif [[ "$probe" == *dragonfly* ]]; then family="dragonfly"; name="DragonFly BSD"
        elif [[ "$probe" == *openindiana* ]]; then family="illumos"; name="OpenIndiana"
        elif [[ "$probe" == *omnios* ]]; then family="illumos"; name="OmniOS"
        elif [[ "$probe" == *tribblix* ]]; then family="illumos"; name="Tribblix"
        elif [[ "$probe" == *illumos* ]]; then family="illumos"; name="illumos"
        elif [[ "$probe" == *solaris* ]]; then family="solaris"; name="Oracle Solaris"
        elif [[ "$probe" == *haiku* ]]; then family="haiku"; name="Haiku OS"
        elif [[ "$probe" == *redox* ]]; then family="redox"; name="Redox OS"
        elif [[ "$probe" == *9front* ]]; then family="plan9"; name="9front"
        elif [[ "$probe" == *plan9* || "$probe" == *"plan 9"* ]]; then family="plan9"; name="Plan 9"
        elif [[ "$probe" == *qnx* ]]; then family="qnx"; name="QNX Neutrino"
        elif [[ "$probe" == *minix* ]]; then family="minix"; name="MINIX 3"
        fi

        [[ -n "$family" ]] || continue

        _UNIX_NVRAM_ENTRIES["$bootnum"]="${family}|${name}|${active}|${part_uuid}|${efi_file}|${label}"
        if [[ -n "$part_uuid" ]]; then
            _UNIX_NVRAM_BY_UUID["${family}|${part_uuid}"]="${bootnum}|${active}"
        fi
        if [[ -n "$efi_file" ]]; then
            _UNIX_NVRAM_BY_PATH["${efi_file,,}"]="${bootnum}|${active}|${part_uuid}"
        fi
    done <<< "$raw_out"
    return 0
}

unix_detect_esp_loaders() {
    local esp_mount="${1:-}"
    local esp_dev="${2:-}"
    local esp_partuuid="${3:-}"

    [[ -n "$esp_mount" && -d "$esp_mount" && -r "$esp_mount" ]] || return 0
    esp_mount="${esp_mount%/}"
    [[ -n "$esp_mount" ]] || esp_mount="/"

    local find_esp="$esp_mount"
    [[ "$find_esp" == -* ]] && find_esp="./${find_esp}"

    unix_detect_efi_nvram

    local efi_root=""
    local entry base_lc
    while IFS= read -r -d '' entry; do
        base_lc="${entry##*/}"
        base_lc="${base_lc,,}"
        if [[ "$base_lc" == "efi" && -d "$entry" ]]; then
            efi_root="$entry"
            break
        fi
    done < <(find "$find_esp" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)

    [[ -n "$efi_root" ]] || return 0

    local find_efi="$efi_root"
    [[ "$find_efi" == -* ]] && find_efi="./${find_efi}"

    local vendor_dir vendor_name vendor_lc spec family os_name prio_list base_conf
    local -A files_lc_map=()
    local -A files_depth_map=()
    local -a candidates=()
    local -a sorted_files=()
    local f fname fname_lc rel_sub depth chosen_file chosen_rel arch sig_out sig_fam sig_name conf meta
    local nvram_hit nv_num nv_act nv_uuid cand strict_mode

    while IFS= read -r -d '' vendor_dir; do
        vendor_name="${vendor_dir##*/}"
        vendor_lc="${vendor_name,,}"

        local find_vendor="$vendor_dir"
        [[ "$find_vendor" == -* ]] && find_vendor="./${find_vendor}"

        files_lc_map=()
        files_depth_map=()
        while IFS= read -r -d '' f; do
            fname="${f##*/}"
            fname_lc="${fname,,}"
            [[ "$fname_lc" == *.efi ]] || continue
            rel_sub="${f#"$vendor_dir"/}"
            if [[ "$rel_sub" == */* ]]; then
                depth=2
            else
                depth=1
            fi
            if [[ -z "${files_lc_map["$fname_lc"]+x}" ]] || (( depth < files_depth_map["$fname_lc"] )) || { (( depth == files_depth_map["$fname_lc"] )) && [[ "$f" < "${files_lc_map["$fname_lc"]}" ]]; }; then
                files_lc_map["$fname_lc"]="$f"
                files_depth_map["$fname_lc"]="$depth"
            fi
        done < <(find "$find_vendor" -mindepth 1 -maxdepth 2 -type f -print0 2>/dev/null)

        (( ${#files_lc_map[@]} > 0 )) || continue

        sorted_files=()
        while IFS= read -r fname_lc; do
            [[ -n "$fname_lc" ]] && sorted_files+=("$fname_lc")
        done < <(printf '%s\n' "${!files_lc_map[@]}" | LC_ALL=C sort)

        chosen_file=""
        arch=""
        family=""
        os_name=""
        conf=80

        if [[ -n "${UNIX_EFI_VENDOR_MAP["$vendor_lc"]:-}" ]]; then
            spec="${UNIX_EFI_VENDOR_MAP["$vendor_lc"]}"
            IFS='|' read -r family os_name prio_list base_conf <<< "$spec"
            conf="${base_conf:-92}"

            candidates=()
            IFS=':' read -ra candidates <<< "$prio_list"
            if (( ${#candidates[@]} > 0 )); then
                for cand in "${candidates[@]}"; do
                    if [[ -n "${files_lc_map["$cand"]:-}" ]]; then
                        if arch="$(_unix_inspect_pe_header "${files_lc_map["$cand"]}")"; then
                            chosen_file="${files_lc_map["$cand"]}"
                            break
                        fi
                    fi
                done
            fi

            if [[ -z "$chosen_file" && ${#sorted_files[@]} -gt 0 ]]; then
                for cand in "${sorted_files[@]}"; do
                    if arch="$(_unix_inspect_pe_header "${files_lc_map["$cand"]}")"; then
                        chosen_file="${files_lc_map["$cand"]}"
                        conf=$(( conf - 3 ))
                        break
                    fi
                done
            fi

            [[ -n "$chosen_file" ]] || continue

            if sig_out="$(_unix_signature_from_efi "$chosen_file" 0)"; then
                IFS='|' read -r sig_fam sig_name <<< "$sig_out"
                if [[ -n "$sig_fam" && "$sig_fam" == "$family" && -n "$sig_name" ]]; then
                    if [[ "$os_name" == "FreeBSD" || "$os_name" == "illumos" ]]; then
                        os_name="$sig_name"
                    fi
                    (( conf < 98 )) && conf=$(( conf + 2 ))
                fi
            fi
        else
            strict_mode=0
            [[ "$vendor_lc" == "boot" ]] && strict_mode=1

            local -a generic_prio=("bootx64.efi" "bootaa64.efi" "bootia32.efi" "bootriscv64.efi" "loader.efi" "loader64.efi" "haiku_loader.efi")
            local -a probe_order=()
            local -A probe_seen=()

            for cand in "${generic_prio[@]}"; do
                if [[ -n "${files_lc_map["$cand"]:-}" ]]; then
                    probe_order+=("$cand")
                    probe_seen["$cand"]=1
                fi
            done
            if (( ${#sorted_files[@]} > 0 )); then
                for cand in "${sorted_files[@]}"; do
                    if [[ -z "${probe_seen["$cand"]+x}" ]]; then
                        probe_order+=("$cand")
                        probe_seen["$cand"]=1
                    fi
                done
            fi

            if (( ${#probe_order[@]} > 0 )); then
                for cand in "${probe_order[@]}"; do
                    if arch="$(_unix_inspect_pe_header "${files_lc_map["$cand"]}")"; then
                        if sig_out="$(_unix_signature_from_efi "${files_lc_map["$cand"]}" "$strict_mode")"; then
                            IFS='|' read -r family os_name <<< "$sig_out"
                            chosen_file="${files_lc_map["$cand"]}"
                            if [[ "$vendor_lc" == "boot" ]]; then
                                conf=88
                            else
                                conf=90
                            fi
                            break
                        fi
                    fi
                done
            fi

            [[ -n "$chosen_file" && -n "$family" ]] || continue
        fi

        if [[ "$esp_mount" == "/" ]]; then
            chosen_rel="$chosen_file"
        else
            chosen_rel="${chosen_file#"$esp_mount"}"
        fi
        chosen_rel="$(_unix_normalize_efi_path "$chosen_rel")"

        meta="source=esp;vendor=${vendor_name};arch=${arch:-unknown}"
        [[ -n "$esp_partuuid" ]] && meta="${meta};esp_partuuid=${esp_partuuid,,}"

        nvram_hit="${_UNIX_NVRAM_BY_PATH["${chosen_rel,,}"]:-}"
        if [[ -n "$nvram_hit" ]]; then
            IFS='|' read -r nv_num nv_act nv_uuid <<< "$nvram_hit"
            meta="${meta};nvram=${nv_num};nvram_active=${nv_act}"
            (( conf < 99 )) && conf=$(( conf + 2 ))
        elif [[ -n "$esp_partuuid" && -n "${_UNIX_NVRAM_BY_UUID["${family}|${esp_partuuid,,}"]:-}" ]]; then
            IFS='|' read -r nv_num nv_act <<< "${_UNIX_NVRAM_BY_UUID["${family}|${esp_partuuid,,}"]}"
            meta="${meta};nvram=${nv_num};nvram_active=${nv_act}"
            (( conf < 99 )) && conf=$(( conf + 1 ))
        fi

        _unix_add_or_merge_entry "$family" "$os_name" "" "uefi" "$esp_dev" "$chosen_rel" "$conf" "$meta" "${esp_partuuid:-$esp_dev}" || true
    done < <(find "$find_efi" -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
    return 0
}

_unix_inspect_mounted_root() {
    local mp="${1:-}"
    local family="${2:-unix}"
    local cur_name="${3:-Unknown Unix}"
    [[ -n "$mp" && -d "$mp" ]] || return 1

    local out_name="$cur_name" out_ver=""
    local f="" val=""

    for f in "${mp}/etc/os-release" "${mp}/usr/local/etc/os-release"; do
        if [[ -f "$f" && -r "$f" && ! -L "$f" ]]; then
            val="$(_unix_read_kv_from_file "$f" "NAME" 2>/dev/null || true)"
            [[ -n "$val" ]] && out_name="$val"
            val="$(_unix_read_kv_from_file "$f" "VERSION_ID" 2>/dev/null || true)"
            [[ -n "$val" ]] && out_ver="$val"
            break
        fi
    done

    if [[ -z "$out_ver" && -f "${mp}/bin/freebsd-version" && -r "${mp}/bin/freebsd-version" && ! -L "${mp}/bin/freebsd-version" ]]; then
        val="$(awk -F= '/^USERLAND_VERSION=/{gsub(/["'\'']/, "", $2); print $2; exit}' "${mp}/bin/freebsd-version" 2>/dev/null || true)"
        [[ -n "$val" ]] && out_ver="$(_unix_sanitize "$val")"
    fi

    if [[ "$family" == "freebsd" ]]; then
        if [[ -f "${mp}/etc/version" && -r "${mp}/etc/version" && ! -L "${mp}/etc/version" ]]; then
            if [[ -d "${mp}/conf" || -f "${mp}/etc/inc/config.inc" ]]; then
                out_name="pfSense"
                out_ver="$(head -n 1 "${mp}/etc/version" 2>/dev/null || true)"
            fi
        elif [[ -f "${mp}/usr/local/opnsense/version/core" && -r "${mp}/usr/local/opnsense/version/core" && ! -L "${mp}/usr/local/opnsense/version/core" ]]; then
            out_name="OPNsense"
            out_ver="$(head -n 1 "${mp}/usr/local/opnsense/version/core" 2>/dev/null || true)"
        elif [[ -f "${mp}/usr/local/etc/pkg/repos/GhostBSD.conf" ]]; then
            out_name="GhostBSD"
        fi
    elif [[ "$family" == "illumos" || "$family" == "solaris" ]]; then
        if [[ -f "${mp}/etc/release" && -r "${mp}/etc/release" && ! -L "${mp}/etc/release" ]]; then
            val="$(head -n 1 "${mp}/etc/release" 2>/dev/null || true)"
            if [[ -n "$val" ]]; then
                val="$(_unix_sanitize "$val")"
                case "${val,,}" in
                    *openindiana*) out_name="OpenIndiana" ;;
                    *omnios*) out_name="OmniOS" ;;
                    *tribblix*) out_name="Tribblix" ;;
                    *solaris*) out_name="Oracle Solaris" ;;
                esac
            fi
        fi
    elif [[ "$family" == "haiku" ]]; then
        if [[ -d "${mp}/system" || -d "${mp}/boot/system" ]]; then
            out_name="Haiku OS"
        fi
    fi

    _unix_sanitize_into "$out_name"; out_name="$_UNIX_SANITIZED"
    _unix_sanitize_into "$out_ver"; out_ver="$_UNIX_SANITIZED"
    printf '%s|%s' "$out_name" "$out_ver"
    return 0
}

unix_detect_partitions() {
    _unix_has_cmd lsblk || return 0
    unix_detect_efi_nvram

    local line="" name="" dtype="" fstype="" parttype="" partuuid="" uuid="" label="" mnt=""
    local spec="" family="" os_name="" map_fs="" conf="" boot_mode="" meta=""
    local mount_tag="" mp="" probed="" p_name="" p_ver="" nv_num="" nv_act=""

    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        _unix_get_kv "$line" "NAME"; name="$_UNIX_KV_VAL"
        _unix_get_kv "$line" "TYPE"; dtype="$_UNIX_KV_VAL"
        _unix_get_kv "$line" "FSTYPE"; fstype="$_UNIX_KV_VAL"
        _unix_get_kv "$line" "PARTTYPE"; parttype="$_UNIX_KV_VAL"
        _unix_get_kv "$line" "PARTUUID"; partuuid="$_UNIX_KV_VAL"
        _unix_get_kv "$line" "UUID"; uuid="$_UNIX_KV_VAL"
        _unix_get_kv "$line" "LABEL"; label="$_UNIX_KV_VAL"
        _unix_get_kv "$line" "MOUNTPOINT"; mnt="$_UNIX_KV_VAL"

        [[ -n "$name" ]] || continue
        case "${dtype,,}" in
            part|lvm|crypt|md|raid*) ;;
            *) continue ;;
        esac
        [[ "$name" == /dev/* ]] || name="/dev/$name"
        [[ -b "$name" ]] || continue

        local pt_lc="${parttype,,}"
        local fs_lc="${fstype,,}"
        local pu_lc="${partuuid,,}"
        spec=""

        if [[ -n "$pt_lc" ]]; then
            if [[ -n "${UNIX_GPT_TYPE_MAP["$pt_lc"]:-}" ]]; then
                spec="${UNIX_GPT_TYPE_MAP["$pt_lc"]}"
            else
                local mbr_id="${pt_lc#0x}"
                [[ ${#mbr_id} -eq 1 ]] && mbr_id="0${mbr_id}"
                if [[ -n "${UNIX_MBR_TYPE_MAP["$mbr_id"]:-}" ]]; then
                    spec="${UNIX_MBR_TYPE_MAP["$mbr_id"]}"
                fi
            fi
        fi

        if [[ -z "$spec" ]]; then
            case "$fs_lc" in
                ufs|ufs2|ffs) spec="freebsd|FreeBSD|ufs2|80" ;;
                befs) spec="haiku|Haiku OS|befs|88" ;;
                hammer2) spec="dragonfly|DragonFly BSD|hammer2|90" ;;
                hammer) spec="dragonfly|DragonFly BSD|hammer|88" ;;
                minix) spec="minix|MINIX 3|minix|80" ;;
                *) continue ;;
            esac
        fi

        IFS='|' read -r family os_name map_fs conf <<< "$spec"
        [[ -n "$family" ]] || continue

        if [[ "$map_fs" == "zfs" && "$fs_lc" != "" && "$fs_lc" != "zfs_member" ]]; then
            continue
        fi

        local use_fs="${fs_lc:-$map_fs}"
        local ver=""
        boot_mode="bios"
        meta="source=partition;fstype=${use_fs}"
        [[ -n "$pu_lc" ]] && meta="${meta};partuuid=${pu_lc}"
        [[ -n "$uuid" ]] && meta="${meta};uuid=${uuid}"
        [[ -n "$label" ]] && meta="${meta};label=${label}"

        if [[ -n "$pu_lc" && -n "${_UNIX_NVRAM_BY_UUID["${family}|${pu_lc}"]:-}" ]]; then
            IFS='|' read -r nv_num nv_act <<< "${_UNIX_NVRAM_BY_UUID["${family}|${pu_lc}"]}"
            boot_mode="uefi"
            meta="${meta};nvram=${nv_num};nvram_active=${nv_act}"
            (( conf < 96 )) && conf=$(( conf + 6 ))
        fi

        if [[ "$map_fs" != "raw" && "$use_fs" != "zfs" && "$use_fs" != "zfs_member" ]]; then
            mount_tag=""
            if [[ -n "$mnt" && -d "$mnt" ]]; then
                mount_tag="EXISTING|${mnt}"
            elif _unix_safe_mount "$name" "$use_fs" "$family" >/dev/null 2>&1; then
                mount_tag="$_UNIX_LAST_MOUNT_TAG"
            fi
            if [[ -n "$mount_tag" ]]; then
                mp="${mount_tag#*|}"
                if probed="$(_unix_inspect_mounted_root "$mp" "$family" "$os_name")"; then
                    p_name="${probed%%|*}"
                    p_ver="${probed#*|}"
                    [[ -n "$p_name" ]] && os_name="$p_name"
                    [[ -n "$p_ver" ]] && ver="$p_ver"
                fi
                _unix_safe_umount "$mount_tag"
            fi
        fi

        _unix_add_or_merge_entry "$family" "$os_name" "$ver" "$boot_mode" "$name" "" "$conf" "$meta" "${pu_lc:-$name}" || true
    done < <(lsblk -P -pno NAME,TYPE,FSTYPE,PARTTYPE,PARTUUID,UUID,LABEL,MOUNTPOINT 2>/dev/null || true)
    return 0
}

unix_detect_zfs() {
    [[ "$MB_UNIX_SCAN_ZFS" == "1" ]] || return 0
    _unix_has_cmd zpool && _unix_has_cmd zfs || return 0

    local pool_name="" bootfs="" ds_name="" ds_mp=""
    local family="" os_name="" ver="" probed="" p_name="" p_ver=""

    while IFS=$'\t' read -r pool_name bootfs || [[ -n "$pool_name" ]]; do
        [[ -n "$pool_name" ]] || continue
        [[ -z "$bootfs" || "$bootfs" == "-" ]] && continue

        ds_mp=""
        while IFS=$'\t' read -r ds_name ds_mp || [[ -n "$ds_name" ]]; do
            if [[ "$ds_name" == "$bootfs" ]]; then
                break
            fi
            ds_mp=""
        done < <(_unix_run_timeout 4 zfs list -H -o name,mountpoint "$bootfs" 2>/dev/null || true)

        family=""
        os_name=""
        ver=""
        if [[ -n "$ds_mp" && "$ds_mp" != "none" && "$ds_mp" != "legacy" && -d "$ds_mp" ]]; then
            if [[ -f "${ds_mp}/bin/freebsd-version" && ! -L "${ds_mp}/bin/freebsd-version" ]]; then
                family="freebsd"
                os_name="FreeBSD"
                if probed="$(_unix_inspect_mounted_root "$ds_mp" "$family" "$os_name")"; then
                    p_name="${probed%%|*}"
                    p_ver="${probed#*|}"
                    [[ -n "$p_name" ]] && os_name="$p_name"
                    [[ -n "$p_ver" ]] && ver="$p_ver"
                fi
            elif [[ -f "${ds_mp}/etc/release" && ! -L "${ds_mp}/etc/release" ]]; then
                family="illumos"
                os_name="illumos"
                if probed="$(_unix_inspect_mounted_root "$ds_mp" "$family" "$os_name")"; then
                    p_name="${probed%%|*}"
                    p_ver="${probed#*|}"
                    [[ -n "$p_name" ]] && os_name="$p_name"
                    [[ -n "$p_ver" ]] && ver="$p_ver"
                fi
            fi
        fi

        [[ -n "$family" ]] || continue
        _unix_add_or_merge_entry "$family" "$os_name" "$ver" "unknown" "zfs:${bootfs}" "" "88" "source=zfs;pool=${pool_name};bootfs=${bootfs}" "zfs:${pool_name}" || true
    done < <(_unix_run_timeout 4 zpool list -H -o name,bootfs 2>/dev/null || true)
    return 0
}

unix_detect_scan() {
    UNIX_DETECTED_ENTRIES=()
    _UNIX_ENTRY_INDEX_MAP=()
    _UNIX_HINT_NOEFI_MAP=()

    unix_detect_efi_nvram
    unix_detect_partitions
    unix_detect_zfs
    return 0
}

unix_detect_all() {
    unix_detect_scan

    local esp_mp=""
    local -A seen_esps=()
    local -a esp_list=()
    for esp_mp in /efi /boot/efi /boot; do
        if [[ -d "$esp_mp" && -z "${seen_esps["$esp_mp"]+x}" ]]; then
            seen_esps["$esp_mp"]=1
            esp_list+=("$esp_mp")
        fi
    done
    if _unix_has_cmd findmnt; then
        while IFS= read -r esp_mp; do
            [[ -n "$esp_mp" && -d "$esp_mp" ]] || continue
            _unix_unescape_lsblk_into "$esp_mp"
            esp_mp="$_UNIX_UNESCAPED"
            if [[ -z "${seen_esps["$esp_mp"]+x}" ]]; then
                seen_esps["$esp_mp"]=1
                esp_list+=("$esp_mp")
            fi
        done < <(findmnt -nr -t vfat,fat,msdos -o TARGET 2>/dev/null || true)
    fi

    if (( ${#esp_list[@]} > 0 )); then
        for esp_mp in "${esp_list[@]}"; do
            unix_detect_esp_loaders "$esp_mp" "" "" || true
        done
    fi
    return 0
}
