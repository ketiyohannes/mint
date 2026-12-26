#!/bin/sh
# The fake app-server with no account signed in.
FAKE_CODEX_LOGGED_OUT=1 exec "$(dirname "$0")/fake_codex.py" "$@"
