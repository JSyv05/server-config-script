# Bootstrap

A menu-driven bash tool that brings a fresh Linux install to a defined state
from a config file: packages, users, password policy, and firewall.

## Status

Scaffold. `lib/config.sh` contains the working INI parser; everything else is
stubbed with TODOs.

## Design

Two config files, split by purpose:

- `conf/bootstrap.conf` is the **what**: desired state, distro-neutral.
- `conf/commands.conf` is the **how**: command templates for this machine's
  package manager and firewall. Copy one from `conf/examples/` to start.

If a setting would change between a Debian box and a Fedora box, it belongs in
`commands.conf`. If it would change between a web server and a dev box, it
belongs in `bootstrap.conf`.

`commands.conf` defines commands that run as root, so it is treated as code:
the script should refuse to load it unless it is root-owned and not
world-writable. Templates are never passed to `eval`; values are validated,
substituted, and the result is run as an argument array.

## Layout

```
my-project/
├── bin/
│   └── main.sh          # entry point: locate dirs, source libs, menu or apply
├── lib/
│   ├── helpers.sh       # logging, validation, run_template, dry-run
│   ├── config.sh        # INI parser (parse_ini, config_list_sections)
│   ├── menu.sh          # interactive menu
│   ├── package.sh       # install packages from config
│   ├── user.sh          # users, groups, admin/wheel membership
│   ├── password.sh      # password expiration and forced change
│   └── firewall.sh      # ports, default policy, SSH lockout check
├── conf/
│   ├── bootstrap.conf   # desired state
│   ├── commands.conf    # (you create this: copy from examples/)
│   └── examples/
│       ├── commands.fedora.conf
│       └── commands.debian.conf
└── README.md
```

Rules for `lib/`: files only define functions, and sourcing one has no side
effects. `config.sh` knows INI syntax, domain modules know what users and
ports mean, and `helpers.sh` holds anything shared that knows neither.

## Setup

```
cp conf/examples/commands.fedora.conf conf/commands.conf   # or commands.debian.conf
```

## Planned usage

```
./bin/main.sh            # interactive menu
./bin/main.sh [options]  # apply config directly

  -c <file>   path to bootstrap.conf
  -m <file>   path to commands.conf
  -n          dry-run (print commands, don't execute)
  -h          help
```

## Next steps

1. Check `main.sh` finds `lib/` from different working directories
2. Try the parser: `parse_ini conf/bootstrap.conf CONF; declare -p CONF`
3. Write `helpers.sh` (logging, validation, `run_template`)
4. Implement one module end to end (packages) with dry-run
5. Add users, passwords, firewall (with the SSH lockout check)
6. Build the menu
7. Test on a fresh Fedora and Debian VM
