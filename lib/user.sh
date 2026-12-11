#!/usr/bin/env bash
#
# lib/user.sh - users, groups, and admin (wheel/sudo) membership
#
# Merges what were originally admin.sh / group.sh / user.sh, since they all
# read from the same [user:NAME] section.
#
# Only defines functions; sourcing this file does nothing.

# Thin domain wrapper over the generic section lister in config.sh.
get_users() {
    config_list_sections CONF user
}

user_exists() {
    id -u "$1" &>/dev/null
}

create_user() {
    local user="$1" shell="$2"

    if ! is_valid_username "$user"; then
        log_error "Invalid username: '$user'"
        return 1
    fi
    if ! grep -qxF -- "$shell" /etc/shells; then
        log_error "Shell '$shell' for $user is not listed in /etc/shells"
        return 1
    fi

    if user_exists "$user"; then
        log_info "User $user already exists, skipping creation"
        return 0
    fi

    log_info "Creating user $user (shell: $shell)"
    run_template user_create user="$user" shell="$shell" || return 1
    NEW_USERS+=("$user")

    set_initial_password "$user"
}

# generate_password -> prints a random 16-character letters+digits password
#
# Not `tr -dc ... </dev/urandom | head -c 16`: head closes the pipe early,
# tr dies of SIGPIPE, and with `set -o pipefail` that randomly counts as a
# failure. Here head reads a fixed 32 bytes, so nothing is cut off.
generate_password() {
    local pw
    pw="$(head -c 32 /dev/urandom | base64)"
    pw="${pw//[^A-Za-z0-9]/}"
    printf '%s' "${pw:0:16}"
}

# set_initial_password <user>
#
# Gives a just-created account a random temporary password via chpasswd
# (stdin, so it never shows up in `ps` or the logs). The password is kept in
# INITIAL_PASSWORDS until show_initial_passwords hands it to the admin.
# The password step's force_passwd_change makes it expire at first login.
set_initial_password() {
    local user="$1" pw

    if [[ -z "$(config_get CMDS password_set.template "")" ]]; then
        log_warn "No [password_set] in commands.conf: $user has no password (account locked)"
        return 0
    fi

    if [[ "$DRY_RUN" == true ]]; then
        log_info "[dry run] would set a random initial password for $user"
        return 0
    fi

    pw="$(generate_password)"
    if (( ${#pw} < 16 )); then
        log_error "Could not generate a password for $user"
        return 1
    fi

    log_info "Setting initial password for $user"
    run_template --input "${user}:${pw}" password_set || return 1
    INITIAL_PASSWORDS+=("${user}:${pw}")
}

# show_initial_passwords
#
# Hands the generated passwords to the admin exactly once, then forgets them.
#   - stdout is a terminal  -> printed on screen
#   - otherwise (cron, piped into a log, ...) -> appended to $PASSWORD_FILE,
#     readable by root only, so they never land in a log file
# Called after every apply/menu action and from the EXIT trap in main.sh, so
# the passwords are not lost if a later step fails.
show_initial_passwords() {
    (( ${#INITIAL_PASSWORDS[@]} > 0 )) || return 0

    local entry stamp
    if [[ -t 1 ]]; then
        echo
        echo "=================== Initial passwords ==================="
        echo " Shown ONCE. Hand them to the users securely. Users with"
        echo " force_passwd_change = true must change it at first login"
        echo " (only if the password policy step ran)."
        echo "----------------------------------------------------------"
        for entry in "${INITIAL_PASSWORDS[@]}"; do
            printf '  %-20s %s\n' "${entry%%:*}" "${entry#*:}"
        done
        echo "=========================================================="
    else
        stamp="$(date '+%Y-%m-%d %H:%M')"
        (
            umask 077
            for entry in "${INITIAL_PASSWORDS[@]}"; do
                printf '%s  %-20s %s\n' "$stamp" "${entry%%:*}" "${entry#*:}"
            done >> "$PASSWORD_FILE"
            chmod 600 "$PASSWORD_FILE"   # umask only applies if the file is new
        )
        log_warn "Initial passwords written to $PASSWORD_FILE (root only) - delete it once handed out"
    fi

    INITIAL_PASSWORDS=()
}

is_new_user() {
    [[ " ${NEW_USERS[*]} " == *" $1 "* ]]
}


set_admin() {
    local user="$1" wheel="$2"
    [[ "$wheel" == true ]] || return 0

    log_info "Granting admin rights to $user"
    run_template user_add_admin user="$user"
}

setup_users() {
    local -a users
    local user shell wheel failed=0

    mapfile -t users < <(get_users)
    if (( ${#users[@]} == 0 )); then
        log_info "No [user:NAME] sections in bootstrap.conf, skipping"
        return 0
    fi

    for user in "${users[@]}"; do
        shell="$(config_get CONF "user:${user}.shell" /bin/bash)"
        wheel="$(config_get CONF "user:${user}.wheel" false)"

        if create_user "$user" "$shell" && set_admin "$user" "$wheel"; then
            continue
        fi
        log_error "Setting up user $user failed"
        failed=$((failed + 1))
    done

    (( failed == 0 ))
}
