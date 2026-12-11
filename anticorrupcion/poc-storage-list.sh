#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SCRIPT_DIR/.env" ] && set -a && source "$SCRIPT_DIR/.env" && set +a
: "${SB:?Falta SB}"
: "${KEY:?Falta KEY}"
: "${BUCKET:=evidencias}"
: "${TIMEOUT:=30}"

OUT="$SCRIPT_DIR/out/poc-evidence"
mkdir -p "$OUT"
STAMP=$(date -u +%Y%m%dT%H%M%SZ)
LOG="$OUT/poc-02-storage-list-$STAMP.txt"
exec > >(tee "$LOG") 2>&1

echo "POC-02 Storage / Listado"
echo "Fecha UTC: $STAMP"
REQUEST="$OUT/poc-02-request-$STAMP.json"
BODY="$OUT/poc-02-body-$STAMP.json"
printf '{"prefix":"","limit":100,"offset":0}' > "$REQUEST"

CODE=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  -H "Content-Type: application/json" \
  --data-binary "@$REQUEST" -o "$BODY" -w "%{http_code}" \
  "$SB/storage/v1/object/list/$BUCKET")

echo "HTTP: $CODE"
if [ "$CODE" = "200" ] && command -v jq >/dev/null 2>&1; then
  echo "Objetos/carpeta: $(jq 'length' "$BODY")"
  jq -r '.[0:5][] | "Nombre=" + ((.name // "?")|tostring|.[0:16]) + "..."' "$BODY"
fi
