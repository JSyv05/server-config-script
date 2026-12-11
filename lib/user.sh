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
    run_template user_create user="$user" shell="$shell"
    NEW_USERS+=("$user")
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
