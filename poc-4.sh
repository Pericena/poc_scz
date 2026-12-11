#!/usr/bin/env bash
# =============================================================================
#  poc-4.sh — Crea evidencia PoC firmada "Luishiño" y la asocia
#  Uso: bash poc-4.sh [--dry-run] [--confirmar] [--limpiar]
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

# =============================================================================
head "0. Configuración"
# =============================================================================
log "Denuncia ID: $DENUNCIA_ID"
log "Bucket:      $BUCKET"
log "Firma:       $FIRMA"
log "DRY-RUN:     $DRY_RUN"
log "CONFIRMAR:   $CONFIRMAR"
log "LIMPIAR:     $LIMPIAR"

# Verificar denuncia
RESP=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  "$SB/rest/v1/$TABLE?select=id,categoria,evidencia_urls&id=eq.$DENUNCIA_ID")
N=$(echo "$RESP" | jq 'length' 2>/dev/null || echo 0)
[ "$N" -eq 0 ] && { err "Denuncia no encontrada"; exit 1; }
ok "Denuncia existe"
CURRENT=$(echo "$RESP" | jq -c '.[0].evidencia_urls // []')
det "Evidencias actuales: $(echo "$CURRENT" | jq 'length')"

# =============================================================================
#  MODO LIMPIAR: solo borra archivos PoC previos
# =============================================================================
if [ "$LIMPIAR" -eq 1 ]; then
  head "Limpiando archivos PoC previos"
  # Buscar archivos con "poc-" en el path de la denuncia
  LIST=$(curl -sS --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Content-Type: application/json" \
    --data "{\"prefix\":\"$DENUNCIA_ID/\",\"limit\":100,\"offset\":0}" \
    "$SB/storage/v1/object/list/$BUCKET" 2>/dev/null | jq -r '.[] | select(.name | startswith("poc-")) | .name')
  if [ -z "$LIST" ]; then
    warn "No hay archivos PoC en $DENUNCIA_ID/"
  else
    echo "$LIST" | while read -r f; do
      [ -z "$f" ] && continue
      CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
        -X DELETE -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
        "$SB/storage/v1/object/$BUCKET/$DENUNCIA_ID/$f" 2>/dev/null || echo "000")
      if [ "$CODE" = "200" ] || [ "$CODE" = "204" ]; then
        ok "Borrado: $f (HTTP $CODE)"
      else
        err "Fallo al borrar $f (HTTP $CODE)"
      fi
    done
    # Revertir evidencia_urls a lo que había antes (quitar PoC)
    NUEVO=$(echo "$CURRENT" | jq '[.[] | select(.name | startswith("poc-") | not)]')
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
IMG_LOCAL="$OUTDIR/poc/${FIRMA}-${TS}.png"

TEXTO="POC - $FIRMA
$TS
NO ES EVIDENCIA REAL
Denuncia: ${DENUNCIA_ID:0:8}..."

if command -v convert >/dev/null 2>&1; then
  convert -size 600x400 xc:white \
    -fill "#4a148c" -draw "rectangle 0,0 600,60" \
    -fill white -pointsize 28 -gravity north -annotate +0+15 "$FIRMA" \
    -fill black -pointsize 16 -gravity center \
    -annotate +0+0 "$TEXTO" \
    "$IMG_LOCAL" 2>/dev/null && ok "Imagen creada (ImageMagick): $IMG_LOCAL"
elif command -v magick >/dev/null 2>&1; then
  magick -size 600x400 xc:white \
    -fill "#4a148c" -draw "rectangle 0,0 600,60" \
    -fill white -pointsize 28 -gravity north -annotate +0+15 "$FIRMA" \
    -fill black -pointsize 16 -gravity center \
    -annotate +0+0 "$TEXTO" \
    "$IMG_LOCAL" 2>/dev/null && ok "Imagen creada (magick): $IMG_LOCAL"
else
  warn "ImageMagick no instalado. Usando PNG 1x1 (sin firma visible)."
  echo "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" | \
    base64 -d > "$IMG_LOCAL"
  ok "Imagen 1x1 creada: $IMG_LOCAL"
fi

SZ=$(stat -c%s "$IMG_LOCAL" 2>/dev/null || stat -f%z "$IMG_LOCAL" 2>/dev/null || echo 0)
HASH=$(sha256sum "$IMG_LOCAL" | awk '{print $1}')
det "Tamaño: $SZ bytes"
det "SHA256: $HASH"

# =============================================================================
head "2. Subir al bucket"
# =============================================================================
UUID=$(python3 -c "import uuid; print(uuid.uuid4())" 2>/dev/null || echo "$(date +%s)-$RANDOM")
OBJ_PATH="$DENUNCIA_ID/${FIRMA}-${UUID}.png"
UPLOAD_URL="$SB/storage/v1/object/$BUCKET/$OBJ_PATH"

log "Destino: $OBJ_PATH"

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
    exit 1
  fi
fi

# =============================================================================
head "3. Asociar a la denuncia"
# =============================================================================
NUEVA=$(cat <<EOF
{
  "name": "$(basename "$IMG_LOCAL")",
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
  warn "Para asociar: bash poc-4.sh --confirmar"
  warn "Para limpiar:  bash poc-4.sh --limpiar"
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
    warn "Archivo huérfano en bucket. Limpia con: bash poc-4.sh --limpiar"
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
  echo "Para limpiar: bash poc-4.sh --limpiar"
else
  warn "Asociación no confirmada. Verifica permisos de escritura."
fi
