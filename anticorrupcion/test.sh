#!/usr/bin/env bash
# =============================================================================
#  cazar-denuncias.sh v3.0 — Volcado DETALLADO de todas las fuentes
#  Uso: bash cazar-denuncias.sh [--quiet] [--no-ofuscar] [--dump-completo]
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

mkdir -p "$OUTDIR" "$OUTDIR/tablas" "$OUTDIR/buckets" "$OUTDIR/jwts" 2>/dev/null || true

# -----------------------------------------------------------------------------
#  FLAGS
# -----------------------------------------------------------------------------
QUIET=0; OFFUSCAR=1; DUMP_COMPLETO=0
for arg in "$@"; do
  case "$arg" in
    --quiet|-q)        QUIET=1 ;;
    --no-ofuscar)      OFFUSCAR=0 ;;
    --dump-completo)   DUMP_COMPLETO=1 ;;
    --help|-h)         echo "Uso: bash $0 [--quiet] [--no-ofuscar] [--dump-completo]"; exit 0 ;;
  esac
done

if [ "$QUIET" -eq 1 ] || [ ! -t 1 ]; then
  C_GRN=''; C_YEL=''; C_RED=''; C_CYN=''; C_BLD=''; C_RST=''; C_DIM=''
else
  C_GRN='\033[0;32m'; C_YEL='\033[0;33m'; C_RED='\033[0;31m'
  C_CYN='\033[0;36m'; C_BLD='\033[1m';   C_RST='\033[0m'; C_DIM='\033[2m'
fi

LOG_FILE="$OUTDIR/cazar-denuncias.txt"
: > "$LOG_FILE"

log()  { printf "${C_CYN}[i]${C_RST} %s\n" "$*" | tee -a "$LOG_FILE"; }
ok()   { printf "${C_GRN}[+]${C_RST} %s\n" "$*" | tee -a "$LOG_FILE"; }
warn() { printf "${C_YEL}[!]${C_RST} %s\n" "$*" | tee -a "$LOG_FILE"; }
err()  { printf "${C_RED}[x]${C_RST} %s\n" "$*" | tee -a "$LOG_FILE" >&2; }
head() { printf "\n${C_BLD}${C_CYN}═══ %s ═══${C_RST}\n" "$*" | tee -a "$LOG_FILE"; }
det()  { printf "${C_DIM}    %s${C_RST}\n" "$*" | tee -a "$LOG_FILE"; }

ofuscar() {
  [ "$OFFUSCAR" -ne 1 ] && cat && return 0
  sed -E \
    -e 's/(eyJ[A-Za-z0-9_-]{20})[A-Za-z0-9_-]+/\1...[JWT-OFUSC]/g' \
    -e 's/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/[EMAIL-OFUSC]/g' \
    -e 's/(\+591[ -]?)?[67][0-9]{7}/[TEL-OFUSC]/g'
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
#  0. VALIDACIÓN
# =============================================================================
head "0. Validación inicial"
log "SB       = $SB"
log "SB_BASE  = ${SB_BASE:-<no definido>}"
log "KEY      = $(printf '%s' "$KEY" | ofuscar) (${#KEY} chars)"
log "TIMEOUT  = ${TIMEOUT}s"

CODE=$(api_code "denuncias?select=id&limit=1")
[ "$CODE" != "200" ] && { err "KEY inválida (HTTP $CODE)"; exit 1; }
ok "KEY válida"

# =============================================================================
#  1. TABLAS — volcado completo
# =============================================================================
head "1. TABLAS — volcado completo de cada una"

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

    # Columnas
    COLS=$(api "$t?select=*&limit=1" | jq -r 'if type=="array" and length>0 then (.[0]|keys|join(", ")) else "(sin filas)" end' 2>/dev/null)
    det "Columnas: $COLS"

    # Volcar TODAS las filas
    DATOS=$(api "$t?select=*&limit=1000")
    FILAS=$(echo "$DATOS" | jq 'length' 2>/dev/null || echo 0)
    det "Filas volcadas: $FILAS"

    # Guardar JSON completo
    echo "$DATOS" | jq . > "$OUTDIR/tablas/${t}.json" 2>/dev/null || true

    # Guardar TSV legible
    echo "$DATOS" | jq -r '
      if type=="array" and length>0 then
        (.[0] | keys_unsorted) as $cols |
        ($cols | join("\t")),
        (.[] | [.[$cols[]] | tostring] | join("\t"))
      else "sin filas" end
    ' 2>/dev/null > "$OUTDIR/tablas/${t}.tsv" || true

    # Mostrar en pantalla (primeras 20 filas, ofuscado)
    det "--- Primeras filas de '$t' ---"
    echo "$DATOS" | jq -r '
      if type=="array" and length>0 then
        (.[0] | keys_unsorted) as $cols |
        (.[] | to_entries | map("\(.key)=\(.value|tostring)") | join(" | "))
      else "(vacía)" end
    ' 2>/dev/null | head -20 | ofuscar | while IFS= read -r line; do
      det "  $line"
    done

    # Si tiene created_at, ordenar y mostrar última
    if echo "$COLS" | grep -q "created_at"; then
      ULTIMA=$(api "$t?select=*&order=created_at.desc&limit=1" | jq -r '.[0] | "\(.created_at)  \(.id // "?")"' 2>/dev/null)
      det "Última fila: $ULTIMA"
    fi

    TABLES_JSON=$(echo "$TABLES_JSON" | jq --arg t "$t" --arg c "${COUNT:-?}" \
      '. + [{"table":$t,"count":$c}]' 2>/dev/null || echo "$TABLES_JSON")
  fi
done
ok "Tablas accesibles: $FOUND_TABLES"

# =============================================================================
#  2. EDGE FUNCTIONS
# =============================================================================
head "2. EDGE FUNCTIONS — probando 30 nombres"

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
    RESP=$(curl -s --max-time "$TIMEOUT" \
      -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
      "$SB/functions/v1/$f" 2>/dev/null)
    echo "$RESP" | jq . > "$OUTDIR/tablas/func_${f}.json" 2>/dev/null || echo "$RESP" > "$OUTDIR/tablas/func_${f}.json"
    echo "$RESP" | jq . 2>/dev/null | head -30 | ofuscar | while IFS= read -r l; do det "  $l"; done
    FUNCS_JSON=$(echo "$FUNCS_JSON" | jq --arg f "$f" --arg c "$CODE" \
      '. + [{"function":$f,"code":$c}]' 2>/dev/null || echo "$FUNCS_JSON")
  fi
done
ok "Funciones accesibles: $FOUND_FUNCS"

# =============================================================================
#  3. STORAGE BUCKETS
# =============================================================================
head "3. STORAGE BUCKETS — listado completo"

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
    echo "$OUT" | jq -r '.[] | "  \(.name)  (\(.metadata.size // "?") bytes)"' 2>/dev/null | head -50 | tee -a "$LOG_FILE"
    BUCKETS_JSON=$(echo "$BUCKETS_JSON" | jq --arg b "$b" --arg n "$N" \
      '. + [{"bucket":$b,"objects":$n}]' 2>/dev/null || echo "$BUCKETS_JSON")
  fi
done
ok "Buckets con objetos: $FOUND_BUCKETS"

# =============================================================================
#  4. OTROS PROYECTOS SUPABASE
# =============================================================================
head "4. OTROS PROYECTOS SUPABASE"

if [ -n "$SB_BASE" ]; then
  ALL_PROJECTS=$( ( \
    curl -s --max-time "$TIMEOUT" "$SB_BASE/" 2>/dev/null; \
    curl -s --max-time "$TIMEOUT" "$SB_BASE/src/integrations/supabase/client.ts" 2>/dev/null; \
    curl -s --max-time "$TIMEOUT" "$SB_BASE/" 2>/dev/null | grep -oE 'src="[^"]+\.js"' | sed 's/src="//;s/"//' | while read -r js; do curl -s --max-time 8 "$SB_BASE/$js" 2>/dev/null; done \
  ) | grep -oE '[a-z0-9]{20}\.supabase\.co' | sort -u)

  if [ -n "$ALL_PROJECTS" ]; then
    ok "Proyectos encontrados:"
    echo "$ALL_PROJECTS" | while read -r p; do det "  $p"; done
  else
    warn "No se encontraron otros proyectos"
  fi
fi

# =============================================================================
#  5. BACKEND PROPIO
# =============================================================================
head "5. BACKEND PROPIO (endpoints REST)"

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
      # Mostrar headers y body
      BODY=$(curl -s --max-time "$TIMEOUT" "$SB_BASE$p" 2>/dev/null | head -20 | ofuscar)
      [ -n "$BODY" ] && det "  Body: $BODY"
    fi
  done
  ok "Endpoints accesibles: $FOUND_EP"
fi

# =============================================================================
#  6. JWT ENCONTRADOS — decodificados
# =============================================================================
head "6. JWT ENCONTRADOS (decodificados)"

if [ -n "$SB_BASE" ]; then
  log "Buscando JWTs en el frontend..."
  for url in "$SB_BASE/" "$SB_BASE/src/integrations/supabase/client.ts" \
             "$SB_BASE/.env" "$SB_BASE/.env.local" "$SB_BASE/package.json"; do
    throttle
    HITS=$(curl -s --max-time "$TIMEOUT" "$url" 2>/dev/null | \
      grep -oE 'eyJ[A-Za-z0-9_-]{100,}' | sort -u | head -5)
    if [ -n "$HITS" ]; then
      ok "JWT(s) en $url:"
      echo "$HITS" | while read -r jwt; do
        # Guardar JWT completo en archivo separado (NUNCA en pantalla)
        JWT_HASH=$(echo "$jwt" | sha256sum | cut -c1-8)
        echo "$jwt" > "$OUTDIR/jwts/jwt_${JWT_HASH}.txt"
        # Decodificar payload
        PAYLOAD=$(echo "$jwt" | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null || true)
        ROLE=$(echo "$PAYLOAD" | jq -r '.role // "?"' 2>/dev/null || echo "?")
        REF=$(echo "$PAYLOAD" | jq -r '.ref // "?"' 2>/dev/null || echo "?")
        IAT=$(echo "$PAYLOAD" | jq -r '.iat // "?"' 2>/dev/null || echo "?")
        EXP=$(echo "$PAYLOAD" | jq -r '.exp // "?"' 2>/dev/null || echo "?")
        # Fechas legibles
        IAT_H=$(date -u -d "@$IAT" +%Y-%m-%d 2>/dev/null || echo "?")
        EXP_H=$(date -u -d "@$EXP" +%Y-%m-%d 2>/dev/null || echo "?")
        det "  JWT: $(echo "$jwt" | cut -c1-40)... (guardado en jwts/jwt_${JWT_HASH}.txt)"
        det "    role: $ROLE"
        det "    ref:  $REF"
        det "    iat:  $IAT ($IAT_H)"
        det "    exp:  $EXP ($EXP_H)"
        det "    len:  ${#jwt} chars"
      done
    fi
  done
fi

# =============================================================================
#  7. RESUMEN
# =============================================================================
head "7. RESUMEN"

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
ok "Resumen JSON: $OUTDIR/cazar-resumen.json"
ok "Log completo: $LOG_FILE"
ok "Datos en: $OUTDIR/tablas/, $OUTDIR/buckets/, $OUTDIR/jwts/"
