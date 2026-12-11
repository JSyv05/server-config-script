#!/usr/bin/env bash
#
# lib/helpers.sh - shared utilities used by several modules
#
# Logging, validation, and template execution. Knows nothing about INI
# syntax (config.sh) or about users/ports/packages (the domain modules).
#
# Only defines functions; sourcing this file does nothing.

# ------------------------------------------------------------------
# Logging
# ------------------------------------------------------------------

log_info()  { printf '[INFO]  %s\n' "$*"; }
log_warn()  { printf '[WARN]  %s\n' "$*" >&2; }
log_error() { printf '[ERROR] %s\n' "$*" >&2; }

# ------------------------------------------------------------------
# Validation (check every value BEFORE it goes into a command template)
# ------------------------------------------------------------------


is_valid_username() { [[ "$1" =~ ^[a-z_][a-z0-9_-]*$ ]]; }
is_valid_port()     { [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )); }
is_valid_proto()    { [[ "$1" == tcp || "$1" == udp ]]; }
is_valid_bool()     { [[ "$1" == true || "$1" == false ]]; }
# ------------------------------------------------------------------
# Template execution
# ------------------------------------------------------------------

run_template() {
    # usage: run_template [--input DATA] <command-key> placeholder=value [...]
    #
    # --input DATA is fed to the command on stdin and is NEVER logged. Use it
    # for secrets (e.g. "user:password" for chpasswd): placeholder values end
    # up in the command's arguments, which any user can see with `ps`, and in
    # the log lines below.
    #
    #   1. look up the template in CMDS (e.g. firewall_allow.template)
    local input="" has_input=false
    if [[ "${1:-}" == --input ]]; then
        input="$2"
        has_input=true
        shift 2
    fi

    local step="$1"
    shift
    local template="$(config_get CMDS "${step}.template" "")"

    if [[ -z "$template" ]]; then
        log_info "No [$step] in commands.conf, skipping..."
        return 0
    fi
    #   2. substitute {placeholders} with the supplied (already validated) values
    local pair name value
    for pair in "$@"; do
        name="${pair%%=*}"
        value="${pair#*=}"
        template="${template//"{$name}"/"$value"}"
    done

    if [[ "$template" =~ \{[^}]*\} ]]; then
        log_error "[$step] placeholder ${BASH_REMATCH[0]} was not filled in: $template"
        return 1
    fi
    #   3. split the result into an ARRAY and execute it - never eval
    local -a cmd
    read -ra cmd <<< "$template"
    #   4. if DRY_RUN=true, print the command instead of running it
    local note=""
    [[ "$has_input" == true ]] && note=" (input on stdin, not shown)"

    if [[ "$DRY_RUN" == true ]]; then
        log_info "[dry run] ${cmd[*]}${note}"
        return 0
    fi

    # Clearer than bash's "command not found" (e.g. ufw on a Fedora box).
    # Only checked on real runs: a dry run may preview a tool that an earlier
    # step (packages) would have installed.
    if ! command_exists "${cmd[0]}"; then
        log_error "[$step] '${cmd[0]}' is not installed or not in PATH"
        return 1
    fi

    log_info "Running: ${cmd[*]}${note}"

    local rc=0
    if [[ "$has_input" == true ]]; then
        "${cmd[@]}" <<< "$input" || rc=$?
    else
        "${cmd[@]}" || rc=$?
    fi

    if (( rc != 0 )); then
        log_error "[$step] command failed: ${cmd[*]}"
        return 1
    fi
}

# ------------------------------------------------------------------
# Misc
# ------------------------------------------------------------------

# command_exists <name>
command_exists() {
    command -v "$1" &>/dev/null
}

# confirm <prompt>
#
# Asks a y/N question. Returns 0 only for y/yes (any case); anything else,
# including just Enter or Ctrl-D, counts as "no".
confirm() {
    local reply
    read -rp "$1 [y/N] " reply || { echo; return 1; }
    [[ "${reply,,}" == y || "${reply,,}" == yes ]]
}

# run_step <description> <function>
#
# Asks the admin before running one stage of the apply:
#   y = run it, s = skip it, q = stop the whole run.
# Empty or unknown answers ask again, so a stray Enter never runs anything.
# No prompt in a dry run (nothing changes) or with -y / ASSUME_YES=true.
#
# Returns: 0 = ran OK or skipped, 1 = the stage failed, 2 = admin stopped.
run_step() {
    local what="$1" fn="$2" reply

    log_info "--- Step: $what ---"

    if [[ "$DRY_RUN" != true && "$ASSUME_YES" != true ]]; then
        while true; do
            if ! read -rp "Run this step? [y]es / [s]kip / [q]uit: " reply; then
                echo
                log_error "No answer (input closed) - stopping. Use -y for unattended runs."
                return 2
            fi
            case "${reply,,}" in
                y|yes)  break ;;
                s|skip) log_warn "Skipped: $what"; return 0 ;;
                q|quit) log_warn "Stopped by admin before: $what"; return 2 ;;
                *)      echo "Please answer y, s, or q." ;;
            esac
        done
    fi

    "$fn"
}
