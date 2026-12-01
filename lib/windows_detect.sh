#!/usr/bin/env bash

if [[ -n "${_LIB_WINDOWS_DETECT_SH_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi
_LIB_WINDOWS_DETECT_SH_LOADED=1

_win_ensure_array() {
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

_win_ensure_array A WINDOWS_OS_CACHE
_win_ensure_array A WINDOWS_BCD_CACHE
_win_ensure_array A TARGET_ID_INDEX
_win_ensure_array a TEMP_CLEANUP_DIRS

for _win_arr in \
    TARGET_BACKENDS TARGET_IDS TARGET_ACTIVE TARGET_DEFAULT TARGET_LABELS \
    TARGET_LOADERS TARGET_PARTUUIDS TARGET_OPTIONS TARGET_FAMILIES \
    TARGET_FLAVORS TARGET_NAMES TARGET_VERSIONS TARGET_RAW_VERSIONS \
    TARGET_DISTROS TARGET_EXTRA; do
    _win_ensure_array a "$_win_arr"
done
unset _win_arr

WIN_US=$'\x1f'
declare -g _WIN_OS_RESULT="${_WIN_OS_RESULT:-}"
declare -g _WIN_BCD_RESULT="${_WIN_BCD_RESULT:-}"
declare -g _WIN_UNESCAPED="${_WIN_UNESCAPED:-}"

win_resolve_helper_py() {
    local cand=""
    for cand in "${PY_HELPER_BIN:-}" "${BINARY_HELPER_PY:-}" "${MB_BINARY_HELPER:-}"; do
        if [[ -n "$cand" && -r "$cand" ]]; then
            printf '%s' "$cand"
            return 0
        fi
    done
    local self_dir=""
    self_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P || true)"
    if [[ -n "$self_dir" && -r "$self_dir/binary_helper.py" ]]; then
        BINARY_HELPER_PY="$self_dir/binary_helper.py"
        printf '%s' "$BINARY_HELPER_PY"
        return 0
    fi
    return 1
}

win_run_helper() {
    local use_root=0
    if [[ "${1:-}" == "--root" ]]; then
        use_root=1
        shift
    fi
    if (( use_root == 0 )) && declare -F run_binary_helper >/dev/null 2>&1; then
        run_binary_helper "$@"
        return $?
    fi
    local helper_py=""
    helper_py="$(win_resolve_helper_py 2>/dev/null || true)"
    local py_bin="${PYTHON_BIN:-}"
    if [[ -z "$py_bin" || ! -x "$py_bin" ]]; then
        py_bin="$(command -v python3 2>/dev/null || true)"
    fi
    [[ -n "$py_bin" && -x "$py_bin" && -n "$helper_py" && -r "$helper_py" ]] || return 1
    if (( use_root == 1 && EUID != 0 )); then
        if declare -F action_run_priv >/dev/null 2>&1; then
            action_run_priv "$py_bin" -B "$helper_py" "$@"
            return $?
        fi
        if sudo -n -- "$py_bin" -B "$helper_py" "$@"; then
            return 0
        fi
        if [[ -t 0 ]] && command -v sudo >/dev/null 2>&1; then
            sudo -- "$py_bin" -B "$helper_py" "$@"
            return $?
        fi
        return 1
    else
        "$py_bin" -B "$helper_py" "$@"
    fi
}

win_kv_get_any() {
    local blob="${1:-}"
    shift || true
    local key="" val="" line=""
    for key in "$@"; do
        if declare -F kv_get >/dev/null 2>&1; then
            val="$(kv_get "$blob" "$key" 2>/dev/null || true)"
            if [[ -n "$val" ]]; then
                printf '%s' "$val"
                return 0
            fi
        else
            while IFS= read -r line || [[ -n "$line" ]]; do
                if [[ "$line" == "${key}="* ]]; then
                    val="${line#*=}"
                    if [[ -n "$val" ]]; then
                        printf '%s' "$val"
                        return 0
                    fi
                fi
            done <<< "$blob"
        fi
    done
    return 1
}

win_trim() {
    local val="${1:-}"
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    printf '%s' "$val"
}

win_sanitize_extra_val() {
    local val="${1:-}"
    val="${val//;/ }"
    val="${val//$'\n'/ }"
    val="${val//$'\r'/ }"
    val="${val//$'\x1f'/ }"
    printf '%s' "$val"
}

win_sanitize_relpath() {
    local raw="${1:-}"
    [[ -n "$raw" ]] || return 1
    if [[ "$raw" == *[[:cntrl:]]* ]]; then
        return 1
    fi
    local rel="${raw//\\//}"
    rel="${rel#"${rel%%[![:space:]]*}"}"
    rel="${rel%"${rel##*[![:space:]]}"}"
    while [[ "$rel" == *"//"* ]]; do
        rel="${rel//\/\//\/}"
    done
    rel="${rel#/}"
    rel="${rel%/}"
    [[ -n "$rel" ]] || return 1
    local -a parts=()
    local -a clean_parts=()
    local part=""
    IFS='/' read -r -a parts <<< "$rel"
    if (( ${#parts[@]} > 0 )); then
        for part in "${parts[@]}"; do
            if [[ -z "$part" || "$part" == "." ]]; then
                continue
            fi
            if [[ "$part" == ".." ]]; then
                return 1
            fi
            clean_parts+=("$part")
        done
    fi
    (( ${#clean_parts[@]} > 0 )) || return 1
    local joined=""
    local IFS='/'
    joined="${clean_parts[*]}"
    printf '%s' "$joined"
}

win_normalize_uuid() {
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

win_normalize_guid() {
    local raw="${1:-}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="${raw,,}"
    raw="${raw#\{}"
    raw="${raw%\}}"
    if [[ "$raw" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]]; then
        printf '{%s}' "$raw"
        return 0
    fi
    return 1
}

win_short_guid_tag() {
    local norm=""
    norm="$(win_normalize_guid "${1:-}" 2>/dev/null || true)"
    [[ -n "$norm" ]] || return 1
    local stripped="${norm#\{}"
    printf '%s' "${stripped:0:8}"
}

windows_release_tag() {
    local build="${1:-}"
    [[ "$build" =~ ^[0-9]+$ ]] || return 0
    local build_num=$((10#$build))
    case "$build_num" in
        10240) printf '1507' ;;
        10586) printf '1511' ;;
        14393) printf '1607' ;;
        15063) printf '1703' ;;
        16299) printf '1709' ;;
        17134) printf '1803' ;;
        17763) printf '1809' ;;
        18362) printf '1903' ;;
        18363) printf '1909' ;;
        19041) printf '2004' ;;
        19042) printf '20H2' ;;
        19043) printf '21H1' ;;
        19044) printf '21H2' ;;
        19045) printf '22H2' ;;
        20348) printf '21H2' ;;
        22000) printf '21H2' ;;
        22621) printf '22H2' ;;
        22631) printf '23H2' ;;
        26100) printf '24H2' ;;
        26200) printf '25H2' ;;
        *)
            if (( build_num >= 27000 )); then
                printf 'Canary'
            fi
            ;;
    esac
}

normalize_windows_edition() {
    local ed="${1:-}"
    ed="${ed,,}"
    ed="${ed// /}"
    case "$ed" in
        professional|pro|professionalcountryspecific|professionalsinglelanguage) printf 'pro' ;;
        professionaln|pron) printf 'pro n' ;;
        professionalworkstation|proforworkstations) printf 'pro for workstations' ;;
        professionalworkstationn) printf 'pro for workstations n' ;;
        professionaleducation|proeducation) printf 'pro education' ;;
        professionaleducationn) printf 'pro education n' ;;
        core|home) printf 'home' ;;
        coren|homen) printf 'home n' ;;
        corecountryspecific|coresinglelanguage|coreconnected*) printf 'home' ;;
        enterprise) printf 'enterprise' ;;
        enterprisen) printf 'enterprise n' ;;
        enterprises|enterpriseltsc|enterpriseltsb) printf 'enterprise ltsc' ;;
        enterprisesn) printf 'enterprise ltsc n' ;;
        iotenterprise) printf 'iot enterprise' ;;
        iotenterprises) printf 'iot enterprise ltsc' ;;
        education) printf 'education' ;;
        educationn) printf 'education n' ;;
        cloudedition*) printf 'se' ;;
        ultimate*) printf 'ultimate' ;;
        homepremium*) printf 'home premium' ;;
        homebasic*) printf 'home basic' ;;
        starter*) printf 'starter' ;;
        serverstandard*) printf 'standard' ;;
        serverdatacenter*) printf 'datacenter' ;;
        serveressentials*) printf 'essentials' ;;
        serverazurestack*) printf 'azure stack hci' ;;
        *) printf '' ;;
    esac
}

infer_windows_major_minor() {
    local build="${1:-}"
    local pe_ver="${2:-}"
    local r_maj="${3:-}"
    local r_min="${4:-}"
    local r_cur_ver="${5:-}"
    if [[ "$r_maj" =~ ^[0-9]+$ ]]; then
        local min_out="0"
        [[ "$r_min" =~ ^[0-9]+$ ]] && min_out="$((10#$r_min))"
        printf '%d.%d' "$((10#$r_maj))" "$min_out"
        return 0
    fi
    if [[ "$build" =~ ^[0-9]+$ ]]; then
        local bnum=$((10#$build))
        if (( bnum >= 10000 )); then
            printf '10.0'
            return 0
        fi
    fi
    if [[ "$pe_ver" =~ ^([0-9]+)\.([0-9]+)\. ]]; then
        printf '%d.%d' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))"
        return 0
    fi
    if [[ "$r_cur_ver" =~ ^([0-9]+)\.([0-9]+) ]]; then
        printf '%d.%d' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))"
        return 0
    fi
    if [[ "$build" =~ ^[0-9]+$ ]]; then
        local bnum=$((10#$build))
        if (( bnum >= 9600 )); then
            printf '6.3'
        elif (( bnum >= 9200 )); then
            printf '6.2'
        elif (( bnum >= 7600 )); then
            printf '6.1'
        elif (( bnum >= 6000 )); then
            printf '6.0'
        elif (( bnum >= 3790 )); then
            printf '5.2'
        elif (( bnum >= 2600 )); then
            printf '5.1'
        else
            printf '10.0'
        fi
        return 0
    fi
    printf '10.0'
}

map_windows_version() {
    local version="${1:-}"
    local hint="${2:-}"
    local edition_raw="${3:-}"
    local inst_type="${4:-}"
    local ver_source="${5:-os}"
    hint="${hint,,}"
    inst_type="${inst_type,,}"
    local ed_lower="${edition_raw,,}"
    local major="" minor="" build=""
    local major_num=0 minor_num=0 build_num=0
    if [[ "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+) ]]; then
        major="${BASH_REMATCH[1]}"
        minor="${BASH_REMATCH[2]}"
        build="${BASH_REMATCH[3]}"
        major_num=$((10#$major))
        minor_num=$((10#$minor))
        build_num=$((10#$build))
    fi
    local ed_tag=""
    ed_tag="$(normalize_windows_edition "$edition_raw")"
    local is_server=0
    if [[ "$inst_type" == *server* || "$hint" == *server* || "$ed_lower" == server* ]]; then
        is_server=1
    fi
    local base_name=""
    if [[ "$ver_source" == "loader" ]]; then
        if [[ "$hint" == *"server 2025"* ]]; then
            base_name="windows server 2025"
        elif [[ "$hint" == *"server 2022"* ]]; then
            base_name="windows server 2022"
        elif [[ "$hint" == *"server 2019"* ]]; then
            base_name="windows server 2019"
        elif [[ "$hint" == *"server 2016"* ]]; then
            base_name="windows server 2016"
        elif [[ "$hint" == *"windows 10"* && "$hint" != *"windows 11"* ]]; then
            base_name="windows 10"
        elif [[ "$hint" == *"windows 11"* && "$hint" != *"windows 10"* ]]; then
            base_name="windows 11"
        elif [[ "$hint" == *"windows 8.1"* ]]; then
            base_name="windows 8.1"
        elif [[ "$hint" == *"windows 8"* ]]; then
            base_name="windows 8"
        elif [[ "$hint" == *"windows 7"* ]]; then
            base_name="windows 7"
        elif [[ "$hint" == *"windows vista"* ]]; then
            base_name="windows vista"
        elif [[ "$hint" == *"windows xp"* ]]; then
            base_name="windows xp"
        fi
    fi
    if [[ -z "$base_name" && -n "$major" ]]; then
        if (( major_num == 5 && minor_num == 1 )); then
            base_name="windows xp"
        elif (( major_num == 5 && minor_num == 2 )); then
            if (( is_server == 1 )); then
                base_name="windows server 2003"
            else
                base_name="windows xp"
            fi
        elif (( major_num == 6 && minor_num == 0 )); then
            if (( is_server == 1 )); then
                base_name="windows server 2008"
            else
                base_name="windows vista"
            fi
        elif (( major_num == 6 && minor_num == 1 )); then
            if (( is_server == 1 )); then
                base_name="windows server 2008 r2"
            else
                base_name="windows 7"
            fi
        elif (( major_num == 6 && minor_num == 2 )); then
            if (( is_server == 1 )); then
                base_name="windows server 2012"
            else
                base_name="windows 8"
            fi
        elif (( major_num == 6 && minor_num == 3 )); then
            if (( is_server == 1 )); then
                base_name="windows server 2012 r2"
            else
                base_name="windows 8.1"
            fi
        elif (( major_num == 10 || (major_num == 6 && minor_num == 4) )); then
            if [[ "$hint" == *"server 2025"* ]] || (( is_server == 1 && build_num >= 26000 )); then
                base_name="windows server 2025"
            elif [[ "$hint" == *"server 2022"* ]] || (( is_server == 1 && build_num >= 20348 && build_num < 26000 )); then
                base_name="windows server 2022"
            elif [[ "$hint" == *"server 2019"* ]] || (( is_server == 1 && build_num >= 17763 && build_num < 20348 )); then
                base_name="windows server 2019"
            elif [[ "$hint" == *"server 2016"* ]] || (( is_server == 1 && build_num >= 14393 && build_num < 17763 )); then
                base_name="windows server 2016"
            elif (( is_server == 1 )); then
                base_name="windows server"
            elif (( build_num >= 22000 )); then
                base_name="windows 11"
            else
                base_name="windows 10"
            fi
        fi
    fi
    [[ -n "$base_name" ]] || return 1
    if [[ -n "$ed_tag" && "$base_name" != *"$ed_tag"* ]]; then
        printf '%s %s' "$base_name" "$ed_tag"
    else
        printf '%s' "$base_name"
    fi
}

format_windows_display_name() {
    local os_name="${1:-}"
    local disp_ver="${2:-}"
    local build="${3:-}"
    local ubr="${4:-}"
    local -a words=()
    local -a formatted=()
    local w="" lw=""
    IFS=' ' read -r -a words <<< "$os_name"
    if (( ${#words[@]} > 0 )); then
        for w in "${words[@]}"; do
            [[ -n "$w" ]] || continue
            lw="${w,,}"
            case "$lw" in
                xp|r2|se|ltsc|ltsb|n|hci)
                    formatted+=("${lw^^}")
                    ;;
                iot)
                    formatted+=("IoT")
                    ;;
                for)
                    formatted+=("for")
                    ;;
                *)
                    formatted+=("${lw^}")
                    ;;
            esac
        done
    fi
    local title=""
    if (( ${#formatted[@]} > 0 )); then
        local IFS=' '
        title="${formatted[*]}"
    else
        title="Windows"
    fi
    local use_disp="$disp_ver"
    if [[ -n "$use_disp" && "${title,,}" == *"${use_disp,,}"* ]]; then
        use_disp=""
    fi
    local build_part=""
    if [[ "$build" =~ ^[0-9]+$ ]]; then
        if [[ "$ubr" =~ ^[0-9]+$ ]]; then
            build_part="${build}.${ubr}"
        else
            build_part="${build}"
        fi
    fi
    if [[ -n "$use_disp" && -n "$build_part" ]]; then
        printf '%s %s (%s)' "$title" "$use_disp" "$build_part"
    elif [[ -n "$use_disp" ]]; then
        printf '%s %s' "$title" "$use_disp"
    elif [[ -n "$build_part" ]]; then
        printf '%s (%s)' "$title" "$build_part"
    else
        printf '%s' "$title"
    fi
}

resolve_windows_mounted_file() {
    local mountpoint="${1:-}"
    local rel_path="${2:-}"
    [[ -n "$mountpoint" && -d "$mountpoint" ]] || return 1
    local clean_rel=""
    clean_rel="$(win_sanitize_relpath "$rel_path" 2>/dev/null || true)"
    [[ -n "$clean_rel" ]] || return 1
    local resolved=""
    if declare -F resolve_case_insensitive_file >/dev/null 2>&1; then
        resolved="$(resolve_case_insensitive_file "$mountpoint" "$clean_rel" 2>/dev/null || true)"
    elif [[ -f "${mountpoint%/}/${clean_rel}" ]]; then
        resolved="${mountpoint%/}/${clean_rel}"
    fi
    if [[ -n "$resolved" && -f "$resolved" && -s "$resolved" && -r "$resolved" ]]; then
        printf '%s' "$resolved"
        return 0
    fi
    return 1
}

win_run_ntfscat() {
    local device="$1"
    local ntfs_path="$2"
    local out_file="$3"
    local force_flag="${4:-0}"
    local ntfscat_cmd="${NTFSCAT_BIN:-}"
    [[ -n "$ntfscat_cmd" && -x "$ntfscat_cmd" && -b "$device" ]] || return 2
    local rc=1 err_msg=""
    if (( force_flag == 1 )); then
        if (( EUID == 0 )); then
            err_msg="$("$ntfscat_cmd" -f "$device" "$ntfs_path" 2>&1 > "$out_file")" && rc=0 || rc=$?
        else
            err_msg="$(sudo -n -- "$ntfscat_cmd" -f "$device" "$ntfs_path" 2>&1 > "$out_file")" && rc=0 || rc=$?
        fi
    else
        if (( EUID == 0 )); then
            err_msg="$("$ntfscat_cmd" "$device" "$ntfs_path" 2>&1 > "$out_file")" && rc=0 || rc=$?
        else
            err_msg="$(sudo -n -- "$ntfscat_cmd" "$device" "$ntfs_path" 2>&1 > "$out_file")" && rc=0 || rc=$?
        fi
    fi
    if (( rc == 0 )) && [[ -s "$out_file" ]]; then
        return 0
    fi
    rm -f -- "$out_file" 2>/dev/null || true
    local err_low="${err_msg,,}"
    if [[ "$err_low" == *"hibernat"* || "$err_low" == *"unclean"* || "$err_low" == *"dirty"* || "$err_low" == *"logfile"* || "$err_low" == *"force"* ]]; then
        return 3
    fi
    if [[ "$err_low" == *"permission denied"* || "$err_low" == *"password is required"* || "$err_low" == *"ntfs signature is missing"* || "$err_low" == *"not an ntfs"* || "$err_low" == *"failed to open"* || "$err_low" == *"failed to mount"* ]]; then
        return 2
    fi
    return 1
}

extract_windows_file_from_device() {
    local device="${1:-}"
    local mountpoint="${2:-}"
    local rel_path="${3:-}"
    local out_file="${4:-}"
    [[ -n "$out_file" ]] || return 1
    local clean_rel=""
    clean_rel="$(win_sanitize_relpath "$rel_path" 2>/dev/null || true)"
    [[ -n "$clean_rel" ]] || return 1
    if [[ -n "$mountpoint" && -d "$mountpoint" ]]; then
        local resolved=""
        resolved="$(resolve_windows_mounted_file "$mountpoint" "$clean_rel" 2>/dev/null || true)"
        if [[ -n "$resolved" ]]; then
            if cp -- "$resolved" "$out_file" 2>/dev/null && [[ -s "$out_file" ]]; then
                return 0
            fi
            rm -f -- "$out_file" 2>/dev/null || true
        fi
    fi
    if [[ -n "${NTFSCAT_BIN:-}" && -b "$device" ]]; then
        local -a candidates=("/$clean_rel")
        local -A seen_paths=()
        seen_paths["/$clean_rel"]=1
        local sys_root="${clean_rel%%/*}"
        local rest=""
        if [[ "$clean_rel" == */* ]]; then
            rest="${clean_rel#*/}"
        fi
        local alt=""
        if [[ -n "$rest" ]]; then
            local rest_low="${rest,,}"
            local -a preset_paths=()
            if [[ "$rest_low" == "system32/config/software" ]]; then
                preset_paths=(
                    "/${sys_root}/System32/config/SOFTWARE"
                    "/Windows/System32/config/SOFTWARE"
                    "/WINDOWS/system32/config/SOFTWARE"
                    "/WINDOWS/SYSTEM32/CONFIG/SOFTWARE"
                    "/windows/system32/config/software"
                )
            elif [[ "$rest_low" == "system32/ntoskrnl.exe" ]]; then
                preset_paths=(
                    "/${sys_root}/System32/ntoskrnl.exe"
                    "/Windows/System32/ntoskrnl.exe"
                    "/WINDOWS/system32/ntoskrnl.exe"
                    "/WINDOWS/SYSTEM32/NTOSKRNL.EXE"
                    "/windows/system32/ntoskrnl.exe"
                )
            elif [[ "$rest_low" == "system32/winload.efi" ]]; then
                preset_paths=(
                    "/${sys_root}/System32/winload.efi"
                    "/Windows/System32/winload.efi"
                    "/WINDOWS/system32/winload.efi"
                    "/windows/system32/winload.efi"
                )
            else
                preset_paths=(
                    "/Windows/${rest}"
                    "/WINDOWS/${rest^^}"
                    "/windows/${rest,,}"
                )
            fi
            if (( ${#preset_paths[@]} > 0 )); then
                for alt in "${preset_paths[@]}"; do
                    if [[ -z "${seen_paths[$alt]+x}" ]]; then
                        seen_paths["$alt"]=1
                        candidates+=("$alt")
                    fi
                done
            fi
        fi
        local cand_path="" rc=1 need_force=0
        if (( ${#candidates[@]} > 0 )); then
            for cand_path in "${candidates[@]}"; do
                win_run_ntfscat "$device" "$cand_path" "$out_file" 0
                rc=$?
                if (( rc == 0 )); then
                    return 0
                elif (( rc == 2 )); then
                    return 1
                elif (( rc == 3 )); then
                    need_force=1
                    break
                fi
            done
        fi
        if (( need_force == 1 && ${#candidates[@]} > 0 )); then
            for cand_path in "${candidates[@]}"; do
                win_run_ntfscat "$device" "$cand_path" "$out_file" 1
                rc=$?
                if (( rc == 0 )); then
                    return 0
                elif (( rc == 2 )); then
                    return 1
                fi
            done
        fi
    fi
    return 1
}

_win_unescape_lsblk_into() {
    local s="${1:-}"
    if [[ "$s" != *'\x'* ]]; then
        _WIN_UNESCAPED="$s"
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
    _WIN_UNESCAPED="${out}${s}"
}

find_windows_candidate_devices() {
    command -v lsblk >/dev/null 2>&1 || return 0
    local line="" name="" dtype="" fstype="" parttype=""
    local -a primary=()
    local -a secondary=()
    local -A seen_devs=()
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        name=""
        dtype=""
        fstype=""
        parttype=""
        if [[ "$line" =~ NAME=\"([^\"]*)\" ]]; then _win_unescape_lsblk_into "${BASH_REMATCH[1]}"; name="$_WIN_UNESCAPED"; fi
        if [[ "$line" =~ TYPE=\"([^\"]*)\" ]]; then _win_unescape_lsblk_into "${BASH_REMATCH[1]}"; dtype="$_WIN_UNESCAPED"; fi
        if [[ "$line" =~ FSTYPE=\"([^\"]*)\" ]]; then _win_unescape_lsblk_into "${BASH_REMATCH[1]}"; fstype="$_WIN_UNESCAPED"; fi
        if [[ "$line" =~ PARTTYPE=\"([^\"]*)\" ]]; then _win_unescape_lsblk_into "${BASH_REMATCH[1]}"; parttype="$_WIN_UNESCAPED"; fi
        [[ -n "$name" ]] || continue
        case "${dtype,,}" in
            part|lvm|crypt|md|raid*) ;;
            *) continue ;;
        esac
        [[ "$name" == /dev/* ]] || name="/dev/$name"
        [[ -b "$name" ]] || continue
        [[ -z "${seen_devs[$name]+x}" ]] || continue
        local pt_low="${parttype,,}"
        local fs_low="${fstype,,}"
        if [[ "$pt_low" == "e3c9e316-0b5c-4db8-817d-f92df00215ae" ]]; then
            continue
        fi
        if [[ "$pt_low" == "c12a7328-f81f-11d2-ba4b-00a0c93ec93b" ]]; then
            continue
        fi
        if [[ "$pt_low" == "de94bba4-06d1-4d40-a16a-bfd50179d6ac" || "$pt_low" == "0x27" ]]; then
            case "$fs_low" in
                ntfs|ntfs3|ntfs-3g|fuseblk|"")
                    seen_devs["$name"]=1
                    secondary+=("$name")
                    ;;
            esac
            continue
        fi
        case "$fs_low" in
            ntfs|ntfs3|ntfs-3g|fuseblk)
                seen_devs["$name"]=1
                primary+=("$name")
                ;;
            "")
                if [[ "$pt_low" == "ebd0a0a2-b9e5-4433-87c0-68b6b72699c7" || "$pt_low" == "0x7" || "$pt_low" == "0x07" ]]; then
                    seen_devs["$name"]=1
                    secondary+=("$name")
                fi
                ;;
        esac
    done < <(lsblk -P -pno NAME,TYPE,FSTYPE,PARTTYPE 2>/dev/null || true)
    local dev=""
    if (( ${#primary[@]} > 0 )); then
        for dev in "${primary[@]}"; do
            printf '%s\n' "$dev"
        done
    fi
    if (( ${#secondary[@]} > 0 )); then
        for dev in "${secondary[@]}"; do
            printf '%s\n' "$dev"
        done
    fi
}

_win_cleanup_temp_dir() {
    local d="${1:-}"
    [[ -n "$d" ]] || return 0
    if declare -F release_temp_path >/dev/null 2>&1; then
        release_temp_path "$d" >/dev/null 2>&1 || true
    elif [[ -d "$d" ]]; then
        rm -rf -- "$d" 2>/dev/null || true
    fi
}

_inspect_windows_os_partition_into() {
    _WIN_OS_RESULT=""
    local raw_partuuid="${1:-}"
    local sysroot="${2:-\\Windows}"
    local win_partuuid=""
    win_partuuid="$(win_normalize_uuid "$raw_partuuid" 2>/dev/null || true)"
    local clean_sysroot=""
    clean_sysroot="$(win_sanitize_relpath "$sysroot" 2>/dev/null || true)"
    [[ -n "$clean_sysroot" ]] || clean_sysroot="Windows"
    local cache_key="${win_partuuid}|${clean_sysroot,,}"
    if [[ -n "${WINDOWS_OS_CACHE[$cache_key]+x}" ]]; then
        _WIN_OS_RESULT="${WINDOWS_OS_CACHE[$cache_key]}"
        [[ -n "$_WIN_OS_RESULT" ]]
        return $?
    fi
    local device="" mountpoint="" tmp_work=""
    local kernel_path="" hive_path=""
    if [[ -n "$win_partuuid" ]] && declare -F get_partuuid_device >/dev/null 2>&1; then
        device="$(get_partuuid_device "$win_partuuid" 2>/dev/null || true)"
    fi
    if [[ -z "$device" ]]; then
        local cand="" cand_mnt="" probe_file=""
        while IFS= read -r cand || [[ -n "$cand" ]]; do
            [[ -b "$cand" ]] || continue
            cand_mnt=""
            if declare -F find_partition_mount >/dev/null 2>&1; then
                cand_mnt="$(find_partition_mount "$cand" 2>/dev/null || true)"
            fi
            if [[ -n "$cand_mnt" && -d "$cand_mnt" ]]; then
                probe_file="$(resolve_windows_mounted_file "$cand_mnt" "${clean_sysroot}/System32/ntoskrnl.exe" 2>/dev/null || true)"
                if [[ -n "$probe_file" ]]; then
                    device="$cand"
                    mountpoint="$cand_mnt"
                    kernel_path="$probe_file"
                    break
                fi
                probe_file="$(resolve_windows_mounted_file "$cand_mnt" "${clean_sysroot}/System32/config/SOFTWARE" 2>/dev/null || true)"
                if [[ -n "$probe_file" ]]; then
                    device="$cand"
                    mountpoint="$cand_mnt"
                    hive_path="$probe_file"
                    break
                fi
                continue
            fi
            if [[ -n "${NTFSCAT_BIN:-}" ]]; then
                if [[ -z "$tmp_work" ]]; then
                    tmp_work="$(mktemp -d)"
                    TEMP_CLEANUP_DIRS+=("$tmp_work")
                fi
                if extract_windows_file_from_device "$cand" "" "${clean_sysroot}/System32/ntoskrnl.exe" "$tmp_work/ntoskrnl.exe"; then
                    device="$cand"
                    kernel_path="$tmp_work/ntoskrnl.exe"
                    break
                fi
                if extract_windows_file_from_device "$cand" "" "${clean_sysroot}/System32/config/SOFTWARE" "$tmp_work/SOFTWARE"; then
                    device="$cand"
                    hive_path="$tmp_work/SOFTWARE"
                    break
                fi
            fi
            if declare -F mount_readonly_temp >/dev/null 2>&1; then
                cand_mnt="$(mount_readonly_temp "$cand" "ntfs" 2>/dev/null || true)"
                if [[ -n "$cand_mnt" && -d "$cand_mnt" ]]; then
                    probe_file="$(resolve_windows_mounted_file "$cand_mnt" "${clean_sysroot}/System32/ntoskrnl.exe" 2>/dev/null || true)"
                    if [[ -n "$probe_file" ]]; then
                        device="$cand"
                        mountpoint="$cand_mnt"
                        kernel_path="$probe_file"
                        break
                    fi
                    probe_file="$(resolve_windows_mounted_file "$cand_mnt" "${clean_sysroot}/System32/config/SOFTWARE" 2>/dev/null || true)"
                    if [[ -n "$probe_file" ]]; then
                        device="$cand"
                        mountpoint="$cand_mnt"
                        hive_path="$probe_file"
                        break
                    fi
                fi
            fi
        done < <(find_windows_candidate_devices)
    fi
    if [[ -z "$device" || ! -b "$device" ]]; then
        _win_cleanup_temp_dir "$tmp_work"
        WINDOWS_OS_CACHE["$cache_key"]=""
        return 1
    fi
    if [[ -z "$mountpoint" ]] && declare -F find_partition_mount >/dev/null 2>&1; then
        mountpoint="$(find_partition_mount "$device" 2>/dev/null || true)"
    fi
    if [[ -n "$mountpoint" && -d "$mountpoint" ]]; then
        if [[ -z "$kernel_path" ]]; then
            kernel_path="$(resolve_windows_mounted_file "$mountpoint" "${clean_sysroot}/System32/ntoskrnl.exe" 2>/dev/null || true)"
            [[ -n "$kernel_path" ]] || kernel_path="$(resolve_windows_mounted_file "$mountpoint" "${clean_sysroot}/System32/winload.efi" 2>/dev/null || true)"
        fi
        if [[ -z "$hive_path" ]]; then
            hive_path="$(resolve_windows_mounted_file "$mountpoint" "${clean_sysroot}/System32/config/SOFTWARE" 2>/dev/null || true)"
        fi
    else
        if [[ -z "$tmp_work" ]]; then
            tmp_work="$(mktemp -d)"
            TEMP_CLEANUP_DIRS+=("$tmp_work")
        fi
        if [[ -z "$kernel_path" ]]; then
            if extract_windows_file_from_device "$device" "" "${clean_sysroot}/System32/ntoskrnl.exe" "$tmp_work/ntoskrnl.exe" || \
               extract_windows_file_from_device "$device" "" "${clean_sysroot}/System32/winload.efi" "$tmp_work/ntoskrnl.exe"; then
                kernel_path="$tmp_work/ntoskrnl.exe"
            fi
        fi
        if [[ -z "$hive_path" ]]; then
            if extract_windows_file_from_device "$device" "" "${clean_sysroot}/System32/config/SOFTWARE" "$tmp_work/SOFTWARE"; then
                hive_path="$tmp_work/SOFTWARE"
            fi
        fi
        if [[ -z "$kernel_path" && -z "$hive_path" ]] && declare -F mount_readonly_temp >/dev/null 2>&1; then
            local ro_mnt=""
            ro_mnt="$(mount_readonly_temp "$device" "ntfs" 2>/dev/null || true)"
            if [[ -n "$ro_mnt" && -d "$ro_mnt" ]]; then
                mountpoint="$ro_mnt"
                kernel_path="$(resolve_windows_mounted_file "$mountpoint" "${clean_sysroot}/System32/ntoskrnl.exe" 2>/dev/null || true)"
                [[ -n "$kernel_path" ]] || kernel_path="$(resolve_windows_mounted_file "$mountpoint" "${clean_sysroot}/System32/winload.efi" 2>/dev/null || true)"
                hive_path="$(resolve_windows_mounted_file "$mountpoint" "${clean_sysroot}/System32/config/SOFTWARE" 2>/dev/null || true)"
            fi
        fi
    fi
    if [[ -z "$kernel_path" && -z "$hive_path" ]]; then
        _win_cleanup_temp_dir "$tmp_work"
        WINDOWS_OS_CACHE["$cache_key"]=""
        return 1
    fi
    local pe_info="" hive_info=""
    if [[ -n "$kernel_path" && -s "$kernel_path" ]]; then
        pe_info="$(win_run_helper pe-details "$kernel_path" 2>/dev/null || true)"
        if [[ -z "$pe_info" ]] && declare -F extract_pe_details >/dev/null 2>&1; then
            pe_info="$(extract_pe_details "$kernel_path" 2>/dev/null || true)"
        fi
    fi
    if [[ -n "$hive_path" && -s "$hive_path" ]]; then
        hive_info="$(win_run_helper win-software "$hive_path" 2>/dev/null || true)"
    fi
    _win_cleanup_temp_dir "$tmp_work"
    local pe_ver="" pe_prod=""
    pe_ver="$(win_kv_get_any "$pe_info" "VERSION" "PE_VERSION" 2>/dev/null || true)"
    pe_prod="$(win_kv_get_any "$pe_info" "PRODUCT_NAME" "PE_PRODUCT_NAME" 2>/dev/null || true)"
    local r_prod="" r_disp="" r_rel="" r_build="" r_ubr="" r_ed="" r_inst="" r_maj="" r_min="" r_cur_ver=""
    r_prod="$(win_kv_get_any "$hive_info" "ProductName" "PRODUCT_NAME" 2>/dev/null || true)"
    r_disp="$(win_kv_get_any "$hive_info" "DisplayVersion" "DISPLAY_VERSION" 2>/dev/null || true)"
    r_rel="$(win_kv_get_any "$hive_info" "ReleaseId" "RELEASE_ID" 2>/dev/null || true)"
    r_build="$(win_kv_get_any "$hive_info" "CurrentBuildNumber" "CURRENT_BUILD_NUMBER" "BUILD" 2>/dev/null || true)"
    r_ubr="$(win_kv_get_any "$hive_info" "UBR" 2>/dev/null || true)"
    r_ed="$(win_kv_get_any "$hive_info" "EditionID" "EDITION_ID" "EDITION" 2>/dev/null || true)"
    r_inst="$(win_kv_get_any "$hive_info" "InstallationType" "INSTALLATION_TYPE" "INST_TYPE" 2>/dev/null || true)"
    r_maj="$(win_kv_get_any "$hive_info" "CurrentMajorVersionNumber" "MAJOR_VERSION" 2>/dev/null || true)"
    r_min="$(win_kv_get_any "$hive_info" "CurrentMinorVersionNumber" "MINOR_VERSION" 2>/dev/null || true)"
    r_cur_ver="$(win_kv_get_any "$hive_info" "CurrentVersion" "CURRENT_VERSION" 2>/dev/null || true)"
    local ver_found="$pe_ver"
    local build_found="" ubr_found="$r_ubr"
    local pe_build="" pe_ubr=""
    if [[ "$pe_ver" =~ ^[0-9]+\.[0-9]+\.([0-9]+)(\.([0-9]+))? ]]; then
        pe_build="${BASH_REMATCH[1]}"
        pe_ubr="${BASH_REMATCH[3]:-}"
    fi
    if [[ "$r_build" =~ ^[0-9]+$ ]]; then
        build_found="$r_build"
        local maj_min=""
        maj_min="$(infer_windows_major_minor "$r_build" "$pe_ver" "$r_maj" "$r_min" "$r_cur_ver")"
        if [[ ! "$ubr_found" =~ ^[0-9]+$ && -n "$pe_ubr" && "$pe_build" == "$r_build" ]]; then
            ubr_found="$pe_ubr"
        fi
        if [[ "$ubr_found" =~ ^[0-9]+$ ]]; then
            ver_found="${maj_min}.${r_build}.${ubr_found}"
        else
            ver_found="${maj_min}.${r_build}"
        fi
    elif [[ -n "$pe_build" ]]; then
        build_found="$pe_build"
        [[ "$ubr_found" =~ ^[0-9]+$ ]] || ubr_found="$pe_ubr"
    fi
    local prod_found="${r_prod:-$pe_prod}"
    local disp_ver="${r_disp:-$r_rel}"
    if [[ -z "$disp_ver" && -n "$build_found" ]]; then
        disp_ver="$(windows_release_tag "$build_found")"
    fi
    local os_name=""
    if [[ -n "$ver_found" ]]; then
        os_name="$(map_windows_version "$ver_found" "$prod_found" "$r_ed" "$r_inst" "os" 2>/dev/null || true)"
    fi
    if [[ -z "$os_name" && -n "$prod_found" ]]; then
        os_name="${prod_found,,}"
    fi
    local display_name=""
    display_name="$(format_windows_display_name "${os_name:-windows}" "$disp_ver" "$build_found" "$ubr_found")"
    local result=""
    printf -v result '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s' \
        "VERSION=${ver_found}" \
        "PRODUCT_NAME=${prod_found}" \
        "DISPLAY_VERSION=${disp_ver}" \
        "BUILD=${build_found}" \
        "UBR=${ubr_found}" \
        "EDITION=${r_ed}" \
        "INST_TYPE=${r_inst}" \
        "OS_NAME=${os_name}" \
        "DISPLAY_NAME=${display_name}" \
        "DEVICE=${device}"
    WINDOWS_OS_CACHE["$cache_key"]="$result"
    _WIN_OS_RESULT="$result"
    return 0
}

inspect_windows_os_partition() {
    _inspect_windows_os_partition_into "$@" || return 1
    printf '%s' "$_WIN_OS_RESULT"
}

resolve_windows_bcd_relpath() {
    local loader_rel="${1:-}"
    local clean=""
    clean="$(win_sanitize_relpath "$loader_rel" 2>/dev/null || true)"
    if [[ -n "$clean" && "$clean" == */* ]]; then
        local dir_part="${clean%/*}"
        printf '/%s/BCD' "$dir_part"
        return 0
    fi
    printf '/EFI/Microsoft/Boot/BCD'
}

_parse_windows_bcd_into() {
    _WIN_BCD_RESULT=""
    local esp_partuuid="${1:-}"
    local bcd_relpath="${2:-/EFI/Microsoft/Boot/BCD}"
    local norm_esp=""
    norm_esp="$(win_normalize_uuid "$esp_partuuid" 2>/dev/null || printf '%s' "${esp_partuuid,,}")"
    local clean_rel=""
    clean_rel="$(win_sanitize_relpath "$bcd_relpath" 2>/dev/null || true)"
    [[ -n "$clean_rel" ]] || clean_rel="EFI/Microsoft/Boot/BCD"
    local norm_rel="/$clean_rel"
    local cache_key="${norm_esp}|${norm_rel,,}"
    if [[ -n "${WINDOWS_BCD_CACHE[$cache_key]+x}" ]]; then
        _WIN_BCD_RESULT="${WINDOWS_BCD_CACHE[$cache_key]}"
        [[ -n "$_WIN_BCD_RESULT" ]]
        return $?
    fi
    local bcd_file="" tmp_dir="" tmp_bcd=""
    if declare -F resolve_esp_file >/dev/null 2>&1; then
        bcd_file="$(resolve_esp_file "$norm_esp" "$norm_rel" 2>/dev/null || true)"
    fi
    if [[ -z "$bcd_file" || ! -r "$bcd_file" ]]; then
        if [[ -n "$norm_esp" ]] && declare -F copy_entry_file >/dev/null 2>&1; then
            tmp_dir="$(mktemp -d)"
            TEMP_CLEANUP_DIRS+=("$tmp_dir")
            tmp_bcd="${tmp_dir}/BCD"
            if copy_entry_file "$norm_esp" "$norm_rel" "$tmp_bcd" 2>/dev/null && [[ -s "$tmp_bcd" ]]; then
                bcd_file="$tmp_bcd"
            else
                _win_cleanup_temp_dir "$tmp_dir"
                tmp_dir=""
                tmp_bcd=""
            fi
        fi
    fi
    if [[ -z "$bcd_file" || ! -s "$bcd_file" ]]; then
        _win_cleanup_temp_dir "$tmp_dir"
        WINDOWS_BCD_CACHE["$cache_key"]=""
        return 1
    fi
    local raw_out=""
    raw_out="$(win_run_helper bcd-parse "$bcd_file" 2>/dev/null || true)"
    _win_cleanup_temp_dir "$tmp_dir"
    if [[ -z "$raw_out" ]]; then
        WINDOWS_BCD_CACHE["$cache_key"]=""
        return 1
    fi
    local default_guid="" display_order="" timeout_val=""
    local -a entry_lines=()
    local line="" f1="" f2="" f3="" f4="" f5="" f6="" f7="" f8=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        if [[ "$line" != *"$WIN_US"* ]]; then
            case "$line" in
                DEFAULT=*|DEFAULT_GUID=*)
                    default_guid="$(win_normalize_guid "${line#*=}" 2>/dev/null || true)"
                    ;;
                DISPLAY_ORDER=*|DISPLAYORDER=*)
                    display_order="${line#*=}"
                    ;;
                TIMEOUT=*)
                    timeout_val="${line#*=}"
                    ;;
            esac
            continue
        fi
        f1="" f2="" f3="" f4="" f5="" f6="" f7="" f8=""
        IFS="$WIN_US" read -r f1 f2 f3 f4 f5 f6 f7 f8 <<< "$line"
        local tag_up="${f1^^}"
        case "$tag_up" in
            BOOTMGR|META|MANAGER)
                [[ -n "$f2" ]] && default_guid="$(win_normalize_guid "$f2" 2>/dev/null || true)"
                [[ -n "$f3" ]] && display_order="$f3"
                [[ -n "$f4" ]] && timeout_val="$f4"
                ;;
            ENTRY|OS|LOADER|OSLOADER)
                local e_guid=""
                e_guid="$(win_normalize_guid "$f2" 2>/dev/null || true)"
                [[ -n "$e_guid" ]] || continue
                local e_desc="$f3" e_part="$f4" e_sys="$f5" e_app="$f6" e_def="$f7"
                if [[ -z "$f7" && ( "$f3" == "0" || "$f3" == "1" ) ]]; then
                    e_def="$f3"
                    e_desc="$f4"
                    e_part="$f5"
                    e_sys="$f6"
                    e_app="$f7"
                fi
                e_part="$(win_normalize_uuid "$e_part" 2>/dev/null || printf '%s' "${e_part,,}")"
                entry_lines+=("${e_guid}${WIN_US}${e_def}${WIN_US}${e_desc}${WIN_US}${e_part}${WIN_US}${e_sys}${WIN_US}${e_app}")
                ;;
            \{*)
                local r_guid=""
                r_guid="$(win_normalize_guid "$f1" 2>/dev/null || true)"
                [[ -n "$r_guid" ]] || continue
                local r_desc="" r_part="" r_sys="" r_app="" r_def=""
                if [[ "$f7" == "0" || "$f7" == "1" ]]; then
                    r_desc="$f2"
                    r_app="$f3"
                    r_sys="$f4"
                    r_part="${f5:-$f6}"
                    r_def="$f7"
                elif [[ -z "$f6" && ( "$f2" == "0" || "$f2" == "1" ) ]]; then
                    r_def="$f2"
                    r_desc="$f3"
                    r_part="$f4"
                    r_sys="$f5"
                    r_app="$f6"
                else
                    r_desc="$f2"
                    r_part="$f3"
                    r_sys="$f4"
                    r_app="$f5"
                    r_def="$f6"
                fi
                r_part="$(win_normalize_uuid "$r_part" 2>/dev/null || printf '%s' "${r_part,,}")"
                entry_lines+=("${r_guid}${WIN_US}${r_def}${WIN_US}${r_desc}${WIN_US}${r_part}${WIN_US}${r_sys}${WIN_US}${r_app}")
                ;;
        esac
    done <<< "$raw_out"
    local entries_buf=""
    local item="" g="" dflag="" desc="" puuid="" sroot="" apath=""
    if (( ${#entry_lines[@]} > 0 )); then
        for item in "${entry_lines[@]}"; do
            g="" dflag="" desc="" puuid="" sroot="" apath=""
            IFS="$WIN_US" read -r g dflag desc puuid sroot apath <<< "$item"
            local is_def="0"
            if [[ -n "$default_guid" && "$g" == "$default_guid" ]]; then
                is_def="1"
            elif [[ "${dflag,,}" == "1" || "${dflag,,}" == "true" || "${dflag,,}" == "yes" ]]; then
                is_def="1"
                [[ -n "$default_guid" ]] || default_guid="$g"
            fi
            [[ -n "$sroot" ]] || sroot='\Windows'
            entries_buf+=$'\n'"ENTRY${WIN_US}${g}${WIN_US}${is_def}${WIN_US}${desc}${WIN_US}${puuid}${WIN_US}${sroot}${WIN_US}${apath}"
        done
    fi
    local normalized="META${WIN_US}${default_guid}${WIN_US}${display_order}${WIN_US}${timeout_val}${entries_buf}"
    WINDOWS_BCD_CACHE["$cache_key"]="$normalized"
    _WIN_BCD_RESULT="$normalized"
    return 0
}

parse_windows_bcd() {
    _parse_windows_bcd_into "$@" || return 1
    printf '%s\n' "$_WIN_BCD_RESULT"
}

enrich_windows_efi_entry() {
    local esp_partuuid="${1:-}"
    local loader_relpath="${2:-/EFI/Microsoft/Boot/bootmgfw.efi}"
    local efi_label="${3:-Windows Boot Manager}"
    local bcd_rel=""
    bcd_rel="$(resolve_windows_bcd_relpath "$loader_relpath")"
    local bcd_data=""
    if _parse_windows_bcd_into "$esp_partuuid" "$bcd_rel"; then
        bcd_data="$_WIN_BCD_RESULT"
    elif [[ "${bcd_rel,,}" != "/efi/microsoft/boot/bcd" ]] && _parse_windows_bcd_into "$esp_partuuid" "/EFI/Microsoft/Boot/BCD"; then
        bcd_data="$_WIN_BCD_RESULT"
    fi
    local bcd_count=0
    local sel_guid="" sel_desc="" sel_part="" sel_sysroot='\Windows'
    local first_guid="" first_desc="" first_part="" first_sysroot='\Windows'
    local line="" tag="" g="" is_def="" desc="" puuid="" sroot="" apath=""
    if [[ -n "$bcd_data" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            [[ -n "$line" ]] || continue
            tag="" g="" is_def="" desc="" puuid="" sroot="" apath=""
            IFS="$WIN_US" read -r tag g is_def desc puuid sroot apath <<< "$line"
            [[ "$tag" == "ENTRY" ]] || continue
            bcd_count=$((bcd_count + 1))
            if (( bcd_count == 1 )); then
                first_guid="$g"
                first_desc="$desc"
                first_part="$puuid"
                first_sysroot="${sroot:-\\Windows}"
            fi
            if [[ "$is_def" == "1" && -z "$sel_guid" ]]; then
                sel_guid="$g"
                sel_desc="$desc"
                sel_part="$puuid"
                sel_sysroot="${sroot:-\\Windows}"
            fi
        done <<< "$bcd_data"
    fi
    if [[ -z "$sel_guid" && -n "$first_guid" ]]; then
        sel_guid="$first_guid"
        sel_desc="$first_desc"
        sel_part="$first_part"
        sel_sysroot="$first_sysroot"
    fi
    local os_info=""
    if _inspect_windows_os_partition_into "$sel_part" "$sel_sysroot"; then
        os_info="$_WIN_OS_RESULT"
    fi
    local os_name="" display_name="" ver="" disp_ver="" build="" ubr="" edition=""
    if [[ -n "$os_info" ]]; then
        os_name="$(win_kv_get_any "$os_info" "OS_NAME" 2>/dev/null || true)"
        display_name="$(win_kv_get_any "$os_info" "DISPLAY_NAME" 2>/dev/null || true)"
        ver="$(win_kv_get_any "$os_info" "VERSION" 2>/dev/null || true)"
        disp_ver="$(win_kv_get_any "$os_info" "DISPLAY_VERSION" 2>/dev/null || true)"
        build="$(win_kv_get_any "$os_info" "BUILD" 2>/dev/null || true)"
        ubr="$(win_kv_get_any "$os_info" "UBR" 2>/dev/null || true)"
        edition="$(win_kv_get_any "$os_info" "EDITION" 2>/dev/null || true)"
    fi
    if [[ -z "$os_name" ]]; then
        local loader_meta="" loader_ver="" loader_prod=""
        if declare -F get_uki_metadata >/dev/null 2>&1; then
            loader_meta="$(get_uki_metadata "$esp_partuuid" "$loader_relpath" 2>/dev/null || true)"
        fi
        loader_ver="$(win_kv_get_any "$loader_meta" "VERSION" 2>/dev/null || true)"
        loader_prod="$(win_kv_get_any "$loader_meta" "PRODUCT_NAME" 2>/dev/null || true)"
        local hint_combo="${sel_desc} ${efi_label} ${loader_prod}"
        if [[ -n "$loader_ver" ]]; then
            ver="$loader_ver"
            if [[ "$loader_ver" =~ ^[0-9]+\.[0-9]+\.([0-9]+)(\.([0-9]+))? ]]; then
                build="${BASH_REMATCH[1]}"
                ubr="${BASH_REMATCH[3]:-}"
            fi
            os_name="$(map_windows_version "$loader_ver" "$hint_combo" "" "" "loader" 2>/dev/null || true)"
        fi
        [[ -n "$os_name" ]] || os_name="windows"
        [[ -n "$disp_ver" || -z "$build" ]] || disp_ver="$(windows_release_tag "$build")"
        display_name="$(format_windows_display_name "$os_name" "$disp_ver" "$build" "$ubr")"
    fi
    local extra=""
    if [[ -n "$sel_guid" ]]; then
        extra="bcd_guid=${sel_guid};bcd_count=${bcd_count}"
    else
        extra="bcd_count=${bcd_count}"
    fi
    printf 'OS_NAME=%s\nDISPLAY_NAME=%s\nVERSION=%s\nDISPLAY_VERSION=%s\nBUILD=%s\nUBR=%s\nEDITION=%s\nBCD_GUID=%s\nOS_PARTUUID=%s\nSYSROOT=%s\nBCD_COUNT=%d\nEXTRA=%s\n' \
        "$os_name" "$display_name" "$ver" "$disp_ver" "$build" "$ubr" "$edition" \
        "$sel_guid" "$sel_part" "$sel_sysroot" "$bcd_count" "$extra"
}

discover_windows_bcd_targets() {
    local register_mode=0
    if [[ "${1:-}" == "--register" ]]; then
        register_mode=1
        shift
    fi
    local esp_partuuid="${1:-}"
    local efi_boot_id="${2:-}"
    local efi_active="${3:-1}"
    local efi_default="${4:-0}"
    local efi_label="${5:-Windows Boot Manager}"
    local loader_relpath="${6:-/EFI/Microsoft/Boot/bootmgfw.efi}"
    local bcd_rel=""
    bcd_rel="$(resolve_windows_bcd_relpath "$loader_relpath")"
    local bcd_data=""
    if _parse_windows_bcd_into "$esp_partuuid" "$bcd_rel"; then
        bcd_data="$_WIN_BCD_RESULT"
    elif [[ "${bcd_rel,,}" != "/efi/microsoft/boot/bcd" ]] && _parse_windows_bcd_into "$esp_partuuid" "/EFI/Microsoft/Boot/BCD"; then
        bcd_data="$_WIN_BCD_RESULT"
    fi
    [[ -n "$bcd_data" ]] || return 1
    local norm_esp=""
    norm_esp="$(win_normalize_uuid "$esp_partuuid" 2>/dev/null || printf '%s' "${esp_partuuid,,}")"
    local max_t="${MAX_TARGETS:-64}"
    local -A seen_guids=()
    local emitted=0
    local line="" tag="" g="" is_def="" desc="" puuid="" sroot="" apath=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        tag="" g="" is_def="" desc="" puuid="" sroot="" apath=""
        IFS="$WIN_US" read -r tag g is_def desc puuid sroot apath <<< "$line"
        [[ "$tag" == "ENTRY" && -n "$g" ]] || continue
        [[ -z "${seen_guids[$g]+x}" ]] || continue
        seen_guids["$g"]=1
        local os_info=""
        if _inspect_windows_os_partition_into "$puuid" "${sroot:-\\Windows}"; then
            os_info="$_WIN_OS_RESULT"
        fi
        local os_name="" display_name="" ver="" disp_ver="" build="" ubr=""
        if [[ -n "$os_info" ]]; then
            os_name="$(win_kv_get_any "$os_info" "OS_NAME" 2>/dev/null || true)"
            display_name="$(win_kv_get_any "$os_info" "DISPLAY_NAME" 2>/dev/null || true)"
            ver="$(win_kv_get_any "$os_info" "VERSION" 2>/dev/null || true)"
            disp_ver="$(win_kv_get_any "$os_info" "DISPLAY_VERSION" 2>/dev/null || true)"
            build="$(win_kv_get_any "$os_info" "BUILD" 2>/dev/null || true)"
            ubr="$(win_kv_get_any "$os_info" "UBR" 2>/dev/null || true)"
        fi
        if [[ -z "$os_name" ]]; then
            if [[ -n "$desc" ]]; then
                os_name="${desc,,}"
                display_name="$desc"
            else
                os_name="windows"
                display_name="Windows"
            fi
        fi
        local target_def="0"
        if [[ "$efi_default" == "1" && "$is_def" == "1" ]]; then
            target_def="1"
        fi
        local flavor="desktop"
        if [[ "$os_name" == *server* ]]; then
            flavor="server"
        fi
        local target_id=""
        if [[ -n "$efi_boot_id" ]]; then
            target_id="${efi_boot_id}:${g}"
        else
            target_id="$g"
        fi
        local safe_sysroot=""
        safe_sysroot="$(win_sanitize_extra_val "${sroot:-\\Windows}")"
        local safe_efi_id=""
        safe_efi_id="$(win_sanitize_extra_val "$efi_boot_id")"
        local extra="bcd_guid=${g};efi_id=${safe_efi_id};esp_partuuid=${norm_esp};os_partuuid=${puuid,,};sysroot=${safe_sysroot};bcd_default=${is_def}"
        local ver_label="${disp_ver:-$ver}"
        if [[ -n "$disp_ver" && -n "$build" ]]; then
            if [[ -n "$ubr" ]]; then
                ver_label="${disp_ver} (${build}.${ubr})"
            else
                ver_label="${disp_ver} (${build})"
            fi
        fi
        if (( register_mode == 1 )); then
            if [[ -n "${TARGET_ID_INDEX["bcd|${target_id}"]+x}" ]]; then
                continue
            fi
            if (( ${#TARGET_IDS[@]} >= max_t )); then
                break
            fi
            local reg_idx="${#TARGET_IDS[@]}"
            TARGET_BACKENDS+=("bcd")
            TARGET_IDS+=("$target_id")
            TARGET_ACTIVE+=("$efi_active")
            TARGET_DEFAULT+=("$target_def")
            TARGET_LABELS+=("${desc:-$efi_label}")
            TARGET_LOADERS+=("$loader_relpath")
            TARGET_PARTUUIDS+=("$norm_esp")
            TARGET_OPTIONS+=("$g")
            TARGET_FAMILIES+=("windows")
            TARGET_FLAVORS+=("$flavor")
            TARGET_NAMES+=("$display_name")
            TARGET_VERSIONS+=("$ver_label")
            TARGET_RAW_VERSIONS+=("${ver:-$ver_label}")
            TARGET_DISTROS+=("$os_name")
            TARGET_EXTRA+=("$extra")
            TARGET_ID_INDEX["bcd|${target_id}"]="$reg_idx"
            if [[ -z "${TARGET_ID_INDEX[$target_id]+x}" ]]; then
                TARGET_ID_INDEX["$target_id"]="$reg_idx"
            fi
        else
            printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\n' \
                "bcd" "$WIN_US" \
                "$target_id" "$WIN_US" \
                "$efi_active" "$WIN_US" \
                "$target_def" "$WIN_US" \
                "${desc:-$efi_label}" "$WIN_US" \
                "$loader_relpath" "$WIN_US" \
                "$norm_esp" "$WIN_US" \
                "$g" "$WIN_US" \
                "$display_name" "$WIN_US" \
                "$ver_label" "$WIN_US" \
                "$extra"
        fi
        emitted=$((emitted + 1))
    done <<< "$bcd_data"
    (( emitted > 0 ))
}

win_fs_exec() {
    local use_root="$1"
    shift
    if (( use_root == 1 && EUID != 0 )); then
        if sudo -n -- "$@" 2>/dev/null; then
            return 0
        fi
        if [[ -t 0 ]] && declare -F action_run_priv >/dev/null 2>&1; then
            action_run_priv "$@"
            return $?
        fi
        if [[ -t 0 ]] && command -v sudo >/dev/null 2>&1; then
            sudo -- "$@"
            return $?
        fi
        return 1
    else
        "$@"
    fi
}

win_atomic_copy_esp_file() {
    local use_root="$1"
    local src_file="$2"
    local dst_file="$3"
    [[ -f "$src_file" && -s "$src_file" ]] || return 1
    if [[ -f "$dst_file" && -s "$dst_file" ]] && cmp -s "$src_file" "$dst_file" 2>/dev/null; then
        return 0
    fi
    local dst_dir=""
    dst_dir="$(dirname -- "$dst_file")"
    local tmp_dst=""
    tmp_dst="$(win_fs_exec "$use_root" mktemp "${dst_dir}/.tmp_win.XXXXXX" 2>/dev/null || true)"
    if [[ -z "$tmp_dst" ]]; then
        return 1
    fi
    if ! win_fs_exec "$use_root" cp -- "$src_file" "$tmp_dst" 2>/dev/null; then
        win_fs_exec "$use_root" rm -f -- "$tmp_dst" 2>/dev/null || true
        return 1
    fi
    if ! win_fs_exec "$use_root" mv -f -- "$tmp_dst" "$dst_file" 2>/dev/null; then
        win_fs_exec "$use_root" rm -f -- "$tmp_dst" 2>/dev/null || true
        return 1
    fi
    return 0
}

create_isolated_windows_boot() {
    local raw_esp="${1:-}"
    local raw_guid="${2:-}"
    local loader_relpath="${3:-/EFI/Microsoft/Boot/bootmgfw.efi}"
    local timeout_sec="${4:-0}"
    local esp_partuuid=""
    esp_partuuid="$(win_normalize_uuid "$raw_esp" 2>/dev/null || true)"
    if [[ -z "$esp_partuuid" ]]; then
        declare -F print_failed >/dev/null 2>&1 && print_failed "Invalid ESP PARTUUID for isolated Windows boot."
        return 1
    fi
    local norm_guid=""
    norm_guid="$(win_normalize_guid "$raw_guid" 2>/dev/null || true)"
    if [[ -z "$norm_guid" ]]; then
        declare -F print_failed >/dev/null 2>&1 && print_failed "Invalid Windows BCD GUID: ${raw_guid}"
        return 1
    fi
    if [[ ! "$timeout_sec" =~ ^[0-9]+$ ]]; then
        timeout_sec=0
    fi
    local timeout_num=$((10#$timeout_sec))
    if (( timeout_num > 999 )); then
        timeout_num=999
    fi
    local esp_dev="" esp_mnt=""
    if declare -F get_partuuid_device >/dev/null 2>&1; then
        esp_dev="$(get_partuuid_device "$esp_partuuid" 2>/dev/null || true)"
    fi
    if [[ -z "$esp_dev" || ! -b "$esp_dev" ]]; then
        declare -F print_failed >/dev/null 2>&1 && print_failed "Unable to locate ESP block device for PARTUUID ${esp_partuuid}."
        return 1
    fi
    if declare -F find_partition_mount >/dev/null 2>&1; then
        esp_mnt="$(find_partition_mount "$esp_dev" 2>/dev/null || true)"
    fi
    if [[ -z "$esp_mnt" || ! -d "$esp_mnt" ]]; then
        declare -F print_failed >/dev/null 2>&1 && print_failed "ESP ${esp_dev} is not mounted; cannot create isolated Windows BCD."
        return 1
    fi
    if [[ "$esp_mnt" != "/" ]]; then
        esp_mnt="${esp_mnt%/}"
    fi
    local clean_loader=""
    clean_loader="$(win_sanitize_relpath "$loader_relpath" 2>/dev/null || true)"
    [[ -n "$clean_loader" ]] || clean_loader="EFI/Microsoft/Boot/bootmgfw.efi"
    local src_loader=""
    if declare -F resolve_case_insensitive_file >/dev/null 2>&1; then
        src_loader="$(resolve_case_insensitive_file "$esp_mnt" "$clean_loader" 2>/dev/null || true)"
        if [[ -z "$src_loader" ]]; then
            src_loader="$(resolve_case_insensitive_file "$esp_mnt" "EFI/Microsoft/Boot/bootmgfw.efi" 2>/dev/null || true)"
        fi
    fi
    if [[ -z "$src_loader" || ! -r "$src_loader" ]]; then
        declare -F print_failed >/dev/null 2>&1 && print_failed "Windows bootmgfw.efi not found on ESP ${esp_mnt}."
        return 1
    fi
    local boot_dir=""
    boot_dir="$(dirname -- "$src_loader")"
    local src_bcd=""
    if declare -F resolve_case_insensitive_file >/dev/null 2>&1; then
        src_bcd="$(resolve_case_insensitive_file "$boot_dir" "BCD" 2>/dev/null || true)"
    fi
    if [[ -z "$src_bcd" || ! -r "$src_bcd" ]]; then
        declare -F print_failed >/dev/null 2>&1 && print_failed "Windows BCD store not found alongside ${src_loader}."
        return 1
    fi
    local rel_bcd="${src_bcd#"$esp_mnt"}"
    rel_bcd="/${rel_bcd#/}"
    local bcd_check=""
    if _parse_windows_bcd_into "$esp_partuuid" "$rel_bcd"; then
        bcd_check="$_WIN_BCD_RESULT"
    fi
    local guid_found=0
    local line="" tag="" g=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        tag="" g=""
        IFS="$WIN_US" read -r tag g _ <<< "$line"
        if [[ "$tag" == "ENTRY" && "$g" == "$norm_guid" ]]; then
            guid_found=1
            break
        fi
    done <<< "$bcd_check"
    if (( guid_found == 0 )); then
        declare -F print_failed >/dev/null 2>&1 && print_failed "Target GUID ${norm_guid} does not exist in ${src_bcd}."
        return 1
    fi
    local use_root=0
    if [[ ! -w "$boot_dir" ]]; then
        if (( EUID != 0 )); then
            use_root=1
            if ! sudo -n true 2>/dev/null; then
                if [[ ! -t 0 ]] || ! command -v sudo >/dev/null 2>&1 || ! sudo -v 2>/dev/null; then
                    declare -F print_failed >/dev/null 2>&1 && print_failed "Root privileges or sudo are required to write to ESP ${boot_dir}."
                    return 1
                fi
            fi
        else
            declare -F print_failed >/dev/null 2>&1 && print_failed "ESP directory ${boot_dir} is not writable."
            return 1
        fi
    fi
    local short_tag=""
    short_tag="$(win_short_guid_tag "$norm_guid")"
    local iso_dir="${boot_dir}/iso-${short_tag}"
    local iso_loader="${iso_dir}/bootmgfw.efi"
    local iso_bcd="${iso_dir}/BCD"
    local iso_created=0
    [[ -d "$iso_dir" ]] || iso_created=1
    if ! win_fs_exec "$use_root" mkdir -p -- "$iso_dir" 2>/dev/null; then
        declare -F print_failed >/dev/null 2>&1 && print_failed "Failed to create isolated boot directory ${iso_dir}."
        return 1
    fi
    if ! win_atomic_copy_esp_file "$use_root" "$src_loader" "$iso_loader"; then
        (( iso_created == 1 )) && win_fs_exec "$use_root" rm -rf -- "$iso_dir" 2>/dev/null || true
        declare -F print_failed >/dev/null 2>&1 && print_failed "Failed to copy bootmgfw.efi into ${iso_dir}."
        return 1
    fi
    local src_stl=""
    if declare -F resolve_case_insensitive_file >/dev/null 2>&1; then
        src_stl="$(resolve_case_insensitive_file "$boot_dir" "boot.stl" 2>/dev/null || true)"
    fi
    if [[ -n "$src_stl" && -r "$src_stl" ]]; then
        win_atomic_copy_esp_file "$use_root" "$src_stl" "${iso_dir}/boot.stl" || true
    fi
    local patch_rc=0
    if (( use_root == 1 )); then
        win_run_helper --root bcd-patch "$src_bcd" "$iso_bcd" "$norm_guid" --timeout "$timeout_num" >/dev/null 2>&1 || patch_rc=$?
    else
        win_run_helper bcd-patch "$src_bcd" "$iso_bcd" "$norm_guid" --timeout "$timeout_num" >/dev/null 2>&1 || patch_rc=$?
    fi
    if (( patch_rc != 0 )) || [[ ! -s "$iso_bcd" ]]; then
        if (( iso_created == 1 )); then
            win_fs_exec "$use_root" rm -rf -- "$iso_dir" 2>/dev/null || true
        else
            win_fs_exec "$use_root" rm -f -- "$iso_bcd" 2>/dev/null || true
        fi
        declare -F print_failed >/dev/null 2>&1 && print_failed "Failed to patch isolated BCD for ${norm_guid}."
        return 1
    fi
    local rel_iso_bcd="${iso_bcd#"$esp_mnt"}"
    rel_iso_bcd="/${rel_iso_bcd#/}"
    local iso_cache_key="${esp_partuuid}|${rel_iso_bcd,,}"
    unset 'WINDOWS_BCD_CACHE[$iso_cache_key]'
    local verify_out=""
    if _parse_windows_bcd_into "$esp_partuuid" "$rel_iso_bcd"; then
        verify_out="$_WIN_BCD_RESULT"
    fi
    local verified_default=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        tag="" g=""
        IFS="$WIN_US" read -r tag g _ <<< "$line"
        if [[ "$tag" == "META" ]]; then
            verified_default="$g"
            break
        fi
    done <<< "$verify_out"
    if [[ "$verified_default" != "$norm_guid" ]]; then
        if (( iso_created == 1 )); then
            win_fs_exec "$use_root" rm -rf -- "$iso_dir" 2>/dev/null || true
        else
            win_fs_exec "$use_root" rm -f -- "$iso_bcd" 2>/dev/null || true
        fi
        unset 'WINDOWS_BCD_CACHE[$iso_cache_key]'
        declare -F print_failed >/dev/null 2>&1 && print_failed "Isolated BCD verification failed: expected ${norm_guid}, got ${verified_default:-empty}."
        return 1
    fi
    sync "$iso_bcd" "$iso_loader" 2>/dev/null || sync 2>/dev/null || true
    local rel_iso_loader="${iso_loader#"$esp_mnt"}"
    rel_iso_loader="/${rel_iso_loader#/}"
    printf '%s\n' "${rel_iso_loader//\//\\}"
}

cleanup_isolated_windows_boots() {
    local raw_esp="${1:-}"
    local loader_relpath="${2:-/EFI/Microsoft/Boot/bootmgfw.efi}"
    local keep_csv="${3:-}"
    local esp_partuuid=""
    esp_partuuid="$(win_normalize_uuid "$raw_esp" 2>/dev/null || true)"
    [[ -n "$esp_partuuid" ]] || return 1
    local esp_dev="" esp_mnt=""
    if declare -F get_partuuid_device >/dev/null 2>&1; then
        esp_dev="$(get_partuuid_device "$esp_partuuid" 2>/dev/null || true)"
    fi
    [[ -n "$esp_dev" && -b "$esp_dev" ]] || return 1
    if declare -F find_partition_mount >/dev/null 2>&1; then
        esp_mnt="$(find_partition_mount "$esp_dev" 2>/dev/null || true)"
    fi
    [[ -n "$esp_mnt" && -d "$esp_mnt" ]] || return 1
    local clean_loader=""
    clean_loader="$(win_sanitize_relpath "$loader_relpath" 2>/dev/null || true)"
    [[ -n "$clean_loader" ]] || clean_loader="EFI/Microsoft/Boot/bootmgfw.efi"
    local src_loader=""
    if declare -F resolve_case_insensitive_file >/dev/null 2>&1; then
        src_loader="$(resolve_case_insensitive_file "$esp_mnt" "$clean_loader" 2>/dev/null || true)"
    fi
    [[ -n "$src_loader" ]] || return 0
    local boot_dir=""
    boot_dir="$(dirname -- "$src_loader")"
    local use_root=0
    if [[ ! -w "$boot_dir" && EUID -ne 0 ]]; then
        use_root=1
        if ! sudo -n true 2>/dev/null; then
            [[ -t 0 ]] && command -v sudo >/dev/null 2>&1 && sudo -v 2>/dev/null || return 1
        fi
    fi
    local -A keep_map=()
    local -a keep_items=()
    local item=""
    if [[ -n "$keep_csv" ]]; then
        IFS=',' read -r -a keep_items <<< "$keep_csv"
        if (( ${#keep_items[@]} > 0 )); then
            for item in "${keep_items[@]}"; do
                item="$(win_trim "$item")"
                item="${item,,}"
                item="${item#iso-}"
                [[ "$item" =~ ^[0-9a-f]{8}$ ]] && keep_map["iso-${item}"]=1
            done
        fi
    fi
    local prev_nullglob=0
    if shopt -q nullglob; then
        prev_nullglob=1
    fi
    shopt -s nullglob
    local entry="" base="" removed=0
    for entry in "$boot_dir"/iso-*; do
        [[ -d "$entry" ]] || continue
        base="${entry##*/}"
        [[ "$base" =~ ^iso-[0-9a-f]{8}$ ]] || continue
        [[ -z "${keep_map[$base]+x}" ]] || continue
        if win_fs_exec "$use_root" rm -rf -- "$entry" 2>/dev/null; then
            removed=$((removed + 1))
        fi
    done
    if (( prev_nullglob == 0 )); then
        shopt -u nullglob
    fi
    printf '%d\n' "$removed"
}
