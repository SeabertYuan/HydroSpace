#!/usr/bin/env bash
cd "$(dirname "$0")"
source ./script/setup.sh

# Also catch pre-rename debug builds that predate the app's single-instance lock. A suspended (Ctrl-Z) process still
# owns its overlay panels and hotkeys; rebuilding doesn't replace it.
case "${1:-}" in
    -h|--help|-v|--version) ;;
    *)
        if pids="$(pgrep -u "$(id -u)" -x 'HydroSpaceApp|AeroSpaceApp')"; then
            echo "HydroSpace debug app is already running (PID(s): $(echo "$pids" | tr '\n' ' '))." >&2
            echo "Quit the existing instance before running ./run-debug.sh again (Ctrl-C, not Ctrl-Z)." >&2
            exit 1
        fi
        ;;
esac

./build-debug.sh
exec ./.debug/HydroSpaceApp "$@"
