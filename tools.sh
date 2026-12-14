#!/usr/bin/env bash
set -euo pipefail

TOOLS_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

# Tools with auto-restart on, one name per line. Git-ignored: a per-machine choice.
AUTORESTART_FILE="$TOOLS_DIR/.autorestart"
# Comes back after a crash, a Docker daemon restart or a reboot; `tools stop` still wins.
AUTORESTART_POLICY="unless-stopped"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# Discover tools: any subdirectory containing a compose file
discover_tools() {
    for dir in "$TOOLS_DIR"/*/; do
        [ -d "$dir" ] || continue
        name="$(basename "$dir")"
        for f in "$dir"compose.yml "$dir"compose.yaml "$dir"docker-compose.yml "$dir"docker-compose.yaml; do
            [ -f "$f" ] && echo "$name" && break
        done
    done
}

# Find the compose file for a given tool name
find_compose_file() {
    local name="$1"
    local dir="$TOOLS_DIR/$name"
    [ -d "$dir" ] || return 1
    for f in "$dir"/compose.yml "$dir"/compose.yaml "$dir"/docker-compose.yml "$dir"/docker-compose.yaml; do
        [ -f "$f" ] && echo "$f" && return 0
    done
    return 1
}

# Check whether a tool name is already in a list
contains() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        [ "$item" = "$needle" ] && return 0
    done
    return 1
}

autorestart_enabled() {
    [ -f "$AUTORESTART_FILE" ] && grep -qxF "$1" "$AUTORESTART_FILE"
}

# autorestart_set <tool> on|off
autorestart_set() {
    local name="$1" state="$2"
    local tmp="$TMP_DIR/autorestart"
    : > "$tmp"
    if [ -f "$AUTORESTART_FILE" ]; then
        grep -vxF "$name" "$AUTORESTART_FILE" >> "$tmp" || true
    fi
    if [ "$state" = on ]; then
        echo "$name" >> "$tmp"
    fi
    sort -u "$tmp" > "$AUTORESTART_FILE"
}

# Print a tool's `-f <file>` arguments, one per line. With auto-restart on, add
# an override setting the restart policy on every service that doesn't set its
# own, so one-shot services keep their restart "no".
compose_files() {
    local name="$1"
    local file
    file="$(find_compose_file "$name")"
    printf '%s\n' -f "$file"

    autorestart_enabled "$name" || return 0

    local services
    services="$(docker compose -f "$file" config --format json |
        jq -r '.services | to_entries[] | select(.value.restart == null) | .key')" || return 1
    [ -n "$services" ] || return 0

    local override="$TMP_DIR/$name.autorestart.yml"
    local svc
    echo "services:" > "$override"
    while IFS= read -r svc; do
        printf '  %s:\n    restart: %s\n' "$svc" "$AUTORESTART_POLICY" >> "$override"
    done <<< "$services"
    printf '%s\n' -f "$override"
}

# Run `docker compose <args>` for a tool, with its override if any
tool_compose() {
    local name="$1"
    shift
    local out
    out="$(compose_files "$name")" || return 1
    local -a files
    mapfile -t files <<< "$out"
    docker compose "${files[@]}" "$@"
}

tool_running() {
    local file
    file="$(find_compose_file "$1")"
    [ -n "$(docker compose -f "$file" ps -q 2>/dev/null)" ]
}

list_tools() {
    local t
    for t in $(discover_tools); do
        if autorestart_enabled "$t"; then
            echo "$t  [autorestart]"
        else
            echo "$t"
        fi
    done
}

usage() {
    cat <<EOF
Usage: tools <command> <tool>...

Commands:
  start   <tool>...              Start one or more tools
  stop    <tool>...              Stop one or more tools
  reload  <tool>...              Restart one or more tools
  autorestart on|off <tool>...   Restart tools after a crash or reboot (saved)
  ls                             List available tools
  help                           Show this help (also -h, --help)

Available tools:
EOF
    list_tools | sed 's/^/  /'
}

die() {
    echo "error: $*" >&2
    echo >&2
    usage >&2
    exit 1
}

ACTION="${1:-}"
if (( $# > 0 )); then
    shift
fi

case "${ACTION}" in
    -h|--help|help)
        usage
        exit 0
        ;;
    ls)
        list_tools
        exit 0
        ;;
    autorestart)
        STATE="${1:-}"
        case "$STATE" in
            on|off) shift ;;
            *) die "usage: tools autorestart on|off <tool>..." ;;
        esac
        ;;
esac

if (( $# == 0 )); then
    usage
    exit 1
fi

# Validate every name before touching any stack, and drop duplicates.
NAMES=()
for name in "$@"; do
    if (( ${#NAMES[@]} > 0 )) && contains "$name" "${NAMES[@]}"; then
        continue
    fi

    find_compose_file "$name" >/dev/null || die "unknown tool '$name'"

    NAMES+=("$name")
done

fail() {
    local status="$1" what="$2" name="$3"
    echo "error: failed to $what '$name'" >&2
    exit "$status"
}

if [ "$ACTION" = autorestart ]; then
    for name in "${NAMES[@]}"; do
        autorestart_set "$name" "$STATE"
        echo "$name: autorestart $STATE"
        # Apply now to a running tool: `up -d` recreates its containers with the
        # new policy. Data lives in named volumes and is kept.
        if tool_running "$name"; then
            echo "==> applying to running $name"
            tool_compose "$name" up -d || fail "$?" "apply autorestart to" "$name"
        fi
    done
    exit 0
fi

case "$ACTION" in
    start)
        COMPOSE_SUBCMD=(up -d)
        VERB=starting
        ;;
    stop)
        COMPOSE_SUBCMD=(down)
        VERB=stopping
        ;;
    reload)
        COMPOSE_SUBCMD=(restart)
        VERB=reloading
        ;;
    *)
        die "unknown command '$ACTION'"
        ;;
esac

SHOW_HEADERS=0
if (( ${#NAMES[@]} > 1 )); then
    SHOW_HEADERS=1
fi

for name in "${NAMES[@]}"; do
    if (( SHOW_HEADERS )); then
        echo "==> $VERB $name"
    fi

    # reload: first bring the containers in line with the current config, which
    # picks up an auto-restart change, then restart them.
    if [ "$ACTION" = reload ]; then
        tool_compose "$name" up -d || fail "$?" "$ACTION" "$name"
    fi

    tool_compose "$name" "${COMPOSE_SUBCMD[@]}" || fail "$?" "$ACTION" "$name"
done
