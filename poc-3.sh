#!/usr/bin/env bash
# =============================================================================
#  crear-evidencia-poc.sh — Crea y asocia evidencia PoC a una denuncia
#  Uso: bash crear-evidencia-poc.sh [--dry-run] [--confirmar]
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

DRY_RUN=0; CONFIRMAR=0
for arg in "$@"; do
  case "$arg" in
    --dry-run)    DRY_RUN=1 ;;
    --confirmar)  CONFIRMAR=1 ;;
    --help|-h)    echo "Uso: bash $0 [--dry-run] [--confirmar]"; exit 0 ;;
  esac
done

C_GRN='\033[0;32m'; C_YEL='\033[0;33m'; C_RED='\033[0;31m'
C_CYN='\033[0;36m'; C_BLD='\033[1m';   C_RST='\033[0m'; C_DIM='\033[2m'
log()  { printf "${C_CYN}[i]${C_RST} %s\n" "$*"; }
ok()   { printf "${C_GRN}[+]${C_RST} %s\n" "$*"; }
warn() { printf "${C_YEL}[!]${C_RST} %s\n" "$*"; }
err()  { printf "${C_RED}[x]${C_RST} %s\n" "$*" >&2; }
head() { printf "\n${C_BLD}${C_CYN}═══ %s ═══${C_RST}\n" "$*"; }
det()  { printf "${C_DIM}    %s${C_RST}\n" "$*"; }

# =============================================================================
head "0. Verificación previa"
# =============================================================================
log "Denuncia ID: $DENUNCIA_ID"
log "Bucket:      $BUCKET"
log "DRY-RUN:     $DRY_RUN"

# Confirmar que la denuncia existe
RESP=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  "$SB/rest/v1/$TABLE?select=id,categoria,evidencia_urls&id=eq.$DENUNCIA_ID")
N=$(echo "$RESP" | jq 'length' 2>/dev/null || echo 0)
[ "$N" -eq 0 ] && { err "Denuncia $DENUNCIA_ID no encontrada"; exit 1; }
ok "Denuncia existe"
det "Categoría: $(echo "$RESP" | jq -r '.[0].categoria')"
det "Evidencias actuales: $(echo "$RESP" | jq -r '.[0].evidencia_urls | length')"

# =============================================================================
head "1. Crear imagen de prueba"
# =============================================================================
mkdir -p "$OUTDIR/poc"
IMG_LOCAL="$OUTDIR/poc/poc-evidencia-$(date +%s).png"

# Crear PNG 400x300 con texto (usa ImageMagick si está)
if command -v convert >/dev/null 2>&1; then
  convert -size 400x300 xc:lightblue \
    -pointsize 24 -fill black -gravity center \
    -annotate +0+0 "POC EVIDENCIA\n$(date -u +%Y-%m-%dT%H:%M:%SZ)\nNO ES EVIDENCIA REAL" \
    "$IMG_LOCAL" 2>/dev/null && ok "Imagen creada (ImageMagick): $IMG_LOCAL"
elif command -v magick >/dev/null 2>&1; then
  magick -size 400x300 xc:lightblue \
    -pointsize 24 -fill black -gravity center \
    -annotate +0+0 "POC EVIDENCIA\n$(date -u +%Y-%m-%dT%H:%M:%SZ)\nNO ES EVIDENCIA REAL" \
    "$IMG_LOCAL" 2>/dev/null && ok "Imagen creada (magick): $IMG_LOCAL"
else
  # Fallback: PNG 1x1 base64
  echo "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==" | \
    base64 -d > "$IMG_LOCAL" && ok "Imagen 1x1 creada (fallback): $IMG_LOCAL"
fi

SZ=$(stat -c%s "$IMG_LOCAL" 2>/dev/null || stat -f%z "$IMG_LOCAL" 2>/dev/null || echo 0)
det "Tamaño: $SZ bytes"
det "SHA256: $(sha256sum "$IMG_LOCAL" | awk '{print $1}')"

# =============================================================================
head "2. Subir al bucket"
# =============================================================================
UUID=$(python3 -c "import uuid; print(uuid.uuid4())" 2>/dev/null || echo "$(date +%s)-$RANDOM")
OBJ_PATH="$DENUNCIA_ID/poc-${UUID}.png"
UPLOAD_URL="$SB/storage/v1/object/$BUCKET/$OBJ_PATH"

log "Destino: $OBJ_PATH"

if [ "$DRY_RUN" -eq 1 ]; then
  warn "DRY-RUN: no se sube nada"
  det "curl -X POST -H 'apikey: ...' -H 'Content-Type: image/png' --data-binary @$IMG_LOCAL '$UPLOAD_URL'"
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
head "3. Asociar a la denuncia (PATCH evidencia_urls)"
# =============================================================================
NUEVA_EVIDENCIA=$(cat <<EOF
{
  "name": "$(basename "$IMG_LOCAL")",
  "path": "$OBJ_PATH",
  "type": "image/png"
}
EOF
)

# Leer evidencia_urls actuales
CURRENT=$(echo "$RESP" | jq -c '.[0].evidencia_urls // []')
NUEVO_ARRAY=$(echo "$CURRENT" | jq --argjson new "$NUEVA_EVIDENCIA" '. + [$new]')

log "Nuevo array de evidencia_urls:"
det "$NUEVO_ARRAY"

if [ "$DRY_RUN" -eq 1 ]; then
  warn "DRY-RUN: no se asocia"
  det "PATCH $SB/rest/v1/$TABLE?id=eq.$DENUNCIA_ID con evidencia_urls=$NUEVO_ARRAY"
else
  if [ "$CONFIRMAR" -ne 1 ]; then
    warn "Para asociar de verdad, ejecuta con --confirmar"
    exit 0
  fi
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
    err "Fallo al asociar (HTTP $CODE) — ¿RLS de escritura deshabilitado?"
  fi
fi

# =============================================================================
head "4. Verificación"
# =============================================================================
RESP2=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  "$SB/rest/v1/$TABLE?select=id,evidencia_urls&id=eq.$DENUNCIA_ID")
N_EV=$(echo "$RESP2" | jq -r '.[0].evidencia_urls | length' 2>/dev/null || echo 0)
ok "Evidencias asociadas ahora: $N_EV"

# =============================================================================
head "5. Limpieza (recomendada)"
# =============================================================================
echo "Para eliminar la evidencia PoC:"
echo
echo "  # 1. Borrar archivo del bucket"
echo "  curl -X DELETE -H 'apikey: \$KEY' -H 'Authorization: Bearer \$KEY' \\"
echo "    '$SB/storage/v1/object/$BUCKET/$OBJ_PATH'"
echo
echo "  # 2. Revertir evidencia_urls"
echo "  curl -X PATCH -H 'apikey: \$KEY' -H 'Authorization: Bearer \$KEY' \\"
echo "    -H 'Content-Type: application/json' \\"
echo "    --data '{\"evidencia_urls\": $CURRENT}' \\"
echo "    '$SB/rest/v1/$TABLE?id=eq.$DENUNCIA_ID'"
