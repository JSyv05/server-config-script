#!/usr/bin/env bash
#
# lib/menu.sh - interactive menu
#
# Shown when main.sh runs without -a. Every action goes through the same
# module functions as -a, so the menu adds no logic of its own.
#
# Actions are called with `||`, so set -e does not apply here: a failed
# stage prints an error and returns to the menu instead of killing it.
#
# Only defines functions; sourcing this file does nothing.

# menu_run <description> <function> [args...]
#
# Runs one action and reports how it went. The per-step y/s/q prompts come
# from run_step (helpers.sh), so there is no extra confirmation here.
menu_run() {
    local what="$1" rc=0
    shift

    NEW_USERS=()    # "created this run" means this action, not the whole session
    "$@" || rc=$?
    show_initial_passwords   # right away, not only when the menu exits

    case "$rc" in
        0) log_info  "Done: $what" ;;
        2) log_warn  "Stopped: $what" ;;
        *) log_error "Failed: $what" ;;
    esac
}

# Preview the full apply, regardless of whether -n was given.
menu_dry_run() {
    local saved="$DRY_RUN"
    DRY_RUN=true
    menu_run "preview all changes" apply_all
    DRY_RUN="$saved"
}

menu_single_stage() {
    local choice

    echo
    echo "  1) Packages"
    echo "  2) Users"
    echo "  3) Password policy"
    echo "  4) Firewall"
    echo "  b) Back"
    read -rp "Stage: " choice || { echo; return 0; }

    case "$choice" in
        1)    menu_run "install packages"          run_step "install packages"          install_packages ;;
        2)    menu_run "create users"              run_step "create users"              setup_users ;;
        3)    menu_run "apply the password policy" run_step "apply the password policy" apply_password_policy ;;
        4)    menu_run "configure the firewall"    run_step "configure the firewall"    configure_firewall ;;
        b|B|"") ;;
        *)    log_warn "Invalid choice: '$choice'" ;;
    esac
}

# Re-read both files from disk, e.g. after editing them in another terminal.
menu_validate() {
    if load_configs; then
        log_info "Config is valid: $BOOTSTRAP_CONF + $COMMANDS_CONF"
    else
        log_error "Config has errors (see above); fix the file and try again"
    fi
}

menu_load_config() {
    local path old="$BOOTSTRAP_CONF"

    read -rp "Path to bootstrap.conf [$BOOTSTRAP_CONF]: " path || { echo; return 0; }
    BOOTSTRAP_CONF="${path:-$BOOTSTRAP_CONF}"

    if load_configs; then
        log_info "Loaded $BOOTSTRAP_CONF"
        return 0
    fi

    log_error "Could not load $BOOTSTRAP_CONF, going back to $old"
    BOOTSTRAP_CONF="$old"
    load_configs || log_error "Previous config no longer loads either - fix it before applying"
}

show_menu() {
    local choice

    while true; do
        echo
        echo "=== Server config ==="
        echo "Config:   $BOOTSTRAP_CONF"
        echo "Commands: $COMMANDS_CONF"
        [[ "$DRY_RUN" == true ]] && echo "Mode:     DRY RUN (started with -n, nothing will be changed)"
        echo
        echo "  1) Apply config"
        echo "  2) Dry run (preview all changes)"
        echo "  3) Run a single stage"
        echo "  4) Validate config"
        echo "  5) Load a different config file"
        echo "  6) Exit"
        read -rp "Choose [1-6]: " choice || { echo; return 0; }   # Ctrl-D exits

        case "$choice" in
            1)      menu_run "apply the full config" apply_all ;;
            2)      menu_dry_run ;;
            3)      menu_single_stage ;;
            4)      menu_validate ;;
            5)      menu_load_config ;;
            6|q|Q)  return 0 ;;
            "")     ;;
            *)      log_warn "Invalid choice: '$choice'" ;;
        esac
    done
}
