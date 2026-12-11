#!/usr/bin/env bash
#
# lib/firewall.sh - ports, default policy, SSH lockout protection
#
# Only defines functions; sourcing this file does nothing.

# get_port_specs <allowed|blocked>
#
# Prints one "PORT/PROTO" per line from ports.allowed / ports.blocked.
get_port_specs() {
    local -a specs
    read -ra specs <<< "$(config_get CONF "ports.$1" "")"
    (( ${#specs[@]} == 0 )) || printf '%s\n' "${specs[@]}"
}

# Format (PORT/PROTO, 1-65535, tcp|udp) is already checked by config_validate;
# this only checks that no port is both allowed and blocked.
validate_ports() {
    local spec failed=0
    local -a allowed blocked
    mapfile -t allowed < <(get_port_specs allowed)
    mapfile -t blocked < <(get_port_specs blocked)

    for spec in "${blocked[@]}"; do
        if [[ " ${allowed[*]} " == *" $spec "* ]]; then
            log_error "Port $spec is in both ports.allowed and ports.blocked"
            failed=$((failed + 1))
        fi
    done

    (( failed == 0 ))
}

# Refuse a default-deny firewall unless SSH is explicitly allowed - prevents
# locking yourself out of a remote machine.
check_ssh_allowed() {
    local ssh_spec="22/tcp" incoming
    local -a allowed

    incoming="$(config_get CONF firewall.default_incoming deny)"
    [[ "$incoming" == deny ]] || return 0      # allow-by-default can't lock you out

    mapfile -t allowed < <(get_port_specs allowed)
    if [[ " ${allowed[*]} " != *" $ssh_spec "* ]]; then
        log_error "default_incoming = deny but $ssh_spec is not in ports.allowed;"
        log_error "enabling the firewall would lock you out of SSH. Refusing."
        return 1
    fi
}

# apply_port_list <allowed|blocked> <step>
#
# Runs <step> (firewall_allow / firewall_block) once per port in the list.
apply_port_list() {
    local list="$1" step="$2" spec
    local -a specs
    mapfile -t specs < <(get_port_specs "$list")

    for spec in "${specs[@]}"; do
        run_template "$step" port="${spec%%/*}" proto="${spec#*/}" || return 1
    done
}

# set_default_policy <incoming|outgoing>
#
# bootstrap.conf always says deny/allow. If commands.conf maps those words
# (e.g. "deny = DROP" for firewalld), the mapped value is passed as {policy};
# otherwise deny/allow is passed through unchanged (ufw).
set_default_policy() {
    local direction="$1" value step backend_value

    value="$(config_get CONF "firewall.default_${direction}" "")"
    [[ -n "$value" ]] || return 0
    step="firewall_default_${direction}"

    # Backend can't do this (e.g. firewalld has no outgoing policy). Only worth
    # a warning if the user asked for something stricter than the default.
    if [[ -z "$(config_get CMDS "${step}.template" "")" ]]; then
        if [[ "$value" != allow ]]; then
            log_warn "default_${direction} = $value, but this backend has no [$step]; NOT applied"
        fi
        return 0
    fi

    backend_value="$(config_get CMDS "${step}.${value}" "$value")"
    run_template "$step" policy="$backend_value"
}

configure_firewall() {
    # Order: checks -> start service -> allow -> block -> defaults -> enable -> reload
    #
    # Enabling comes LAST so SSH is already allowed before any deny policy is
    # active. [firewall_start] is for backends that must be running to accept
    # rules (firewalld); [firewall_enable] is for ones that accept rules while
    # inactive (ufw). Each distro defines only the one it needs.
    #
    # Stops at the first failure: a half-configured firewall is worse than an
    # untouched one.
    validate_ports    || return 1
    check_ssh_allowed || return 1

    log_info "Configuring firewall"
    run_template firewall_start             || return 1
    apply_port_list allowed firewall_allow  || return 1
    apply_port_list blocked firewall_block  || return 1
    set_default_policy incoming             || return 1
    set_default_policy outgoing             || return 1
    run_template firewall_enable            || return 1
    run_template firewall_reload            || return 1
}
