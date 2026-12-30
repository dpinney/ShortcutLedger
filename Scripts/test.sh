#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir "$d/timeline" "$d/demo" "$d/stop" "$d/writers"
swiftc --version
swiftc -frontend -parse App/*.swift
echo 'PASS Apple-only source parsed (syntax only).'
swiftc -swift-version 6 "$@" -typecheck Storage/Ledger.swift App/LocalLog.swift
swiftc -swift-version 6 "$@" Storage/Ledger.swift Tests/Proof.swift -lsqlite3 -o "$d/proof"
"$d/proof" demo "$d/demo"
"$d/proof" timeline "$d/timeline"
swiftc -swift-version 6 "$@" Storage/Ledger.swift Mac/ReadExport.swift -lsqlite3 -o "$d/read-log"
"$d/read-log" "$d/demo/demo.json" "Simulated 503" > "$d/result"
test "$(wc -l < "$d/result" | tr -d ' ')" = 2
grep -q 'retry failed' "$d/result"
echo 'PASS Command-line reader found both 503 records in the exported snapshot.'
"$d/proof" stop "$d/stop" &
child=$!
for i in {1..100}; do
    if [ -f "$d/stop/ready" ]; then break; fi
    sleep 0.05
done
test -f "$d/stop/ready"
kill -KILL "$child"
status=0
wait "$child" 2>/dev/null || status=$?
test "$status" -eq 137
"$d/proof" reopen "$d/stop"
pids=()
for i in {1..8}; do
    "$d/proof" writer "$d/writers" "$i" &
    pids+=("$!")
done
for p in "${pids[@]}"; do wait "$p"; done
"$d/proof" check "$d/writers"
