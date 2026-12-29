#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
nonce="run-$$-$(date +%s)"

tern ctl carly lua "return loadstring(tern.fs.read('$root/tests/run.luau'), 'run')('$root', '$nonce')" >/dev/null

i=0
while [ "$i" -lt 50 ]; do
	out=$(tern ctl state 2>/dev/null | jq -r '.carly.last_tool.text // empty' 2>/dev/null || true)
	case "$out" in
	*"$nonce"*)
		printf '%s\n' "$out" | sed "/$nonce/d"
		case "$out" in
		*PASS:*) exit 0 ;;
		*) exit 1 ;;
		esac
		;;
	esac
	i=$((i + 1))
	sleep 0.2
done

echo "no answer from Tern's Lua VM; run this inside a Tern pane" >&2
exit 2
