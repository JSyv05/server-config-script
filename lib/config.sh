#!/usr/bin/env bash
#
# lib/config.sh - INI parsing
#
# Knows about the INI *format*, not about what users/ports/packages mean.
# Domain modules (user.sh, firewall.sh, ...) build on these functions.
#
# Only defines functions; sourcing this file does nothing.

# Trim leading/trailing whitespace from a string.
trim() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"   # leading whitespace
    s="${s%"${s##*[![:space:]]}"}"   # trailing whitespace
    printf '%s' "$s"
}

# parse_ini <file> <array_name>
#
# Reads an INI file into the named associative array as "section.key" => value.
# The array must already be declared with `declare -A`.
# Requires bash 4.3+ (nameref).
parse_ini() {
    local file="$1"
    local -n _out="$2"          # nameref: _out IS the array you passed in
    local section="" line key value

    while IFS= read -r line || [[ -n "$line" ]]; do
        line="$(trim "$line")"
        [[ -z "$line" || "$line" == \#* ]] && continue

        # Section header
        if [[ "$line" =~ ^\[(.+)\]$ ]]; then
            section="$(trim "${BASH_REMATCH[1]}")"
            section="${section//: /:}"      # "user: bob"      -> "user:bob"
            section="${section// :/:}"
            section="${section// /_}"       # "firewall allow" -> "firewall_allow"
            continue
        fi

        # key = value
        if [[ "$line" =~ ^([^=]+)=(.*)$ ]]; then
            if [[ -z "$section" ]]; then
                echo "Error: key outside any section in $file: $line" >&2
                return 1
            fi
            key="$(trim "${BASH_REMATCH[1]}")"
            value="$(trim "${BASH_REMATCH[2]}")"
            value="${value#\"}"; value="${value%\"}"   # strip surrounding quotes only
            _out["${section}.${key}"]="$value"
        fi
    done < "$file"
}

# config_list_sections <array_name> <prefix>
#
# Prints the names of all sections starting with "<prefix>:", sorted.
#   config_list_sections CONF user   -> admin_jane, admin_john
config_list_sections() {
    local -n _arr="$1"
    local prefix="$2" k name
    declare -A seen

    for k in "${!_arr[@]}"; do
        if [[ "$k" =~ ^${prefix}:([^.]+)\. ]]; then
            name="${BASH_REMATCH[1]}"
            if [[ -z "${seen[$name]:-}" ]]; then
                seen[$name]=1
                echo "$name"
            fi
        fi
    done | sort
}

# TODO: config_get <array_name> <section.key> [default]
#       small accessor so modules don't poke at arrays directly
config_get() {
    local -n _cg_arr="$1"
    local key="$2"

    if [[ -n "${_cg_arr[$key]+set}" ]]; then
        printf '%s\n' "${_cg_arr[$key]}"
    elif (( $# >= 3 )); then
        printf '%s\n' "$3"
    else
        echo "Error: missing config key: $key" >&2
        return 1
    fi
}
# TODO: config_validate  (check required keys exist, booleans are true/false, etc.)
config_validate() {
    local -n _cv_arr="$1"
    local errors=0 key section field value spec bad
    local -a specs

    # Required keys
    for key in package.packages firewall.default_incoming \
               firewall.default_outgoing password.max_age_days; do
        if [[ -z "${_cv_arr[$key]+set}" ]]; then
            echo "Config error: missing required key '$key'" >&2
            errors=$((errors + 1))
        fi
    done

    # Every key present: known section, known field, valid value
    for key in "${!_cv_arr[@]}"; do
        section="${key%.*}"
        field="${key##*.}"
        value="${_cv_arr[$key]}"
        bad=""

        case "$section" in
            package)
                case "$field" in
                    packages) [[ "$value" =~ ^[A-Za-z0-9._+\ -]+$ ]] || bad="invalid package list" ;;
                    *) bad="unknown key" ;;
                esac ;;
            ports)
                case "$field" in
                    allowed|blocked)
                        read -ra specs <<< "$value"
                        for spec in "${specs[@]}"; do
                            if [[ "$spec" != */* ]] || ! is_valid_port "${spec%%/*}" \
                               || ! is_valid_proto "${spec#*/}"; then
                                bad="invalid port spec '$spec' (want PORT/tcp|udp)"
                            fi
                        done ;;
                    *) bad="unknown key" ;;
                esac ;;
            firewall)
                case "$field" in
                    default_incoming|default_outgoing)
                        [[ "$value" == deny || "$value" == allow ]] || bad="must be 'deny' or 'allow'" ;;
                    *) bad="unknown key" ;;
                esac ;;
            password)
                case "$field" in
                    max_age_days) [[ "$value" =~ ^[0-9]+$ ]] || bad="must be a whole number" ;;
                    *) bad="unknown key" ;;
                esac ;;
            user:*)
                is_valid_username "${section#user:}" || bad="invalid username '${section#user:}'"
                case "$field" in
                    wheel|force_passwd_change) is_valid_bool "$value" || bad="must be 'true' or 'false'" ;;
                    shell) [[ "$value" =~ ^/[A-Za-z0-9/_.-]+$ ]] || bad="must be an absolute path" ;;
                    *) bad="unknown key" ;;
                esac ;;
            *) bad="unknown section [$section]" ;;
        esac

        if [[ -n "$bad" ]]; then
            echo "Config error: $key = '$value': $bad" >&2
            errors=$((errors + 1))
        fi
    done

    (( errors == 0 ))
}

commands_validate() {
    local -n _cmv_arr="$1"
    local errors=0 key section field value ph rest
    local -a placeholders

    for key in "${!_cmv_arr[@]}"; do
        section="${key%.*}"
        field="${key##*.}"
        value="${_cmv_arr[$key]}"

        if [[ "$field" != template ]]; then
            # firewall_default_* may map bootstrap's deny/allow to backend
            # words, e.g. "deny = DROP" for firewalld. The value becomes
            # {policy}, so it must be a single plain word.
            if [[ "$section" == firewall_default_* && ( "$field" == deny || "$field" == allow ) ]]; then
                if [[ ! "$value" =~ ^[A-Za-z]+$ ]]; then
                    echo "Commands error: [$section] $field must be a single word, got '$value'" >&2
                    errors=$((errors + 1))
                fi
                continue
            fi
            echo "Commands error: [$section] has unknown key '$field'" >&2
            errors=$((errors + 1)); continue
        fi

        if [[ -z "$value" ]]; then
            echo "Commands error: [$section] template is empty" >&2
            errors=$((errors + 1)); continue
        fi

        # Templates are split into an array and run directly (no eval), so shell
        # syntax like && | ; > $(...) would be passed as literal arguments.
        if [[ "$value" =~ [\;\&\|\<\>\$\`\\] ]]; then
            echo "Commands error: [$section] template contains shell syntax: $value" >&2
            errors=$((errors + 1))
        fi

        # Which placeholders each step is allowed to use
        case "$section" in
            package_update|firewall_start|firewall_enable|firewall_reload|password_set)  placeholders=() ;;
            package_install)                                      placeholders=(packages) ;;
            firewall_allow|firewall_block)                        placeholders=(port proto) ;;
            firewall_default_incoming|firewall_default_outgoing)  placeholders=(policy) ;;
            user_create)                                          placeholders=(shell user) ;;
            user_add_admin|password_force_change)                 placeholders=(user) ;;
            password_expiration)                                  placeholders=(days user) ;;
            *)
                echo "Commands error: unknown section [$section]" >&2
                errors=$((errors + 1)); continue ;;
        esac

        # Every {name} in the template must be one this step fills in
        rest="$value"
        while [[ "$rest" =~ \{([^}]*)\} ]]; do
            ph="${BASH_REMATCH[1]}"
            rest="${rest#*"{$ph}"}"          # drop up to and including this match
            if [[ " ${placeholders[*]} " != *" $ph "* ]]; then
                echo "Commands error: [$section] unknown placeholder {$ph}" >&2
                errors=$((errors + 1))
            fi
        done
    done

    (( errors == 0 ))
}
