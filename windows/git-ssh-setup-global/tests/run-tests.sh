#!/usr/bin/env bash
set -u
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 1
exec bash "$SCRIPT_DIR/run-global-tests.sh" "$@"
