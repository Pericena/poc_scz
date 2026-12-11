#!/usr/bin/env bash
# =============================================================================
#  cazar-denuncias.sh v4.0 — Volcado DETALLADO sin pérdida de datos
#  Uso: bash cazar-denuncias.sh [--quiet] [--no-ofuscar] [--max-filas N]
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
SB_BASE="${SB_BASE:-}"
RATE_LIMIT_MS="${RATE_LIMIT_MS:-100}"
MAX_FILAS="${MAX_FILAS:-50}"

mkdir -p "$OUTDIR" "$OUTDIR/tablas" "$OUTDIR/buckets" "$OUTDIR/jwts" "$OUTDIR/relaciones" 2>/dev/null || true

QUIET=0; OFFUSCAR=1
for arg in "$@"; do
  case "$arg" in
    --quiet|-q)      QUIET=1 ;;
    --no-ofuscar)    OFFUSCAR=0 ;;
    --max-filas)     shift; MAX_FILAS="${1:-50}" ;;
    --help|-h)       echo "Uso: bash $0 [--quiet] [--no-ofuscar] [--max-filas N]"; exit 0 ;;
  esac
  [ "$arg" = "--max-filas" ] && shift
done

if [ "$QUIET" -eq 1 ] || [ ! -t 1 ]; then
  C_GRN=''; C_YEL=''; C_RED=''; C_CYN=''; C_BLD=''; C_RST=''; C_DIM=''
else
  C_GRN='\033[0;32m'; C_YEL='\033[0;33m'; C_RED='\033[0;31m'
  C_CYN='\033[0;36m'; C_BLD='\033[1m';   C_RST='\033[0m'; C_DIM='\033[2m'
fi

LOG_FILE="$OUTDIR/cazar-denuncias.txt"
: > "$LOG_FILE"

# -----------------------------------------------------------------------------
#  LOGGING — sin tee en pipes (evita SIGPIPE)
# -----------------------------------------------------------------------------
_emit() {
  local msg="$1"
  printf '%b\n' "$msg" >> "$LOG_FILE"
  [ "$QUIET" -eq 0 ] && printf '%b\n' "$msg"
}
log()  { _emit "${C_CYN}[i]${C_RST} $*"; }
ok()   { _emit "${C_GRN}[+]${C_RST} $*"; }
warn() { _emit "${C_YEL}[!]${C_RST} $*"; }
err()  { _emit "${C_RED}[x]${C_RST} $*"; }
head() { _emit "\n${C_BLD}${C_CYN}═══ $* ═══${C_RST}"; }
det()  { _emit "${C_DIM}    $*${C_RST}"; }

# Ofuscar (solo para pantalla, NO para archivos)
ofuscar() {
  [ "$OFFUSCAR" -ne 1 ] && cat && return 0
  sed -E \
    -e 's/(eyJ[A-Za-z0-9_-]{20})[A-Za-z0-9_-]+/\1...[JWT]/g' \
    -e 's/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/[EMAIL]/g' \
    -e 's/(\+591[ -]?)?[67][0-9]{7}/[TEL]/g'
}

# Mostrar líneas de un archivo (con ofuscación opcional) — SIN head en pipe
mostrar_archivo() {
  local file="$1" max="${2:-$MAX_FILAS}"
  [ ! -f "$file" ] && return 0
  local i=0
  while IFS= read -r line && [ "$i" -lt "$max" ]; do
    if [ "$OFFUSCAR" -eq 1 ]; then
      printf '%s\n' "$line" | ofuscar | while IFS= read -r l; do det "  $l"; done
    else
      det "  $line"
    fi
    i=$((i+1))
  done < "$file"
  local total
  total=$(wc -l < "$file" 2>/dev/null || echo 0)
  [ "$total" -gt "$max" ] && det "  ... ($((total-max)) líneas más en $file)"
}

throttle() {
  [ "$RATE_LIMIT_MS" -gt 0 ] && sleep "$(awk "BEGIN{printf \"%.3f\", $RATE_LIMIT_MS/1000}")" 2>/dev/null || true
}

api() {
  throttle
  curl -sS --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    "$SB/rest/v1/$1" "${@:2}" 2>/dev/null
}

api_code() {
  throttle
  curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    "$SB/rest/v1/$1" "${@:2}" 2>/dev/null || echo "000"
}

api_count() {
  throttle
  curl -sS -I --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Prefer: count=exact" \
    "$SB/rest/v1/$1" 2>/dev/null \
    | grep -i '^content-range:' | awk -F/ '{print $2}' | tr -d '\r'
}

# =============================================================================
head "0. Validación"
# =============================================================================
log "SB       = $SB"
log "SB_BASE  = ${SB_BASE:-<no definido>}"
log "KEY      = ${KEY:0:30}... (${#KEY} chars)"
log "TIMEOUT  = ${TIMEOUT}s"

CODE=$(api_code "denuncias?select=id&limit=1")
[ "$CODE" != "200" ] && { err "KEY inválida (HTTP $CODE)"; exit 1; }
ok "KEY válida"

# =============================================================================
head "1. TABLAS — volcado completo"
# =============================================================================
TABLAS=(
  denuncias denuncias_archivadas denuncias_pendientes denuncias_borrador
  denuncias_eliminadas denuncias_cerradas denuncias_resueltas denuncias_v2
  solicitudes tramites casos expedientes registros reportes formularios
  usuarios funcionarios evidencias logs auditoria
  denuncias_anticorrupcion denuncias_web denuncias_ciudadanas
  denuncias_publicas denuncia solicitud_denuncia anticorrupcion
  quejas reclamos peticiones recursos consultas
  documentos archivos adjuntos attachments files
  contratos licitaciones informes resoluciones
)

FOUND_TABLES=0
TABLES_JSON="[]"

for t in "${TABLAS[@]}"; do
  CODE=$(api_code "$t?select=*&limit=1")
  if [ "$CODE" = "200" ]; then
    COUNT=$(api_count "$t?select=*")
    ok "TABLA: $t → ${COUNT:-?} filas"
    FOUND_TABLES=$((FOUND_TABLES+1))

    # Guardar JSON completo
    api "$t?select=*&limit=1000" | jq . > "$OUTDIR/tablas/${t}.json" 2>/dev/null || true

    # Columnas
    COLS=$(jq -r 'if type=="array" and length>0 then (.[0]|keys|join(", ")) else "(vacía)" end' "$OUTDIR/tablas/${t}.json" 2>/dev/null)
    det "Columnas: $COLS"

    # Guardar TSV legible
    jq -r '
      if type=="array" and length>0 then
        (.[0] | keys_unsorted) as $c |
        ($c | join("\t")),
        (.[] | [.[$c[]] | tostring] | join("\t"))
      else empty end
    ' "$OUTDIR/tablas/${t}.json" 2>/dev/null > "$OUTDIR/tablas/${t}.tsv" || true

    # Guardar líneas "id | created_at | descripcion[0:80]" para mostrar
    jq -r '.[] | "\(.id // "?")  |  \(.created_at // "?")  |  \((.descripcion // .titulo // .nombre // "")[0:80])"' \
      "$OUTDIR/tablas/${t}.json" 2>/dev/null > "$OUTDIR/tablas/${t}.resumen.txt" || true

    det "--- Filas de '$t' (máx $MAX_FILAS) ---"
    mostrar_archivo "$OUTDIR/tablas/${t}.resumen.txt" "$MAX_FILAS"

    TABLES_JSON=$(echo "$TABLES_JSON" | jq --arg t "$t" --arg c "${COUNT:-?}" \
      '. + [{"table":$t,"count":$c}]' 2>/dev/null || echo "$TABLES_JSON")
  fi
done
ok "Tablas accesibles: $FOUND_TABLES"

# =============================================================================
head "2. EDGE FUNCTIONS"
# =============================================================================
FUNCS=(
  crear-denuncia submit-denuncia nueva-denuncia denuncia create-denuncia
  denuncias crear-solicitud submit crear denuncia-create
  create insert crear_denuncia submit_denuncia listar-denuncias
  get-denuncias obtener-denuncias consultar-denuncias
  admin export dump backup auth login register upload file
)
FOUND_FUNCS=0
FUNCS_JSON="[]"
for f in "${FUNCS[@]}"; do
  throttle
  CODE=$(curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    "$SB/functions/v1/$f" 2>/dev/null || echo "000")
  if [ "$CODE" != "404" ] && [ "$CODE" != "000" ]; then
    ok "FUNCIÓN: $f → HTTP $CODE"
    FOUND_FUNCS=$((FOUND_FUNCS+1))
    curl -s --max-time "$TIMEOUT" \
      -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
      "$SB/functions/v1/$f" 2>/dev/null | jq . > "$OUTDIR/tablas/func_${f}.json" 2>/dev/null || true
    FUNCS_JSON=$(echo "$FUNCS_JSON" | jq --arg f "$f" --arg c "$CODE" \
      '. + [{"function":$f,"code":$c}]' 2>/dev/null || echo "$FUNCS_JSON")
  fi
done
ok "Funciones accesibles: $FOUND_FUNCS"

# =============================================================================
head "3. STORAGE BUCKETS — con objetos y tamaños"
# =============================================================================
BUCKETS=(
  staging inbox pending denuncias_tmp uploads procesamiento cola queue
  evidencias denuncias dumps backups exports
  documentos archivos attachments files
  public private temp
)
FOUND_BUCKETS=0
BUCKETS_JSON="[]"
for b in "${BUCKETS[@]}"; do
  throttle
  OUT=$(curl -sS --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Content-Type: application/json" \
    --data '{"prefix":"","limit":1000,"offset":0}' \
    "$SB/storage/v1/object/list/$b" 2>/dev/null || echo '[]')
  N=$(echo "$OUT" | jq 'length' 2>/dev/null || echo 0)
  if [ "$N" -gt 0 ]; then
    ok "BUCKET: $b → $N objetos"
    FOUND_BUCKETS=$((FOUND_BUCKETS+1))
    echo "$OUT" | jq . > "$OUTDIR/buckets/${b}.json" 2>/dev/null
    # Generar resumen legible
    echo "$OUT" | jq -r '.[] | "\(.name)  |  \((.metadata.size // "?")|tostring) bytes  |  \(.updated_at // "?")"' \
      2>/dev/null > "$OUTDIR/buckets/${b}.resumen.txt" || true
    det "--- Objetos de '$b' (máx $MAX_FILAS) ---"
    mostrar_archivo "$OUTDIR/buckets/${b}.resumen.txt" "$MAX_FILAS"
    BUCKETS_JSON=$(echo "$BUCKETS_JSON" | jq --arg b "$b" --arg n "$N" \
      '. + [{"bucket":$b,"objects":$n}]' 2>/dev/null || echo "$BUCKETS_JSON")
  fi
done
ok "Buckets con objetos: $FOUND_BUCKETS"

# =============================================================================
head "4. RELACIÓN denuncias ↔ evidencias"
# =============================================================================
REL_FILE="$OUTDIR/relaciones/denuncias_evidencias.txt"
: > "$REL_FILE"
if [ -f "$OUTDIR/tablas/denuncias.json" ]; then
  log "Cruzando id de denuncia con archivos en bucket 'evidencias'..."
  # Extraer IDs y evidencia_urls
  jq -r '.[] | "\(.id)\t\((.evidencia_urls // []) | length)"' \
    "$OUTDIR/tablas/denuncias.json" 2>/dev/null > "$OUTDIR/relaciones/_ids.txt" || true
  while IFS=$'\t' read -r id n_ev; do
    [ -z "$id" ] && continue
    echo "DENUNCIA: $id  (evidencias en tabla: $n_ev)" >> "$REL_FILE"
    # Buscar carpeta con ese ID en el bucket evidencias
    if [ -f "$OUTDIR/buckets/evidencias.json" ]; then
      jq -r --arg id "$id" '.[] | select(.name | startswith($id)) | "  → \(.name)"' \
        "$OUTDIR/buckets/evidencias.json" 2>/dev/null >> "$REL_FILE" || true
    fi
    # Extraer evidencia_urls (path + name)
    jq -r --arg id "$id" '.[] | select(.id==$id) | .evidencia_urls[]? | "  · \(.name)  →  \(.path)  [\(.type)]"' \
      "$OUTDIR/tablas/denuncias.json" 2>/dev/null >> "$REL_FILE" || true
    echo "" >> "$REL_FILE"
  done < "$OUTDIR/relaciones/_ids.txt"
  rm -f "$OUTDIR/relaciones/_ids.txt"
  det "Relación guardada en: $REL_FILE"
  mostrar_archivo "$REL_FILE" "$MAX_FILAS"
fi

# =============================================================================
head "5. OTROS PROYECTOS SUPABASE"
# =============================================================================
if [ -n "$SB_BASE" ]; then
  ALL=$( ( \
    curl -s --max-time "$TIMEOUT" "$SB_BASE/" 2>/dev/null; \
    curl -s --max-time "$TIMEOUT" "$SB_BASE/src/integrations/supabase/client.ts" 2>/dev/null; \
    curl -s --max-time "$TIMEOUT" "$SB_BASE/" 2>/dev/null | grep -oE 'src="[^"]+\.js"' | sed 's/src="//;s/"//' | while read -r js; do curl -s --max-time 8 "$SB_BASE/$js" 2>/dev/null; done \
  ) | grep -oE '[a-z0-9]{20}\.supabase\.co' | sort -u)
  if [ -n "$ALL" ]; then
    ok "Proyectos encontrados:"
    echo "$ALL" | while read -r p; do det "  $p"; done
  else
    warn "No se encontraron otros proyectos"
  fi
fi

# =============================================================================
head "6. BACKEND PROPIO (endpoints REST)"
# =============================================================================
if [ -n "$SB_BASE" ]; then
  ENDPOINTS=(
    /api/denuncias /api/v1/denuncias /api/solicitudes /denuncias
    /api/tramites /api/casos /backend/denuncias /rest/denuncias
    /api /api/v1 /swagger.json /openapi.json /api-docs
    /api/health /health /status /.well-known/openapi.json
  )
  FOUND_EP=0
  for p in "${ENDPOINTS[@]}"; do
    throttle
    CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$SB_BASE$p" 2>/dev/null || echo "000")
    if [ "$CODE" != "404" ] && [ "$CODE" != "000" ]; then
      ok "ENDPOINT: $p → HTTP $CODE"
      FOUND_EP=$((FOUND_EP+1))
      # Guardar headers y body
      curl -sI --max-time "$TIMEOUT" "$SB_BASE$p" 2>/dev/null > "$OUTDIR/tablas/ep_$(echo "$p"|tr '/' '_').headers.txt" || true
      curl -s  --max-time "$TIMEOUT" "$SB_BASE$p" 2>/dev/null > "$OUTDIR/tablas/ep_$(echo "$p"|tr '/' '_').body.txt" || true
      BODY=$(cat "$OUTDIR/tablas/ep_$(echo "$p"|tr '/' '_').body.txt" 2>/dev/null)
      [ -n "$BODY" ] && det "  Body: $(echo "$BODY" | head -5 | ofuscar | tr '\n' ' ')"
      # Headers clave
      det "  Headers clave:"
      grep -iE '^(www-authenticate|content-type|x-|server|allow)' \
        "$OUTDIR/tablas/ep_$(echo "$p"|tr '/' '_').headers.txt" 2>/dev/null | while IFS= read -r h; do det "    $h"; done
    fi
  done
  ok "Endpoints accesibles: $FOUND_EP"
fi

# =============================================================================
head "7. JWT ENCONTRADOS — decodificados"
# =============================================================================
if [ -n "$SB_BASE" ]; then
  for url in "$SB_BASE/" "$SB_BASE/src/integrations/supabase/client.ts" \
             "$SB_BASE/.env" "$SB_BASE/.env.local" "$SB_BASE/package.json"; do
    throttle
    curl -s --max-time "$TIMEOUT" "$url" 2>/dev/null > "$OUTDIR/jwts/_source.tmp" || true
    # Extraer JWTs válidos (con 2 puntos y >=100 chars)
    grep -oE 'eyJ[A-Za-z0-9_-]{50,}\.[A-Za-z0-9_-]{50,}\.[A-Za-z0-9_-]{10,}' \
      "$OUTDIR/jwts/_source.tmp" 2>/dev/null | sort -u > "$OUTDIR/jwts/_jwts.tmp" || true
    N=$(wc -l < "$OUTDIR/jwts/_jwts.tmp" 2>/dev/null || echo 0)
    if [ "$N" -gt 0 ]; then
      ok "JWT(s) válidos en $url:"
      while IFS= read -r jwt; do
        HASH=$(echo "$jwt" | sha256sum | cut -c1-8)
        echo "$jwt" > "$OUTDIR/jwts/jwt_${HASH}.txt"
        PAYLOAD=$(echo "$jwt" | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null || true)
        ROLE=$(echo "$PAYLOAD" | jq -r '.role // "?"' 2>/dev/null || echo "?")
        REF=$(echo "$PAYLOAD" | jq -r '.ref // "?"' 2>/dev/null || echo "?")
        IAT=$(echo "$PAYLOAD" | jq -r '.iat // "?"' 2>/dev/null || echo "?")
        EXP=$(echo "$PAYLOAD" | jq -r '.exp // "?"' 2>/dev/null || echo "?")
        IAT_H=$(date -u -d "@$IAT" +%Y-%m-%d 2>/dev/null || echo "?")
        EXP_H=$(date -u -d "@$EXP" +%Y-%m-%d 2>/dev/null || echo "?")
        det "  JWT: ${jwt:0:40}...  (guardado en jwts/jwt_${HASH}.txt)"
        det "    role: $ROLE"
        det "    ref:  $REF"
        det "    iat:  $IAT ($IAT_H)"
        det "    exp:  $EXP ($EXP_H)"
        det "    len:  ${#jwt} chars"
      done < "$OUTDIR/jwts/_jwts.tmp"
    fi
  done
  rm -f "$OUTDIR/jwts/_source.tmp" "$OUTDIR/jwts/_jwts.tmp"
fi

# =============================================================================
head "8. RESUMEN"
# =============================================================================
echo "Tablas accesibles:    $FOUND_TABLES" | tee -a "$LOG_FILE"
echo "Funciones accesibles: $FOUND_FUNCS" | tee -a "$LOG_FILE"
echo "Buckets con objetos:  $FOUND_BUCKETS" | tee -a "$LOG_FILE"

cat > "$OUTDIR/cazar-resumen.json" <<EOF
{
  "timestamp": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "sb": "$SB",
  "sb_base": "${SB_BASE:-}",
  "tables": $TABLES_JSON,
  "functions": $FUNCS_JSON,
  "buckets": $BUCKETS_JSON,
  "found": {
    "tables": $FOUND_TABLES,
    "functions": $FOUND_FUNCS,
    "buckets": $FOUND_BUCKETS
  }
}
EOF
ok "Resumen JSON:   $OUTDIR/cazar-resumen.json"
ok "Log completo:   $LOG_FILE"
ok "Datos en:       $OUTDIR/tablas/, $OUTDIR/buckets/, $OUTDIR/jwts/"
ok "Relaciones:     $OUTDIR/relaciones/denuncias_evidencias.txt"
