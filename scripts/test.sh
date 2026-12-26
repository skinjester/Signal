#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
cc -std=c11 -Wall -Wextra -Werror -pedantic Sources/Clock.c tests/clock_test.c -lm -o "$temp/clock_test"
"$temp/clock_test"
