#!/usr/bin/env bash
# =============================================================================
#  descargar-evidencias.sh — Descarga y relaciona evidencia con denuncias
#  Uso: bash descargar-evidencias.sh [--dry-run] [--max N] [--no-thumbs]
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="$SCRIPT_DIR/.env"
[ ! -f "$ENV_FILE" ] && { echo "[x] No existe $ENV_FILE" >&2; exit 1; }

set -a; source "$ENV_FILE"; set +a
: "${SB:?Falta SB en .env}"
: "${KEY:?Falta KEY en .env}"

TIMEOUT="${TIMEOUT:-30}"
OUTDIR="${OUTDIR:-$SCRIPT_DIR/out}"
EVDDIR="${EVDDIR:-$SCRIPT_DIR/evidence}"
THUMBDIR="${THUMBDIR:-$SCRIPT_DIR/thumbnails}"
BUCKET="${BUCKET:-evidencias}"
RATE_LIMIT_MS="${RATE_LIMIT_MS:-200}"
MAX_DESCARGAS="${MAX_DESCARGAS:-0}"
DRY_RUN=0
HACER_THUMBS=1

for arg in "$@"; do
  case "$arg" in
    --dry-run)     DRY_RUN=1 ;;
    --max)         shift; MAX_DESCARGAS="${1:-0}" ;;
    --no-thumbs)   HACER_THUMBS=0 ;;
    --help|-h)     echo "Uso: bash $0 [--dry-run] [--max N] [--no-thumbs]"; exit 0 ;;
  esac
  [ "$arg" = "--max" ] && shift
done

mkdir -p "$OUTDIR" "$EVDDIR" "$THUMBDIR" "$OUTDIR/relaciones" 2>/dev/null || true

C_GRN='\033[0;32m'; C_YEL='\033[0;33m'; C_RED='\033[0;31m'
C_CYN='\033[0;36m'; C_BLD='\033[1m';   C_RST='\033[0m'; C_DIM='\033[2m'

LOG_FILE="$OUTDIR/descarga-evidencias.txt"
: > "$LOG_FILE"

_emit() { printf '%b\n' "$1" | tee -a "$LOG_FILE"; }
log()  { _emit "${C_CYN}[i]${C_RST} $*"; }
ok()   { _emit "${C_GRN}[+]${C_RST} $*"; }
warn() { _emit "${C_YEL}[!]${C_RST} $*"; }
err()  { _emit "${C_RED}[x]${C_RST} $*"; }
head() { _emit "\n${C_BLD}${C_CYN}═══ $* ═══${C_RST}"; }
det()  { _emit "${C_DIM}    $*${C_RST}"; }

throttle() {
  [ "$RATE_LIMIT_MS" -gt 0 ] && sleep "$(awk "BEGIN{printf \"%.3f\", $RATE_LIMIT_MS/1000}")" 2>/dev/null || true
}

sha256() {
  if [ -f "$1" ]; then
    sha256sum "$1" 2>/dev/null | awk '{print $1}' || \
      shasum -a 256 "$1" 2>/dev/null | awk '{print $1}' || echo "?"
  else
    echo "?"
  fi
}

human_size() {
  local b="${1:-0}"
  [[ ! "$b" =~ ^[0-9]+$ ]] && { echo "?"; return; }
  awk -v b="$b" 'BEGIN{
    split("B KB MB GB", u, " "); i=1;
    while (b>=1024 && i<4) { b/=1024; i++ }
    printf "%.1f%s\n", b, u[i]
  }'
}

# =============================================================================
head "0. Validación"
# =============================================================================
log "SB        = $SB"
log "BUCKET    = $BUCKET"
log "EVDDIR    = $EVDDIR"
log "MAX_DESC  = $MAX_DESCARGAS (0=sin límite)"
log "DRY-RUN   = $DRY_RUN"
[ "$DRY_RUN" -eq 1 ] && warn "MODO DRY-RUN: no se descargará nada"

# =============================================================================
head "1. Leer denuncias desde Supabase"
# =============================================================================
DEN_JSON="$OUTDIR/tablas/denuncias.json"
if [ ! -f "$DEN_JSON" ]; then
  log "No existe $DEN_JSON, descargando..."
  curl -sS --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    "$SB/rest/v1/denuncias?select=*&limit=1000" > "$DEN_JSON" 2>/dev/null
fi

N_DEN=$(jq 'length' "$DEN_JSON" 2>/dev/null || echo 0)
ok "Denuncias cargadas: $N_DEN"

# =============================================================================
head "2. Generar manifiesto de descargas"
# =============================================================================
MANIFEST="$OUTDIR/relaciones/manifiesto.tsv"
: > "$MANIFEST"
printf 'id_denuncia\tcategoria\tcreated_at\tarchivo_original\tpath_storage\ttipo_mime\n' >> "$MANIFEST"

TOTAL_DESCARGAS=0
jq -r '.[] | .id as $id | .categoria as $cat | .created_at as $ca |
  (.evidencia_urls // [])[]? |
  "\($id)\t\($cat // "")\t\($ca // "")\t\(.name)\t\(.path)\t\(.type)"' \
  "$DEN_JSON" 2>/dev/null >> "$MANIFEST"

TOTAL_LINEAS=$(($(wc -l < "$MANIFEST" 2>/dev/null || echo 1) - 1))
ok "Evidencias a descargar: $TOTAL_LINEAS"
det "Manifiesto: $MANIFEST"

# =============================================================================
head "3. Descargar evidencias"
# =============================================================================
COUNT=0; OK=0; FAIL=0; SKIP=0
MANIFEST_FINAL="$OUTDIR/relaciones/manifiesto_final.tsv"
: > "$MANIFEST_FINAL"
printf 'id_denuncia\tarchivo_original\tpath_storage\tarchivo_local\ttamano_bytes\tsha256\tmime\n' >> "$MANIFEST_FINAL"

while IFS=$'\t' read -r id cat ca name path mime; do
  [ -z "$path" ] && continue
  [ "$path" = "path_storage" ] && continue
  COUNT=$((COUNT+1))

  if [ "$MAX_DESCARGAS" -gt 0 ] && [ "$COUNT" -gt "$MAX_DESCARGAS" ]; then
    warn "Límite alcanzado ($MAX_DESCARGAS). Deteniendo."
    break
  fi

  # Sanitizar nombre (evitar path traversal)
  SAFE_NAME=$(echo "$name" | tr '/ ' '__' | tr -cd 'A-Za-z0-9._-')
  DEST="$EVDDIR/${id}__${SAFE_NAME}"

  if [ -f "$DEST" ]; then
    SZ=$(stat -c%s "$DEST" 2>/dev/null || stat -f%z "$DEST" 2>/dev/null || echo 0)
    H=$(sha256 "$DEST")
    ok "[$COUNT/$TOTAL_LINEAS] Ya existe: $(basename "$DEST")  ($(human_size "$SZ"))"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$name" "$path" "$(basename "$DEST")" "$SZ" "$H" "$mime" >> "$MANIFEST_FINAL"
    SKIP=$((SKIP+1))
    OK=$((OK+1))
    continue
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    log "[$COUNT/$TOTAL_LINEAS] [DRY-RUN] $path → $DEST"
    continue
  fi

  log "[$COUNT/$TOTAL_LINEAS] $path"
  throttle

  # Descargar con URL-encoding del path
  ENCODED_PATH=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$path" 2>/dev/null || echo "$path")
  HTTP_CODE=$(curl -sSL --max-time 120 \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -o "$DEST" -w '%{http_code}' \
    "$SB/storage/v1/object/$BUCKET/$ENCODED_PATH" 2>/dev/null || echo "000")

  if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "206" ]; then
    SZ=$(stat -c%s "$DEST" 2>/dev/null || stat -f%z "$DEST" 2>/dev/null || echo 0)
    H=$(sha256 "$DEST")
    MIME_DET=$(file --mime-type -b "$DEST" 2>/dev/null || echo "?")
    ok "  OK ($(human_size "$SZ"))  sha256:${H:0:12}  $MIME_DET"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$name" "$path" "$(basename "$DEST")" "$SZ" "$H" "$MIME_DET" >> "$MANIFEST_FINAL"
    OK=$((OK+1))
  else
    warn "  FALLÓ (HTTP $HTTP_CODE)"
    [ -f "$DEST" ] && rm -f "$DEST"
    FAIL=$((FAIL+1))
  fi
done < "$MANIFEST"

head "4. Resumen de descargas"
ok "Descargadas: $OK"
[ "$SKIP" -gt 0 ] && ok "Ya existían: $SKIP"
[ "$FAIL" -gt 0 ] && warn "Fallidas:   $FAIL"
det "Manifiesto final: $MANIFEST_FINAL"

# =============================================================================
head "5. Miniaturas (opcional)"
# =============================================================================
if [ "$HACER_THUMBS" -eq 1 ] && [ "$DRY_RUN" -eq 0 ]; then
  if ! command -v convert >/dev/null 2>&1 && ! command -v magick >/dev/null 2>&1; then
    warn "ImageMagick no instalado. Saltando miniaturas."
  else
    N_THUMBS=0
    while IFS= read -r f; do
      MIME=$(file --mime-type -b "$f" 2>/dev/null || echo "?")
      [[ "$MIME" != image/* ]] && continue
      DEST_T="$THUMBDIR/$(basename "$f")"
      if command -v magick >/dev/null 2>&1; then
        magick "$f" -resize 200x200 "$DEST_T" 2>/dev/null && N_THUMBS=$((N_THUMBS+1)) || true
      else
        convert "$f" -resize 200x200 "$DEST_T" 2>/dev/null && N_THUMBS=$((N_THUMBS+1)) || true
      fi
    done < <(find "$EVDDIR" -type f 2>/dev/null)
    ok "Miniaturas generadas: $N_THUMBS en $THUMBDIR/"
  fi
fi

# =============================================================================
head "6. Generar reporte HTML con galería relacionada"
# =============================================================================
REPORT_REL="$OUTDIR/relaciones/reporte-relacionado.html"
{
cat <<'HTML'
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="UTF-8">
<title>Relación Denuncias ↔ Evidencias</title>
<style>
  body { font-family: system-ui, sans-serif; max-width: 1400px; margin: 2em auto; padding: 0 1em; background: #f5f5f5; }
  h1 { color: #4a148c; border-bottom: 3px solid #4a148c; }
  h2 { color: #6a1b9a; margin-top: 2em; background: #fff; padding: .5em 1em; border-left: 4px solid #6a1b9a; }
  .denuncia { background: #fff; margin: 1em 0; padding: 1em; border-radius: 8px; box-shadow: 0 2px 4px rgba(0,0,0,.1); }
  .meta { color: #666; font-size: .9em; margin-bottom: .5em; }
  .meta code { background: #eee; padding: .1em .3em; border-radius: 3px; }
  .desc { background: #fafafa; padding: .5em; border-left: 3px solid #ddd; margin: .5em 0; font-size: .9em; max-height: 150px; overflow-y: auto; }
  .galeria { display: grid; grid-template-columns: repeat(auto-fill, minmax(200px, 1fr)); gap: 1em; margin-top: 1em; }
  .foto { background: #f9f9f9; border: 1px solid #ddd; border-radius: 4px; padding: .5em; text-align: center; }
  .foto img { max-width: 100%; max-height: 180px; border-radius: 4px; cursor: pointer; }
  .foto .nombre { font-size: .75em; color: #666; word-break: break-all; margin-top: .3em; }
  .foto .hash { font-size: .7em; color: #999; font-family: monospace; }
  .sin-ev { color: #999; font-style: italic; padding: 1em; }
  .stats { background: #e8f5e9; padding: 1em; border-left: 4px solid #4caf50; margin: 1em 0; }
  .footer { text-align: center; color: #777; margin-top: 3em; padding-top: 1em; border-top: 1px solid #ddd; font-size: .85em; }
</style>
</head>
<body>
<h1>Relación Denuncias ↔ Evidencias</h1>
HTML
echo "<div class='stats'>"
echo "<p><strong>Total denuncias:</strong> $N_DEN</p>"
echo "<p><strong>Evidencias descargadas:</strong> $OK</p>"
echo "<p><strong>Fecha:</strong> $(date -u +%Y-%m-%dT%H:%M:%SZ)</p>"
echo "</div>"

# Iterar denuncias
jq -r '.[] | @base64' "$DEN_JSON" 2>/dev/null | while read -r b64; do
  DEN=$(echo "$b64" | base64 -d 2>/dev/null)
  ID=$(echo "$DEN" | jq -r '.id')
  CAT=$(echo "$DEN" | jq -r '.categoria // ""')
  DESC=$(echo "$DEN" | jq -r '.descripcion // ""')
  UBI=$(echo "$DEN" | jq -r '.ubicacion // ""')
  CA=$(echo "$DEN" | jq -r '.created_at // ""')
  N_EV=$(echo "$DEN" | jq -r '(.evidencia_urls // []) | length')

  echo "<div class='denuncia'>"
  echo "<h2>Denuncia <code>$ID</code></h2>"
  echo "<div class='meta'>"
  echo "<p><strong>Categoría:</strong> $CAT · <strong>Creada:</strong> $CA · <strong>Ubicación:</strong> $UBI · <strong>Evidencias:</strong> $N_EV</p>"
  echo "</div>"
  echo "<div class='desc'><strong>Descripción:</strong><br>$(echo "$DESC" | head -c 500 | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')...</div>"

  if [ "$N_EV" -gt 0 ]; then
    echo "<div class='galeria'>"
    echo "$DEN" | jq -r '.evidencia_urls[]? | "\(.name)\t\(.path)"' 2>/dev/null | \
    while IFS=$'\t' read -r name path; do
      SAFE_NAME=$(echo "$name" | tr '/ ' '__' | tr -cd 'A-Za-z0-9._-')
      LOCAL="$EVDDIR/${ID}__${SAFE_NAME}"
      if [ -f "$LOCAL" ]; then
        H=$(sha256 "$LOCAL")
        SZ=$(stat -c%s "$LOCAL" 2>/dev/null || stat -f%z "$LOCAL" 2>/dev/null || echo 0)
        echo "<div class='foto'>"
        echo "  <a href='../../evidence/$(basename "$LOCAL")' target='_blank'>"
        echo "    <img src='../../evidence/$(basename "$LOCAL")' alt='$(echo "$name" | sed 's/&/\&amp;/g; s/</\&lt;/g')'>"
        echo "  </a>"
        echo "  <div class='nombre'>$(echo "$name" | sed 's/&/\&amp;/g; s/</\&lt;/g')</div>"
        echo "  <div class='nombre'>$(human_size "$SZ")</div>"
        echo "  <div class='hash'>${H:0:16}...</div>"
        echo "</div>"
      else
        echo "<div class='foto' style='opacity:.5'>"
        echo "  <div class='nombre'>⚠ No descargada</div>"
        echo "  <div class='nombre'>$(echo "$name" | sed 's/&/\&amp;/g; s/</\&lt;/g')</div>"
        echo "</div>"
      fi
    done
    echo "</div>"
  else
    echo "<div class='sin-ev'>Sin evidencias asociadas</div>"
  fi
  echo "</div>"
done

cat <<'HTML'
<div class="footer">
Reporte generado por descargar-evidencias.sh — Divulgación responsable
</div>
</body>
</html>
HTML
} > "$REPORT_REL"

ok "Reporte HTML: $REPORT_REL"

# =============================================================================
head "7. Resumen final"
# =============================================================================
TOTAL_BYTES=$(find "$EVDDIR" -type f -exec stat -c%s {} \; 2>/dev/null | awk '{s+=$1} END{print s+0}')
echo "Denuncias:         $N_DEN"
echo "Evidencias OK:     $OK"
echo "Evidencias fallo:  $FAIL"
echo "Ya existían:       $SKIP"
echo "Tamaño total:      $(human_size "$TOTAL_BYTES")"
echo "Directorio:        $EVDDIR"
echo "Manifiesto:        $MANIFEST_FINAL"
echo "Reporte HTML:      $REPORT_REL"
echo
echo "Para ver el reporte:"
echo "  xdg-open $REPORT_REL    # Linux"
echo "  open $REPORT_REL        # macOS"
