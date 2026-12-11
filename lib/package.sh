#!/usr/bin/env bash
#
# lib/package.sh - install packages listed in bootstrap.conf
#
# The package LIST lives in bootstrap.conf ([package] packages = ...).
# The install COMMAND lives in commands.conf ([package_install] template = ...).
# This file is only the logic that connects the two.
#
# Only defines functions; sourcing this file does nothing.

install_packages() {

    # TODO: read CONF[package.packages]
    local packages="$(config_get CONF package.packages "")"

    # TODO: skip step if the list is empty
    if [[ -z "$packages" ]]; then
        log_info "No packages listed in bootstrap.conf. Skipping..."
        return 0
    fi

    # TODO: run [package_update] template first if one exists
    log_info "Installing packages: $packages"
    run_template package_update || return 1
    # TODO: run [package_install] template with packages=<list>
    run_template package_install packages="$packages" || return 1
    # TODO: (optional) skip packages that are already installed (idempotency)
}
