#!/bin/sh
# The fake claude CLI with no account signed in.
FAKE_CLAUDE_LOGGED_OUT=1 exec "$(dirname "$0")/fake_claude.py" "$@"
