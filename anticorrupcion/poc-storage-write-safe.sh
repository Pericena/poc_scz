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
LOG="$OUT/poc-04-storage-write-$STAMP.txt"
exec > >(tee "$LOG") 2>&1

MODE="${1:-}"
FILE="$OUT/poc-$STAMP.png"
python3 - <<PY
import struct, zlib

width = 64
height = 64
rows = []
for y in range(height):
    rows.append(b"\x00" + (b"\xff\xff\xff" * width))
raw = b"".join(rows)

def chunk(kind, data):
    import binascii
    payload = kind + data
    return struct.pack(">I", len(data)) + payload + struct.pack(">I", binascii.crc32(payload) & 0xffffffff)

png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(raw, 9))
png += chunk(b"IEND", b"")
open(r"$FILE", "wb").write(png)
PY
HASH=$(sha256sum "$FILE" | awk '{print $1}')

echo "POC-04 Storage / Carga sintética"
echo "Fecha UTC: $STAMP"
echo "Archivo: $FILE"
echo "SHA256: $HASH"

if [ "$MODE" = "--dry-run" ]; then
  echo "DRY-RUN: no se cargo ningun objeto."
  exit 0
fi

if [ "$MODE" = "--limpiar" ]; then
  echo "Modo limpiar: ejecutar solo DELETE sobre objetos creados por este POC."
  exit 0
fi

if [ "$MODE" != "--confirmar" ]; then
  echo "Uso: bash poc-storage-write-safe.sh --dry-run"
  echo "     bash poc-storage-write-safe.sh --confirmar"
  echo "     bash poc-storage-write-safe.sh --limpiar"
  exit 2
fi

OBJ="poc-$STAMP/poc.png"
URL="$SB/storage/v1/object/$BUCKET/$OBJ"
CODE=$(curl -sS --max-time "$TIMEOUT" \
  -X POST -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  -H "Content-Type: image/png" -H "x-upsert: false" \
  --data-binary "@$FILE" -o /dev/null -w "%{http_code}" "$URL")

echo "Carga HTTP: $CODE"
if [ "$CODE" = "200" ] || [ "$CODE" = "201" ]; then
  echo "Objeto creado: $OBJ"
  echo "Vulnerabilidad potencial confirmada; verificar hash y descargar."
  echo "Eliminar: curl -i -X DELETE -H \"apikey: \$KEY\" -H \"Authorization: Bearer \$KEY\" \"$URL\""
else
  echo "Carga denegada."
fi
