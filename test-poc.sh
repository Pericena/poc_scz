#!/usr/bin/env bash
# =============================================================================
#  poc-script.sh — Auditoría Exhaustiva Supabase + Visor de Evidencias
#  Versión: 7.0.0
#  Autor:   By Luishiño (mejoras v7.0.0)
#  Fecha:   2026
#  Licencia: MIT (uso legítimo únicamente)
# -----------------------------------------------------------------------------
#  ADVERTENCIA LEGAL:
#    Este script puede DESCARGAR archivos de evidencia de un backend Supabase
#    de un tercero. Eso puede constituir delito (Código Penal Boliviano
#    Art. 363 bis y ss., Ley 1768). Úsalo SOLO con autorización escrita o
#    en el marco de divulgación responsable. Por defecto NO descarga.
# =============================================================================
set -uo pipefail

# =============================================================================
#  METADATOS
# =============================================================================
readonly VERSION="7.0.0"
readonly AUTHOR="By Luishiño"
readonly SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly BUILD_DATE="2026-09-17"
readonly SCRIPT_HASH="$(sha256sum "${BASH_SOURCE[0]}" 2>/dev/null | awk '{print $1}' || echo '?')"

# =============================================================================
#  CONFIGURACIÓN POR DEFECTO
# =============================================================================
SB="${SB:-}"
KEY="${KEY:-}"
SB_BASE="${SB_BASE:-}"
TABLE="${TABLE:-denuncias}"
BUCKET="${BUCKET:-evidencias}"
TIMEOUT="${TIMEOUT:-30}"
MAX_DOWNLOADS="${MAX_DOWNLOADS:-0}"
MAX_RETRIES="${MAX_RETRIES:-3}"
BACKOFF_BASE="${BACKOFF_BASE:-1}"
RATE_LIMIT_MS="${RATE_LIMIT_MS:-200}"
OUTDIR="${OUTDIR:-$SCRIPT_DIR/out}"
LOGDIR="${LOGDIR:-$SCRIPT_DIR/logs}"
EVDDIR="${EVDDIR:-$SCRIPT_DIR/evidence}"
THUMBDIR="${THUMBDIR:-$SCRIPT_DIR/thumbnails}"
DUMPDIR="${DUMPDIR:-$SCRIPT_DIR/dump}"

LOG="$LOGDIR/audit.log"
LOG_JSONL="$LOGDIR/audit.jsonl"
REPORT_MD="$OUTDIR/report.md"
REPORT_HTML="$OUTDIR/report.html"
AUTH_FILE="$SCRIPT_DIR/.authorization"

TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
START_TIME="$(date +%s)"

# Flags
INTERACTIVE=0
QUIET=0
VERBOSE=0
PHASES=""
NO_COLOR=0
DOWNLOAD_EVIDENCE=0
MAKE_THUMBS=1
MAKE_HTML=1
EXPORT_CSV=1
DRY_RUN=0
STRICT=0
OFFUSCATE=1
SELF_TEST=0

# =============================================================================
#  COLORES (compatibles macOS/Linux)
# =============================================================================
if [ -t 1 ] && [ "${NO_COLOR:-0}" -eq 0 ]; then
  C_RED='\033[0;31m'; C_GRN='\033[0;32m'; C_YEL='\033[0;33m'
  C_BLU='\033[0;34m'; C_MAG='\033[0;35m'; C_CYN='\033[0;36m'
  C_BLD='\033[1m';   C_RST='\033[0m';   C_DIM='\033[2m'
else
  C_RED=''; C_GRN=''; C_YEL=''; C_BLU=''; C_MAG=''; C_CYN=''; C_BLD=''; C_RST=''; C_DIM=''
fi

# =============================================================================
#  UTILIDADES
# =============================================================================
json_escape() {
  # Escape mínimo para JSON
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  printf '%s' "$s"
}

log() {
  local level="$1"; shift
  local msg="$*"
  local ts; ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  mkdir -p "$LOGDIR" 2>/dev/null || true

  # Texto plano
  printf '[%s] [%s] %s\n' "$ts" "$level" "$msg" >> "$LOG" 2>/dev/null || true

  # JSONL estructurado
  printf '{"ts":"%s","level":"%s","msg":"%s","script":"%s","version":"%s"}\n' \
    "$ts" "$level" "$(json_escape "$msg")" "$SCRIPT_NAME" "$VERSION" \
    >> "$LOG_JSONL" 2>/dev/null || true

  [ "$QUIET" -eq 1 ] && [ "$level" != "ERR" ] && [ "$level" != "WARN" ] && return 0
  case "$level" in
    INFO)  printf "${C_CYN}[i]${C_RST} %s\n" "$msg" ;;
    OK)    printf "${C_GRN}[+]${C_RST} %s\n" "$msg" ;;
    WARN)  printf "${C_YEL}[!]${C_RST} %s\n" "$msg" ;;
    ERR)   printf "${C_RED}[x]${C_RST} %s\n" "$msg" >&2 ;;
    HEAD)  printf "\n${C_BLD}${C_BLU}═══ %s ═══${C_RST}\n" "$msg" ;;
    DATA)  printf "${C_MAG}%s${C_RST}\n" "$msg" ;;
    DBG)   [ "$VERBOSE" -eq 1 ] && printf "${C_DIM}[dbg] %s${C_RST}\n" "$msg" || true ;;
    *)     printf '%s\n' "$msg" ;;
  esac
}

die() { log ERR "$*"; exit 1; }

# Rate limit simple (ms)
throttle() {
  [ "$RATE_LIMIT_MS" -gt 0 ] && sleep "$(awk "BEGIN{printf \"%.3f\", $RATE_LIMIT_MS/1000}")" 2>/dev/null || true
}

# Retry con backoff exponencial
retry() {
  local n=0
  local max="$MAX_RETRIES"
  local delay="$BACKOFF_BASE"
  until [ "$n" -ge "$max" ]; do
    if "$@"; then return 0; fi
    n=$((n+1))
    log DBG "Reintento $n/$max: $* (espera ${delay}s)"
    sleep "$delay" 2>/dev/null || true
    delay=$((delay*2))
  done
  return 1
}

file_hash() {
  if [ -f "$1" ]; then
    sha256sum "$1" 2>/dev/null | awk '{print $1}' || \
      shasum -a 256 "$1" 2>/dev/null | awk '{print $1}' || echo "?"
  else
    echo "?"
  fi
}

human_size() {
  local bytes="${1:-}"
  if [ -z "$bytes" ] || [ "$bytes" = "?" ] || ! [[ "$bytes" =~ ^[0-9]+$ ]]; then
    echo "?"
    return
  fi
  if command -v numfmt >/dev/null 2>&1; then
    numfmt --to=iec --suffix=B "$bytes" 2>/dev/null || echo "${bytes}B"
  else
    # Fallback portátil
    awk -v b="$bytes" 'BEGIN{
      split("B KB MB GB TB", u, " ");
      i=1; while (b>=1024 && i<5) { b/=1024; i++ }
      printf "%.1f%s\n", b, u[i]
    }'
  fi
}

# Ofuscar datos sensibles en texto (para reportes)
offuscate() {
  [ "$OFFUSCATE" -ne 1 ] && cat && return 0
  sed -E \
    -e 's/[0-9]{7,8}/[CI-OFUSC]/g' \
    -e 's/[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}/[EMAIL-OFUSC]/g' \
    -e 's/(eyJ[A-Za-z0-9_-]{10})[A-Za-z0-9_-]+/\1...[JWT-OFUSC]/g' \
    -e 's/(\+591[ -]?)?[67][0-9]{7}/[TEL-OFUSC]/g'
}

# =============================================================================
#  VERIFICACIONES
# =============================================================================
check_deps() {
  log HEAD "Verificando dependencias"
  local d
  for d in curl python3 jq file; do
    if command -v "$d" >/dev/null 2>&1; then
      log OK "Encontrado: $d"
    else
      log WARN "Falta: $d (algunas fases pueden fallar)"
    fi
  done
  # Opcionales
  command -v numfmt   >/dev/null 2>&1 || log DBG "numfmt no disponible (fallback activo)"
  command -v convert  >/dev/null 2>&1 || command -v magick >/dev/null 2>&1 || \
    log DBG "ImageMagick no disponible (miniaturas deshabilitadas)"
  command -v php      >/dev/null 2>&1 || log DBG "PHP no disponible (visor deshabilitado)"
}

check_vars() {
  log HEAD "Verificando variables"
  if [ -z "$SB" ]; then
    log ERR "Falta SB en .env"
    return 1
  fi
  if [ -z "$KEY" ]; then
    log ERR "Falta KEY en .env"
    return 1
  fi
  # Validación básica de URL
  if ! [[ "$SB" =~ ^https?:// ]]; then
    log ERR "SB no es una URL válida: $SB"
    return 1
  fi
  if [ -n "$SB_BASE" ] && ! [[ "$SB_BASE" =~ ^https?:// ]]; then
    log ERR "SB_BASE no es una URL válida: $SB_BASE"
    return 1
  fi
  log OK "SB  = $SB"
  log OK "KEY = ${KEY:0:12}... (${#KEY} chars)"
  return 0
}

# Confirmación de autorización escrita para descargas
require_authorization() {
  if [ "$DRY_RUN" -eq 1 ]; then
    log WARN "Modo DRY-RUN: no se descargará evidencia."
    return 0
  fi
  if [ ! -f "$AUTH_FILE" ]; then
    log ERR "Descarga habilitada pero falta $AUTH_FILE."
    log ERR "Crea el archivo con el hash SHA256 de tu autorización escrita:"
    log ERR "  sha256sum autorizacion.pdf > .authorization"
    return 1
  fi
  local auth_hash
  auth_hash="$(head -1 "$AUTH_FILE" | awk '{print $1}')"
  if ! [[ "$auth_hash" =~ ^[a-f0-9]{64}$ ]]; then
    log ERR "Hash de autorización inválido en $AUTH_FILE"
    return 1
  fi
  log OK "Autorización verificada (hash: ${auth_hash:0:12}...)"
  return 0
}

# =============================================================================
#  WRAPPERS HTTP (con throttle + retry + dry-run)
# =============================================================================
rest_get() {
  if [ "$DRY_RUN" -eq 1 ]; then
    log DBG "[DRY-RUN] GET $SB/rest/v1/$1"
    echo '[]'
    return 0
  fi
  throttle
  curl -sS --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    "$SB/rest/v1/$1" "${@:2}" 2>/dev/null || true
}

rest_code() {
  if [ "$DRY_RUN" -eq 1 ]; then echo "200"; return 0; fi
  throttle
  curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    "$SB/rest/v1/$1" 2>/dev/null || echo "000"
}

storage_list_prefix() {
  local bucket="$1" prefix="${2:-}"
  if [ "$DRY_RUN" -eq 1 ]; then
    log DBG "[DRY-RUN] LIST $bucket/$prefix"
    echo '[]'
    return 0
  fi
  throttle
  curl -sS --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Content-Type: application/json" \
    --data "{\"prefix\":\"$(json_escape "$prefix")\",\"limit\":100,\"offset\":0}" \
    "$SB/storage/v1/object/list/$bucket" 2>/dev/null || echo '[]'
}

storage_probe() {
  if [ "$DRY_RUN" -eq 1 ]; then echo "206"; return 0; fi
  throttle
  curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Range: bytes=0-0" \
    "$SB/storage/v1/object/$1/$2" 2>/dev/null || echo "000"
}

storage_info() {
  if [ "$DRY_RUN" -eq 1 ]; then return 0; fi
  throttle
  curl -sS -I --max-time "$TIMEOUT" \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -H "Range: bytes=0-0" \
    "$SB/storage/v1/object/$1/$2" 2>/dev/null || true
}

storage_download() {
  local bucket="$1" objpath="$2" dest="$3"
  if [ "$DRY_RUN" -eq 1 ]; then
    log DBG "[DRY-RUN] DOWNLOAD $bucket/$objpath -> $dest"
    return 0
  fi
  retry curl -sSL --max-time 120 \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    "$SB/storage/v1/object/$bucket/$objpath" -o "$dest" 2>/dev/null
}

# =============================================================================
#  FASE 0 — EXTRAER CLAVE DEL BUNDLE
# =============================================================================
phase_00_extract_key() {
  log HEAD "Fase 0 — Extraer clave desde bundle del portal"
  if [ -z "$SB_BASE" ]; then
    log WARN "Define SB_BASE en .env"
    return 0
  fi
  local tmp="$OUTDIR/00_client.ts"
  mkdir -p "$OUTDIR"
  local url="$SB_BASE/src/integrations/supabase/client.ts"
  log INFO "GET $url"
  if [ "$DRY_RUN" -eq 1 ]; then
    log DBG "[DRY-RUN] omitido"
    return 0
  fi
  if retry curl -sS --max-time "$TIMEOUT" "$url" -o "$tmp" 2>/dev/null; then
    local size_bundle
    size_bundle="$(stat -c%s "$tmp" 2>/dev/null || stat -f%z "$tmp" 2>/dev/null || echo 0)"
    local size_human
    size_human="$(human_size "$size_bundle")"
    log OK "Bundle descargado: $tmp ($size_human)"
    local proj url2 key2
    proj="$(grep -oE '"VITE_SUPABASE_PROJECT_ID": "[^"]+"' "$tmp" 2>/dev/null | sed 's/.*": "//;s/"$//' || true)"
    url2="$(grep -oE '"VITE_SUPABASE_URL": "[^"]+"' "$tmp" 2>/dev/null | sed 's/.*": "//;s/"$//' || true)"
    key2="$(grep -o 'VITE_SUPABASE_PUBLISHABLE_KEY": "[^"]*' "$tmp" 2>/dev/null | sed 's/.*": "//' || true)"
    [ -n "$proj" ] && log OK "PROJECT_ID = $proj"
    [ -n "$url2" ] && log OK "URL        = $url2"
    [ -n "$key2" ] && log OK "KEY length = ${#key2}"
    {
      echo "project_id=$proj"
      echo "url=$url2"
      echo "key_length=${#key2}"
      echo "sha256_bundle=$(file_hash "$tmp")"
    } > "$OUTDIR/00_extracted.txt"
    [ -z "$SB" ]  && [ -n "$url2" ] && SB="$url2"
    [ -z "$KEY" ] && [ -n "$key2" ] && KEY="$key2"
  else
    log WARN "No se pudo descargar el bundle."
  fi
  return 0
}

# =============================================================================
#  FASE 1 — METADATOS
# =============================================================================
phase_01_env() {
  log HEAD "Fase 1 — Metadatos del proyecto"
  mkdir -p "$OUTDIR"
  cat > "$OUTDIR/01_env.json" <<EOF
{
  "sb_url": "$(json_escape "$SB")",
  "sb_base": "$(json_escape "$SB_BASE")",
  "key_prefix": "$(json_escape "${KEY:0:12}")",
  "key_length": ${#KEY},
  "timestamp": "$TIMESTAMP",
  "script_version": "$VERSION",
  "script_hash": "$SCRIPT_HASH",
  "author": "$AUTHOR",
  "dry_run": $DRY_RUN,
  "strict": $STRICT
}
EOF

  log INFO "GET /auth/v1/settings"
  rest_get ".." >/dev/null 2>&1 || true
  if [ "$DRY_RUN" -ne 1 ]; then
    curl -sS --max-time "$TIMEOUT" -H "apikey: $KEY" \
      "$SB/auth/v1/settings" > "$OUTDIR/01_auth_settings.json" 2>/dev/null || true
    jq . "$OUTDIR/01_auth_settings.json" 2>/dev/null || cat "$OUTDIR/01_auth_settings.json" 2>/dev/null || true
  fi

  log INFO "GET /rest/v1/"
  if [ "$DRY_RUN" -ne 1 ]; then
    curl -sS --max-time "$TIMEOUT" -H "apikey: $KEY" \
      "$SB/rest/v1/" > "$OUTDIR/01_rest_root.json" 2>/dev/null || true
    jq . "$OUTDIR/01_rest_root.json" 2>/dev/null || cat "$OUTDIR/01_rest_root.json" 2>/dev/null || true
  fi

  log OK "Fase 1 completa"
  return 0
}

# =============================================================================
#  FASE 2 — ESQUEMA
# =============================================================================
phase_02_schema() {
  log HEAD "Fase 2 — Esquema de tablas (OpenAPI)"
  if [ "$DRY_RUN" -ne 1 ]; then
    curl -sS --max-time "$TIMEOUT" \
      -H "apikey: $KEY" -H "Accept: application/openapi+json" \
      "$SB/rest/v1/" > "$OUTDIR/02_openapi.json" 2>/dev/null || true
  fi

  if jq -e . "$OUTDIR/02_openapi.json" >/dev/null 2>&1; then
    jq -r '
      (.definitions // .components.schemas // {})
      | to_entries[]
      | "\(.key): \((.value.properties // {}) | keys | join(", "))"
    ' "$OUTDIR/02_openapi.json" 2>/dev/null > "$OUTDIR/02_tables.txt" || true
    cat "$OUTDIR/02_tables.txt"
    log OK "Esquema guardado"
  else
    log WARN "OpenAPI no disponible."
    : > "$OUTDIR/02_tables.txt"
  fi
  return 0
}

# =============================================================================
#  FASE 3 — CONTEO
# =============================================================================
phase_03_counts() {
  log HEAD "Fase 3 — Conteo de filas"
  : > "$OUTDIR/03_counts.txt"
  if [ ! -s "$OUTDIR/02_tables.txt" ]; then
    log WARN "No hay tablas."
    return 0
  fi
  while IFS=: read -r t _c; do
    t="$(echo "$t" | xargs)"
    [ -z "$t" ] && continue
    local cnt
    cnt="$(rest_get "$t?select=count" -H "Prefer: count=exact" 2>/dev/null || echo 'ERR')"
    printf '%-40s %s\n' "$t" "$cnt" | tee -a "$OUTDIR/03_counts.txt"
  done < "$OUTDIR/02_tables.txt"
  log OK "Fase 3 completa"
  return 0
}

# =============================================================================
#  FASE 4 — RLS CHECK
# =============================================================================
phase_04_rls_check() {
  log HEAD "Fase 4 — Verificación RLS"
  : > "$OUTDIR/04_rls.txt"
  if [ ! -s "$OUTDIR/02_tables.txt" ]; then
    log WARN "No hay tablas."
    return 0
  fi
  local open=0
  while IFS=: read -r t _c; do
    t="$(echo "$t" | xargs)"
    [ -z "$t" ] && continue
    local code v
    code="$(rest_code "$t?select=*&limit=1")"
    case "$code" in
      200) v="⚠ ABIERTA"; open=$((open+1)) ;;
      401) v="✓ protegida (401)" ;;
      403) v="✓ protegida (403)" ;;
      404) v="? no existe" ;;
      *)   v="? HTTP $code" ;;
    esac
    printf '%-40s %s\n' "$t" "$v" | tee -a "$OUTDIR/04_rls.txt"
  done < "$OUTDIR/02_tables.txt"
  [ "$STRICT" -eq 1 ] && [ "$open" -gt 0 ] && die "STRICT: $open tablas abiertas detectadas."
  log OK "Fase 4 completa"
  return 0
}

# =============================================================================
#  FASE 5 — BUCKETS
# =============================================================================
phase_05_buckets() {
  log HEAD "Fase 5 — Buckets de Storage"
  if [ "$DRY_RUN" -ne 1 ]; then
    curl -sS --max-time "$TIMEOUT" \
      -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
      "$SB/storage/v1/bucket" > "$OUTDIR/05_buckets.json" 2>/dev/null || true
  fi
  jq . "$OUTDIR/05_buckets.json" 2>/dev/null || cat "$OUTDIR/05_buckets.json" 2>/dev/null || true
  if jq -e 'type=="array" and length>0' "$OUTDIR/05_buckets.json" >/dev/null 2>&1; then
    log OK "Buckets visibles"
  else
    log WARN "API admin no lista buckets (normal con anon)."
  fi
  return 0
}

# =============================================================================
#  FASE 6 — LISTAR OBJETOS
# =============================================================================
phase_06_objects() {
  log HEAD "Fase 6 — Listado de objetos (raíz + subcarpetas)"
  : > "$OUTDIR/06_objects.txt"
  local buckets=()
  if jq -e 'type=="array" and length>0' "$OUTDIR/05_buckets.json" >/dev/null 2>&1; then
    mapfile -t buckets < <(jq -r '.[].name' "$OUTDIR/05_buckets.json" 2>/dev/null)
  fi
  local candidates=("${buckets[@]}" "$BUCKET" "public" "uploads" "documents" "files" "images")
  local seen=""
  local b
  for b in "${candidates[@]}"; do
    [ -z "$b" ] && continue
    case " $seen " in *" $b "*) continue ;; esac
    seen="$seen $b"
    local out
    out="$(storage_list_prefix "$b" "" 2>/dev/null || echo '[]')"
    if echo "$out" | jq -e 'type=="array" and length>0' >/dev/null 2>&1; then
      local n
      n="$(echo "$out" | jq 'length' 2>/dev/null || echo 0)"
      log OK "Bucket '$b': $n objetos en raíz"
      {
        echo "### Bucket: $b"
        echo "$out" | jq -r '.[].name' 2>/dev/null | sed 's/^/  - /'
        echo
      } >> "$OUTDIR/06_objects.txt"

      local name
      while IFS= read -r name; do
        [[ "$name" == *.* ]] && continue
        local sub
        sub="$(storage_list_prefix "$b" "$name/" 2>/dev/null || echo '[]')"
        if echo "$sub" | jq -e 'type=="array" and length>0' >/dev/null 2>&1; then
          local sn
          sn="$(echo "$sub" | jq 'length' 2>/dev/null || echo 0)"
          log OK "  Subcarpeta '$name/': $sn archivos"
          {
            echo "### Bucket: $b  (subcarpeta: $name/)"
            echo "$sub" | jq -r '.[].name' 2>/dev/null | sed "s|^|  - $name/|"
            echo
          } >> "$OUTDIR/06_objects.txt"
        fi
      done < <(echo "$out" | jq -r '.[].name' 2>/dev/null)
    else
      log INFO "Bucket '$b': vacío o inaccesible"
    fi
  done
  log OK "Fase 6 completa"
  return 0
}

# =============================================================================
#  FASE 7 — PROBAR OBJETOS
# =============================================================================
phase_07_object_probe() {
  log HEAD "Fase 7 — Probar objetos (Range: bytes=0-0)"
  : > "$OUTDIR/07_object_probe.txt"
  if [ ! -s "$OUTDIR/06_objects.txt" ]; then
    log WARN "No hay objetos."
    return 0
  fi
  local bucket=""
  local line
  while IFS= read -r line; do
    if [[ "$line" =~ ^###\ Bucket:\ ([^ ]+) ]]; then
      bucket="${BASH_REMATCH[1]}"
      continue
    fi
    if [[ "$line" =~ ^\ \ -\ (.+)$ ]]; then
      local obj="${BASH_REMATCH[1]}"
      [[ "$obj" == *.* ]] || continue
      local code
      code="$(storage_probe "$bucket" "$obj")"
      local size=""
      if [ "$code" = "206" ] || [ "$code" = "200" ]; then
        size="$(storage_info "$bucket" "$obj" 2>/dev/null | grep -i '^content-range:' | awk -F/ '{print $2}' | tr -d '\r' || true)"
      fi
      local size_human=""
      if [ -n "$size" ]; then
        size_human="($(human_size "$size"))"
      fi
      printf '%-70s HTTP %-3s %s\n' "$bucket/$obj" "$code" "$size_human" | tee -a "$OUTDIR/07_object_probe.txt"
    fi
  done < "$OUTDIR/06_objects.txt"
  log OK "Fase 7 completa"
  return 0
}

# =============================================================================
#  FASE 8 — RUTAS DE EVIDENCIA
# =============================================================================
phase_08_evidence_paths() {
  log HEAD "Fase 8 — Rutas de evidencia desde '$TABLE'"
  : > "$OUTDIR/08_evidence_paths.txt"
  [ -z "$TABLE" ] && { log WARN "TABLE vacío."; return 0; }
  local json
  json="$(rest_get "$TABLE?select=id,evidencia_urls" 2>/dev/null || echo '[]')"
  if ! echo "$json" | jq -e 'type=="array"' >/dev/null 2>&1; then
    log WARN "No se pudo leer $TABLE.evidencia_urls"
    return 0
  fi
  echo "$json" | jq -r '
    .[] | .id as $id | (.evidencia_urls // [])[]? |
    "\($id)\t\(.name)\t\(.path)\t\(.type)"
  ' 2>/dev/null | tee "$OUTDIR/08_evidence_paths.txt"
  local n
  n="$(wc -l < "$OUTDIR/08_evidence_paths.txt" 2>/dev/null || echo 0)"
  log OK "Rutas de evidencia: $n"
  return 0
}

# =============================================================================
#  FASE 9 — DESCARGAR EVIDENCIA
# =============================================================================
phase_09_download_evidence() {
  log HEAD "Fase 9 — Descarga de evidencia (desde tabla)"
  if [ "$DOWNLOAD_EVIDENCE" -ne 1 ]; then
    log WARN "Descarga DESHABILITADA. Usa --download-evidence."
    return 0
  fi
  if ! require_authorization; then return 1; fi
  if [ ! -s "$OUTDIR/08_evidence_paths.txt" ]; then
    log WARN "Sin rutas."
    return 0
  fi
  mkdir -p "$EVDDIR"
  local count=0 ok=0 fail=0
  local id name path mime
  while IFS=$'\t' read -r id name path mime; do
    [ -z "$path" ] && continue
    count=$((count+1))
    if [ "$MAX_DOWNLOADS" -gt 0 ] && [ "$count" -gt "$MAX_DOWNLOADS" ]; then
      log WARN "Límite alcanzado ($MAX_DOWNLOADS)."
      break
    fi
    local dest="$EVDDIR/${id}__${name}"
    if [ -f "$dest" ]; then
      log INFO "Ya existe: $dest"
      ok=$((ok+1))
      continue
    fi
    log INFO "[$count] $path"
    if storage_download "$BUCKET" "$path" "$dest"; then
      local sz
      sz="$(stat -c%s "$dest" 2>/dev/null || stat -f%z "$dest" 2>/dev/null || echo '?')"
      local h
      h="$(file_hash "$dest")"
      local sz_human
      sz_human="$(human_size "$sz")"
      local h_short="${h:0:12}"
      log OK "  OK $sz_human  sha256:$h_short"
      echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) OK $path $sz $h" >> "$OUTDIR/09_downloads.log"
      ok=$((ok+1))
    else
      log WARN "  Falló: $path"
      echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) FAIL $path" >> "$OUTDIR/09_downloads.log"
      fail=$((fail+1))
    fi
  done < "$OUTDIR/08_evidence_paths.txt"
  log OK "Fase 9: $ok OK, $fail fallos"
  return 0
}

# =============================================================================
#  FASE 10 — ARCHIVOS ESTÁTICOS
# =============================================================================
phase_10_static_files() {
  log HEAD "Fase 10 — Archivos estáticos"
  [ -z "$SB_BASE" ] && { log WARN "Define SB_BASE."; return 0; }
  : > "$OUTDIR/10_static.txt"
  local p
  for p in "/@vite/client" "/package.json" "/src/main.tsx" "/src/App.tsx" \
           "/src/integrations/supabase/client.ts" "/.env" "/.git/config" \
           "/vite.config.ts" "/tsconfig.json" "/.env.local"; do
    local code
    if [ "$DRY_RUN" -eq 1 ]; then code="404"; else
      code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$SB_BASE$p" 2>/dev/null || echo 'ERR')"
    fi
    printf '%-55s HTTP %s\n' "$p" "$code" | tee -a "$OUTDIR/10_static.txt"
  done
  log OK "Fase 10 completa"
  return 0
}

# =============================================================================
#  FASE 11 — RESUMEN
# =============================================================================
phase_11_summary() {
  log HEAD "Fase 11 — Resumen"
  local open_tables=0 buckets=0 objects=0 evidence=0 downloads=0
  [ -f "$OUTDIR/04_rls.txt" ] && open_tables="$(grep -c '⚠ ABIERTA' "$OUTDIR/04_rls.txt" 2>/dev/null || echo 0)"
  [ -f "$OUTDIR/06_objects.txt" ] && buckets="$(grep -c '^### Bucket:' "$OUTDIR/06_objects.txt" 2>/dev/null || echo 0)"
  [ -f "$OUTDIR/07_object_probe.txt" ] && objects="$(grep -cE 'HTTP 200|HTTP 206' "$OUTDIR/07_object_probe.txt" 2>/dev/null || echo 0)"
  [ -f "$OUTDIR/08_evidence_paths.txt" ] && evidence="$(wc -l < "$OUTDIR/08_evidence_paths.txt" 2>/dev/null || echo 0)"
  [ -f "$OUTDIR/09_downloads.log" ] && downloads="$(grep -c ' OK ' "$OUTDIR/09_downloads.log" 2>/dev/null || echo 0)"
  {
    echo "Tablas con RLS abierto:        $open_tables"
    echo "Buckets con objetos:           $buckets"
    echo "Objetos accesibles (200/206):  $objects"
    echo "Rutas de evidencia:            $evidence"
    echo "Descargas exitosas:            $downloads"
  } | tee "$OUTDIR/11_summary.txt"
  if [ "$open_tables" -gt 0 ] || [ "$objects" -gt 0 ]; then
    log WARN "Exposiciones detectadas."
  else
    log OK "Sin exposiciones evidentes."
  fi
  return 0
}

# =============================================================================
#  FASE 12 — ENUMERAR DENUNCIAS
# =============================================================================
phase_12_enumerate_denuncias() {
  log HEAD "Fase 12 — Enumerar denuncias de '$TABLE'"

  local count
  count="$(rest_get "$TABLE?select=count" -H "Prefer: count=exact" 2>/dev/null | jq -r '.[0].count // "?"' 2>/dev/null || echo '?')"
  log OK "Total: $count"

  log INFO "Listando id/categoria/created_at"
  rest_get "$TABLE?select=id,categoria,created_at&order=created_at.asc&limit=1000" \
    > "$OUTDIR/12_denuncias_lista.json" 2>/dev/null || true
  jq -r '.[] | "\(.created_at)  \(.id)  \(.categoria)"' \
    "$OUTDIR/12_denuncias_lista.json" 2>/dev/null \
    | tee "$OUTDIR/12_denuncias_lista.txt" || true

  log INFO "Leyendo descripciones completas"
  rest_get "$TABLE?select=id,categoria,descripcion,ubicacion,fecha_hecho,evidencia_urls,created_at&limit=1000" \
    > "$OUTDIR/12_denuncias_completas.json" 2>/dev/null || true
  jq -r '.[] | "══════════════════════════════════════════════════\nID:        \(.id)\nCategoria: \(.categoria)\nUbicacion: \(.ubicacion)\nFecha:     \(.fecha_hecho // "(sin fecha)")\nCreada:    \(.created_at)\nDescripcion:\n\(.descripcion)\nEvidencias: \(.evidencia_urls | length)\n"' \
    "$OUTDIR/12_denuncias_completas.json" 2>/dev/null \
    | tee "$OUTDIR/12_denuncias_completas.txt" || true

  log INFO "Paginación"
  : > "$OUTDIR/12_paginacion.txt"
  local off=0
  while :; do
    local page
    page="$(rest_get "$TABLE?select=id,categoria&limit=3&offset=$off" 2>/dev/null || echo '[]')"
    local n
    n="$(echo "$page" | jq 'length' 2>/dev/null || echo 0)"
    [ "$n" -eq 0 ] && break
    echo "── offset=$off ──" | tee -a "$OUTDIR/12_paginacion.txt"
    echo "$page" | jq -r '.[] | "  \(.id)  \(.categoria)"' 2>/dev/null \
      | tee -a "$OUTDIR/12_paginacion.txt"
    off=$((off+3))
    [ "$off" -gt 300 ] && break
  done

  log INFO "Filtrando por categoría"
  rest_get "$TABLE?select=id,categoria&categoria=eq.No%20especificado" \
    > "$OUTDIR/12_por_categoria.json" 2>/dev/null || true
  jq -r '.[] | "\(.id)  \(.categoria)"' "$OUTDIR/12_por_categoria.json" 2>/dev/null || true

  log INFO "Extrayendo evidencia_urls"
  rest_get "$TABLE?select=id,evidencia_urls&order=created_at.asc" \
    > "$OUTDIR/12_evidencia_urls.json" 2>/dev/null || true
  jq -r '.[] | .id as $id | if (.evidencia_urls|length)>0 then "\($id): \((.evidencia_urls|length)) archivo(s)" else "\($id): (sin evidencia)" end' \
    "$OUTDIR/12_evidencia_urls.json" 2>/dev/null || true

  log OK "Fase 12 completa"
  return 0
}

# =============================================================================
#  FASE 13 — DESCARGAR TODA LA EVIDENCIA
# =============================================================================
phase_13_download_all_evidence() {
  log HEAD "Fase 13 — Descarga de TODA la evidencia (imágenes)"
  if [ "$DOWNLOAD_EVIDENCE" -ne 1 ]; then
    log WARN "Descarga DESHABILITADA. Usa --download-evidence."
    return 0
  fi
  if ! require_authorization; then return 1; fi
  if [ ! -s "$OUTDIR/08_evidence_paths.txt" ]; then
    log WARN "Ejecuta fase 8 primero."
    return 0
  fi
  mkdir -p "$EVDDIR"
  local total=0 ok=0 fail=0
  : > "$OUTDIR/13_manifest.tsv"
  local id name path mime
  while IFS=$'\t' read -r id name path mime; do
    [ -z "$path" ] && continue
    total=$((total+1))
    if [ "$MAX_DOWNLOADS" -gt 0 ] && [ "$total" -gt "$MAX_DOWNLOADS" ]; then
      log WARN "Límite alcanzado ($MAX_DOWNLOADS)."
      break
    fi
    local dest="$EVDDIR/${id}__${name}"
    if [ -f "$dest" ]; then
      local sz
      sz="$(stat -c%s "$dest" 2>/dev/null || stat -f%z "$dest" 2>/dev/null || echo 0)"
      local h
      h="$(file_hash "$dest")"
      printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$name" "$path" "$sz" "$h" >> "$OUTDIR/13_manifest.tsv"
      ok=$((ok+1))
      continue
    fi
    log INFO "[$total] Descargando $path"
    if storage_download "$BUCKET" "$path" "$dest"; then
      local sz
      sz="$(stat -c%s "$dest" 2>/dev/null || stat -f%z "$dest" 2>/dev/null || echo '?')"
      local h
      h="$(file_hash "$dest")"
      local mime_detected
      mime_detected="$(file --mime-type -b "$dest" 2>/dev/null || echo '?')"
      local sz_human
      sz_human="$(human_size "$sz")"
      local h_short="${h:0:12}"
      log OK "  $sz_human  $mime_detected  sha256:$h_short"
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$id" "$name" "$path" "$sz" "$h" "$mime_detected" >> "$OUTDIR/13_manifest.tsv"
      echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) OK $path $sz $h $mime_detected" >> "$OUTDIR/13_downloads.log"
      ok=$((ok+1))
    else
      log WARN "  Falló"
      fail=$((fail+1))
    fi
  done < "$OUTDIR/08_evidence_paths.txt"
  log OK "Fase 13: $ok OK, $fail fallos de $total"
  ls -la "$EVDDIR" 2>/dev/null | tee "$OUTDIR/13_evidence_files.txt" || true
  return 0
}

# =============================================================================
#  FASE 14 — DUMP COMPLETO
# =============================================================================
phase_14_dump_all_tables() {
  log HEAD "Fase 14 — Volcado de todas las tablas"
  if [ ! -s "$OUTDIR/02_tables.txt" ]; then
    log WARN "Sin esquema."
    return 0
  fi
  mkdir -p "$DUMPDIR"
  while IFS=: read -r t _c; do
    t="$(echo "$t" | xargs)"
    [ -z "$t" ] && continue
    local code
    code="$(rest_code "$t?select=*&limit=1")"
    if [ "$code" != "200" ]; then
      log INFO "Tabla '$t': HTTP $code (saltando)"
      continue
    fi
    log INFO "Volcando: $t"
    rest_get "$t?select=*&limit=1000" > "$DUMPDIR/${t}.json" 2>/dev/null || true
    jq -r '.[] | to_entries | map("\(.key)=\(.value|tostring)") | join(" | ")' \
      "$DUMPDIR/${t}.json" 2>/dev/null > "$DUMPDIR/${t}.txt" || true
    local n
    n="$(jq 'length' "$DUMPDIR/${t}.json" 2>/dev/null || echo '?')"
    log OK "  $n filas"
  done < "$OUTDIR/02_tables.txt"
  log OK "Dump en: $DUMPDIR/"
  return 0
}

# =============================================================================
#  FASE 15 — METADATOS DE EVIDENCIA
# =============================================================================
phase_15_evidence_metadata() {
  log HEAD "Fase 15 — Metadatos de evidencia descargada"
  if [ ! -d "$EVDDIR" ]; then
    log WARN "Sin evidencia."
    return 0
  fi
  local n
  n="$(find "$EVDDIR" -type f 2>/dev/null | wc -l)"
  log OK "Archivos: $n"
  : > "$OUTDIR/15_metadata.tsv"
  printf 'archivo\ttamano_bytes\ttipo_mime\thash_sha256\tfecha_mod\n' >> "$OUTDIR/15_metadata.tsv"
  local total_bytes=0
  local f
  while IFS= read -r f; do
    local sz
    sz="$(stat -c%s "$f" 2>/dev/null || stat -f%z "$f" 2>/dev/null || echo 0)"
    local mime
    mime="$(file --mime-type -b "$f" 2>/dev/null || echo '?')"
    local h
    h="$(file_hash "$f")"
    local mt
    mt="$(stat -c%y "$f" 2>/dev/null | cut -d. -f1 || stat -f "%Sm" -t "%Y-%m-%d %H:%M:%S" "$f" 2>/dev/null || echo '?')"
    printf '%s\t%s\t%s\t%s\t%s\n' "$(basename "$f")" "$sz" "$mime" "$h" "$mt" >> "$OUTDIR/15_metadata.tsv"
    total_bytes=$((total_bytes+sz))
  done < <(find "$EVDDIR" -type f 2>/dev/null)
  local total_human
  total_human="$(human_size "$total_bytes")"
  log OK "Tamaño total: $total_human"
  log OK "Metadata en: $OUTDIR/15_metadata.tsv"
  return 0
}

# =============================================================================
#  FASE 16 — DUPLICADOS
# =============================================================================
phase_16_duplicates() {
  log HEAD "Fase 16 — Detección de duplicados (por SHA256)"
  if [ ! -s "$OUTDIR/15_metadata.tsv" ]; then
    log WARN "Ejecuta fase 15."
    return 0
  fi
  : > "$OUTDIR/16_duplicates.txt"
  tail -n +2 "$OUTDIR/15_metadata.tsv" | awk -F'\t' '{print $4}' | sort | uniq -d > "$OUTDIR/16_dupes_hashes.txt"
  local n
  n="$(wc -l < "$OUTDIR/16_dupes_hashes.txt" 2>/dev/null || echo 0)"
  if [ "$n" -gt 0 ]; then
    log WARN "Hasheos duplicados: $n"
    local h
    while IFS= read -r h; do
      echo "── Hash: $h ──" | tee -a "$OUTDIR/16_duplicates.txt"
      grep "$h" "$OUTDIR/15_metadata.tsv" 2>/dev/null | awk -F'\t' '{print "  " $1 " (" $2 " bytes)"}' | tee -a "$OUTDIR/16_duplicates.txt"
    done < "$OUTDIR/16_dupes_hashes.txt"
  else
    log OK "Sin duplicados."
  fi
  return 0
}

# =============================================================================
#  FASE 17 — ESTADÍSTICAS
# =============================================================================
phase_17_statistics() {
  log HEAD "Fase 17 — Estadísticas"
  : > "$OUTDIR/17_statistics.txt"
  {
    echo "=== Estadísticas generales ==="
    echo "Fecha: $TIMESTAMP"
    echo
    echo "=== Denuncias por categoría ==="
    if [ -f "$OUTDIR/12_denuncias_lista.json" ]; then
      jq -r '.[].categoria' "$OUTDIR/12_denuncias_lista.json" 2>/dev/null | sort | uniq -c | sort -rn
    fi
    echo
    echo "=== Denuncias por fecha ==="
    if [ -f "$OUTDIR/12_denuncias_lista.json" ]; then
      jq -r '.[].created_at[0:10]' "$OUTDIR/12_denuncias_lista.json" 2>/dev/null | sort | uniq -c | sort
    fi
    echo
    echo "=== Evidencia por tipo MIME ==="
    if [ -f "$OUTDIR/15_metadata.tsv" ]; then
      tail -n +2 "$OUTDIR/15_metadata.tsv" | awk -F'\t' '{print $3}' | sort | uniq -c | sort -rn
    fi
    echo
    echo "=== Top 10 archivos más grandes ==="
    if [ -f "$OUTDIR/15_metadata.tsv" ]; then
      tail -n +2 "$OUTDIR/15_metadata.tsv" | sort -t$'\t' -k2 -rn | head -10 | awk -F'\t' '{print $1, $2, "bytes"}'
    fi
  } | tee "$OUTDIR/17_statistics.txt"
  log OK "Fase 17 completa"
  return 0
}

# =============================================================================
#  FASE 18 — CSV
# =============================================================================
phase_18_export_csv() {
  log HEAD "Fase 18 — Exportar CSV"
  [ "$EXPORT_CSV" -ne 1 ] && { log WARN "Deshabilitado."; return 0; }
  if [ -f "$OUTDIR/12_denuncias_completas.json" ]; then
    jq -r '(["id","categoria","descripcion","ubicacion","fecha_hecho","created_at"] | @csv), (.[] | [.id,.categoria,.descripcion,.ubicacion,.fecha_hecho,.created_at] | @csv)' \
      "$OUTDIR/12_denuncias_completas.json" 2>/dev/null > "$OUTDIR/18_denuncias.csv" || true
    log OK "CSV: $OUTDIR/18_denuncias.csv"
  fi
  if [ -f "$OUTDIR/15_metadata.tsv" ]; then
    cp "$OUTDIR/15_metadata.tsv" "$OUTDIR/18_evidencia_metadata.tsv" 2>/dev/null || true
    log OK "TSV: $OUTDIR/18_evidencia_metadata.tsv"
  fi
  return 0
}

# =============================================================================
#  FASE 19 — MINIATURAS
# =============================================================================
phase_19_thumbnails() {
  log HEAD "Fase 19 — Miniaturas"
  [ "$MAKE_THUMBS" -ne 1 ] && { log WARN "Deshabilitado."; return 0; }
  [ ! -d "$EVDDIR" ] && { log WARN "Sin evidencia."; return 0; }
  if ! command -v convert >/dev/null 2>&1 && ! command -v magick >/dev/null 2>&1; then
    log WARN "ImageMagick no instalado (sudo apt install imagemagick). Saltando."
    return 0
  fi
  mkdir -p "$THUMBDIR"
  local n=0
  local f
  while IFS= read -r f; do
    local mime
    mime="$(file --mime-type -b "$f" 2>/dev/null || echo '?')"
    [[ "$mime" != image/* ]] && continue
    local dest="$THUMBDIR/$(basename "$f")"
    if command -v magick >/dev/null 2>&1; then
      magick "$f" -resize 200x200 "$dest" 2>/dev/null && n=$((n+1)) || true
    else
      convert "$f" -resize 200x200 "$dest" 2>/dev/null && n=$((n+1)) || true
    fi
  done < <(find "$EVDDIR" -type f 2>/dev/null)
  log OK "Miniaturas generadas: $n"
  return 0
}

# =============================================================================
#  FASE 20 — REPORTE HTML
# =============================================================================
phase_20_html_report() {
  log HEAD "Fase 20 — Reporte HTML"
  [ "$MAKE_HTML" -ne 1 ] && { log WARN "Deshabilitado."; return 0; }
  local duration=$(( $(date +%s) - START_TIME ))
  {
    cat <<HTML
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="UTF-8">
<title>Reporte Auditoría Supabase — $AUTHOR</title>
<style>
  body { font-family: system-ui, sans-serif; max-width: 1200px; margin: 2em auto; padding: 0 1em; background: #f5f5f5; color: #222; }
  h1 { color: #4a148c; border-bottom: 3px solid #4a148c; padding-bottom: .3em; }
  h2 { color: #6a1b9a; margin-top: 2em; border-bottom: 1px solid #ddd; padding-bottom: .2em; }
  h3 { color: #7b1fa2; }
  pre { background: #263238; color: #eee; padding: 1em; overflow-x: auto; border-radius: 4px; font-size: .85em; }
  code { background: #eee; padding: .1em .3em; border-radius: 3px; }
  .meta { background: #fff; padding: 1em; border-left: 4px solid #6a1b9a; margin: 1em 0; }
  .warn { background: #fff3e0; border-left: 4px solid #ff9800; padding: 1em; margin: 1em 0; }
  .crit { background: #ffebee; border-left: 4px solid #f44336; padding: 1em; margin: 1em 0; }
  .ok { background: #e8f5e9; border-left: 4px solid #4caf50; padding: 1em; margin: 1em 0; }
  table { border-collapse: collapse; width: 100%; margin: 1em 0; background: #fff; }
  th, td { border: 1px solid #ddd; padding: .5em; text-align: left; font-size: .9em; }
  th { background: #6a1b9a; color: #fff; }
  tr:nth-child(even) { background: #f9f9f9; }
  .gallery { display: grid; grid-template-columns: repeat(auto-fill, minmax(180px, 1fr)); gap: 1em; }
  .gallery img { max-width: 100%; border: 1px solid #ddd; border-radius: 4px; }
  .footer { text-align: center; color: #777; margin-top: 3em; padding-top: 1em; border-top: 1px solid #ddd; font-size: .85em; }
</style>
</head>
<body>
<h1>Reporte de Auditoría — Supabase</h1>
<div class="meta">
  <p><strong>Autor del reporte:</strong> $AUTHOR</p>
  <p><strong>Script:</strong> $SCRIPT_NAME v$VERSION (build $BUILD_DATE)</p>
  <p><strong>Script SHA256:</strong> <code>${SCRIPT_HASH:0:16}...</code></p>
  <p><strong>Fecha (UTC):</strong> $TIMESTAMP</p>
  <p><strong>Duración:</strong> ${duration}s</p>
  <p><strong>SB URL:</strong> <code>$SB</code></p>
  <p><strong>SB_BASE:</strong> <code>${SB_BASE:-N/A}</code></p>
  <p><strong>Key prefix:</strong> <code>${KEY:0:12}...</code> (${#KEY} chars)</p>
  <p><strong>Descarga evidencia:</strong> $([ "$DOWNLOAD_EVIDENCE" -eq 1 ] && echo "SÍ" || echo "NO")</p>
  <p><strong>DRY-RUN:</strong> $([ "$DRY_RUN" -eq 1 ] && echo "SÍ" || echo "NO")</p>
  <p><strong>STRICT:</strong> $([ "$STRICT" -eq 1 ] && echo "SÍ" || echo "NO")</p>
  <p><strong>Ofuscación:</strong> $([ "$OFFUSCATE" -eq 1 ] && echo "SÍ" || echo "NO")</p>
</div>
HTML

    local f
    for f in "$OUTDIR"/01_*.json "$OUTDIR"/02_*.txt "$OUTDIR"/03_*.txt "$OUTDIR"/04_*.txt \
             "$OUTDIR"/05_*.json "$OUTDIR"/06_*.txt "$OUTDIR"/07_*.txt "$OUTDIR"/08_*.txt \
             "$OUTDIR"/10_*.txt "$OUTDIR"/11_*.txt "$OUTDIR"/12_*.txt "$OUTDIR"/15_*.tsv \
             "$OUTDIR"/16_*.txt "$OUTDIR"/17_*.txt; do
      [ -f "$f" ] || continue
      echo "<h2>$(basename "$f")</h2>" >> "$REPORT_HTML"
      echo "<pre>" >> "$REPORT_HTML"
      head -300 "$f" 2>/dev/null | offuscate | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g' >> "$REPORT_HTML"
      echo "</pre>" >> "$REPORT_HTML"
    done

    if [ -d "$THUMBDIR" ] && [ "$(find "$THUMBDIR" -type f 2>/dev/null | wc -l)" -gt 0 ]; then
      echo '<h2>Galería de evidencia (miniaturas)</h2>' >> "$REPORT_HTML"
      echo '<div class="gallery">' >> "$REPORT_HTML"
      find "$THUMBDIR" -type f \( -name '*.jpg' -o -name '*.jpeg' -o -name '*.png' \) 2>/dev/null | while read -r t; do
        echo "<img src=\"file://$(realpath "$t" 2>/dev/null || echo "$t")\" alt=\"$(basename "$t")\" title=\"$(basename "$t")\">" >> "$REPORT_HTML"
      done
      echo '</div>' >> "$REPORT_HTML"
    fi

    cat <<HTML
<h2>Recomendaciones</h2>
<div class="crit">
<ol>
<li>Habilitar RLS en <strong>todas</strong> las tablas del esquema <code>public</code>.</li>
<li>Revocar privilegios al rol <code>anon</code> sobre tablas sensibles.</li>
<li>Restringir listado y descarga de buckets de Storage.</li>
<li>Rotar el JWT secret de Supabase.</li>
<li>Desplegar frontend compilado (no <code>vite dev</code>).</li>
<li>Bloquear <code>*.ts</code>, <code>*.tsx</code>, <code>package.json</code>, <code>/@vite/*</code>.</li>
<li>Revisar logs de acceso y notificar a denunciantes si hubo exposición.</li>
</ol>
</div>

<h2>Nota ética</h2>
<div class="warn">
<p>Reporte generado con consultas de solo lectura y, opcionalmente, descarga de evidencia <strong>solo con autorización</strong>. No se modificó ningún registro.</p>
</div>

<div class="footer">
Generado por <strong>$SCRIPT_NAME v$VERSION</strong> — <strong>$AUTHOR</strong> — $TIMESTAMP
</div>
</body>
</html>
HTML
  } > "$REPORT_HTML"
  log OK "Reporte HTML: $REPORT_HTML"
  return 0
}

# =============================================================================
#  REPORTE MARKDOWN
# =============================================================================
generate_report_md() {
  log HEAD "Generando reporte Markdown"
  local duration=$(( $(date +%s) - START_TIME ))
  {
    echo "# Reporte de Auditoría — Supabase"
    echo
    echo "> **$AUTHOR**  "
    echo "> Script \`$SCRIPT_NAME\` v$VERSION (build $BUILD_DATE)"
    echo "> SHA256: \`${SCRIPT_HASH:0:16}...\`"
    echo
    echo "## Metadatos"
    echo
    echo "| Campo | Valor |"
    echo "|---|---|"
    echo "| Fecha (UTC) | $TIMESTAMP |"
    echo "| Duración | ${duration}s |"
    echo "| SB URL | \`$SB\` |"
    echo "| SB_BASE | \`${SB_BASE:-N/A}\` |"
    echo "| Key prefix | \`${KEY:0:12}...\` (${#KEY} chars) |"
    echo "| Descarga evidencia | $([ "$DOWNLOAD_EVIDENCE" -eq 1 ] && echo "SÍ" || echo "NO") |"
    echo "| DRY-RUN | $([ "$DRY_RUN" -eq 1 ] && echo "SÍ" || echo "NO") |"
    echo "| STRICT | $([ "$STRICT" -eq 1 ] && echo "SÍ" || echo "NO") |"
    echo "| Ofuscación | $([ "$OFFUSCATE" -eq 1 ] && echo "SÍ" || echo "NO") |"
    echo
    local f
    for f in "$OUTDIR"/0*_*.txt "$OUTDIR"/0*_*.json "$OUTDIR"/1*_*.txt "$OUTDIR"/1*_*.json; do
      [ -f "$f" ] || continue
      echo "## Anexo — $(basename "$f")"
      echo '```'
      head -200 "$f" 2>/dev/null | offuscate
      echo '```'
      echo
    done
    echo "## Recomendaciones"
    echo
    echo "1. Habilitar RLS en todas las tablas del esquema \`public\`."
    echo "2. Revocar privilegios al rol \`anon\` sobre tablas sensibles."
    echo "3. Restringir listado y descarga de buckets de Storage."
    echo "4. Rotar el JWT secret de Supabase."
    echo "5. Desplegar frontend compilado."
    echo "6. Bloquear \`*.ts\`, \`*.tsx\`, \`package.json\`, \`/@vite/*\`."
    echo "7. Revisar logs de acceso."
    echo
    echo "---"
    echo
    echo "*Generado por $SCRIPT_NAME v$VERSION — $AUTHOR — $TIMESTAMP*"
  } > "$REPORT_MD"
  log OK "Reporte Markdown: $REPORT_MD"
  return 0
}

# =============================================================================
#  VISOR PHP
# =============================================================================
launch_viewer() {
  local viewer="$SCRIPT_DIR/viewer"
  mkdir -p "$viewer"

  if [ ! -f "$viewer/index.php" ]; then
    log WARN "No existe $viewer/index.php"
    return 1
  fi

  if ! command -v php >/dev/null 2>&1; then
    log ERR "PHP no instalado (sudo apt install php-cli)"
    return 1
  fi

  local nfiles
  nfiles="$(find "$EVDDIR" -type f 2>/dev/null | wc -l)"
  if [ "$nfiles" -eq 0 ]; then
    log WARN "No hay archivos en $EVDDIR"
    log INFO "Ejecuta primero la opción 1 con descarga."
    return 1
  fi

  log OK "Iniciando visor en http://127.0.0.1:8080"
  log INFO "Presiona Ctrl+C para detener."
  ( cd "$viewer" && php -S 127.0.0.1:8080 )
}

# =============================================================================
#  SELF-TEST
# =============================================================================
self_test() {
  log HEAD "Self-test v$VERSION"
  local ok=0 fail=0
  # Test 1: json_escape
  local r
  r="$(json_escape 'a"b\c')"
  if [ "$r" = 'a\"b\\c' ]; then log OK "json_escape"; ok=$((ok+1)); else log ERR "json_escape: $r"; fail=$((fail+1)); fi
  # Test 2: human_size
  r="$(human_size 2048)"
  if [ "$r" = "2.0KB" ] || [ "$r" = "2K" ]; then log OK "human_size: $r"; ok=$((ok+1)); else log WARN "human_size: $r"; fail=$((fail+1)); fi
  # Test 3: file_hash
  r="$(file_hash "$0")"
  if [[ "$r" =~ ^[a-f0-9]{64}$ ]]; then log OK "file_hash"; ok=$((ok+1)); else log ERR "file_hash: $r"; fail=$((fail+1)); fi
  # Test 4: ofuscate
  r="$(echo 'CI 12345678 email a@b.com JWT eyJhbGciOiJIUzI1NiJ9.xxxxx' | offuscate)"
  if [[ "$r" == *"[CI-OFUSC]"* ]] && [[ "$r" == *"[EMAIL-OFUSC]"* ]]; then
    log OK "ofuscate"; ok=$((ok+1))
  else
    log WARN "ofuscate: $r"; fail=$((fail+1))
  fi
  log HEAD "Resultado: $ok OK, $fail fallos"
  [ "$fail" -eq 0 ] && return 0 || return 1
}

# =============================================================================
#  BANNER
# =============================================================================
show_banner() {
  cat <<EOF
${C_BLD}${C_MAG}
╔══════════════════════════════════════════════════════════════════════╗
║              Auditoría Exhaustiva Supabase — v$VERSION                 ║
║                        $AUTHOR                                     ║
║   Uso ético: propietario / autorización escrita / divulgación       ║
║   SHA256: ${SCRIPT_HASH:0:16}...                                       ║
╚══════════════════════════════════════════════════════════════════════╝
${C_RST}
EOF
}

# =============================================================================
#  MENÚ
# =============================================================================
menu() {
  clear 2>/dev/null || true
  show_banner
  echo
  echo "Configuración:"
  echo "  SB       = ${SB:-<no definido>}"
  echo "  SB_BASE  = ${SB_BASE:-<no definido>}"
  echo "  TABLE    = $TABLE"
  echo "  BUCKET   = $BUCKET"
  echo "  EVIDENCE = $EVDDIR"
  echo "  MAX_DL   = $MAX_DOWNLOADS  (0=sin límite)"
  echo "  DRY-RUN  = $DRY_RUN"
  echo "  STRICT   = $STRICT"
  echo
  echo "────────────────────────────────────────────"
  echo "  1) Auditoría autorizada — solo lectura"
  echo "  2) Visor de evidencias locales"
  echo "  3) Self-test"
  echo "  0) Salir"
  echo "────────────────────────────────────────────"
  echo
  read -rp "Selecciona una opción: " opt

  case "$opt" in
    1)
      echo
      read -rp "¿Descargar también la evidencia? [s/N]: " dl
      if [[ "$dl" =~ ^[sS]$ ]]; then
        read -rp "⚠ ¿Tienes autorización escrita? [s/N]: " auth
        if [[ "$auth" =~ ^[sS]$ ]] && require_authorization; then
          PHASES="0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20"
          DOWNLOAD_EVIDENCE=1
        else
          log WARN "Sin autorización, se omite la descarga."
          PHASES="0,1,2,3,4,5,6,7,8,10,11,12,14,15,17,18,20"
          DOWNLOAD_EVIDENCE=0
        fi
      else
        PHASES="0,1,2,3,4,5,6,7,8,10,11,12,14,15,17,18,20"
        DOWNLOAD_EVIDENCE=0
      fi

      echo
      log INFO "Iniciando auditoría..."
      log INFO "Fases: $PHASES"
      log INFO "Descarga: $([ "$DOWNLOAD_EVIDENCE" -eq 1 ] && echo "SÍ" || echo "NO")"
      echo

      if [[ ",$PHASES," == *",0,"* ]] && [ -n "$SB_BASE" ]; then
        phase_00_extract_key
      fi

      if [ -z "$SB" ] || [ -z "$KEY" ]; then
        log ERR "SB o KEY vacíos. Revisa .env"
        return 1
      fi

      run_phases
      generate_report_md
      [ "$MAKE_HTML" -eq 1 ] && phase_20_html_report

      echo
      log OK "Auditoría terminada."
      log OK "Reporte:    $REPORT_HTML"
      log OK "Reporte MD: $REPORT_MD"
      log OK "Evidencia:  $EVDDIR"
      echo
      if [ -d "$OUTDIR" ]; then
        log INFO "Archivos en $OUTDIR:"
        ls -la "$OUTDIR" 2>/dev/null | sed 's/^/    /'
      fi
      ;;
    2)
      launch_viewer
      ;;
    3)
      self_test
      ;;
    0)
      exit 0
      ;;
    *)
      log WARN "Opción inválida."
      ;;
  esac
}

# =============================================================================
#  RUN PHASES
# =============================================================================
run_phases() {
  IFS=',' read -ra list <<< "$PHASES"
  local total=${#list[@]}
  local i=0
  local p
  for p in "${list[@]}"; do
    i=$((i+1))
    log INFO "[$i/$total] Ejecutando fase $p..."
    case "$p" in
      0)  phase_00_extract_key ;;
      1)  phase_01_env ;;
      2)  phase_02_schema ;;
      3)  phase_03_counts ;;
      4)  phase_04_rls_check ;;
      5)  phase_05_buckets ;;
      6)  phase_06_objects ;;
      7)  phase_07_object_probe ;;
      8)  phase_08_evidence_paths ;;
      9)  phase_09_download_evidence ;;
      10) phase_10_static_files ;;
      11) phase_11_summary ;;
      12) phase_12_enumerate_denuncias ;;
      13) phase_13_download_all_evidence ;;
      14) phase_14_dump_all_tables ;;
      15) phase_15_evidence_metadata ;;
      16) phase_16_duplicates ;;
      17) phase_17_statistics ;;
      18) phase_18_export_csv ;;
      19) phase_19_thumbnails ;;
      20) phase_20_html_report ;;
      *)  log WARN "Fase desconocida: $p" ;;
    esac
  done
  return 0
}

# =============================================================================
#  USO
# =============================================================================
usage() {
  cat <<EOF
${C_BLD}$SCRIPT_NAME v$VERSION${C_RST} — $AUTHOR
Auditoría exhaustiva de exposición Supabase + Visor de evidencias.

USO:
  bash $SCRIPT_NAME                    # Menú interactivo
  bash $SCRIPT_NAME --help             # Esta ayuda
  bash $SCRIPT_NAME --self-test        # Autotest
  bash $SCRIPT_NAME --phases ...       # Ejecución directa

OPCIONES:
  -h, --help                Ayuda.
  -i, --interactive         Menú interactivo.
  -o, --out DIR             Directorio salida.
  -l, --log DIR             Directorio logs.
  -e, --evidence DIR        Directorio evidencia.
  -d, --dump DIR            Directorio dump.
  -q, --quiet               Silencioso.
  -v, --verbose             Verboso.
  -n, --no-color            Sin colores.
  -t, --timeout SEC         Timeout (default: 30).
  -T, --table NAME          Tabla (default: denuncias).
  -B, --bucket NAME         Bucket (default: evidencias).
  -b, --sb-base URL         URL del portal.
      --phases LIST         Fases.
      --download-evidence   Habilita descarga (requiere .authorization).
      --max-downloads N     Límite descargas (default: 0 = sin límite).
      --max-retries N       Reintentos HTTP (default: 3).
      --rate-limit MS       Throttle entre requests (default: 200).
      --dry-run             Simula sin tocar el backend.
      --strict              Aborta ante cualquier anomalía.
      --no-offuscate        No ofuscar datos en reportes.
      --no-thumbs           Sin miniaturas.
      --no-html             Sin reporte HTML.
      --no-csv              Sin CSV.
      --self-test           Ejecuta autotest y sale.

FASES:
  0   Extraer clave del bundle
  1   Metadatos
  2   Esquema OpenAPI
  3   Conteo de filas
  4   RLS check
  5   Buckets
  6   Listar objetos (raíz + subcarpetas)
  7   Probar objetos (Range)
  8   Rutas de evidencia
  9   Descargar evidencia (desde tabla)
  10  Archivos estáticos
  11  Resumen
  12  Enumerar TODAS las denuncias
  13  Descargar TODA la evidencia
  14  Dump completo de tablas
  15  Metadatos de evidencia
  16  Detección de duplicados
  17  Estadísticas
  18  Exportar CSV
  19  Miniaturas
  20  Reporte HTML

SEGURIDAD:
  - Descarga deshabilitada por defecto.
  - Requiere .authorization con SHA256 de la autorización escrita.
  - DRY-RUN simula sin tocar el backend.
  - STRICT aborta ante cualquier anomalía.
  - Ofuscación automática de CI/email/teléfono/JWT en reportes.

${C_BLD}Autor:${C_RST} $AUTHOR
${C_BLD}Versión:${C_RST} $VERSION (build $BUILD_DATE)
${C_BLD}SHA256:${C_RST} $SCRIPT_HASH
EOF
}

# =============================================================================
#  PARSEO
# =============================================================================
parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      -h|--help)             usage; exit 0 ;;
      -i|--interactive)      INTERACTIVE=1; shift ;;
      -o|--out)              OUTDIR="$2"; shift 2 ;;
      -l|--log)              LOGDIR="$2"; shift 2 ;;
      -e|--evidence)         EVDDIR="$2"; shift 2 ;;
      -d|--dump)             DUMPDIR="$2"; shift 2 ;;
      -q|--quiet)            QUIET=1; shift ;;
      -v|--verbose)          VERBOSE=1; shift ;;
      -n|--no-color)         NO_COLOR=1; shift ;;
      -t|--timeout)          TIMEOUT="$2"; shift 2 ;;
      -T|--table)            TABLE="$2"; shift 2 ;;
      -B|--bucket)           BUCKET="$2"; shift 2 ;;
      -b|--sb-base)          SB_BASE="$2"; shift 2 ;;
      --phases)              PHASES="$2"; shift 2 ;;
      --download-evidence)   DOWNLOAD_EVIDENCE=1; shift ;;
      --max-downloads)       MAX_DOWNLOADS="$2"; shift 2 ;;
      --max-retries)         MAX_RETRIES="$2"; shift 2 ;;
      --rate-limit)          RATE_LIMIT_MS="$2"; shift 2 ;;
      --dry-run)             DRY_RUN=1; shift ;;
      --strict)              STRICT=1; shift ;;
      --no-offuscate)        OFFUSCATE=0; shift ;;
      --no-thumbs)           MAKE_THUMBS=0; shift ;;
      --no-html)             MAKE_HTML=0; shift ;;
      --no-csv)              EXPORT_CSV=0; shift ;;
      --self-test)           SELF_TEST=1; shift ;;
      *) die "Opción desconocida: $1 (usa -h)" ;;
    esac
  done
}

# =============================================================================
#  CARGAR .env
# =============================================================================
load_env() {
  local env_file="$SCRIPT_DIR/.env"
  if [ ! -f "$env_file" ]; then
    die "No existe $env_file. Copia .env.example a .env y edítalo."
  fi
  set -a
  # shellcheck disable=SC1090
  source "$env_file"
  set +a

  # Re-aplicar defaults (por si el .env no los define)
  SB="${SB:-}"
  KEY="${KEY:-}"
  SB_BASE="${SB_BASE:-}"
  TABLE="${TABLE:-denuncias}"
  BUCKET="${BUCKET:-evidencias}"
  TIMEOUT="${TIMEOUT:-30}"
  MAX_DOWNLOADS="${MAX_DOWNLOADS:-0}"
  MAX_RETRIES="${MAX_RETRIES:-3}"
  BACKOFF_BASE="${BACKOFF_BASE:-1}"
  RATE_LIMIT_MS="${RATE_LIMIT_MS:-200}"
  OUTDIR="${OUTDIR:-$SCRIPT_DIR/out}"
  LOGDIR="${LOGDIR:-$SCRIPT_DIR/logs}"
  EVDDIR="${EVDDIR:-$SCRIPT_DIR/evidence}"
  THUMBDIR="${THUMBDIR:-$SCRIPT_DIR/thumbnails}"
  DUMPDIR="${DUMPDIR:-$SCRIPT_DIR/dump}"

  LOG="$LOGDIR/audit.log"
  LOG_JSONL="$LOGDIR/audit.jsonl"
  REPORT_MD="$OUTDIR/report.md"
  REPORT_HTML="$OUTDIR/report.html"
}

# =============================================================================
#  MAIN
# =============================================================================
main() {
  parse_args "$@"

  if [ "$SELF_TEST" -eq 1 ]; then
    self_test
    exit $?
  fi

  load_env
  mkdir -p "$OUTDIR" "$LOGDIR" 2>/dev/null || true

  log HEAD "Auditoría Supabase v$VERSION — $AUTHOR — inicio ($TIMESTAMP)"
  log INFO "SHA256 del script: $SCRIPT_HASH"
  check_deps

  if [ "$INTERACTIVE" -eq 1 ] || [ -z "$PHASES" ]; then
    while true; do
      menu
      echo
      read -rp "¿Otra operación? [s/N]: " again
      [[ "$again" =~ ^[sS]$ ]] || break
      PHASES=""
    done
  else
    show_banner
    if [[ ",$PHASES," == *",0,"* ]] && [ -n "$SB_BASE" ]; then
      phase_00_extract_key
    fi
    if ! check_vars; then
      die "Variables incompletas. Revisa .env"
    fi
    if [ "$DOWNLOAD_EVIDENCE" -eq 1 ]; then
      require_authorization || die "Autorización no verificada."
    fi
    run_phases
    generate_report_md
    [ "$MAKE_HTML" -eq 1 ] && phase_20_html_report
    log OK "Auditoría completa. Resultados: $OUTDIR/"
    log OK "Reporte MD:   $REPORT_MD"
    [ -f "$REPORT_HTML" ] && log OK "Reporte HTML: $REPORT_HTML"
    log OK "$AUTHOR — v$VERSION"
  fi
}

main "$@"
