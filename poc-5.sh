#!/usr/bin/env bash
# =============================================================================
#  poc-5.sh — Crea evidencia PoC firmada "Luishiño" (nombre ASCII-safe)
#  Uso: bash poc-5.sh [--dry-run] [--confirmar] [--limpiar]
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SCRIPT_DIR/.env" ] && { set -a; source "$SCRIPT_DIR/.env"; set +a; }
: "${SB:?Falta SB}"; : "${KEY:?Falta KEY}"

TABLE="${TABLE:-denuncias}"
BUCKET="${BUCKET:-evidencias}"
TIMEOUT="${TIMEOUT:-30}"
OUTDIR="${OUTDIR:-$SCRIPT_DIR/out}"
DENUNCIA_ID="${DENUNCIA_ID:-f73e578b-d063-43eb-a7a6-c3faad98a3cc}"
FIRMA="${FIRMA:-Luishiño}"
# Nombre ASCII-safe para el archivo (sin ñ, sin acentos)
FIRMA_SLUG="luishino"

DRY_RUN=0; CONFIRMAR=0; LIMPIAR=0
for arg in "$@"; do
  case "$arg" in
    --dry-run)    DRY_RUN=1 ;;
    --confirmar)  CONFIRMAR=1 ;;
    --limpiar)    LIMPIAR=1 ;;
    --help|-h)    echo "Uso: bash $0 [--dry-run] [--confirmar] [--limpiar]"; exit 0 ;;
  esac
done

C_GRN='\033[0;32m'; C_YEL='\033[0;33m'; C_RED='\033[0;31m'
C_CYN='\033[0;36m'; C_MAG='\033[0;35m'; C_BLD='\033[1m'; C_RST='\033[0m'; C_DIM='\033[2m'
log()  { printf "${C_CYN}[i]${C_RST} %s\n" "$*"; }
ok()   { printf "${C_GRN}[+]${C_RST} %s\n" "$*"; }
warn() { printf "${C_YEL}[!]${C_RST} %s\n" "$*"; }
err()  { printf "${C_RED}[x]${C_RST} %s\n" "$*" >&2; }
head() { printf "\n${C_BLD}${C_MAG}═══ %s ═══${C_RST}\n" "$*"; }
det()  { printf "${C_DIM}    %s${C_RST}\n" "$*"; }

# Sanitizar cualquier string a ASCII-safe
slugify() {
  echo "$1" | iconv -f UTF-8 -t ASCII//TRANSLIT 2>/dev/null | \
    tr -cd 'A-Za-z0-9._-' | tr 'A-Z' 'a-z'
}

# =============================================================================
head "0. Configuración"
# =============================================================================
log "Denuncia ID: $DENUNCIA_ID"
log "Bucket:      $BUCKET"
log "Firma:       $FIRMA (slug: $FIRMA_SLUG)"
log "DRY-RUN:     $DRY_RUN"
log "CONFIRMAR:   $CONFIRMAR"

RESP=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  "$SB/rest/v1/$TABLE?select=id,categoria,evidencia_urls&id=eq.$DENUNCIA_ID")
N=$(echo "$RESP" | jq 'length' 2>/dev/null || echo 0)
[ "$N" -eq 0 ] && { err "Denuncia no encontrada"; exit 1; }
ok "Denuncia existe"
CURRENT=$(echo "$RESP" | jq -c '.[0].evidencia_urls // []')
det "Evidencias actuales: $(echo "$CURRENT" | jq 'length')"

# =============================================================================
#  MODO LIMPIAR
# =============================================================================
if [ "$LIMPIAR" -eq 1 ]; then
  head "Limpiando archivos PoC previos"
  LIST=$(curl -sS --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Content-Type: application/json" \
    --data "{\"prefix\":\"$DENUNCIA_ID/\",\"limit\":100,\"offset\":0}" \
    "$SB/storage/v1/object/list/$BUCKET" 2>/dev/null | \
    jq -r '.[] | select(.name | (startswith("poc-") or startswith("luishino-") or startswith("Luishi"))) | .name')
  if [ -z "$LIST" ]; then
    warn "No hay archivos PoC en $DENUNCIA_ID/"
  else
    echo "$LIST" | while read -r f; do
      [ -z "$f" ] && continue
      # URL-encode del nombre
      ENC=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$f" 2>/dev/null || echo "$f")
      CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
        -X DELETE -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
        "$SB/storage/v1/object/$BUCKET/$DENUNCIA_ID/$ENC" 2>/dev/null || echo "000")
      if [ "$CODE" = "200" ] || [ "$CODE" = "204" ]; then
        ok "Borrado: $f (HTTP $CODE)"
      else
        err "Fallo al borrar $f (HTTP $CODE)"
      fi
    done
    # Revertir evidencia_urls
    NUEVO=$(echo "$CURRENT" | jq '[.[] | select((.name | startswith("poc-") or startswith("luishino-") or startswith("Luishi")) | not)]')
    curl -sS -o /dev/null -X PATCH \
      -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
      -H "Content-Type: application/json" \
      --data "{\"evidencia_urls\": $NUEVO}" \
      "$SB/rest/v1/$TABLE?id=eq.$DENUNCIA_ID" 2>/dev/null
    ok "evidencia_urls revertido"
  fi
  exit 0
fi

# =============================================================================
head "1. Crear imagen PoC firmada"
# =============================================================================
mkdir -p "$OUTDIR/poc"
TS=$(date -u +%Y%m%dT%H%M%SZ)
IMG_LOCAL="$OUTDIR/poc/${FIRMA_SLUG}-${TS}.png"

TEXTO="POC - $FIRMA
$TS
NO ES EVIDENCIA REAL
Denuncia: ${DENUNCIA_ID:0:8}..."

# Intentar crear imagen con texto (ImageMagick)
CREADA=0
if command -v convert >/dev/null 2>&1; then
  convert -size 600x400 xc:white \
    -fill "#4a148c" -draw "rectangle 0,0 600,60" \
    -fill white -pointsize 28 -gravity north -annotate +0+15 "$FIRMA" \
    -fill black -pointsize 16 -gravity center \
    -annotate +0+0 "$TEXTO" \
    "$IMG_LOCAL" 2>/dev/null && CREADA=1
  [ "$CREADA" -eq 1 ] && ok "Imagen creada (ImageMagick): $IMG_LOCAL"
elif command -v magick >/dev/null 2>&1; then
  magick -size 600x400 xc:white \
    -fill "#4a148c" -draw "rectangle 0,0 600,60" \
    -fill white -pointsize 28 -gravity north -annotate +0+15 "$FIRMA" \
    -fill black -pointsize 16 -gravity center \
    -annotate +0+0 "$TEXTO" \
    "$IMG_LOCAL" 2>/dev/null && CREADA=1
  [ "$CREADA" -eq 1 ] && ok "Imagen creada (magick): $IMG_LOCAL"
fi

if [ "$CREADA" -eq 0 ]; then
  # Fallback: generar PNG con Python (sin ImageMagick)
  warn "ImageMagick no instalado. Generando PNG con Python..."
  python3 - "$IMG_LOCAL" "$FIRMA" "$TS" "$DENUNCIA_ID" <<'PYEOF' 2>/dev/null && CREADA=1
import sys, struct, zlib

out, firma, ts, den = sys.argv[1:5]

# PNG 600x400 con texto "dibujado" (rectángulos simples, sin fuentes)
W, H = 600, 400
px = [[(255, 255, 255)] * W for _ in range(H)]

# Barra superior morada (60 px)
for y in range(60):
    for x in range(W):
        px[y][x] = (74, 20, 140)

# Barra inferior gris
for y in range(H-40, H):
    for x in range(W):
        px[y][x] = (240, 240, 240)

# "Firma" como barras negras (representación simple de texto)
# Cada letra = 20x30 px
def barra(x0, y0, w=20, h=30):
    for y in range(y0, min(y0+h, H)):
        for x in range(x0, min(x0+w, W)):
            px[y][x] = (0, 0, 0)

# Dibujar "LUISHINO" con barras (10 letras × 25 px)
x = 40
for _ in "LUISHINO":
    barra(x, 200)
    x += 30

# Serializar PNG
raw = b""
for y in range(H):
    raw += b"\x00"
    for x in range(W):
        raw += bytes(px[y][x])

def chunk(t, d):
    c = t + d
    return struct.pack(">I", len(d)) + c + struct.pack(">I", zlib.crc32(c) & 0xffffffff)

png = b"\x89PNG\r\n\x1a\n"
png += chunk(b"IHDR", struct.pack(">IIBBBBB", W, H, 8, 2, 0, 0, 0))
png += chunk(b"IDAT", zlib.compress(raw, 9))
png += chunk(b"IEND", b"")
open(out, "wb").write(png)
PYEOF
  [ "$CREADA" -eq 1 ] && ok "Imagen creada (Python): $IMG_LOCAL"
fi

if [ "$CREADA" -eq 0 ]; then
  err "No se pudo crear imagen. ¿Instala ImageMagick: sudo apt install imagemagick?"
  exit 1
fi

SZ=$(stat -c%s "$IMG_LOCAL" 2>/dev/null || stat -f%z "$IMG_LOCAL" 2>/dev/null || echo 0)
HASH=$(sha256sum "$IMG_LOCAL" | awk '{print $1}')
det "Tamaño: $SZ bytes"
det "SHA256: $HASH"

# =============================================================================
head "2. Subir al bucket (nombre ASCII-safe)"
# =============================================================================
UUID=$(python3 -c "import uuid; print(uuid.uuid4())" 2>/dev/null || echo "$(date +%s)-$RANDOM")
# Nombre ASCII puro: slug + uuid + .png
OBJ_NAME="${FIRMA_SLUG}-${UUID}.png"
OBJ_PATH="$DENUNCIA_ID/$OBJ_NAME"
UPLOAD_URL="$SB/storage/v1/object/$BUCKET/$OBJ_PATH"

log "Destino: $OBJ_PATH"
det "Nombre ASCII: $OBJ_NAME (sin ñ, sin acentos)"

if [ "$DRY_RUN" -eq 1 ]; then
  warn "DRY-RUN: no se sube"
else
  CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
    -X POST \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Content-Type: image/png" \
    -H "x-upsert: false" \
    --data-binary "@$IMG_LOCAL" \
    "$UPLOAD_URL" 2>/dev/null || echo "000")
  if [ "$CODE" = "200" ] || [ "$CODE" = "201" ]; then
    ok "Subida OK (HTTP $CODE)"
  else
    err "Fallo al subir (HTTP $CODE)"
    det "Posible causa: nombre con caracteres no-ASCII o bucket sin permisos"
    exit 1
  fi
fi

# =============================================================================
head "3. Asociar a la denuncia"
# =============================================================================
NUEVA=$(cat <<EOF
{
  "name": "$OBJ_NAME",
  "path": "$OBJ_PATH",
  "type": "image/png"
}
EOF
)
NUEVO_ARRAY=$(echo "$CURRENT" | jq --argjson new "$NUEVA" '. + [$new]')

if [ "$DRY_RUN" -eq 1 ]; then
  warn "DRY-RUN: no se asocia"
elif [ "$CONFIRMAR" -ne 1 ]; then
  warn "Falta --confirmar. Archivo subido pero NO asociado."
  warn "Para asociar: bash poc-5.sh --confirmar"
  warn "Para limpiar:  bash poc-5.sh --limpiar"
  exit 0
else
  CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
    -X PATCH \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Content-Type: application/json" \
    -H "Prefer: return=representation" \
    --data "{\"evidencia_urls\": $NUEVO_ARRAY}" \
    "$SB/rest/v1/$TABLE?id=eq.$DENUNCIA_ID" 2>/dev/null || echo "000")
  if [ "$CODE" = "200" ] || [ "$CODE" = "204" ]; then
    ok "Asociación OK (HTTP $CODE)"
  else
    err "Fallo al asociar (HTTP $CODE)"
    warn "Archivo huérfano. Limpia con: bash poc-5.sh --limpiar"
    exit 1
  fi
fi

# =============================================================================
head "4. Verificación"
# =============================================================================
RESP2=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  "$SB/rest/v1/$TABLE?select=id,evidencia_urls&id=eq.$DENUNCIA_ID")
N_EV=$(echo "$RESP2" | jq -r '.[0].evidencia_urls | length' 2>/dev/null || echo 0)
ok "Evidencias asociadas: $N_EV"
echo "$RESP2" | jq .

# =============================================================================
head "5. Resultado"
# =============================================================================
if [ "$N_EV" -gt 0 ]; then
  ok "✅ H-11 CONFIRMADO: escritura anónima en bucket + tabla"
  echo
  echo "Evidencia PoC firmada por '$FIRMA':"
  echo "  Archivo: $OBJ_PATH"
  echo "  SHA256:  $HASH"
  echo "  Tamaño:  $SZ bytes"
  echo
  echo "URL pública:"
  echo "  $SB/storage/v1/object/public/$BUCKET/$OBJ_PATH"
  echo
  echo "Para limpiar: bash poc-5.sh --limpiar"
else
  warn "Asociación no confirmada."
fi
