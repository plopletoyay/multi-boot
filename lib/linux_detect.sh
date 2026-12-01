#!/usr/bin/env bash

if [[ -n "${_MULTIBOOT_LINUX_DETECT_LOADED:-}" ]]; then
    return 0 2>/dev/null || exit 0
fi
_MULTIBOOT_LINUX_DETECT_LOADED=1

_ld_ensure_assoc() {
    local name="$1"
    local decl=""
    decl="$(declare -p "$name" 2>/dev/null || true)"
    if [[ ! "$decl" =~ ^declare\ -[[:alpha:]]*A ]]; then
        unset "$name" 2>/dev/null || true
        declare -gA "$name=()"
    fi
}

_ld_ensure_assoc ROOT_OS_CACHE
_ld_ensure_assoc UKI_META_CACHE
_ld_ensure_assoc LINUX_KERNEL_VER_CACHE

_ld_trim_into() {
    local _ld_str="${1:-}"
    local -n _ld_out="$2"
    _ld_str="${_ld_str//$'\r'/}"
    _ld_str="${_ld_str#"${_ld_str%%[![:space:]]*}"}"
    _ld_str="${_ld_str%"${_ld_str##*[![:space:]]}"}"
    _ld_out="$_ld_str"
}

_ld_kv_get_into() {
    local _ld_blob="${1:-}"
    local _ld_key="${2:-}"
    local -n _ld_out="$3"
    local _ld_line=""
    _ld_out=""
    [[ -n "$_ld_key" ]] || return 1
    while IFS= read -r _ld_line; do
        if [[ "$_ld_line" == "${_ld_key}="* ]]; then
            _ld_out="${_ld_line#*=}"
            return 0
        fi
    done <<< "$_ld_blob"
    return 1
}

_ld_normalize_relpath_into() {
    local _ld_rel="${1:-}"
    local -n _ld_out="$2"
    _ld_rel="${_ld_rel//\\//}"
    _ld_trim_into "$_ld_rel" _ld_rel
    if [[ -z "$_ld_rel" ]]; then
        _ld_out=""
        return 1
    fi
    while [[ "$_ld_rel" == *"//"* ]]; do
        _ld_rel="${_ld_rel//\/\//\/}"
    done
    if [[ "$_ld_rel" != /* ]]; then
        _ld_rel="/$_ld_rel"
    fi
    _ld_out="$_ld_rel"
    return 0
}

_ld_unescape_mount_path() {
    local _ld_raw="${1:-}"
    local _ld_bs='\'
    _ld_raw="${_ld_raw//\\040/ }"
    _ld_raw="${_ld_raw//\\011/$'\t'}"
    _ld_raw="${_ld_raw//\\012/$'\n'}"
    _ld_raw="${_ld_raw//\\043/#}"
    _ld_raw="${_ld_raw//\\134/"$_ld_bs"}"
    printf '%s' "$_ld_raw"
}

_ld_is_mounted() {
    local _ld_target="${1:-}"
    local _ld_real=""
    local _ld_src=""
    local _ld_mnt=""
    local _ld_rest=""
    local _ld_unesc=""
    [[ -n "$_ld_target" && -d "$_ld_target" ]] || return 1
    if command -v mountpoint >/dev/null 2>&1; then
        mountpoint -q -- "$_ld_target" 2>/dev/null && return 0
        return 1
    fi
    _ld_real="$(readlink -f -- "$_ld_target" 2>/dev/null || printf '%s' "$_ld_target")"
    if [[ -r /proc/mounts ]]; then
        while read -r _ld_src _ld_mnt _ld_rest; do
            _ld_unesc="$(_ld_unescape_mount_path "$_ld_mnt")"
            if [[ "$_ld_unesc" == "$_ld_real" || "$_ld_unesc" == "$_ld_target" ]]; then
                return 0
            fi
        done < /proc/mounts
    fi
    return 1
}

_ld_unmount_linux_ro() {
    local _ld_mnt="${1:-}"
    [[ -n "$_ld_mnt" && -d "$_ld_mnt" ]] || return 0
    if declare -F unmount_and_release_temp >/dev/null 2>&1; then
        unmount_and_release_temp "$_ld_mnt" >/dev/null 2>&1 || true
        return 0
    fi
    if _ld_is_mounted "$_ld_mnt"; then
        if (( EUID == 0 )); then
            umount -- "$_ld_mnt" 2>/dev/null || umount -l -- "$_ld_mnt" 2>/dev/null || true
        else
            sudo -n -- umount -- "$_ld_mnt" 2>/dev/null || sudo -n -- umount -l -- "$_ld_mnt" 2>/dev/null || true
        fi
    fi
    if ! _ld_is_mounted "$_ld_mnt"; then
        rmdir -- "$_ld_mnt" 2>/dev/null || true
    fi
    return 0
}

_ld_mount_linux_ro_into() {
    local _ld_dev="${1:-}"
    local _ld_fstype="${2:-}"
    local _ld_subvol="${3:-}"
    local -n _ld_out_mnt="$4"
    local -n _ld_out_tmp="$5"
    local _ld_existing=""
    local _ld_tmp_dir=""
    local _ld_mounted=0
    local _ld_opts="ro,nosuid,nodev,noexec"
    local -a _ld_mcmd=()

    _ld_fstype="${_ld_fstype,,}"
    _ld_out_mnt=""
    _ld_out_tmp=0

    case "$_ld_fstype" in
        crypto_luks|bitlocker|swap|zfs_member|lvm2_member|linux_raid_member|ntfs|vfat|fat|msdos|apfs|hfsplus)
            return 1
            ;;
    esac

    if declare -F find_partition_mount >/dev/null 2>&1; then
        _ld_existing="$(find_partition_mount "$_ld_dev" 2>/dev/null || true)"
    elif command -v findmnt >/dev/null 2>&1; then
        _ld_existing="$(findmnt -lnf -S "$_ld_dev" -o TARGET 2>/dev/null | head -n 1 || true)"
    fi
    if [[ -n "$_ld_existing" && -d "$_ld_existing" ]]; then
        _ld_out_mnt="$_ld_existing"
        _ld_out_tmp=0
        return 0
    fi

    _ld_tmp_dir="$(mktemp -d 2>/dev/null || true)"
    [[ -n "$_ld_tmp_dir" && -d "$_ld_tmp_dir" ]] || return 1

    if (( EUID == 0 )); then
        _ld_mcmd=(mount)
    else
        _ld_mcmd=(sudo -n mount)
    fi

    case "$_ld_fstype" in
        ext2|ext3|ext4)
            if "${_ld_mcmd[@]}" -t "$_ld_fstype" -o "ro,noload,nosuid,nodev,noexec" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            elif "${_ld_mcmd[@]}" -t "$_ld_fstype" -o "$_ld_opts" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            fi
            ;;
        xfs)
            if "${_ld_mcmd[@]}" -t xfs -o "ro,norecovery,nosuid,nodev,noexec" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            elif "${_ld_mcmd[@]}" -t xfs -o "$_ld_opts" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            fi
            ;;
        btrfs)
            if [[ -n "$_ld_subvol" ]] && "${_ld_mcmd[@]}" -t btrfs -o "${_ld_opts},subvol=${_ld_subvol}" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            elif "${_ld_mcmd[@]}" -t btrfs -o "$_ld_opts" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            fi
            ;;
        f2fs|squashfs|erofs|jfs|reiserfs|iso9660)
            if "${_ld_mcmd[@]}" -t "$_ld_fstype" -o "$_ld_opts" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            fi
            ;;
        *)
            if "${_ld_mcmd[@]}" -o "$_ld_opts" -- "$_ld_dev" "$_ld_tmp_dir" 2>/dev/null; then
                _ld_mounted=1
            fi
            ;;
    esac

    if (( _ld_mounted == 1 )); then
        if declare -F register_temp_mount >/dev/null 2>&1; then
            register_temp_mount "$_ld_tmp_dir"
        fi
        _ld_out_mnt="$_ld_tmp_dir"
        _ld_out_tmp=1
        return 0
    fi

    rmdir -- "$_ld_tmp_dir" 2>/dev/null || true
    return 1
}

_ld_resolve_device_into() {
    local _ld_spec="${1:-}"
    local -n _ld_out="$2"
    local _ld_val=""
    local _ld_dev=""

    _ld_out=""
    _ld_trim_into "$_ld_spec" _ld_spec
    _ld_spec="${_ld_spec%\"}"
    _ld_spec="${_ld_spec#\"}"
    _ld_spec="${_ld_spec%\'}"
    _ld_spec="${_ld_spec#\'}"
    [[ -n "$_ld_spec" ]] || return 1

    if declare -F resolve_root_spec_device >/dev/null 2>&1; then
        _ld_dev="$(resolve_root_spec_device "$_ld_spec" 2>/dev/null || true)"
        if [[ -n "$_ld_dev" && -b "$_ld_dev" ]]; then
            _ld_out="$_ld_dev"
            return 0
        fi
    fi

    case "$_ld_spec" in
        UUID=*)
            _ld_val="${_ld_spec#UUID=}"
            if [[ -b "/dev/disk/by-uuid/$_ld_val" ]]; then
                _ld_out="/dev/disk/by-uuid/$_ld_val"
                return 0
            elif [[ -b "/dev/disk/by-uuid/${_ld_val,,}" ]]; then
                _ld_out="/dev/disk/by-uuid/${_ld_val,,}"
                return 0
            elif [[ -b "/dev/disk/by-uuid/${_ld_val^^}" ]]; then
                _ld_out="/dev/disk/by-uuid/${_ld_val^^}"
                return 0
            fi
            ;;
        PARTUUID=*)
            _ld_val="${_ld_spec#PARTUUID=}"
            if [[ -b "/dev/disk/by-partuuid/${_ld_val,,}" ]]; then
                _ld_out="/dev/disk/by-partuuid/${_ld_val,,}"
                return 0
            fi
            if [[ -b "/dev/disk/by-partuuid/${_ld_val^^}" ]]; then
                _ld_out="/dev/disk/by-partuuid/${_ld_val^^}"
                return 0
            fi
            ;;
        LABEL=*)
            _ld_val="${_ld_spec#LABEL=}"
            if [[ -b "/dev/disk/by-label/$_ld_val" ]]; then
                _ld_out="/dev/disk/by-label/$_ld_val"
                return 0
            fi
            ;;
        PARTLABEL=*)
            _ld_val="${_ld_spec#PARTLABEL=}"
            if [[ -b "/dev/disk/by-partlabel/$_ld_val" ]]; then
                _ld_out="/dev/disk/by-partlabel/$_ld_val"
                return 0
            fi
            ;;
        /dev/*)
            if [[ -b "$_ld_spec" ]]; then
                _ld_out="$_ld_spec"
                return 0
            fi
            ;;
    esac

    if command -v blkid >/dev/null 2>&1; then
        case "$_ld_spec" in
            UUID=*|PARTUUID=*|LABEL=*|PARTLABEL=*)
                _ld_dev="$(blkid -t "$_ld_spec" -o device 2>/dev/null | head -n 1 || true)"
                if [[ -z "$_ld_dev" && $EUID -ne 0 ]]; then
                    _ld_dev="$(sudo -n -- blkid -t "$_ld_spec" -o device 2>/dev/null | head -n 1 || true)"
                fi
                if [[ -n "$_ld_dev" && -b "$_ld_dev" ]]; then
                    _ld_out="$_ld_dev"
                    return 0
                fi
                ;;
        esac
    fi
    return 1
}

_ld_get_fstype_into() {
    local _ld_dev="${1:-}"
    local -n _ld_out="$2"
    local _ld_type=""
    _ld_out=""
    if declare -F get_partition_type >/dev/null 2>&1; then
        _ld_type="$(get_partition_type "$_ld_dev" 2>/dev/null || true)"
    else
        _ld_type="$(lsblk -dnro FSTYPE -- "$_ld_dev" 2>/dev/null | head -n 1 || true)"
        if [[ -z "$_ld_type" ]] && command -v blkid >/dev/null 2>&1; then
            _ld_type="$(blkid -o value -s TYPE -- "$_ld_dev" 2>/dev/null | head -n 1 || true)"
            if [[ -z "$_ld_type" && $EUID -ne 0 ]]; then
                _ld_type="$(sudo -n -- blkid -o value -s TYPE -- "$_ld_dev" 2>/dev/null | head -n 1 || true)"
            fi
        fi
    fi
    _ld_out="${_ld_type,,}"
}

_ld_get_partlabel_into() {
    local _ld_dev="${1:-}"
    local -n _ld_out="$2"
    local _ld_lbl=""
    _ld_out=""
    if declare -F get_partition_label >/dev/null 2>&1; then
        _ld_lbl="$(get_partition_label "$_ld_dev" 2>/dev/null || true)"
    else
        _ld_lbl="$(lsblk -dnro LABEL -- "$_ld_dev" 2>/dev/null | head -n 1 || true)"
        if [[ -z "$_ld_lbl" ]]; then
            _ld_lbl="$(lsblk -dnro PARTLABEL -- "$_ld_dev" 2>/dev/null | head -n 1 || true)"
        fi
    fi
    _ld_trim_into "$_ld_lbl" _ld_out
}

_ld_unquote_osrel_into() {
    local _ld_val="${1:-}"
    local -n _ld_out="$2"
    _ld_trim_into "$_ld_val" _ld_val
    if [[ ${#_ld_val} -ge 2 && "${_ld_val:0:1}" == '"' && "${_ld_val: -1}" == '"' ]]; then
        _ld_val="${_ld_val:1:${#_ld_val}-2}"
        _ld_val="${_ld_val//\\\"/\"}"
        _ld_val="${_ld_val//\\\$/\$}"
        _ld_val="${_ld_val//\\\`/\`}"
        _ld_val="${_ld_val//\\\\/\\}"
    elif [[ ${#_ld_val} -ge 2 && "${_ld_val:0:1}" == "'" && "${_ld_val: -1}" == "'" ]]; then
        _ld_val="${_ld_val:1:${#_ld_val}-2}"
    fi
    _ld_val="${_ld_val//$'\n'/ }"
    _ld_out="$_ld_val"
}

_ld_parse_os_release_into() {
    local _ld_text="${1:-}"
    local -n _ld_out="$2"
    local _ld_line=""
    local _ld_key=""
    local _ld_val=""
    local _ld_os_id=""
    local _ld_os_id_like=""
    local _ld_os_name=""
    local _ld_os_pretty=""
    local _ld_os_ver_id=""
    local _ld_os_ver=""
    local _ld_os_codename=""
    local _ld_os_build=""
    local _ld_os_variant=""

    _ld_out=""
    [[ -n "$_ld_text" ]] || return 1

    while IFS= read -r _ld_line || [[ -n "$_ld_line" ]]; do
        _ld_trim_into "$_ld_line" _ld_line
        [[ -n "$_ld_line" && "${_ld_line:0:1}" != "#" && "$_ld_line" == *"="* ]] || continue
        _ld_key="${_ld_line%%=*}"
        _ld_val="${_ld_line#*=}"
        _ld_trim_into "$_ld_key" _ld_key
        _ld_unquote_osrel_into "$_ld_val" _ld_val
        case "$_ld_key" in
            ID) _ld_os_id="${_ld_val,,}" ;;
            ID_LIKE) _ld_os_id_like="${_ld_val,,}" ;;
            NAME) _ld_os_name="$_ld_val" ;;
            PRETTY_NAME) _ld_os_pretty="$_ld_val" ;;
            VERSION_ID) _ld_os_ver_id="$_ld_val" ;;
            VERSION) _ld_os_ver="$_ld_val" ;;
            VERSION_CODENAME) _ld_os_codename="$_ld_val" ;;
            BUILD_ID) _ld_os_build="$_ld_val" ;;
            VARIANT) _ld_os_variant="$_ld_val" ;;
        esac
    done <<< "$_ld_text"

    if [[ -z "$_ld_os_id" && -z "$_ld_os_pretty" && -z "$_ld_os_name" ]]; then
        return 1
    fi

    printf -v _ld_out 'OS_ID=%s\nOS_ID_LIKE=%s\nOS_NAME=%s\nOS_PRETTY=%s\nOS_VER_ID=%s\nOS_VERSION=%s\nOS_CODENAME=%s\nOS_BUILD_ID=%s\nOS_VARIANT=%s\n' \
        "$_ld_os_id" \
        "$_ld_os_id_like" \
        "$_ld_os_name" \
        "$_ld_os_pretty" \
        "$_ld_os_ver_id" \
        "$_ld_os_ver" \
        "$_ld_os_codename" \
        "$_ld_os_build" \
        "$_ld_os_variant"
    return 0
}

parse_os_release_text() {
    local _ld_res=""
    if _ld_parse_os_release_into "${1:-}" _ld_res; then
        printf '%s' "$_ld_res"
        return 0
    fi
    return 1
}

_ld_read_os_release_debugfs_into() {
    local _ld_dev="${1:-}"
    local -n _ld_out="$2"
    local _ld_path=""
    local _ld_raw=""
    local _ld_dbg="${DEBUGFS_BIN:-}"

    _ld_out=""
    if [[ -z "$_ld_dbg" ]]; then
        _ld_dbg="$(command -v debugfs 2>/dev/null || true)"
    fi
    [[ -n "$_ld_dbg" && -x "$_ld_dbg" ]] || return 1

    for _ld_path in "/etc/os-release" "/usr/lib/os-release"; do
        if (( EUID == 0 )); then
            _ld_raw="$("$_ld_dbg" -R "cat $_ld_path" "$_ld_dev" 2>/dev/null || true)"
        else
            _ld_raw="$(sudo -n -- "$_ld_dbg" -R "cat $_ld_path" "$_ld_dev" 2>/dev/null || true)"
        fi
        if [[ -n "$_ld_raw" ]] && _ld_parse_os_release_into "$_ld_raw" _ld_out; then
            return 0
        fi
    done
    return 1
}

_ld_resolve_in_root_file() {
    local _ld_root="${1%/}"
    local _ld_rel="${2#/}"
    [[ -n "$_ld_root" ]] || _ld_root="/"
    local _ld_path=""
    if [[ "$_ld_root" == "/" ]]; then
        _ld_path="/${_ld_rel}"
    else
        _ld_path="${_ld_root}/${_ld_rel}"
    fi
    if [[ -L "$_ld_path" ]]; then
        local _ld_target=""
        _ld_target="$(readlink -- "$_ld_path" 2>/dev/null || true)"
        [[ -n "$_ld_target" ]] || return 1
        if [[ "$_ld_target" == /* ]]; then
            local _ld_clean="${_ld_target#/}"
            case "/${_ld_clean}/" in
                */../*) return 1 ;;
            esac
            if [[ "$_ld_root" == "/" ]]; then
                _ld_path="/${_ld_clean}"
            else
                _ld_path="${_ld_root}/${_ld_clean}"
            fi
        else
            local _ld_parent="${_ld_path%/*}"
            local _ld_joined="" _ld_real_root=""
            _ld_joined="$(readlink -f -- "${_ld_parent}/${_ld_target}" 2>/dev/null || true)"
            _ld_real_root="$(readlink -f -- "$_ld_root" 2>/dev/null || printf '%s' "$_ld_root")"
            [[ -n "$_ld_joined" ]] || return 1
            if [[ "$_ld_real_root" != "/" && "$_ld_joined" != "${_ld_real_root}/"* ]]; then
                return 1
            fi
            _ld_path="$_ld_joined"
        fi
        [[ ! -L "$_ld_path" ]] || return 1
    fi
    [[ -f "$_ld_path" && -r "$_ld_path" && -s "$_ld_path" ]] || return 1
    printf '%s' "$_ld_path"
}

_ld_read_os_release_from_dir_into() {
    local _ld_base="${1:-}"
    local _ld_subvol="${2:-}"
    local -n _ld_out="$3"
    local _ld_prefix=""
    local _ld_rel=""
    local _ld_root=""
    local _ld_resolved=""
    local _ld_raw=""
    local -a _ld_prefixes=("")

    _ld_out=""
    [[ -n "$_ld_base" && -d "$_ld_base" ]] || return 1
    _ld_base="${_ld_base%/}"
    [[ -n "$_ld_base" ]] || _ld_base="/"

    _ld_subvol="${_ld_subvol#/}"
    _ld_subvol="${_ld_subvol%/}"
    if [[ -n "$_ld_subvol" ]]; then
        _ld_prefixes=("$_ld_subvol" "" "@" "@rootfs" "root" "current")
    else
        _ld_prefixes=("" "@" "@rootfs" "root" "current")
    fi

    for _ld_prefix in "${_ld_prefixes[@]}"; do
        if [[ -n "$_ld_prefix" ]]; then
            if [[ "$_ld_base" == "/" ]]; then
                _ld_root="/${_ld_prefix}"
            else
                _ld_root="${_ld_base}/${_ld_prefix}"
            fi
        else
            _ld_root="$_ld_base"
        fi
        [[ -d "$_ld_root" ]] || continue
        for _ld_rel in "etc/os-release" "usr/lib/os-release"; do
            _ld_resolved="$(_ld_resolve_in_root_file "$_ld_root" "$_ld_rel" 2>/dev/null || true)"
            if [[ -n "$_ld_resolved" ]]; then
                _ld_raw="$(head -c 65536 -- "$_ld_resolved" 2>/dev/null || true)"
                if [[ -n "$_ld_raw" ]] && _ld_parse_os_release_into "$_ld_raw" _ld_out; then
                    return 0
                fi
            fi
        done
    done
    return 1
}

parse_linux_cmdline_root() {
    local _ld_cmd="${1:-}"
    local _ld_tok=""
    local _ld_val=""
    local -a _ld_tokens=()
    [[ -n "$_ld_cmd" ]] || return 1
    read -r -a _ld_tokens <<< "$_ld_cmd"
    (( ${#_ld_tokens[@]} > 0 )) || return 1
    for _ld_tok in "${_ld_tokens[@]}"; do
        if [[ "$_ld_tok" == root=* ]]; then
            _ld_val="${_ld_tok#root=}"
            _ld_val="${_ld_val%\"}"
            _ld_val="${_ld_val#\"}"
            _ld_val="${_ld_val%\'}"
            _ld_val="${_ld_val#\'}"
            if [[ -n "$_ld_val" ]]; then
                printf '%s' "$_ld_val"
                return 0
            fi
        fi
    done
    return 1
}

parse_linux_cmdline_subvol() {
    local _ld_cmd="${1:-}"
    local _ld_tok=""
    local _ld_flags=""
    local _ld_part=""
    local _ld_sv=""
    local _ld_found=""
    local -a _ld_tokens=()
    local -a _ld_parts=()
    [[ -n "$_ld_cmd" ]] || return 1
    read -r -a _ld_tokens <<< "$_ld_cmd"
    (( ${#_ld_tokens[@]} > 0 )) || return 1
    for _ld_tok in "${_ld_tokens[@]}"; do
        if [[ "$_ld_tok" == rootflags=* ]]; then
            _ld_flags="${_ld_tok#rootflags=}"
            _ld_flags="${_ld_flags%\"}"
            _ld_flags="${_ld_flags#\"}"
            _ld_parts=()
            IFS=',' read -r -a _ld_parts <<< "$_ld_flags"
            if (( ${#_ld_parts[@]} > 0 )); then
                for _ld_part in "${_ld_parts[@]}"; do
                    if [[ "$_ld_part" == subvol=* ]]; then
                        _ld_sv="${_ld_part#subvol=}"
                        _ld_sv="${_ld_sv#/}"
                        _ld_sv="${_ld_sv%/}"
                        [[ -n "$_ld_sv" ]] && _ld_found="$_ld_sv"
                    fi
                done
            fi
        fi
    done
    if [[ -n "$_ld_found" ]]; then
        printf '%s' "$_ld_found"
        return 0
    fi
    return 1
}

_ld_cmdline_indicates_luks() {
    local _ld_cmd="${1:-}"
    _ld_cmd="${_ld_cmd,,}"
    if [[ "$_ld_cmd" == *"cryptdevice="* || "$_ld_cmd" == *"rd.luks.uuid="* || "$_ld_cmd" == *"luks.uuid="* || "$_ld_cmd" == *"root=/dev/mapper/luks"* || "$_ld_cmd" == *"root=/dev/mapper/crypt"* ]]; then
        return 0
    fi
    return 1
}

linux_get_uki_metadata_into() {
    local _ld_partuuid="${1:-}"
    local _ld_loader="${2:-}"
    local -n _ld_out="$3"
    local _ld_norm_loader=""
    local _ld_cache_key=""
    local _ld_resolved=""
    local _ld_tmp=""
    local _ld_details=""

    _ld_out=""
    if ! _ld_normalize_relpath_into "$_ld_loader" _ld_norm_loader; then
        _ld_norm_loader="$_ld_loader"
    fi
    _ld_cache_key="${_ld_partuuid,,}|${_ld_norm_loader,,}"

    if [[ -n "${UKI_META_CACHE[$_ld_cache_key]+x}" ]]; then
        _ld_out="${UKI_META_CACHE[$_ld_cache_key]}"
        [[ -n "$_ld_out" ]] && return 0
        return 1
    fi

    if declare -F resolve_esp_file >/dev/null 2>&1; then
        _ld_resolved="$(resolve_esp_file "$_ld_partuuid" "$_ld_norm_loader" 2>/dev/null || true)"
    fi

    if [[ -n "$_ld_resolved" && -r "$_ld_resolved" && -s "$_ld_resolved" ]]; then
        if declare -F extract_pe_details >/dev/null 2>&1; then
            _ld_details="$(extract_pe_details "$_ld_resolved" 2>/dev/null || true)"
        else
            _ld_details="$(_ld_extract_uki_pe_python "$_ld_resolved" 2>/dev/null || true)"
        fi
    elif [[ -n "$_ld_partuuid" ]] && declare -F copy_entry_file >/dev/null 2>&1; then
        _ld_tmp="$(mktemp 2>/dev/null || true)"
        if [[ -n "$_ld_tmp" ]]; then
            if copy_entry_file "$_ld_partuuid" "$_ld_norm_loader" "$_ld_tmp" 2>/dev/null; then
                if declare -F extract_pe_details >/dev/null 2>&1; then
                    _ld_details="$(extract_pe_details "$_ld_tmp" 2>/dev/null || true)"
                else
                    _ld_details="$(_ld_extract_uki_pe_python "$_ld_tmp" 2>/dev/null || true)"
                fi
            fi
            rm -f -- "$_ld_tmp" 2>/dev/null || true
        fi
    fi

    UKI_META_CACHE["$_ld_cache_key"]="$_ld_details"
    _ld_out="$_ld_details"
    [[ -n "$_ld_details" ]] && return 0
    return 1
}

get_uki_metadata() {
    local _ld_res=""
    if linux_get_uki_metadata_into "${1:-}" "${2:-}" _ld_res; then
        printf '%s' "$_ld_res"
        return 0
    fi
    return 1
}

_ld_extract_uki_pe_python() {
    local _ld_file="$1"
    local _ld_py="${PYTHON_BIN:-}"
    if [[ -z "$_ld_py" ]]; then
        _ld_py="$(command -v python3 2>/dev/null || true)"
    fi
    [[ -n "$_ld_py" && -x "$_ld_py" && -s "$_ld_file" ]] || return 1
    "$_ld_py" -B - "$_ld_file" << 'PYEOF' 2>/dev/null
import os
import struct
import sys

path = sys.argv[1]
with open(path, "rb") as fh:
    size = os.fstat(fh.fileno()).st_size
    if size < 64:
        sys.exit(1)
    hdr = fh.read(4096)
    if len(hdr) < 64 or hdr[:2] != b"MZ":
        sys.exit(1)
    pe_off = struct.unpack_from("<I", hdr, 0x3C)[0]
    if pe_off + 24 > size:
        sys.exit(1)
    fh.seek(pe_off)
    pe_hdr = fh.read(24)
    if len(pe_hdr) < 24 or pe_hdr[:4] != b"PE\x00\x00":
        sys.exit(1)
    num_sec = struct.unpack_from("<H", pe_hdr, 6)[0]
    opt_size = struct.unpack_from("<H", pe_hdr, 20)[0]
    sec_off = pe_off + 24 + opt_size
    if num_sec <= 0 or num_sec > 96 or sec_off + num_sec * 40 > size:
        sys.exit(1)
    fh.seek(sec_off)
    sec_tbl = fh.read(num_sec * 40)

    osrel_blob = b""
    cmdline_blob = b""
    uname_blob = b""
    for i in range(num_sec):
        off = i * 40
        name = sec_tbl[off:off + 8].rstrip(b"\x00").decode("latin1", errors="ignore")
        raw_size, raw_ptr = struct.unpack_from("<II", sec_tbl, off + 16)
        if raw_ptr == 0 or raw_size == 0 or raw_ptr + raw_size > size:
            continue
        if name in (".osrel", ".cmdline", ".uname"):
            fh.seek(raw_ptr)
            chunk = fh.read(min(raw_size, 65536))
            if name == ".osrel":
                osrel_blob = chunk
            elif name == ".cmdline":
                cmdline_blob = chunk
            elif name == ".uname":
                uname_blob = chunk

    os_id = ""
    os_pretty = ""
    os_ver_id = ""
    if osrel_blob:
        for line in osrel_blob.decode("utf-8", errors="ignore").splitlines():
            line = line.strip()
            if line.startswith("ID="):
                os_id = line[3:].strip().strip('"').strip("'").lower()
            elif line.startswith("PRETTY_NAME="):
                os_pretty = line[12:].strip().strip('"').strip("'")
            elif line.startswith("VERSION_ID="):
                os_ver_id = line[11:].strip().strip('"').strip("'")

    cmd_txt = cmdline_blob.rstrip(b"\x00").decode("utf-8", errors="ignore").replace("\n", " ").strip() if cmdline_blob else ""
    uname_txt = uname_blob.rstrip(b"\x00").decode("utf-8", errors="ignore").strip() if uname_blob else ""

    fh.seek(0)
    low_data = fh.read(min(size, 1048576)).lower()
    loader_sig = ""
    if b"systemd-boot" in low_data:
        loader_sig = "systemd-boot"
    elif b"grub" in low_data and (b"grub_prefix" in low_data or b"gnu grub" in low_data or b"grub.cfg" in low_data):
        loader_sig = "grub"
    elif b"refind" in low_data:
        loader_sig = "refind"
    elif b"limine" in low_data:
        loader_sig = "limine"
    elif b"opencore" in low_data:
        loader_sig = "opencore"
    elif b"clover" in low_data:
        loader_sig = "clover"

    print("VERSION=")
    print("PRODUCT_NAME=")
    print("FILE_DESC=")
    print(f"OS_ID={os_id}")
    print(f"OS_PRETTY={os_pretty}")
    print(f"OS_VER_ID={os_ver_id}")
    print(f"CMDLINE={cmd_txt}")
    print(f"UNAME={uname_txt}")
    print(f"LOADER_SIG={loader_sig}")
PYEOF
}

_ld_extract_kernel_ver_python() {
    local _ld_file="$1"
    local _ld_py="${PYTHON_BIN:-}"
    if [[ -z "$_ld_py" ]]; then
        _ld_py="$(command -v python3 2>/dev/null || true)"
    fi
    [[ -n "$_ld_py" && -x "$_ld_py" && -s "$_ld_file" ]] || return 1
    "$_ld_py" -B - "$_ld_file" << 'PYEOF' 2>/dev/null
import os
import re
import struct
import sys
import zlib

try:
    import lzma
except ImportError:
    lzma = None

path = sys.argv[1]
ver_re = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+[^\s\x00]*")
banner_re = re.compile(rb"Linux version ([0-9]+\.[0-9]+\.[0-9]+[^\s\x00]*)")

def clean_token(raw):
    text = raw.split(b"\x00", 1)[0].decode("utf-8", errors="ignore").strip()
    if not text:
        return ""
    tok = text.split()[0]
    m = ver_re.match(tok)
    return m.group(0) if m else ""

def check_x86_setup(fh, base_off, limit_end):
    if base_off + 528 > limit_end:
        return ""
    fh.seek(base_off + 514)
    if fh.read(4) != b"HdrS":
        return ""
    fh.seek(base_off + 526)
    raw_off = fh.read(2)
    if len(raw_off) < 2:
        return ""
    ver_off = struct.unpack("<H", raw_off)[0]
    target = base_off + ver_off + 512
    if ver_off > 0 and ver_off < 65536 and target < limit_end:
        fh.seek(target)
        return clean_token(fh.read(128))
    return ""

def scan_blob(buf):
    if not buf:
        return ""
    if len(buf) >= 2 and buf[:2] == b"\x1f\x8b":
        try:
            d = zlib.decompressobj(16 + zlib.MAX_WBITS)
            decomp = d.decompress(buf, 2097152)
            m = banner_re.search(decomp)
            if m:
                return m.group(1).decode("utf-8", errors="ignore")
        except Exception:
            pass
    if lzma is not None and len(buf) >= 6 and buf[:6] == b"\xfd7zXZ\x00":
        try:
            d = lzma.LZMADecompressor()
            decomp = d.decompress(buf, max_length=2097152)
            m = banner_re.search(decomp)
            if m:
                return m.group(1).decode("utf-8", errors="ignore")
        except Exception:
            pass
    m = banner_re.search(buf)
    if m:
        return m.group(1).decode("utf-8", errors="ignore")
    return ""

with open(path, "rb") as fh:
    size = os.fstat(fh.fileno()).st_size
    if size < 64:
        sys.exit(1)
    hdr = fh.read(min(size, 4096))
    if len(hdr) >= 64 and hdr[:2] == b"MZ":
        pe_off = struct.unpack_from("<I", hdr, 0x3C)[0]
        if 64 <= pe_off and pe_off + 24 <= size:
            fh.seek(pe_off)
            pe_hdr = fh.read(24)
            if len(pe_hdr) == 24 and pe_hdr[:4] == b"PE\x00\x00":
                num_sec = struct.unpack_from("<H", pe_hdr, 6)[0]
                opt_size = struct.unpack_from("<H", pe_hdr, 20)[0]
                sec_off = pe_off + 24 + opt_size
                if 0 < num_sec <= 96 and sec_off + num_sec * 40 <= size:
                    fh.seek(sec_off)
                    sec_tbl = fh.read(num_sec * 40)
                    linux_sec = None
                    for i in range(num_sec):
                        off = i * 40
                        name = sec_tbl[off:off + 8].rstrip(b"\x00").decode("latin1", errors="ignore")
                        raw_size, raw_ptr = struct.unpack_from("<II", sec_tbl, off + 16)
                        if raw_ptr == 0 or raw_size == 0 or raw_ptr + raw_size > size:
                            continue
                        if name == ".uname":
                            fh.seek(raw_ptr)
                            ver = clean_token(fh.read(min(raw_size, 512)))
                            if ver:
                                print(ver)
                                sys.exit(0)
                        elif name == ".linux":
                            linux_sec = (raw_ptr, raw_size)
                    if linux_sec is not None:
                        lptr, lsize = linux_sec
                        ver = check_x86_setup(fh, lptr, min(size, lptr + lsize))
                        if ver:
                            print(ver)
                            sys.exit(0)
                        fh.seek(lptr)
                        ver = scan_blob(fh.read(min(lsize, 2097152)))
                        if ver:
                            print(ver)
                            sys.exit(0)

    ver = check_x86_setup(fh, 0, size)
    if ver:
        print(ver)
        sys.exit(0)

    fh.seek(0)
    ver = scan_blob(fh.read(min(size, 2097152)))
    if ver:
        print(ver)
        sys.exit(0)

sys.exit(1)
PYEOF
}

_ld_extract_kernel_ver_shell() {
    local _ld_file="$1"
    local _ld_size=""
    local _ld_magic=""
    local _ld_offset=""
    local _ld_ver=""

    [[ -s "$_ld_file" ]] || return 1
    _ld_size="$(wc -c < "$_ld_file" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ "$_ld_size" =~ ^[0-9]+$ && "$_ld_size" -ge 1024 ]] || return 1

    _ld_magic="$(od -An -tx1 -j 514 -N 4 -- "$_ld_file" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$_ld_magic" == "48647253" ]]; then
        _ld_offset="$(od -An -tu2 -j 526 -N 2 -- "$_ld_file" 2>/dev/null | tr -d '[:space:]' || true)"
        if [[ "$_ld_offset" =~ ^[0-9]+$ && "$_ld_offset" -gt 0 && "$_ld_offset" -lt 65536 && $((_ld_offset + 512)) -lt "$_ld_size" ]]; then
            _ld_ver="$(dd if="$_ld_file" bs=1 skip=$((_ld_offset + 512)) count=96 2>/dev/null | tr -d '\000' | awk '{print $1}' || true)"
            if [[ "$_ld_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
                printf '%s' "$_ld_ver"
                return 0
            fi
        fi
    fi

    _ld_ver="$({ head -c 2097152 -- "$_ld_file" 2>/dev/null || true; } | tr -d '\000' | grep -aoE 'Linux version [0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*' | head -n 1 | awk '{print $3}' || true)"
    if [[ "$_ld_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
        printf '%s' "$_ld_ver"
        return 0
    fi
    return 1
}

version_from_kernel_name() {
    local _ld_name="${1:-}"
    _ld_name="${_ld_name##*/}"
    local _ld_lower="${_ld_name,,}"
    case "$_ld_lower" in
        *.efi) _ld_name="${_ld_name%.[Ee][Ff][Ii]}" ;;
        *.uki) _ld_name="${_ld_name%.[Uu][Kk][Ii]}" ;;
        *.img) _ld_name="${_ld_name%.[Ii][Mm][Gg]}" ;;
        *.bin) _ld_name="${_ld_name%.[Bb][Ii][Nn]}" ;;
        *.gz)  _ld_name="${_ld_name%.[Gg][Zz]}" ;;
        *.zst) _ld_name="${_ld_name%.[Zz][Ss][Tt]}" ;;
    esac
    if [[ "$_ld_name" =~ ([0-9]+\.[0-9]+\.[0-9]+([-._][[:alnum:]_.+-]+)?) ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
        return 0
    fi
    return 1
}

linux_get_kernel_version_into() {
    local _ld_file="${1:-}"
    local _ld_pre_uname="${2:-}"
    local -n _ld_out="$3"
    local _ld_cache_key=""
    local _ld_stat=""
    local _ld_ver=""

    _ld_out=""
    if [[ "$_ld_pre_uname" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
        _ld_out="$_ld_pre_uname"
        return 0
    fi
    [[ -n "$_ld_file" && -s "$_ld_file" && -r "$_ld_file" ]] || return 1

    _ld_stat="$(stat -c '%s:%Y' -- "$_ld_file" 2>/dev/null || printf '0:0')"
    _ld_cache_key="${_ld_file}|${_ld_stat}"
    if [[ -n "${LINUX_KERNEL_VER_CACHE[$_ld_cache_key]+x}" ]]; then
        _ld_out="${LINUX_KERNEL_VER_CACHE[$_ld_cache_key]}"
        [[ -n "$_ld_out" ]] && return 0
        return 1
    fi

    if declare -F binary_helper_kernel_version >/dev/null 2>&1; then
        _ld_ver="$(binary_helper_kernel_version "$_ld_file" 2>/dev/null || true)"
    fi
    if [[ -z "$_ld_ver" ]]; then
        _ld_ver="$(_ld_extract_kernel_ver_python "$_ld_file" 2>/dev/null || true)"
    fi
    if [[ -z "$_ld_ver" ]]; then
        _ld_ver="$(_ld_extract_kernel_ver_shell "$_ld_file" 2>/dev/null || true)"
    fi
    if [[ -z "$_ld_ver" ]]; then
        _ld_ver="$(version_from_kernel_name "$_ld_file" 2>/dev/null || true)"
    fi

    LINUX_KERNEL_VER_CACHE["$_ld_cache_key"]="$_ld_ver"
    _ld_out="$_ld_ver"
    [[ -n "$_ld_ver" ]] && return 0
    return 1
}

get_kernel_image_version() {
    local _ld_res=""
    if linux_get_kernel_version_into "${1:-}" "${2:-}" _ld_res; then
        printf '%s' "$_ld_res"
        return 0
    fi
    return 1
}

detect_linux_flavor() {
    local _ld_haystack="${1:-} ${2:-} ${3:-} ${4:-}"
    _ld_haystack="${_ld_haystack,,}"
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])(fallback|initramfs-fallback)([^a-z0-9]|$) ]]; then
        printf 'fallback'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])emergency([^a-z0-9]|$) ]]; then
        printf 'emergency'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])rescue([^a-z0-9]|$) ]]; then
        printf 'rescue'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])recovery([^a-z0-9]|$) ]]; then
        printf 'recovery'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[[:space:]])single($|[[:space:]]) || "$_ld_haystack" == *"systemd.unit=rescue"* ]]; then
        printf 'single'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])(live|archiso|casper)([^a-z0-9]|$) ]]; then
        printf 'live'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])cachyos([^a-z0-9]|$) ]]; then
        printf 'cachyos'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])xanmod([^a-z0-9]|$) ]]; then
        printf 'xanmod'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])(liquorix|lqx)([^a-z0-9]|$) ]]; then
        printf 'liquorix'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])zen([^a-z0-9]|$) ]]; then
        printf 'zen'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])hardened([^a-z0-9]|$) ]]; then
        printf 'hardened'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])(rt-lts|realtime)([^a-z0-9]|$) || "$_ld_haystack" =~ -rt([^a-z0-9]|$) ]]; then
        printf 'rt'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])bore([^a-z0-9]|$) ]]; then
        printf 'bore'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])tkg([^a-z0-9]|$) ]]; then
        printf 'tkg'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])lts([^a-z0-9]|$) ]]; then
        printf 'lts'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])mainline([^a-z0-9]|$) ]]; then
        printf 'mainline'
        return 0
    fi
    if [[ "$_ld_haystack" =~ (^|[^a-z0-9])debug([^a-z0-9]|$) ]]; then
        printf 'debug'
        return 0
    fi
    printf 'standard'
    return 0
}

normalize_linux_distro() {
    local _ld_raw="${1:-}"
    local _ld_hint="${2:-}"
    _ld_raw="${_ld_raw,,}"
    _ld_hint="${_ld_hint,,}"
    local _ld_combined="${_ld_raw} ${_ld_hint}"

    case "$_ld_raw" in
        cachyos) printf 'cachyos'; return 0 ;;
        endeavouros) printf 'endeavouros'; return 0 ;;
        manjaro|manjaro-arm) printf 'manjaro'; return 0 ;;
        garuda) printf 'garuda'; return 0 ;;
        artix) printf 'artix'; return 0 ;;
        steamos) printf 'steamos'; return 0 ;;
        arch|archlinux) printf 'arch'; return 0 ;;
        pop|popos|pop_os) printf 'pop'; return 0 ;;
        linuxmint|mint) printf 'linuxmint'; return 0 ;;
        elementary) printf 'elementary'; return 0 ;;
        zorin) printf 'zorin'; return 0 ;;
        kubuntu|xubuntu|lubuntu|ubuntustudio|ubuntu-mate|ubuntu) printf 'ubuntu'; return 0 ;;
        kali) printf 'kali'; return 0 ;;
        mx) printf 'mx'; return 0 ;;
        parrot) printf 'parrot'; return 0 ;;
        proxmox|pve) printf 'proxmox'; return 0 ;;
        raspbian) printf 'raspbian'; return 0 ;;
        debian) printf 'debian'; return 0 ;;
        nobara) printf 'nobara'; return 0 ;;
        bazzite) printf 'bazzite'; return 0 ;;
        silverblue|kinoite|fedora) printf 'fedora'; return 0 ;;
        rocky) printf 'rocky'; return 0 ;;
        almalinux|alma) printf 'almalinux'; return 0 ;;
        centos) printf 'centos'; return 0 ;;
        rhel|redhat) printf 'rhel'; return 0 ;;
        ol|oracle) printf 'ol'; return 0 ;;
        opensuse-tumbleweed|tumbleweed) printf 'opensuse-tumbleweed'; return 0 ;;
        opensuse-leap|leap) printf 'opensuse-leap'; return 0 ;;
        opensuse-microos|microos) printf 'opensuse-microos'; return 0 ;;
        opensuse|suse|sles|sled) printf 'opensuse'; return 0 ;;
        nixos) printf 'nixos'; return 0 ;;
        gentoo) printf 'gentoo'; return 0 ;;
        alpine) printf 'alpine'; return 0 ;;
        void) printf 'void'; return 0 ;;
        slackware) printf 'slackware'; return 0 ;;
        solus) printf 'solus'; return 0 ;;
        clear-linux-os|clearlinux) printf 'clear-linux-os'; return 0 ;;
        chimera) printf 'chimera'; return 0 ;;
        guix) printf 'guix'; return 0 ;;
    esac

    case "$_ld_combined" in
        *cachyos*) printf 'cachyos' ;;
        *endeavouros*) printf 'endeavouros' ;;
        *manjaro*) printf 'manjaro' ;;
        *garuda*) printf 'garuda' ;;
        *artix*) printf 'artix' ;;
        *steamos*) printf 'steamos' ;;
        *bazzite*) printf 'bazzite' ;;
        *nobara*) printf 'nobara' ;;
        *pop_os*|*pop!_os*|*/efi/pop*|*pop-os*) printf 'pop' ;;
        *linuxmint*|*linux\ mint*|*/efi/mint*) printf 'linuxmint' ;;
        *elementary*) printf 'elementary' ;;
        *zorin*) printf 'zorin' ;;
        *kali*) printf 'kali' ;;
        *parrot*) printf 'parrot' ;;
        *proxmox*|*-pve*) printf 'proxmox' ;;
        *mx\ linux*|*mxlinux*) printf 'mx' ;;
        *ubuntu*|*kubuntu*|*xubuntu*|*lubuntu*) printf 'ubuntu' ;;
        *debian*) printf 'debian' ;;
        *fedora*|*.fc[0-9]*) printf 'fedora' ;;
        *rocky*) printf 'rocky' ;;
        *almalinux*|*alma*) printf 'almalinux' ;;
        *centos*) printf 'centos' ;;
        *redhat*|*rhel*|*.el[0-9]*) printf 'rhel' ;;
        *tumbleweed*) printf 'opensuse-tumbleweed' ;;
        *opensuse*leap*) printf 'opensuse-leap' ;;
        *opensuse*|*suse*) printf 'opensuse' ;;
        *nixos*|*/nixos/*) printf 'nixos' ;;
        *gentoo*) printf 'gentoo' ;;
        *alpine*) printf 'alpine' ;;
        *void*) printf 'void' ;;
        *slackware*) printf 'slackware' ;;
        *solus*) printf 'solus' ;;
        *clearlinux*|*clear-linux*) printf 'clear-linux-os' ;;
        *chimera*) printf 'chimera' ;;
        *guix*) printf 'guix' ;;
        *arch*|*-arch[0-9]*) printf 'arch' ;;
        *) printf 'linux' ;;
    esac
}

format_linux_distro_name() {
    local _ld_distro="${1:-}"
    _ld_distro="${_ld_distro,,}"
    case "$_ld_distro" in
        cachyos) printf 'CachyOS' ;;
        endeavouros) printf 'EndeavourOS' ;;
        manjaro) printf 'Manjaro Linux' ;;
        garuda) printf 'Garuda Linux' ;;
        artix) printf 'Artix Linux' ;;
        steamos) printf 'SteamOS' ;;
        arch) printf 'Arch Linux' ;;
        pop) printf 'Pop!_OS' ;;
        linuxmint) printf 'Linux Mint' ;;
        elementary) printf 'elementary OS' ;;
        zorin) printf 'Zorin OS' ;;
        ubuntu) printf 'Ubuntu' ;;
        kali) printf 'Kali Linux' ;;
        mx) printf 'MX Linux' ;;
        parrot) printf 'Parrot OS' ;;
        proxmox) printf 'Proxmox VE' ;;
        raspbian) printf 'Raspbian' ;;
        debian) printf 'Debian GNU/Linux' ;;
        nobara) printf 'Nobara Linux' ;;
        bazzite) printf 'Bazzite' ;;
        fedora) printf 'Fedora Linux' ;;
        rocky) printf 'Rocky Linux' ;;
        almalinux) printf 'AlmaLinux' ;;
        centos) printf 'CentOS' ;;
        rhel) printf 'Red Hat Enterprise Linux' ;;
        ol) printf 'Oracle Linux' ;;
        opensuse-tumbleweed) printf 'openSUSE Tumbleweed' ;;
        opensuse-leap) printf 'openSUSE Leap' ;;
        opensuse-microos) printf 'openSUSE MicroOS' ;;
        opensuse) printf 'openSUSE' ;;
        nixos) printf 'NixOS' ;;
        gentoo) printf 'Gentoo Linux' ;;
        alpine) printf 'Alpine Linux' ;;
        void) printf 'Void Linux' ;;
        slackware) printf 'Slackware Linux' ;;
        solus) printf 'Solus' ;;
        clear-linux-os) printf 'Clear Linux OS' ;;
        chimera) printf 'Chimera Linux' ;;
        guix) printf 'Guix System' ;;
        *) printf 'Linux' ;;
    esac
}

probe_linux_root_os_into() {
    local _ld_root_spec="${1:-}"
    local _ld_subvol="${2:-}"
    local -n _ld_out="$3"
    local _ld_dev=""
    local _ld_real_dev=""
    local _ld_cache_key=""
    local _ld_fstype=""
    local _ld_plabel=""
    local _ld_mnt=""
    local _ld_is_tmp=0
    local _ld_parsed=""
    local _ld_norm_sv="${_ld_subvol#/}"
    _ld_norm_sv="${_ld_norm_sv%/}"

    _ld_out=""
    [[ -n "$_ld_root_spec" ]] || return 1

    if [[ "${_ld_root_spec^^}" == ZFS=* ]]; then
        printf -v _ld_out 'ROOT_DEV=%s\nROOT_FS=zfs\nROOT_ENCRYPTED=0\nROOT_LABEL=\n' "$_ld_root_spec"
        return 0
    fi

    if ! _ld_resolve_device_into "$_ld_root_spec" _ld_dev; then
        return 1
    fi
    _ld_real_dev="$(readlink -f -- "$_ld_dev" 2>/dev/null || printf '%s' "$_ld_dev")"
    _ld_cache_key="${_ld_real_dev}|${_ld_norm_sv}"

    if [[ -n "${ROOT_OS_CACHE[$_ld_cache_key]+x}" ]]; then
        _ld_out="${ROOT_OS_CACHE[$_ld_cache_key]}"
        [[ -n "$_ld_out" ]] && return 0
        return 1
    fi

    _ld_get_fstype_into "$_ld_real_dev" _ld_fstype
    _ld_get_partlabel_into "$_ld_real_dev" _ld_plabel

    if [[ "$_ld_fstype" == "crypto_luks" || "$_ld_fstype" == "bitlocker" ]]; then
        printf -v _ld_out 'ROOT_DEV=%s\nROOT_FS=%s\nROOT_ENCRYPTED=1\nROOT_LABEL=%s\n' \
            "$_ld_real_dev" "$_ld_fstype" "$_ld_plabel"
        ROOT_OS_CACHE["$_ld_cache_key"]="$_ld_out"
        return 0
    fi

    if [[ "$_ld_fstype" == "ext2" || "$_ld_fstype" == "ext3" || "$_ld_fstype" == "ext4" ]]; then
        _ld_read_os_release_debugfs_into "$_ld_real_dev" _ld_parsed || true
    fi

    if [[ -z "$_ld_parsed" ]]; then
        if _ld_mount_linux_ro_into "$_ld_real_dev" "$_ld_fstype" "$_ld_norm_sv" _ld_mnt _ld_is_tmp; then
            _ld_read_os_release_from_dir_into "$_ld_mnt" "$_ld_norm_sv" _ld_parsed || true
            if (( _ld_is_tmp == 1 )); then
                _ld_unmount_linux_ro "$_ld_mnt"
            fi
        fi
    fi

    printf -v _ld_out '%sROOT_DEV=%s\nROOT_FS=%s\nROOT_ENCRYPTED=0\nROOT_LABEL=%s\n' \
        "$_ld_parsed" "$_ld_real_dev" "$_ld_fstype" "$_ld_plabel"
    ROOT_OS_CACHE["$_ld_cache_key"]="$_ld_out"
    return 0
}

probe_linux_root_os() {
    local _ld_res=""
    if probe_linux_root_os_into "${1:-}" "${2:-}" _ld_res; then
        printf '%s' "$_ld_res"
        return 0
    fi
    return 1
}

is_linux_boot_entry() {
    local _ld_label="${1:-}"
    local _ld_loader="${2:-}"
    local _ld_partuuid="${3:-}"
    local _ld_options="${4:-}"
    _ld_label="${_ld_label,,}"
    _ld_loader="${_ld_loader,,}"
    _ld_options="${_ld_options,,}"
    local _ld_uki=""
    local _ld_os_id=""
    local _ld_uname=""
    local _ld_sig=""

    _ld_loader="${_ld_loader//\\//}"

    case "$_ld_loader" in
        */microsoft/boot/*|*bootmgfw.efi|*bootmgr*|*/apple/*|*/core_services/*|*/coreservices/boot.efi|*opencore*|*clover*|*freebsd*|*openbsd*|*netbsd*|*dragonfly*|*solaris*|*illumos*|*memtest*|*shell*.efi|*fwupd*.efi)
            return 1
            ;;
    esac

    case "$_ld_label" in
        *windows*|*macos*|*"mac os"*|*freebsd*|*openbsd*|*netbsd*|*dragonfly*|*solaris*|*illumos*|*"uefi firmware"*|*"efi shell"*|*memtest*)
            return 1
            ;;
    esac

    if [[ -n "$_ld_loader" && "$_ld_loader" == *.efi ]]; then
        if linux_get_uki_metadata_into "$_ld_partuuid" "$_ld_loader" _ld_uki; then
            _ld_kv_get_into "$_ld_uki" "OS_ID" _ld_os_id || true
            _ld_kv_get_into "$_ld_uki" "UNAME" _ld_uname || true
            _ld_kv_get_into "$_ld_uki" "LOADER_SIG" _ld_sig || true
            if [[ -n "$_ld_os_id" || -n "$_ld_uname" ]]; then
                return 0
            fi
            if [[ "$_ld_sig" == "opencore" || "$_ld_sig" == "clover" ]]; then
                return 1
            fi
        fi
    fi

    if [[ "$_ld_loader" == *vmlinuz* || "$_ld_loader" == *vmlinux* || "$_ld_loader" == *bzimage* || "$_ld_loader" == */efi/linux/* || "$_ld_loader" == *.uki ]]; then
        return 0
    fi

    if [[ "$_ld_options" == *"root="* || "$_ld_options" == *"initrd="* || "$_ld_options" == *"rd.luks."* || "$_ld_options" == *"cryptdevice="* ]]; then
        return 0
    fi

    case "${_ld_loader} ${_ld_label}" in
        *linux*|*arch*|*cachyos*|*endeavouros*|*manjaro*|*garuda*|*ubuntu*|*debian*|*fedora*|*nobara*|*bazzite*|*opensuse*|*suse*|*nixos*|*gentoo*|*alpine*|*void*|*kali*|*mint*|*pop*|*zorin*|*elementary*|*rocky*|*alma*|*rhel*|*centos*|*slackware*|*solus*|*steamos*|*proxmox*)
            return 0
            ;;
    esac

    return 1
}

detect_linux_target_into() {
    local _ld_label="${1:-}"
    local _ld_loader="${2:-}"
    local _ld_partuuid="${3:-}"
    local _ld_options="${4:-}"
    local _ld_kernel_path="${5:-}"
    local -n _ld_out="$6"

    local _ld_uki_blob=""
    local _ld_uki_os_id=""
    local _ld_uki_pretty=""
    local _ld_uki_ver_id=""
    local _ld_uki_cmd=""
    local _ld_uki_uname=""
    local _ld_is_uki=0

    local _ld_eff_cmd="$_ld_options"
    local _ld_root_spec=""
    local _ld_subvol=""
    local _ld_root_blob=""
    local _ld_root_os_id=""
    local _ld_root_pretty=""
    local _ld_root_name=""
    local _ld_root_ver_id=""
    local _ld_root_dev=""
    local _ld_root_fs=""
    local _ld_root_enc=0
    local _ld_root_label=""

    local _ld_kernel_file=""
    local _ld_kernel_ver=""
    local _ld_distro=""
    local _ld_display_name=""
    local _ld_display_ver=""
    local _ld_flavor=""
    local _ld_extra=""
    local -a _ld_extra_parts=()

    _ld_out=""

    if [[ -n "$_ld_loader" && ( "${_ld_loader,,}" == *.efi || "${_ld_loader,,}" == *.uki ) ]]; then
        if linux_get_uki_metadata_into "$_ld_partuuid" "$_ld_loader" _ld_uki_blob; then
            _ld_kv_get_into "$_ld_uki_blob" "OS_ID" _ld_uki_os_id || true
            _ld_kv_get_into "$_ld_uki_blob" "OS_PRETTY" _ld_uki_pretty || true
            _ld_kv_get_into "$_ld_uki_blob" "OS_VER_ID" _ld_uki_ver_id || true
            _ld_kv_get_into "$_ld_uki_blob" "CMDLINE" _ld_uki_cmd || true
            _ld_kv_get_into "$_ld_uki_blob" "UNAME" _ld_uki_uname || true
            if [[ -n "$_ld_uki_os_id" || -n "$_ld_uki_uname" || -n "$_ld_uki_cmd" ]]; then
                _ld_is_uki=1
            fi
        fi
    fi

    if [[ -z "$_ld_eff_cmd" && -n "$_ld_uki_cmd" ]]; then
        _ld_eff_cmd="$_ld_uki_cmd"
    elif [[ -n "$_ld_uki_cmd" && "$_ld_eff_cmd" != *"root="* ]]; then
        _ld_eff_cmd="${_ld_eff_cmd} ${_ld_uki_cmd}"
    fi

    _ld_root_spec="$(parse_linux_cmdline_root "$_ld_eff_cmd" 2>/dev/null || true)"
    _ld_subvol="$(parse_linux_cmdline_subvol "$_ld_eff_cmd" 2>/dev/null || true)"

    if [[ -n "$_ld_root_spec" ]]; then
        if probe_linux_root_os_into "$_ld_root_spec" "$_ld_subvol" _ld_root_blob; then
            _ld_kv_get_into "$_ld_root_blob" "OS_ID" _ld_root_os_id || true
            _ld_kv_get_into "$_ld_root_blob" "OS_PRETTY" _ld_root_pretty || true
            _ld_kv_get_into "$_ld_root_blob" "OS_NAME" _ld_root_name || true
            _ld_kv_get_into "$_ld_root_blob" "OS_VER_ID" _ld_root_ver_id || true
            _ld_kv_get_into "$_ld_root_blob" "ROOT_DEV" _ld_root_dev || true
            _ld_kv_get_into "$_ld_root_blob" "ROOT_FS" _ld_root_fs || true
            _ld_kv_get_into "$_ld_root_blob" "ROOT_ENCRYPTED" _ld_root_enc || true
            _ld_kv_get_into "$_ld_root_blob" "ROOT_LABEL" _ld_root_label || true
        else
            _ld_root_dev="$_ld_root_spec"
        fi
    fi

    if (( _ld_root_enc == 0 )) && _ld_cmdline_indicates_luks "$_ld_eff_cmd"; then
        _ld_root_enc=1
        if [[ -z "$_ld_root_fs" ]]; then
            _ld_root_fs="crypto_luks"
        fi
    fi

    if [[ -n "$_ld_kernel_path" && -r "$_ld_kernel_path" && -s "$_ld_kernel_path" ]]; then
        _ld_kernel_file="$_ld_kernel_path"
    elif [[ -n "$_ld_loader" ]] && declare -F resolve_esp_file >/dev/null 2>&1; then
        _ld_kernel_file="$(resolve_esp_file "$_ld_partuuid" "$_ld_loader" 2>/dev/null || true)"
    fi

    if [[ -n "$_ld_uki_uname" || -n "$_ld_kernel_file" ]]; then
        linux_get_kernel_version_into "$_ld_kernel_file" "$_ld_uki_uname" _ld_kernel_ver || true
    fi
    if [[ -z "$_ld_kernel_ver" && -n "$_ld_kernel_path" ]]; then
        _ld_kernel_ver="$(version_from_kernel_name "$_ld_kernel_path" 2>/dev/null || true)"
    fi
    if [[ -z "$_ld_kernel_ver" && -n "$_ld_loader" ]]; then
        _ld_kernel_ver="$(version_from_kernel_name "$_ld_loader" 2>/dev/null || true)"
    fi

    if [[ -n "$_ld_uki_os_id" ]]; then
        _ld_distro="$(normalize_linux_distro "$_ld_uki_os_id" "$_ld_uki_pretty $_ld_loader $_ld_label $_ld_kernel_ver")"
    elif [[ -n "$_ld_root_os_id" ]]; then
        _ld_distro="$(normalize_linux_distro "$_ld_root_os_id" "$_ld_root_pretty $_ld_loader $_ld_label $_ld_kernel_ver")"
    else
        _ld_distro="$(normalize_linux_distro "" "$_ld_loader $_ld_label $_ld_kernel_path $_ld_kernel_ver $_ld_root_label")"
    fi

    if [[ -n "$_ld_uki_pretty" ]]; then
        _ld_display_name="$_ld_uki_pretty"
    elif [[ -n "$_ld_root_pretty" ]]; then
        _ld_display_name="$_ld_root_pretty"
    elif [[ -n "$_ld_root_name" ]]; then
        _ld_display_name="$_ld_root_name"
    else
        _ld_display_name="$(format_linux_distro_name "$_ld_distro")"
    fi

    if [[ -n "$_ld_uki_ver_id" ]]; then
        _ld_display_ver="$_ld_uki_ver_id"
    elif [[ -n "$_ld_root_ver_id" ]]; then
        _ld_display_ver="$_ld_root_ver_id"
    elif [[ -n "$_ld_kernel_ver" ]]; then
        _ld_display_ver="$_ld_kernel_ver"
    fi

    _ld_flavor="$(detect_linux_flavor "$_ld_label" "$_ld_loader" "$_ld_kernel_path $_ld_kernel_ver" "$_ld_eff_cmd")"

    if (( _ld_is_uki == 1 )); then
        _ld_extra_parts+=("UKI")
    fi
    if (( _ld_root_enc == 1 )); then
        _ld_extra_parts+=("encrypted root")
    fi
    if [[ -n "$_ld_subvol" ]]; then
        _ld_extra_parts+=("subvol=${_ld_subvol}")
    fi
    if [[ -n "$_ld_kernel_ver" ]]; then
        _ld_extra_parts+=("kernel ${_ld_kernel_ver}")
    fi

    if (( ${#_ld_extra_parts[@]} > 0 )); then
        local _ld_i=0
        _ld_extra="${_ld_extra_parts[0]}"
        for (( _ld_i = 1; _ld_i < ${#_ld_extra_parts[@]}; _ld_i = _ld_i + 1 )); do
            _ld_extra="${_ld_extra}, ${_ld_extra_parts[$_ld_i]}"
        done
    fi

    printf -v _ld_out 'FAMILY=linux\nDISTRO=%s\nNAME=%s\nVERSION=%s\nKERNEL=%s\nFLAVOR=%s\nROOT_DEV=%s\nROOT_FS=%s\nUKI=%d\nEXTRA=%s\n' \
        "$_ld_distro" \
        "$_ld_display_name" \
        "$_ld_display_ver" \
        "$_ld_kernel_ver" \
        "$_ld_flavor" \
        "$_ld_root_dev" \
        "$_ld_root_fs" \
        "$_ld_is_uki" \
        "$_ld_extra"
    return 0
}

detect_linux_target() {
    local _ld_res=""
    if detect_linux_target_into "${1:-}" "${2:-}" "${3:-}" "${4:-}" "${5:-}" _ld_res; then
        printf '%s' "$_ld_res"
        return 0
    fi
    return 1
}
