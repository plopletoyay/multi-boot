#!/usr/bin/env bash

if [[ -n "${_LIB_MACOS_DETECT_SH_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi
_LIB_MACOS_DETECT_SH_LOADED=1

_mac_ensure_array() {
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

_mac_ensure_array A MACOS_OS_CACHE
_mac_ensure_array A MACOS_CONFIG_CACHE
_mac_ensure_array A TARGET_ID_INDEX
_mac_ensure_array a TEMP_CLEANUP_DIRS

for _mac_arr in \
    TARGET_BACKENDS TARGET_IDS TARGET_ACTIVE TARGET_DEFAULT TARGET_LABELS \
    TARGET_LOADERS TARGET_PARTUUIDS TARGET_OPTIONS TARGET_FAMILIES \
    TARGET_FLAVORS TARGET_NAMES TARGET_VERSIONS TARGET_RAW_VERSIONS \
    TARGET_DISTROS TARGET_EXTRA; do
    _mac_ensure_array a "$_mac_arr"
done
unset _mac_arr

MAC_US=$'\x1f'
declare -g _MAC_OS_RESULT="${_MAC_OS_RESULT:-}"
declare -g _MAC_CFG_RESULT="${_MAC_CFG_RESULT:-}"
declare -g _MAC_UNESCAPED="${_MAC_UNESCAPED:-}"

mac_python_bin() {
    local py_bin="${PYTHON_BIN:-}"
    if [[ -n "$py_bin" && -x "$py_bin" ]]; then
        printf '%s' "$py_bin"
        return 0
    fi
    py_bin="$(command -v python3 2>/dev/null || true)"
    if [[ -n "$py_bin" && -x "$py_bin" ]]; then
        PYTHON_BIN="$py_bin"
        printf '%s' "$py_bin"
        return 0
    fi
    return 1
}

mac_kv_get_any() {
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

mac_sanitize_extra_val() {
    local val="${1:-}"
    val="${val//;/ }"
    val="${val//$'\n'/ }"
    val="${val//$'\r'/ }"
    val="${val//$'\x1f'/ }"
    printf '%s' "$val"
}

mac_sanitize_relpath() {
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

mac_normalize_uuid() {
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

is_macos_efi_loader() {
    local loader="${1:-}"
    local label="${2:-}"
    local l_low="${loader,,}"
    l_low="${l_low//\\//}"
    local lbl_low="${label,,}"
    if [[ "$l_low" == *"/efi/oc/"* || "$l_low" == *"opencore.efi"* || \
          "$l_low" == *"/efi/clover/"* || "$l_low" == *"cloverx64.efi"* || \
          "$l_low" == *"/efi/apple/"* || "$l_low" == *"/system/library/coreservices/boot.efi"* || \
          "$l_low" == *"com.apple.recovery.boot/boot.efi"* ]]; then
        return 0
    fi
    if [[ "$lbl_low" == *"macos"* || "$lbl_low" == *"mac os"* || "$lbl_low" == *"os x"* || \
          "$lbl_low" == *"opencore"* || "$lbl_low" == *"clover"* || "$lbl_low" == *"hackintosh"* ]]; then
        return 0
    fi
    return 1
}

classify_macos_loader() {
    local loader="${1:-}"
    local label="${2:-}"
    local l_low="${loader,,}"
    l_low="${l_low//\\//}"
    local lbl_low="${label,,}"
    if [[ "$l_low" == *"/efi/oc/"* || "$l_low" == *"opencore.efi"* || "$lbl_low" == *"opencore"* ]]; then
        printf 'opencore'
    elif [[ "$l_low" == *"/efi/clover/"* || "$l_low" == *"cloverx64.efi"* || "$lbl_low" == *"clover"* ]]; then
        printf 'clover'
    else
        printf 'apple'
    fi
}

map_macos_version() {
    local version="${1:-}"
    local major="" minor=""
    if [[ "$version" =~ ^([0-9]+)(\.([0-9]+))? ]]; then
        major="$((10#${BASH_REMATCH[1]}))"
        if [[ -n "${BASH_REMATCH[3]:-}" ]]; then
            minor="$((10#${BASH_REMATCH[3]}))"
        else
            minor="0"
        fi
    else
        return 1
    fi
    if (( major >= 26 )); then
        case "$major" in
            26) printf 'macOS Tahoe' ;;
            *) printf 'macOS %d' "$major" ;;
        esac
        return 0
    fi
    case "$major" in
        15) printf 'macOS Sequoia' ;;
        14) printf 'macOS Sonoma' ;;
        13) printf 'macOS Ventura' ;;
        12) printf 'macOS Monterey' ;;
        11) printf 'macOS Big Sur' ;;
        10)
            case "$minor" in
                15) printf 'macOS Catalina' ;;
                14) printf 'macOS Mojave' ;;
                13) printf 'macOS High Sierra' ;;
                12) printf 'macOS Sierra' ;;
                11) printf 'OS X El Capitan' ;;
                10) printf 'OS X Yosemite' ;;
                9) printf 'OS X Mavericks' ;;
                8) printf 'OS X Mountain Lion' ;;
                7) printf 'Mac OS X Lion' ;;
                6) printf 'Mac OS X Snow Leopard' ;;
                5) printf 'Mac OS X Leopard' ;;
                4) printf 'Mac OS X Tiger' ;;
                *) printf 'macOS 10.%d' "$minor" ;;
            esac
            ;;
        *)
            printf 'macOS'
            ;;
    esac
}

macos_codename_from_version() {
    local mapped=""
    mapped="$(map_macos_version "${1:-}" 2>/dev/null || true)"
    case "$mapped" in
        "macOS "*) printf '%s' "${mapped#macOS }" ;;
        "OS X "*) printf '%s' "${mapped#OS X }" ;;
        "Mac OS X "*) printf '%s' "${mapped#Mac OS X }" ;;
        *) printf '' ;;
    esac
}

format_macos_display_name() {
    local base_title="${1:-macOS}"
    local version="${2:-}"
    local build="${3:-}"
    local flavor="${4:-desktop}"
    [[ -n "$base_title" ]] || base_title="macOS"
    local title="$base_title"
    if [[ -n "$version" && "$title" != *"$version"* ]]; then
        title="${title} ${version}"
    fi
    if [[ "$flavor" == "recovery" && "${title,,}" != *"recovery"* ]]; then
        title="${title} Recovery"
    elif [[ "$flavor" == "installer" && "${title,,}" != *"install"* ]]; then
        title="${title} Installer"
    fi
    if [[ -n "$build" ]]; then
        printf '%s (%s)' "$title" "$build"
    else
        printf '%s' "$title"
    fi
}

mac_parse_plist_system_version() {
    local plist_file="${1:-}"
    [[ -f "$plist_file" && -s "$plist_file" && -r "$plist_file" ]] || return 1
    local py_bin=""
    py_bin="$(mac_python_bin 2>/dev/null || true)"
    if [[ -n "$py_bin" ]]; then
        "$py_bin" -B - "$plist_file" <<'PYEOF'
import plistlib
import re
import sys

ctrl_re = re.compile(r"[\x00-\x1f\x7f]+")

def clean(val):
    if val is None:
        return ""
    return " ".join(ctrl_re.sub(" ", str(val)).split()).strip()

try:
    with open(sys.argv[1], "rb") as fp:
        data = plistlib.load(fp)
    if not isinstance(data, dict):
        sys.exit(1)
    prod = clean(data.get("ProductName", ""))
    ver = clean(data.get("ProductUserVisibleVersion") or data.get("ProductVersion") or "")
    raw_ver = clean(data.get("ProductVersion", ""))
    build = clean(data.get("ProductBuildVersion", ""))
    if not ver and not build and not prod:
        sys.exit(1)
    print(f"PRODUCT_NAME={prod}")
    print(f"VERSION={ver or raw_ver}")
    print(f"RAW_VERSION={raw_ver}")
    print(f"BUILD={build}")
except Exception:
    sys.exit(1)
PYEOF
        return $?
    fi
    local key="" val="" prod="" ver="" uver="" build=""
    local line=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ \<key\>([^<]+)\</key\> ]]; then
            key="${BASH_REMATCH[1]}"
        elif [[ -n "$key" && "$line" =~ \<string\>([^<]*)\</string\> ]]; then
            val="${BASH_REMATCH[1]}"
            case "$key" in
                ProductName) prod="$val" ;;
                ProductVersion) ver="$val" ;;
                ProductUserVisibleVersion) uver="$val" ;;
                ProductBuildVersion) build="$val" ;;
            esac
            key=""
        fi
    done < "$plist_file"
    local final_ver="${uver:-$ver}"
    [[ -n "$final_ver" || -n "$build" || -n "$prod" ]] || return 1
    printf 'PRODUCT_NAME=%s\nVERSION=%s\nRAW_VERSION=%s\nBUILD=%s\n' \
        "$prod" "$final_ver" "$ver" "$build"
}

mac_parse_opencore_config() {
    local plist_file="${1:-}"
    [[ -f "$plist_file" && -s "$plist_file" && -r "$plist_file" ]] || return 1
    local py_bin=""
    py_bin="$(mac_python_bin 2>/dev/null || true)"
    [[ -n "$py_bin" ]] || return 1
    "$py_bin" -B - "$plist_file" <<'PYEOF'
import plistlib
import re
import sys

us = "\x1f"
ctrl_re = re.compile(r"[\x00-\x1f\x7f]+")

def clean(val):
    if val is None:
        return ""
    return " ".join(ctrl_re.sub(" ", str(val)).split()).strip()

try:
    with open(sys.argv[1], "rb") as fp:
        data = plistlib.load(fp)
    if not isinstance(data, dict):
        sys.exit(1)
    misc = data.get("Misc") if isinstance(data.get("Misc"), dict) else {}
    boot = misc.get("Boot") if isinstance(misc.get("Boot"), dict) else {}
    timeout = clean(boot.get("Timeout", ""))
    show_picker = "1" if boot.get("ShowPicker", True) else "0"
    launcher_opt = clean(boot.get("LauncherOption", ""))
    pinfo = data.get("PlatformInfo") if isinstance(data.get("PlatformInfo"), dict) else {}
    generic = pinfo.get("Generic") if isinstance(pinfo.get("Generic"), dict) else {}
    smbios = clean(generic.get("SystemProductName", ""))
    nvram = data.get("NVRAM") if isinstance(data.get("NVRAM"), dict) else {}
    add_map = nvram.get("Add") if isinstance(nvram.get("Add"), dict) else {}
    apple_guid = add_map.get("7C436110-AB2A-4BBB-A880-FE41995C9F82")
    boot_args = ""
    if isinstance(apple_guid, dict):
        boot_args = clean(apple_guid.get("boot-args", ""))
    print(us.join(["META", "opencore", timeout, show_picker, smbios, boot_args, launcher_opt]))
    entries = misc.get("Entries")
    if isinstance(entries, list):
        for item in entries:
            if not isinstance(item, dict):
                continue
            if not item.get("Enabled", True):
                continue
            name = clean(item.get("Name", ""))
            path = clean(item.get("Path", ""))
            args = clean(item.get("Arguments", ""))
            aux = "1" if item.get("Auxiliary", False) else "0"
            flavour = clean(item.get("Flavour", "Auto"))
            if name or path:
                print(us.join(["ENTRY", name, path, args, aux, flavour]))
except Exception:
    sys.exit(1)
PYEOF
}

mac_parse_clover_config() {
    local plist_file="${1:-}"
    [[ -f "$plist_file" && -s "$plist_file" && -r "$plist_file" ]] || return 1
    local py_bin=""
    py_bin="$(mac_python_bin 2>/dev/null || true)"
    [[ -n "$py_bin" ]] || return 1
    "$py_bin" -B - "$plist_file" <<'PYEOF'
import plistlib
import re
import sys

us = "\x1f"
ctrl_re = re.compile(r"[\x00-\x1f\x7f]+")

def clean(val):
    if val is None:
        return ""
    return " ".join(ctrl_re.sub(" ", str(val)).split()).strip()

try:
    with open(sys.argv[1], "rb") as fp:
        data = plistlib.load(fp)
    if not isinstance(data, dict):
        sys.exit(1)
    boot = data.get("Boot") if isinstance(data.get("Boot"), dict) else {}
    timeout = clean(boot.get("Timeout", ""))
    default_vol = clean(boot.get("DefaultVolume", ""))
    boot_args = clean(boot.get("Arguments", ""))
    smbios_dict = data.get("SMBIOS") if isinstance(data.get("SMBIOS"), dict) else {}
    smbios = clean(smbios_dict.get("ProductName", ""))
    print(us.join(["META", "clover", timeout, "1", smbios, boot_args, default_vol]))
except Exception:
    sys.exit(1)
PYEOF
}

_mac_unescape_lsblk_into() {
    local s="${1:-}"
    if [[ "$s" != *'\x'* ]]; then
        _MAC_UNESCAPED="$s"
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
    _MAC_UNESCAPED="${out}${s}"
}

find_macos_candidate_devices() {
    command -v lsblk >/dev/null 2>&1 || return 0
    local line="" name="" dtype="" fstype="" parttype="" label=""
    local -a primary=()
    local -a secondary=()
    local -A seen_devs=()
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -n "$line" ]] || continue
        name="" dtype="" fstype="" parttype="" label=""
        if [[ "$line" =~ NAME=\"([^\"]*)\" ]]; then _mac_unescape_lsblk_into "${BASH_REMATCH[1]}"; name="$_MAC_UNESCAPED"; fi
        if [[ "$line" =~ TYPE=\"([^\"]*)\" ]]; then _mac_unescape_lsblk_into "${BASH_REMATCH[1]}"; dtype="$_MAC_UNESCAPED"; fi
        if [[ "$line" =~ FSTYPE=\"([^\"]*)\" ]]; then _mac_unescape_lsblk_into "${BASH_REMATCH[1]}"; fstype="$_MAC_UNESCAPED"; fi
        if [[ "$line" =~ PARTTYPE=\"([^\"]*)\" ]]; then _mac_unescape_lsblk_into "${BASH_REMATCH[1]}"; parttype="$_MAC_UNESCAPED"; fi
        if [[ "$line" =~ LABEL=\"([^\"]*)\" ]]; then _mac_unescape_lsblk_into "${BASH_REMATCH[1]}"; label="$_MAC_UNESCAPED"; fi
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
        local lbl_low="${label,,}"
        if [[ "$pt_low" == "c12a7328-f81f-11d2-ba4b-00a0c93ec93b" || \
              "$pt_low" == "e3c9e316-0b5c-4db8-817d-f92df00215ae" ]]; then
            continue
        fi
        case "$pt_low" in
            426f6f74-0000-11aa-aa11-00306543ecac)
                seen_devs["$name"]=1
                secondary+=("$name")
                continue
                ;;
            7c3457ef-0000-11aa-aa11-00306543ecac|48465300-0000-11aa-aa11-00306543ecac|53746f72-6167-11aa-aa11-00306543ecac)
                seen_devs["$name"]=1
                if [[ "$lbl_low" == *"recovery"* ]]; then
                    secondary+=("$name")
                else
                    primary+=("$name")
                fi
                continue
                ;;
        esac
        case "$fs_low" in
            apfs|hfsplus|hfs)
                seen_devs["$name"]=1
                if [[ "$lbl_low" == *"recovery"* ]]; then
                    secondary+=("$name")
                else
                    primary+=("$name")
                fi
                ;;
        esac
    done < <(lsblk -P -pno NAME,TYPE,FSTYPE,PARTTYPE,LABEL 2>/dev/null || true)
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

mac_find_system_version_plist() {
    local root_dir="${1:-}"
    [[ -n "$root_dir" && -d "$root_dir" ]] || return 1
    local -a direct_paths=(
        "System/Library/CoreServices/SystemVersion.plist"
        "System/Library/CoreServices/SystemVersionCompat.plist"
        "com.apple.recovery.boot/SystemVersion.plist"
        "macOS Install Data/Locked Files/Boot Files/SystemVersion.plist"
    )
    local rel="" found=""
    for rel in "${direct_paths[@]}"; do
        if [[ -f "${root_dir}/${rel}" && -s "${root_dir}/${rel}" && -r "${root_dir}/${rel}" ]]; then
            printf '%s' "${root_dir}/${rel}"
            return 0
        fi
        if declare -F resolve_case_insensitive_file >/dev/null 2>&1; then
            found="$(resolve_case_insensitive_file "$root_dir" "$rel" 2>/dev/null || true)"
            if [[ -n "$found" && -f "$found" && -s "$found" && -r "$found" ]]; then
                printf '%s' "$found"
                return 0
            fi
        fi
    done
    local prev_nullglob=0
    if shopt -q nullglob; then
        prev_nullglob=1
    fi
    shopt -s nullglob
    local cand=""
    for cand in \
        "$root_dir"/Preboot/*/System/Library/CoreServices/SystemVersion.plist \
        "$root_dir"/*/System/Library/CoreServices/SystemVersion.plist; do
        if [[ -f "$cand" && -s "$cand" && -r "$cand" ]]; then
            if (( prev_nullglob == 0 )); then
                shopt -u nullglob
            fi
            printf '%s' "$cand"
            return 0
        fi
    done
    if (( prev_nullglob == 0 )); then
        shopt -u nullglob
    fi
    return 1
}

mac_detect_flavor_from_path() {
    local p_low="${1,,}"
    if [[ "$p_low" == *"com.apple.recovery.boot"* || "$p_low" == *"recovery"* ]]; then
        printf 'recovery'
    elif [[ "$p_low" == *"install data"* || "$p_low" == *"installer"* ]]; then
        printf 'installer'
    else
        printf 'desktop'
    fi
}

_mac_cleanup_temp_dir() {
    local d="${1:-}"
    [[ -n "$d" ]] || return 0
    if declare -F release_temp_path >/dev/null 2>&1; then
        release_temp_path "$d" >/dev/null 2>&1 || true
    elif [[ -d "$d" ]]; then
        rm -rf -- "$d" 2>/dev/null || true
    fi
}

_inspect_macos_os_partition_into() {
    _MAC_OS_RESULT=""
    local raw_partuuid="${1:-}"
    local partuuid=""
    partuuid="$(mac_normalize_uuid "$raw_partuuid" 2>/dev/null || true)"
    local cache_key="${partuuid:-auto}"
    if [[ -n "${MACOS_OS_CACHE[$cache_key]+x}" ]]; then
        _MAC_OS_RESULT="${MACOS_OS_CACHE[$cache_key]}"
        [[ -n "$_MAC_OS_RESULT" ]]
        return $?
    fi
    local device="" mountpoint="" plist_path=""
    if [[ -n "$partuuid" ]] && declare -F get_partuuid_device >/dev/null 2>&1; then
        device="$(get_partuuid_device "$partuuid" 2>/dev/null || true)"
    fi
    if [[ -n "$device" && -b "$device" ]]; then
        if declare -F find_partition_mount >/dev/null 2>&1; then
            mountpoint="$(find_partition_mount "$device" 2>/dev/null || true)"
        fi
        if [[ -n "$mountpoint" && -d "$mountpoint" ]]; then
            plist_path="$(mac_find_system_version_plist "$mountpoint" 2>/dev/null || true)"
        elif declare -F mount_readonly_temp >/dev/null 2>&1; then
            local fstype=""
            if declare -F get_partition_type >/dev/null 2>&1; then
                fstype="$(get_partition_type "$device" 2>/dev/null || true)"
            else
                fstype="$(lsblk -dnro FSTYPE -- "$device" 2>/dev/null | head -n 1 || true)"
            fi
            local ro_mnt=""
            if [[ "${fstype,,}" == "hfsplus" || "${fstype,,}" == "hfs" ]]; then
                ro_mnt="$(mount_readonly_temp "$device" "$fstype" 2>/dev/null || true)"
            elif [[ "${fstype,,}" == "apfs" ]]; then
                ro_mnt="$(mount_readonly_temp "$device" "apfs" 2>/dev/null || true)"
            else
                ro_mnt="$(mount_readonly_temp "$device" "hfsplus" 2>/dev/null || true)"
            fi
            if [[ -n "$ro_mnt" && -d "$ro_mnt" ]]; then
                mountpoint="$ro_mnt"
                plist_path="$(mac_find_system_version_plist "$mountpoint" 2>/dev/null || true)"
            fi
        fi
    fi
    if [[ -z "$plist_path" ]]; then
        local cand="" cand_mnt="" cand_fs="" probe=""
        while IFS= read -r cand || [[ -n "$cand" ]]; do
            [[ -b "$cand" ]] || continue
            cand_mnt=""
            if declare -F find_partition_mount >/dev/null 2>&1; then
                cand_mnt="$(find_partition_mount "$cand" 2>/dev/null || true)"
            fi
            if [[ -n "$cand_mnt" && -d "$cand_mnt" ]]; then
                probe="$(mac_find_system_version_plist "$cand_mnt" 2>/dev/null || true)"
                if [[ -n "$probe" ]]; then
                    device="$cand"
                    mountpoint="$cand_mnt"
                    plist_path="$probe"
                    break
                fi
                continue
            fi
            if declare -F mount_readonly_temp >/dev/null 2>&1; then
                if declare -F get_partition_type >/dev/null 2>&1; then
                    cand_fs="$(get_partition_type "$cand" 2>/dev/null || true)"
                else
                    cand_fs="$(lsblk -dnro FSTYPE -- "$cand" 2>/dev/null | head -n 1 || true)"
                fi
                case "${cand_fs,,}" in
                    hfsplus|hfs|apfs)
                        cand_mnt="$(mount_readonly_temp "$cand" "${cand_fs,,}" 2>/dev/null || true)"
                        ;;
                    "")
                        cand_mnt="$(mount_readonly_temp "$cand" "hfsplus" 2>/dev/null || true)"
                        ;;
                    *)
                        continue
                        ;;
                esac
                if [[ -n "$cand_mnt" && -d "$cand_mnt" ]]; then
                    probe="$(mac_find_system_version_plist "$cand_mnt" 2>/dev/null || true)"
                    if [[ -n "$probe" ]]; then
                        device="$cand"
                        mountpoint="$cand_mnt"
                        plist_path="$probe"
                        break
                    fi
                fi
            fi
        done < <(find_macos_candidate_devices)
    fi
    if [[ -z "$plist_path" || ! -r "$plist_path" ]]; then
        MACOS_OS_CACHE["$cache_key"]=""
        return 1
    fi
    local plist_kv=""
    plist_kv="$(mac_parse_plist_system_version "$plist_path" 2>/dev/null || true)"
    if [[ -z "$plist_kv" ]]; then
        MACOS_OS_CACHE["$cache_key"]=""
        return 1
    fi
    local prod="" ver="" build=""
    prod="$(mac_kv_get_any "$plist_kv" "PRODUCT_NAME" 2>/dev/null || true)"
    ver="$(mac_kv_get_any "$plist_kv" "VERSION" "RAW_VERSION" 2>/dev/null || true)"
    build="$(mac_kv_get_any "$plist_kv" "BUILD" 2>/dev/null || true)"
    local mapped_name="" codename="" flavor=""
    mapped_name="$(map_macos_version "$ver" 2>/dev/null || true)"
    [[ -n "$mapped_name" ]] || mapped_name="${prod:-macOS}"
    codename="$(macos_codename_from_version "$ver")"
    flavor="$(mac_detect_flavor_from_path "$plist_path")"
    local display_name=""
    display_name="$(format_macos_display_name "$mapped_name" "$ver" "$build" "$flavor")"
    local os_name="${mapped_name,,}"
    local dev_partuuid=""
    if [[ -n "$device" && -b "$device" ]]; then
        if declare -F get_device_partuuid_into >/dev/null 2>&1; then
            get_device_partuuid_into dev_partuuid "$device" || true
        else
            dev_partuuid="$(lsblk -dnro PARTUUID -- "$device" 2>/dev/null | head -n 1 || true)"
        fi
        dev_partuuid="$(mac_normalize_uuid "$dev_partuuid" 2>/dev/null || true)"
    fi
    local result=""
    printf -v result '%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s\n%s' \
        "OS_NAME=${os_name}" \
        "DISPLAY_NAME=${display_name}" \
        "VERSION=${ver}" \
        "BUILD=${build}" \
        "CODENAME=${codename}" \
        "PRODUCT_NAME=${prod}" \
        "FLAVOR=${flavor}" \
        "OS_PARTUUID=${dev_partuuid:-$partuuid}" \
        "DEVICE=${device}" \
        "PLIST_PATH=${plist_path}"
    MACOS_OS_CACHE["$cache_key"]="$result"
    _MAC_OS_RESULT="$result"
    return 0
}

inspect_macos_os_partition() {
    _inspect_macos_os_partition_into "$@" || return 1
    printf '%s' "$_MAC_OS_RESULT"
}

resolve_macos_config_relpath() {
    local loader_rel="${1:-}"
    local loader_type="${2:-}"
    [[ -n "$loader_type" ]] || loader_type="$(classify_macos_loader "$loader_rel" "")"
    local clean=""
    clean="$(mac_sanitize_relpath "$loader_rel" 2>/dev/null || true)"
    if [[ -n "$clean" && "$clean" == */* ]]; then
        local dir_part="${clean%/*}"
        if [[ "${dir_part,,}" == *"/bootstrap" ]]; then
            dir_part="${dir_part%/*}"
        fi
        if [[ "$loader_type" == "opencore" || "$loader_type" == "clover" ]]; then
            printf '/%s/config.plist' "$dir_part"
            return 0
        fi
    fi
    case "$loader_type" in
        opencore) printf '/EFI/OC/config.plist' ;;
        clover) printf '/EFI/CLOVER/config.plist' ;;
        *) return 1 ;;
    esac
}

_parse_macos_bootloader_config_into() {
    _MAC_CFG_RESULT=""
    local esp_partuuid="${1:-}"
    local config_relpath="${2:-}"
    local loader_type="${3:-opencore}"
    [[ -n "$config_relpath" ]] || return 1
    local norm_esp=""
    norm_esp="$(mac_normalize_uuid "$esp_partuuid" 2>/dev/null || printf '%s' "${esp_partuuid,,}")"
    local clean_rel=""
    clean_rel="$(mac_sanitize_relpath "$config_relpath" 2>/dev/null || true)"
    [[ -n "$clean_rel" ]] || return 1
    local norm_rel="/$clean_rel"
    local cache_key="${norm_esp}|${loader_type}|${norm_rel,,}"
    if [[ -n "${MACOS_CONFIG_CACHE[$cache_key]+x}" ]]; then
        _MAC_CFG_RESULT="${MACOS_CONFIG_CACHE[$cache_key]}"
        [[ -n "$_MAC_CFG_RESULT" ]]
        return $?
    fi
    local cfg_file="" tmp_dir="" tmp_cfg=""
    if declare -F resolve_esp_file >/dev/null 2>&1; then
        cfg_file="$(resolve_esp_file "$norm_esp" "$norm_rel" 2>/dev/null || true)"
    fi
    if [[ -z "$cfg_file" || ! -r "$cfg_file" ]]; then
        if [[ -n "$norm_esp" ]] && declare -F copy_entry_file >/dev/null 2>&1; then
            tmp_dir="$(mktemp -d)"
            TEMP_CLEANUP_DIRS+=("$tmp_dir")
            tmp_cfg="${tmp_dir}/config.plist"
            if copy_entry_file "$norm_esp" "$norm_rel" "$tmp_cfg" 2>/dev/null && [[ -s "$tmp_cfg" ]]; then
                cfg_file="$tmp_cfg"
            else
                _mac_cleanup_temp_dir "$tmp_dir"
                tmp_dir=""
                tmp_cfg=""
            fi
        fi
    fi
    if [[ -z "$cfg_file" || ! -s "$cfg_file" ]]; then
        _mac_cleanup_temp_dir "$tmp_dir"
        MACOS_CONFIG_CACHE["$cache_key"]=""
        return 1
    fi
    local parsed=""
    if [[ "$loader_type" == "opencore" ]]; then
        parsed="$(mac_parse_opencore_config "$cfg_file" 2>/dev/null || true)"
    elif [[ "$loader_type" == "clover" ]]; then
        parsed="$(mac_parse_clover_config "$cfg_file" 2>/dev/null || true)"
    fi
    _mac_cleanup_temp_dir "$tmp_dir"
    if [[ -z "$parsed" ]]; then
        MACOS_CONFIG_CACHE["$cache_key"]=""
        return 1
    fi
    MACOS_CONFIG_CACHE["$cache_key"]="$parsed"
    _MAC_CFG_RESULT="$parsed"
    return 0
}

parse_macos_bootloader_config() {
    _parse_macos_bootloader_config_into "$@" || return 1
    printf '%s\n' "$_MAC_CFG_RESULT"
}

enrich_macos_efi_entry() {
    local esp_partuuid="${1:-}"
    local loader_relpath="${2:-/EFI/OC/OpenCore.efi}"
    local efi_label="${3:-macOS}"
    local os_partuuid_hint="${4:-}"
    local loader_type=""
    loader_type="$(classify_macos_loader "$loader_relpath" "$efi_label")"
    local cfg_rel="" cfg_data=""
    local timeout_val="" show_picker="" smbios_model="" boot_args="" extra_opt=""
    local custom_entries=0
    if [[ "$loader_type" == "opencore" || "$loader_type" == "clover" ]]; then
        cfg_rel="$(resolve_macos_config_relpath "$loader_relpath" "$loader_type" 2>/dev/null || true)"
        if [[ -n "$cfg_rel" ]] && _parse_macos_bootloader_config_into "$esp_partuuid" "$cfg_rel" "$loader_type"; then
            cfg_data="$_MAC_CFG_RESULT"
            local line="" tag="" f2="" f3="" f4="" f5="" f6="" f7=""
            while IFS= read -r line || [[ -n "$line" ]]; do
                [[ -n "$line" ]] || continue
                tag="" f2="" f3="" f4="" f5="" f6="" f7=""
                IFS="$MAC_US" read -r tag f2 f3 f4 f5 f6 f7 <<< "$line"
                if [[ "$tag" == "META" ]]; then
                    timeout_val="$f3"
                    show_picker="$f4"
                    smbios_model="$f5"
                    boot_args="$f6"
                    extra_opt="$f7"
                elif [[ "$tag" == "ENTRY" ]]; then
                    custom_entries=$((custom_entries + 1))
                fi
            done <<< "$cfg_data"
        fi
    fi
    local os_info=""
    if _inspect_macos_os_partition_into "$os_partuuid_hint"; then
        os_info="$_MAC_OS_RESULT"
    fi
    local os_name="" display_name="" ver="" build="" codename="" flavor="desktop" os_partuuid=""
    if [[ -n "$os_info" ]]; then
        os_name="$(mac_kv_get_any "$os_info" "OS_NAME" 2>/dev/null || true)"
        display_name="$(mac_kv_get_any "$os_info" "DISPLAY_NAME" 2>/dev/null || true)"
        ver="$(mac_kv_get_any "$os_info" "VERSION" 2>/dev/null || true)"
        build="$(mac_kv_get_any "$os_info" "BUILD" 2>/dev/null || true)"
        codename="$(mac_kv_get_any "$os_info" "CODENAME" 2>/dev/null || true)"
        flavor="$(mac_kv_get_any "$os_info" "FLAVOR" 2>/dev/null || printf 'desktop')"
        os_partuuid="$(mac_kv_get_any "$os_info" "OS_PARTUUID" 2>/dev/null || true)"
    fi
    if [[ -z "$os_name" ]]; then
        os_name="macos"
        case "$loader_type" in
            opencore)
                if [[ -n "$smbios_model" ]]; then
                    display_name="macOS (OpenCore - ${smbios_model})"
                else
                    display_name="macOS (OpenCore)"
                fi
                ;;
            clover)
                if [[ -n "$smbios_model" ]]; then
                    display_name="macOS (Clover - ${smbios_model})"
                else
                    display_name="macOS (Clover)"
                fi
                ;;
            *)
                display_name="${efi_label:-macOS}"
                ;;
        esac
    fi
    local safe_smbios="" safe_cfg=""
    safe_smbios="$(mac_sanitize_extra_val "$smbios_model")"
    safe_cfg="$(mac_sanitize_extra_val "$cfg_rel")"
    local extra="loader_type=${loader_type}"
    [[ -n "$safe_smbios" ]] && extra+=";smbios=${safe_smbios}"
    [[ -n "$timeout_val" ]] && extra+=";timeout=${timeout_val}"
    [[ -n "$safe_cfg" ]] && extra+=";config=${safe_cfg}"
    [[ -n "$os_partuuid" ]] && extra+=";os_partuuid=${os_partuuid}"
    (( custom_entries > 0 )) && extra+=";oc_entries=${custom_entries}"
    printf 'OS_NAME=%s\nDISPLAY_NAME=%s\nVERSION=%s\nBUILD=%s\nCODENAME=%s\nFLAVOR=%s\nLOADER_TYPE=%s\nSMBIOS_MODEL=%s\nTIMEOUT=%s\nBOOT_ARGS=%s\nOS_PARTUUID=%s\nCONFIG_PATH=%s\nEXTRA=%s\n' \
        "$os_name" "$display_name" "$ver" "$build" "$codename" "$flavor" \
        "$loader_type" "$smbios_model" "$timeout_val" "$boot_args" \
        "$os_partuuid" "$cfg_rel" "$extra"
}

discover_macos_targets() {
    local register_mode=0
    if [[ "${1:-}" == "--register" ]]; then
        register_mode=1
        shift
    fi
    local esp_partuuid="${1:-}"
    local efi_boot_id="${2:-}"
    local efi_active="${3:-1}"
    local efi_default="${4:-0}"
    local efi_label="${5:-macOS}"
    local loader_relpath="${6:-/EFI/OC/OpenCore.efi}"
    local norm_esp=""
    norm_esp="$(mac_normalize_uuid "$esp_partuuid" 2>/dev/null || printf '%s' "${esp_partuuid,,}")"
    local loader_type=""
    loader_type="$(classify_macos_loader "$loader_relpath" "$efi_label")"
    local max_t="${MAX_TARGETS:-64}"
    local emitted=0
    if [[ "$loader_type" == "opencore" ]]; then
        local cfg_rel="" cfg_data=""
        cfg_rel="$(resolve_macos_config_relpath "$loader_relpath" "opencore" 2>/dev/null || true)"
        if [[ -n "$cfg_rel" ]] && _parse_macos_bootloader_config_into "$norm_esp" "$cfg_rel" "opencore"; then
            cfg_data="$_MAC_CFG_RESULT"
            local line="" tag="" e_name="" e_path="" e_args="" e_aux="" e_flavour=""
            local idx=0
            while IFS= read -r line || [[ -n "$line" ]]; do
                [[ -n "$line" ]] || continue
                tag="" e_name="" e_path="" e_args="" e_aux="" e_flavour=""
                IFS="$MAC_US" read -r tag e_name e_path e_args e_aux e_flavour <<< "$line"
                [[ "$tag" == "ENTRY" ]] || continue
                idx=$((idx + 1))
                local t_id="${efi_boot_id:+${efi_boot_id}:}oc-${idx}"
                local t_flavor="desktop"
                local flav_low="${e_flavour,,} ${e_name,,}"
                if [[ "$flav_low" == *"recovery"* ]]; then
                    t_flavor="recovery"
                elif [[ "$flav_low" == *"install"* ]]; then
                    t_flavor="installer"
                fi
                local safe_path="" safe_args=""
                safe_path="$(mac_sanitize_extra_val "$e_path")"
                safe_args="$(mac_sanitize_extra_val "$e_args")"
                local t_extra="loader_type=opencore;efi_id=$(mac_sanitize_extra_val "$efi_boot_id");esp_partuuid=${norm_esp};oc_path=${safe_path};auxiliary=${e_aux}"
                [[ -n "$safe_args" ]] && t_extra+=";boot_args=${safe_args}"
                if (( register_mode == 1 )); then
                    if [[ -n "${TARGET_ID_INDEX["opencore|${t_id}"]+x}" ]]; then
                        continue
                    fi
                    if (( ${#TARGET_IDS[@]} >= max_t )); then
                        break
                    fi
                    local reg_idx="${#TARGET_IDS[@]}"
                    TARGET_BACKENDS+=("opencore")
                    TARGET_IDS+=("$t_id")
                    TARGET_ACTIVE+=("$efi_active")
                    TARGET_DEFAULT+=("0")
                    TARGET_LABELS+=("${e_name:-$efi_label}")
                    TARGET_LOADERS+=("$loader_relpath")
                    TARGET_PARTUUIDS+=("$norm_esp")
                    TARGET_OPTIONS+=("$e_path")
                    TARGET_FAMILIES+=("macos")
                    TARGET_FLAVORS+=("$t_flavor")
                    TARGET_NAMES+=("${e_name:-macOS OpenCore Entry}")
                    TARGET_VERSIONS+=("")
                    TARGET_RAW_VERSIONS+=("")
                    TARGET_DISTROS+=("macos")
                    TARGET_EXTRA+=("$t_extra")
                    TARGET_ID_INDEX["opencore|${t_id}"]="$reg_idx"
                    if [[ -z "${TARGET_ID_INDEX[$t_id]+x}" ]]; then
                        TARGET_ID_INDEX["$t_id"]="$reg_idx"
                    fi
                else
                    printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\n' \
                        "opencore" "$MAC_US" \
                        "$t_id" "$MAC_US" \
                        "$efi_active" "$MAC_US" \
                        "0" "$MAC_US" \
                        "${e_name:-$efi_label}" "$MAC_US" \
                        "$loader_relpath" "$MAC_US" \
                        "$norm_esp" "$MAC_US" \
                        "$e_path" "$MAC_US" \
                        "${e_name:-macOS OpenCore Entry}" "$MAC_US" \
                        "" "$MAC_US" \
                        "$t_extra"
                fi
                emitted=$((emitted + 1))
            done <<< "$cfg_data"
        fi
    fi
    if (( emitted == 0 )); then
        local enriched=""
        enriched="$(enrich_macos_efi_entry "$norm_esp" "$loader_relpath" "$efi_label" "" 2>/dev/null || true)"
        local d_name="" d_ver="" d_build="" d_os="" d_flavor="" d_extra=""
        d_name="$(mac_kv_get_any "$enriched" "DISPLAY_NAME" 2>/dev/null || printf '%s' "${efi_label:-macOS}")"
        d_ver="$(mac_kv_get_any "$enriched" "VERSION" 2>/dev/null || true)"
        d_build="$(mac_kv_get_any "$enriched" "BUILD" 2>/dev/null || true)"
        d_os="$(mac_kv_get_any "$enriched" "OS_NAME" 2>/dev/null || printf 'macos')"
        d_flavor="$(mac_kv_get_any "$enriched" "FLAVOR" 2>/dev/null || printf 'desktop')"
        d_extra="$(mac_kv_get_any "$enriched" "EXTRA" 2>/dev/null || printf 'loader_type=%s' "$loader_type")"
        local ver_label="$d_ver"
        if [[ -n "$d_ver" && -n "$d_build" ]]; then
            ver_label="${d_ver} (${d_build})"
        elif [[ -n "$d_build" ]]; then
            ver_label="$d_build"
        fi
        local t_id="${efi_boot_id:-macos:${norm_esp}}"
        if (( register_mode == 1 )); then
            if [[ -z "${TARGET_ID_INDEX["uefi|${t_id}"]+x}" ]] && (( ${#TARGET_IDS[@]} < max_t )); then
                local reg_idx="${#TARGET_IDS[@]}"
                TARGET_BACKENDS+=("uefi")
                TARGET_IDS+=("$t_id")
                TARGET_ACTIVE+=("$efi_active")
                TARGET_DEFAULT+=("$efi_default")
                TARGET_LABELS+=("$efi_label")
                TARGET_LOADERS+=("$loader_relpath")
                TARGET_PARTUUIDS+=("$norm_esp")
                TARGET_OPTIONS+=("")
                TARGET_FAMILIES+=("macos")
                TARGET_FLAVORS+=("$d_flavor")
                TARGET_NAMES+=("$d_name")
                TARGET_VERSIONS+=("$ver_label")
                TARGET_RAW_VERSIONS+=("${d_ver:-$ver_label}")
                TARGET_DISTROS+=("$d_os")
                TARGET_EXTRA+=("$d_extra")
                TARGET_ID_INDEX["uefi|${t_id}"]="$reg_idx"
                if [[ -z "${TARGET_ID_INDEX[$t_id]+x}" ]]; then
                    TARGET_ID_INDEX["$t_id"]="$reg_idx"
                fi
                emitted=1
            fi
        else
            printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\n' \
                "uefi" "$MAC_US" \
                "$t_id" "$MAC_US" \
                "$efi_active" "$MAC_US" \
                "$efi_default" "$MAC_US" \
                "$efi_label" "$MAC_US" \
                "$loader_relpath" "$MAC_US" \
                "$norm_esp" "$MAC_US" \
                "" "$MAC_US" \
                "$d_name" "$MAC_US" \
                "$ver_label" "$MAC_US" \
                "$d_extra"
            emitted=1
        fi
    fi
    (( emitted > 0 ))
}
