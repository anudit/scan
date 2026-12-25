#!/bin/bash
# Starts the DuckDB UI server (v1.5.6 CLI) with the file as a view, then opens the UI
# in a fresh-profile Chrome app window. Stays alive while Chrome is open so bench_app.py
# can sample the whole process tree (server + browser). Usage: duckdb_ui_launch.sh <file>
DUCKDB="${DUCKDB:-/private/tmp/claude-501/-Users-anudit-Documents-GitHub-scan/511af026-9b85-47c6-a96f-9caaa04560f3/scratchpad/duckdb156/duckdb}"
PROFILE="$(mktemp -d /tmp/duckdb-ui-bench-profile.XXXXXX)"
(sleep 3600 | "$DUCKDB" -cmd "CREATE VIEW data AS SELECT * FROM '$1'" -cmd "CALL start_ui_server()" >/dev/null 2>&1) &
sleep 1.5
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --user-data-dir="$PROFILE" \
  --no-first-run --no-default-browser-check --app=http://localhost:4213/ >/dev/null 2>&1
