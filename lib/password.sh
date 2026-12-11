#!/usr/bin/env bash
#
# lib/password.sh - password expiration and forced change on first login
#
# Only defines functions; sourcing this file does nothing.

apply_password_policy() {
    local -a users
    local user max_age force failed=0

    max_age="$(config_get CONF password.max_age_days "")"
    mapfile -t users < <(get_users)

    for user in "${users[@]}"; do
        if [[ -n "$max_age" ]]; then
            if ! run_template password_expiration days="$max_age" user="$user"; then
                failed=$((failed + 1))
                continue
            fi
        fi

        # Only force a change for accounts created this run, otherwise every
        # re-run would make existing users change their password again.
        force="$(config_get CONF "user:${user}.force_passwd_change" false)"
        if [[ "$force" == true ]] && is_new_user "$user"; then
            run_template password_force_change user="$user" || failed=$((failed + 1))
        fi
    done

    (( failed == 0 ))
}
