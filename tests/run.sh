#!/bin/sh
# Run all host-side tests. Requires a host ucode build with fs/digest (set UCODE=...).
set -e

ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
UCODE="${UCODE:-/opt/ucode-src/build-host/ucode}"
if [ ! -x "$UCODE" ]; then
	echo "SKIP: ucode host binary not found (set UCODE=/path/to/ucode)" >&2
	exit 77
fi

echo "=== ucode unit tests ==="
"$UCODE" -L "$ROOT/files/ucode/xlnetacc" -L "$(dirname "$UCODE")" "$ROOT/tests/unit.uc"

echo "=== host integration tests (local mock API) ==="
UCODE="$UCODE" bash "$ROOT/tests/integration.sh"
