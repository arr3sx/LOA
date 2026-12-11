#!/system/bin/sh
# Legacy entrypoint wrapper; delegates directly to loa.sh
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
exec "$SCRIPT_DIR/loa.sh" "$@"
