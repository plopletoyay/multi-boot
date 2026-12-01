#!/usr/bin/env bash

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3) )); then
    printf '%s\n' "Failed: boot requires Bash 4.3 or newer." >&2
    exit 1
fi

boot_early_err() {
    printf 'Failed: %s\n' "${1:-Operation failed.}" >&2
}

boot_resolve_self_dir() {
    local src="${BASH_SOURCE[0]}"
    local resolved=""
    if command -v readlink >/dev/null 2>&1; then
        resolved="$(readlink -f -- "$src" 2>/dev/null || true)"
    fi
    if [[ -z "$resolved" ]]; then
        local dir=""
        while [[ -L "$src" ]]; do
            dir="$(CDPATH='' cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || break
            src="$(readlink -- "$src" 2>/dev/null)" || break
            [[ "$src" == /* ]] || src="${dir}/${src}"
        done
        resolved="$src"
    fi
    CDPATH='' cd -P -- "$(dirname -- "$resolved")" 2>/dev/null && pwd -P
}

boot_find_lib_dir() {
    local self_dir="$1"
    local cand=""
    for cand in \
        "${BOOT_LIB_DIR:-}" \
        "${MULTIBOOT_LIB_DIR:-}" \
        "${self_dir}/lib" \
        "/usr/local/lib/multi-boot" \
        "/usr/lib/multi-boot" \
        "$self_dir"; do
        if [[ -n "$cand" && -d "$cand" && -r "${cand}/core.sh" ]]; then
            CDPATH='' cd -P -- "$cand" 2>/dev/null && pwd -P
            return 0
        fi
    done
    return 1
}

boot_cleanup_all() {
    local rc=$?
    if declare -F unix_detect_cleanup >/dev/null 2>&1; then
        unix_detect_cleanup >/dev/null 2>&1 || true
    fi
    if declare -F cleanup_boot_temp >/dev/null 2>&1; then
        cleanup_boot_temp >/dev/null 2>&1 || true
    fi
    return "$rc"
}

boot_signal_exit() {
    local sig_code="${1:-1}"
    boot_cleanup_all || true
    exit "$sig_code"
}

boot_load_modules() {
    local lib_dir="$1"
    local mod=""
    local -a required_mods=("core.sh" "scanners.sh" "ui_render.sh" "boot_actions.sh")
    local -a optional_mods=("windows_detect.sh" "macos_detect.sh" "linux_detect.sh" "unix_detect.sh")
    for mod in "${required_mods[@]}"; do
        if [[ ! -r "${lib_dir}/${mod}" ]]; then
            boot_early_err "Required library module missing or unreadable: ${lib_dir}/${mod}"
            return 1
        fi
    done
    source "${lib_dir}/core.sh" || return 1
    for mod in "${optional_mods[@]}"; do
        if [[ -r "${lib_dir}/${mod}" ]]; then
            source "${lib_dir}/${mod}" || return 1
        fi
    done
    source "${lib_dir}/scanners.sh" || return 1
    source "${lib_dir}/ui_render.sh" || return 1
    source "${lib_dir}/boot_actions.sh" || return 1
    return 0
}

run_privileged() {
    if (( EUID == 0 )); then
        "$@"
        return $?
    fi
    if declare -F run_priv_interactive >/dev/null 2>&1; then
        run_priv_interactive "$@"
        return $?
    fi
    local sudo_cmd="${SUDO_BIN:-}"
    if [[ -z "$sudo_cmd" ]]; then
        sudo_cmd="$(command -v sudo 2>/dev/null || true)"
    fi
    if [[ -n "$sudo_cmd" && -x "$sudo_cmd" ]]; then
        "$sudo_cmd" -- "$@"
        return $?
    fi
    print_failed "Root privileges or sudo are required for this operation."
    return 1
}

boot_append_extra_kv() {
    local idx="$1"
    local key="$2"
    local val="$3"
    [[ -n "$key" && -n "$val" ]] || return 0
    if ui_extra_get_into "$idx" "$key" && [[ -n "$_UI_EXTRA_OUT" ]]; then
        return 0
    fi
    if [[ -n "${TARGET_EXTRA[$idx]:-}" ]]; then
        TARGET_EXTRA[$idx]="${TARGET_EXTRA[$idx]};${key}=${val}"
    else
        TARGET_EXTRA[$idx]="${key}=${val}"
    fi
}

boot_prepare_targets() {
    if declare -F scanners_sync_parallel_arrays >/dev/null 2>&1; then
        scanners_sync_parallel_arrays
    fi
    local count="${#TARGET_IDS[@]}"
    local i=0 be=""
    for (( i = 0; i < count; i++ )); do
        be="${TARGET_BACKENDS[$i]:-}"
        be="${be,,}"
        case "$be" in
            efi)
                TARGET_BACKENDS[$i]="uefi"
                ;;
            sdboot)
                [[ -n "${SDBOOT_MANAGER_ID:-}" ]] && boot_append_extra_kv "$i" "uefi_id" "$SDBOOT_MANAGER_ID"
                ;;
            grub)
                [[ -n "${GRUB_MANAGER_ID:-}" ]] && boot_append_extra_kv "$i" "uefi_id" "$GRUB_MANAGER_ID"
                ;;
            refind)
                [[ -n "${REFIND_MANAGER_ID:-}" ]] && boot_append_extra_kv "$i" "efi_id" "$REFIND_MANAGER_ID"
                ;;
            limine)
                [[ -n "${LIMINE_MANAGER_ID:-}" ]] && boot_append_extra_kv "$i" "efi_id" "$LIMINE_MANAGER_ID"
                ;;
        esac
    done
    if declare -F scanners_sync_parallel_arrays >/dev/null 2>&1; then
        scanners_sync_parallel_arrays
    fi
    if [[ -n "${BOOT_CURRENT_ID:-}" ]]; then
        EFI_CURRENT_ID="$BOOT_CURRENT_ID"
    fi
    if declare -F ui_reset_runtime_cache >/dev/null 2>&1; then
        ui_reset_runtime_cache
    fi
}

boot_set_mode() {
    local current="$1"
    local next_mode="$2"
    if [[ "$current" != "auto" && "$current" != "$next_mode" ]]; then
        boot_early_err "Conflicting action flags: '--${current}' and '--${next_mode}' cannot be combined."
        return 2
    fi
    return 0
}

boot_validate_max_targets() {
    local val="${1:-}"
    if [[ ! "$val" =~ ^[0-9]+$ ]]; then
        boot_early_err "Invalid --max-targets value: '${val}'."
        return 2
    fi
    local stripped="${val#"${val%%[!0]*}"}"
    if [[ -z "$stripped" || ${#stripped} -gt 4 ]]; then
        boot_early_err "--max-targets must be between 1 and 4096."
        return 2
    fi
    local num=$(( 10#$stripped ))
    if (( num < 1 || num > 4096 )); then
        boot_early_err "--max-targets must be between 1 and 4096."
        return 2
    fi
    return 0
}

boot_parse_args() {
    local -n _pa_mode="$1"
    local -n _pa_force="$2"
    local -n _pa_rescan="$3"
    local -n _pa_query="$4"
    shift 4

    _pa_mode="auto"
    _pa_force=0
    _pa_rescan=0
    _pa_query=""

    local -a pos_args=()
    local end_opts=0
    local arg="" ch="" i=0 len=0 val=""

    while (( $# > 0 )); do
        arg="$1"
        if (( end_opts == 1 )); then
            pos_args+=("$arg")
            shift
            continue
        fi
        case "$arg" in
            --)
                end_opts=1
                shift
                ;;
            -h|--help)
                boot_set_mode "$_pa_mode" "help" || return $?
                _pa_mode="help"
                shift
                ;;
            -l|--list)
                boot_set_mode "$_pa_mode" "list" || return $?
                _pa_mode="list"
                shift
                ;;
            -t|--test|--check)
                boot_set_mode "$_pa_mode" "test" || return $?
                _pa_mode="test"
                shift
                ;;
            -s|--split-windows)
                boot_set_mode "$_pa_mode" "split" || return $?
                _pa_mode="split"
                shift
                ;;
            -j|--json)
                boot_set_mode "$_pa_mode" "json" || return $?
                _pa_mode="json"
                shift
                ;;
            --complete|--completions)
                boot_set_mode "$_pa_mode" "completions" || return $?
                _pa_mode="completions"
                shift
                ;;
            -V|--version)
                boot_set_mode "$_pa_mode" "version" || return $?
                _pa_mode="version"
                shift
                ;;
            -f|--force)
                _pa_force=1
                shift
                ;;
            -n|--dry-run)
                BOOT_DRY_RUN=1
                BOOT_NO_REBOOT=1
                shift
                ;;
            -y|--yes)
                BOOT_ASSUME_YES=1
                shift
                ;;
            --no-reboot)
                BOOT_NO_REBOOT=1
                shift
                ;;
            --allow-same)
                BOOT_ALLOW_SAME_TARGET=1
                shift
                ;;
            --redact)
                BOOT_REDACT_CMDLINE=1
                shift
                ;;
            --no-color)
                NO_COLOR=1
                BOOT_COLOR=0
                shift
                ;;
            --color)
                unset NO_COLOR
                BOOT_COLOR=1
                shift
                ;;
            --rescan)
                _pa_rescan=1
                shift
                ;;
            --max-targets)
                if (( $# < 2 )); then
                    boot_early_err "Missing numeric value for --max-targets."
                    return 2
                fi
                boot_validate_max_targets "$2" || return $?
                BOOT_MAX_TARGETS="$2"
                shift 2
                ;;
            --max-targets=*)
                val="${arg#*=}"
                boot_validate_max_targets "$val" || return $?
                BOOT_MAX_TARGETS="$val"
                shift
                ;;
            --*)
                boot_early_err "Unknown option: ${arg}"
                return 2
                ;;
            -?)
                case "${arg:1:1}" in
                    h)
                        boot_set_mode "$_pa_mode" "help" || return $?
                        _pa_mode="help"
                        ;;
                    l)
                        boot_set_mode "$_pa_mode" "list" || return $?
                        _pa_mode="list"
                        ;;
                    t)
                        boot_set_mode "$_pa_mode" "test" || return $?
                        _pa_mode="test"
                        ;;
                    s)
                        boot_set_mode "$_pa_mode" "split" || return $?
                        _pa_mode="split"
                        ;;
                    j)
                        boot_set_mode "$_pa_mode" "json" || return $?
                        _pa_mode="json"
                        ;;
                    V)
                        boot_set_mode "$_pa_mode" "version" || return $?
                        _pa_mode="version"
                        ;;
                    f)
                        _pa_force=1
                        ;;
                    n)
                        BOOT_DRY_RUN=1
                        BOOT_NO_REBOOT=1
                        ;;
                    y)
                        BOOT_ASSUME_YES=1
                        ;;
                    *)
                        boot_early_err "Unknown option: ${arg}"
                        return 2
                        ;;
                esac
                shift
                ;;
            -*)
                len="${#arg}"
                for (( i = 1; i < len; i++ )); do
                    ch="${arg:i:1}"
                    case "$ch" in
                        h)
                            boot_set_mode "$_pa_mode" "help" || return $?
                            _pa_mode="help"
                            ;;
                        l)
                            boot_set_mode "$_pa_mode" "list" || return $?
                            _pa_mode="list"
                            ;;
                        t)
                            boot_set_mode "$_pa_mode" "test" || return $?
                            _pa_mode="test"
                            ;;
                        s)
                            boot_set_mode "$_pa_mode" "split" || return $?
                            _pa_mode="split"
                            ;;
                        j)
                            boot_set_mode "$_pa_mode" "json" || return $?
                            _pa_mode="json"
                            ;;
                        V)
                            boot_set_mode "$_pa_mode" "version" || return $?
                            _pa_mode="version"
                            ;;
                        f)
                            _pa_force=1
                            ;;
                        n)
                            BOOT_DRY_RUN=1
                            BOOT_NO_REBOOT=1
                            ;;
                        y)
                            BOOT_ASSUME_YES=1
                            ;;
                        *)
                            boot_early_err "Unknown option '-${ch}' in '${arg}'."
                            return 2
                            ;;
                    esac
                done
                shift
                ;;
            *)
                pos_args+=("$arg")
                shift
                ;;
        esac
    done

    if (( ${#pos_args[@]} > 0 )); then
        local IFS=' '
        _pa_query="${pos_args[*]}"
    fi

    case "$_pa_mode" in
        test)
            if [[ -z "$_pa_query" ]]; then
                boot_early_err "Missing target OS, ID, or index for -t/--test."
                return 2
            fi
            ;;
        help|list|split|json|completions|version)
            if [[ -n "$_pa_query" ]]; then
                boot_early_err "Unexpected argument '${_pa_query}' for mode '${_pa_mode}'."
                return 2
            fi
            ;;
    esac

    return 0
}

main() {
    local mode="auto"
    local force_mode=0
    local force_rescan=0
    local target_query=""
    local parse_rc=0

    boot_parse_args mode force_mode force_rescan target_query "$@" || parse_rc=$?
    if (( parse_rc != 0 )); then
        return "$parse_rc"
    fi

    local self_dir="" lib_dir=""
    self_dir="$(boot_resolve_self_dir)" || self_dir="."
    lib_dir="$(boot_find_lib_dir "$self_dir")" || {
        if [[ "$mode" == "version" ]]; then
            printf 'boot 3.0.0\n'
            return 0
        fi
        boot_early_err "Unable to locate multi-boot library directory (core.sh not found)."
        return 1
    }

    export MULTIBOOT_LIB_DIR="$lib_dir"
    if [[ -r "${lib_dir}/binary_helper.py" ]]; then
        export PY_HELPER_BIN="${lib_dir}/binary_helper.py"
        export BINARY_HELPER_PY="${lib_dir}/binary_helper.py"
        export MB_BINARY_HELPER="${lib_dir}/binary_helper.py"
    fi

    BOOT_DRY_RUN="${BOOT_DRY_RUN:-0}"
    BOOT_NO_REBOOT="${BOOT_NO_REBOOT:-0}"
    BOOT_ASSUME_YES="${BOOT_ASSUME_YES:-0}"
    BOOT_ALLOW_SAME_TARGET="${BOOT_ALLOW_SAME_TARGET:-0}"
    BOOT_REDACT_CMDLINE="${BOOT_REDACT_CMDLINE:-0}"
    SDBOOT_MANAGER_PARTUUID="${SDBOOT_MANAGER_PARTUUID:-}"
    EFI_CURRENT_ID="${EFI_CURRENT_ID:-}"
    MCOPY_BIN="${MCOPY_BIN:-}"

    if [[ "$mode" == "version" ]]; then
        local ver="3.0.0"
        if [[ -r "${lib_dir}/core.sh" ]]; then
            source "${lib_dir}/core.sh" >/dev/null 2>&1 || true
            ver="${BOOT_SCRIPT_VERSION:-3.0.0}"
        fi
        printf 'boot %s\n' "$ver"
        return 0
    fi

    if ! boot_load_modules "$lib_dir"; then
        return 1
    fi

    trap boot_cleanup_all EXIT
    trap 'boot_signal_exit 130' INT
    trap 'boot_signal_exit 143' TERM
    trap 'boot_signal_exit 129' HUP

    if declare -F init_max_targets >/dev/null 2>&1; then
        init_max_targets
    fi
    if declare -F ui_refresh_colors >/dev/null 2>&1; then
        ui_refresh_colors
    fi

    if (( force_rescan == 1 )); then
        scan_all_boot_targets --force || return 1
    else
        scan_all_boot_targets || return 1
    fi
    boot_prepare_targets

    case "$mode" in
        help)
            render_help_view
            ;;
        list)
            render_target_list
            ;;
        json)
            if declare -F render_targets_json >/dev/null 2>&1; then
                render_targets_json
            else
                scanners_emit_json
            fi
            ;;
        completions)
            render_completions
            ;;
        split)
            action_split_windows
            ;;
        test)
            action_execute_test "$target_query"
            ;;
        auto)
            if [[ -n "$target_query" ]]; then
                action_execute_boot "$target_query" "$force_mode"
            else
                action_execute_interactive "$force_mode"
            fi
            ;;
        *)
            print_failed "Unhandled execution mode: ${mode}"
            return 1
            ;;
    esac
}

main "$@"
exit $?
