#!/usr/bin/env bash
#
# main.sh - entry point
#
# Locates the project, loads the library modules, parses both config files,
# then either launches the interactive menu (default) or applies the
# config directly (-a / --apply). See usage() for all options.

set -euo pipefail

# ------------------------------------------------------------------
# Locate project directories (main.sh lives in bin/, so go up one level)
# ------------------------------------------------------------------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
LIB_DIR="${PROJECT_ROOT}/lib"
CONF_DIR="${PROJECT_ROOT}/conf"

BOOTSTRAP_CONF="${CONF_DIR}/bootstrap.conf"
COMMANDS_CONF="${CONF_DIR}/commands.conf"

[[ -d "$LIB_DIR" ]] || { echo "Error: lib directory not found at $LIB_DIR" >&2; exit 1; }

# ------------------------------------------------------------------
# Load library modules (shared code first)
# ------------------------------------------------------------------

for module in helpers config menu package user password firewall; do
    # shellcheck source=/dev/null
    source "${LIB_DIR}/${module}.sh" || { echo "Failed to load ${module}.sh" >&2; exit 1; }
done

# ------------------------------------------------------------------
# Globals
# ------------------------------------------------------------------

DRY_RUN=false
ASSUME_YES=false   # -y: don't ask before each step (unattended runs)
NEW_USERS=()
MODE=menu          # menu | apply  (set by parse_args)

# Generated initial passwords ("user:password"), held only until
# show_initial_passwords (user.sh) hands them to the admin.
INITIAL_PASSWORDS=()
PASSWORD_FILE="/root/initial-passwords"   # used when output isn't a terminal

# Parsed config lives here (filled by parse_ini in config.sh)
declare -A CONF    # bootstrap.conf  -> what the system should look like
declare -A CMDS    # commands.conf   -> how this distro does things

# ------------------------------------------------------------------
# Argument parsing
# ------------------------------------------------------------------

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

With no options, starts the interactive menu.

Options:
  -c, --config FILE     path to bootstrap.conf (default: $BOOTSTRAP_CONF)
  -m, --commands FILE   path to commands.conf  (default: $COMMANDS_CONF)
  -a, --apply           apply the config directly, skipping the menu
  -n, --dry-run         print commands instead of running them
  -y, --yes             don't ask before each step (for unattended runs)
  -h, --help            show this help

Before each step (packages, users, passwords, firewall) you are asked to
run it, skip it, or quit. Dry runs never ask.
EOF
}

# Print an error plus usage to stderr and exit with status 2 (bad usage).
usage_error() {
    echo "Error: $*" >&2
    echo >&2
    usage >&2
    exit 2
}

# Manual while/case loop instead of getopts so long options work too.
parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -c|--config)
                [[ $# -ge 2 ]] || usage_error "$1 needs a file argument"
                BOOTSTRAP_CONF="$2"
                shift 2 ;;
            -m|--commands)
                [[ $# -ge 2 ]] || usage_error "$1 needs a file argument"
                COMMANDS_CONF="$2"
                shift 2 ;;
            -a|--apply)   MODE=apply;   shift ;;
            -n|--dry-run) DRY_RUN=true; shift ;;
            -y|--yes)     ASSUME_YES=true; shift ;;
            -h|--help)    usage; exit 0 ;;
            -*)           usage_error "unknown option: $1" ;;
            *)            usage_error "unexpected argument: $1" ;;
        esac
    done
}

# ------------------------------------------------------------------
# Setup
# ------------------------------------------------------------------

# Root is required for anything that changes system state. A dry run changes
# nothing, so it is allowed as a normal user (handy for testing configs).
check_privileges() {
    [[ $EUID -eq 0 ]] && return 0

    if [[ "$DRY_RUN" == true ]]; then
        echo "Note: not running as root - dry run only, nothing will be changed." >&2
        return 0
    fi

    echo "Error: this script must be run as root (try: sudo $0)," >&2
    echo "       or pass -n / --dry-run to preview without changing anything." >&2
    exit 1
}

# check_config_file <path> [root_owned]
#
# Fails if the file is missing or unreadable. With root_owned=true, it must
# also be owned by root and not group/world-writable: commands.conf defines
# commands that run as root, so anyone who can edit it could run anything.
# In a dry run nothing executes, so a bad owner/mode is only a warning.
check_config_file() {
    local file="$1" root_owned="${2:-false}" owner mode msg

    if [[ ! -f "$file" || ! -r "$file" ]]; then
        log_error "Cannot read config file: $file"
        return 1
    fi
    [[ "$root_owned" == true ]] || return 0

    read -r owner mode < <(stat -L -c '%u %a' -- "$file")
    if (( owner != 0 || (8#$mode & 8#022) )); then
        msg="$file must be owned by root and not group/world-writable (owner uid $owner, mode $mode)"
        if [[ "$DRY_RUN" == true ]]; then
            log_warn "$msg - be sure to set owner to root when using on a real server."
        else
            log_error "$msg"
            log_error "Fix with: sudo chown root:root '$file' && sudo chmod 644 '$file'"
            return 1
        fi
    fi
}

# Returns 1 instead of exiting so the menu can reload configs without dying.
load_configs() {
    CONF=()     # clear anything from a previous load (menu reloads)
    CMDS=()
    NEW_USERS=()

    check_config_file "$BOOTSTRAP_CONF"     || return 1
    parse_ini "$BOOTSTRAP_CONF" CONF        || return 1
    config_validate CONF                    || return 1

    check_config_file "$COMMANDS_CONF" true || return 1
    parse_ini "$COMMANDS_CONF" CMDS         || return 1
    commands_validate CMDS                  || return 1

    # Firewall sanity checks up front, so a bad config fails before any
    # packages are installed or users created.
    validate_ports    || return 1
    check_ssh_allowed || return 1
}

# ------------------------------------------------------------------
# Apply config (explicit run order lives here)
# ------------------------------------------------------------------

apply_all() {
    # Order matters:
    #   1. packages  (ufw/firewalld/sudo may not exist yet)
    #   2. groups + users
    #   3. password policy
    #   4. firewall  (SSH must be allowed BEFORE the firewall is enabled)
    #
    # Config is already validated by load_configs.
    #
    # Each step asks the admin first (run_step in helpers.sh).
    #
    # Explicit "|| return": the menu calls this inside an `if`, and set -e
    # is switched off there, so without these a failed or stopped step would
    # not stop the later ones. Plain `return` passes on run_step's status
    # (1 = failed, 2 = stopped by admin).
    run_step "install packages"          install_packages      || return
    run_step "create users"              setup_users           || return
    run_step "apply the password policy" apply_password_policy || return
    run_step "configure the firewall"    configure_firewall    || return
}

# ------------------------------------------------------------------
# Main
# ------------------------------------------------------------------

main() {
    parse_args "$@"
    check_privileges
    load_configs || exit 1

    # Whatever happens next (success, failed step, admin quits, crash), any
    # passwords already set must still reach the admin before the script ends.
    trap show_initial_passwords EXIT

    if [[ "$MODE" == apply ]]; then
        apply_all
    else
        show_menu
    fi
}

main "$@"
