#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SCRIPT_DIR/.env" ] && set -a && source "$SCRIPT_DIR/.env" && set +a

: "${SB:?Falta SB}"
: "${KEY:?Falta KEY}"
: "${TABLE:=denuncias}"
: "${TIMEOUT:=30}"

OUT="$SCRIPT_DIR/out/poc-evidence"
mkdir -p "$OUT"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOG="$OUT/poc-01-rls-$STAMP.txt"

exec > >(tee "$LOG") 2>&1

echo "POC-01 RLS / Acceso REST"
echo "Fecha UTC: $STAMP"

URL="$SB/rest/v1/$TABLE?select=id,categoria,ubicacion,created_at&limit=3"
BODY="$OUT/poc-01-body-$STAMP.json"
CODE=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  -o "$BODY" -w "%{http_code}" "$URL")

echo "HTTP: $CODE"
if [ "$CODE" = "200" ] && command -v jq >/dev/null 2>&1; then
  jq -r '.[] | "ID=" + ((.id // "?")|tostring|.[0:8]) + "... categoria=" + ((.categoria // "?")|tostring)' "$BODY"
fi

echo "Prueba: comparar propietario, usuario ajeno y sesion anonima."
