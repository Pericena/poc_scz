# Descargar los archivos que subiste (PoC huérfanos)

Los archivos que subiste están en el bucket `evidencias`, en la carpeta `f73e578b-d063-43eb-a7a6-c3faad98a3cc/`. Aquí tienes cómo **listarlos** y **descargarlos** para verificar qué quedó.

---

## 1. Listar todo lo que hay en esa carpeta

```bash
curl -sS -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  -H "Content-Type: application/json" \
  --data '{"prefix":"f73e578b-d063-43eb-a7a6-c3faad98a3cc/","limit":100,"offset":0}' \
  "$SB/storage/v1/object/list/evidencias" \
  | jq -r '.[] | "\(.name)  |  \(.metadata.size // "?") bytes  |  \(.updated_at // "?")"'
```

Deberías ver algo así:

```
poc-cd528702-dea6-4c85-80f4-f5c1f89084d3.png        |  70 bytes    |  2026-11-30T20:59:25Z
luishino-1d042c6e-53a1-481d-85b6-e11a941fa61d.png   |  1503 bytes  |  2026-11-30T21:01:04Z
luishino-6d8956cc-914c-4917-9ad8-85506da57779.png   |  1503 bytes  |  2026-11-30T21:01:31Z  ← dry-run, no debería existir
```

> **Nota:** El de `6d8956cc` fue del `--dry-run`, así que **no debería existir**. Si aparece, es que el dry-run **sí subió** (bug). Verifícalo.

---

## 2. Descargar cada archivo

```bash
# Crear carpeta destino
mkdir -p out/poc-subidos

# Listar nombres
NAMES=$(curl -sS -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  -H "Content-Type: application/json" \
  --data '{"prefix":"f73e578b-d063-43eb-a7a6-c3faad98a3cc/","limit":100,"offset":0}' \
  "$SB/storage/v1/object/list/evidencias" | jq -r '.[].name')

# Descargar cada uno
echo "$NAMES" | while read -r f; do
  [ -z "$f" ] && continue
  ENC=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$f")
  DEST="out/poc-subidos/$f"
  CODE=$(curl -sSL --max-time 60 \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -o "$DEST" -w '%{http_code}' \
    "$SB/storage/v1/object/evidencias/f73e578b-d063-43eb-a7a6-c3faad98a3cc/$ENC")
  if [ "$CODE" = "200" ] || [ "$CODE" = "206" ]; then
    SZ=$(stat -c%s "$DEST" 2>/dev/null || echo 0)
    H=$(sha256sum "$DEST" | awk '{print $1}')
    echo "[+] $f  ($SZ bytes)  sha256:${H:0:16}..."
  else
    echo "[x] $f  HTTP $CODE"
  fi
done
```

---

## 3. Verificar qué descargaste

```bash
# Listar archivos descargados
ls -la out/poc-subidos/

# Ver tipo MIME y tamaño
file out/poc-subidos/*

# Ver hashes
sha256sum out/poc-subidos/*

# Abrir uno (si es imagen)
xdg-open out/poc-subidos/luishino-*.png 2>/dev/null || \
  explorer.exe out/poc-subidos/luishino-*.png
```

---

## Script completo — `descargar-poc-subidos.sh`

```bash
#!/usr/bin/env bash
# =============================================================================
#  descargar-poc-subidos.sh — Lista y descarga archivos PoC del bucket
#  Uso: bash descargar-poc-subidos.sh [--prefix PREFIX]
# =============================================================================
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SCRIPT_DIR/.env" ] && { set -a; source "$SCRIPT_DIR/.env"; set +a; }
: "${SB:?}"; : "${KEY:?}"

BUCKET="${BUCKET:-evidencias}"
TIMEOUT="${TIMEOUT:-30}"
DENUNCIA_ID="${DENUNCIA_ID:-f73e578b-d063-43eb-a7a6-c3faad98a3cc}"
PREFIX="${1:-$DENUNCIA_ID/}"
DEST_DIR="${OUTDIR:-$SCRIPT_DIR/out}/poc-subidos"

mkdir -p "$DEST_DIR"

head() { printf "\n\033[1m\033[0;35m═══ %s ═══\033[0m\n" "$*"; }
log()  { printf "\033[0;36m[i]\033[0m %s\n" "$*"; }
ok()   { printf "\033[0;32m[+] \033[0m %s\n" "$*"; }
warn() { printf "\033[0;33m[!]\033[0m %s\n" "$*"; }
err()  { printf "\033[0;31m[x]\033[0m %s\n" "$*" >&2; }

# =============================================================================
head "1. Listando archivos en '$PREFIX'"
# =============================================================================
LIST_JSON=$(curl -sS --max-time "$TIMEOUT" \
  -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  -H "Content-Type: application/json" \
  --data "{\"prefix\":\"$PREFIX\",\"limit\":100,\"offset\":0}" \
  "$SB/storage/v1/object/list/$BUCKET" 2>/dev/null || echo '[]')

N=$(echo "$LIST_JSON" | jq 'length' 2>/dev/null || echo 0)
if [ "$N" -eq 0 ]; then
  warn "No hay archivos en '$PREFIX'"
  exit 0
fi

ok "$N archivos encontrados:"
echo "$LIST_JSON" | jq -r '.[] | "  \(.name)  (\(.metadata.size // "?") bytes)  \(.updated_at // "?")"'

# =============================================================================
head "2. Descargando a '$DEST_DIR'"
# =============================================================================
OK=0; FAIL=0; TOTAL=0

echo "$LIST_JSON" | jq -r '.[].name' | while read -r f; do
  [ -z "$f" ] && continue
  TOTAL=$((TOTAL+1))
  ENC=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "$f" 2>/dev/null || echo "$f")
  DEST="$DEST_DIR/$f"
  log "[$TOTAL] $f"
  CODE=$(curl -sSL --max-time 60 \
    -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
    -o "$DEST" -w '%{http_code}' \
    "$SB/storage/v1/object/$BUCKET/$PREFIX$ENC" 2>/dev/null || echo "000")
  if [ "$CODE" = "200" ] || [ "$CODE" = "206" ]; then
    SZ=$(stat -c%s "$DEST" 2>/dev/null || echo 0)
    H=$(sha256sum "$DEST" | awk '{print $1}')
    MIME=$(file --mime-type -b "$DEST" 2>/dev/null || echo "?")
    ok "  OK ($SZ bytes) $MIME sha256:${H:0:16}..."
  else
    err "  FALLÓ (HTTP $CODE)"
    [ -f "$DEST" ] && rm -f "$DEST"
  fi
done

# =============================================================================
head "3. Resumen"
# =============================================================================
echo "Directorio: $DEST_DIR"
ls -la "$DEST_DIR" 2>/dev/null | tail -n +2
echo
echo "Para ver una imagen:"
echo "  xdg-open $DEST_DIR/*.png"
echo "  # o en WSL:"
echo "  explorer.exe $DEST_DIR/"
```

---

## 4. Ver el contenido de la imagen Python

El PNG de `poc-5.sh` tiene **barras negras simulando "LUISHINO"** (no texto real). Para verlo:

```bash
# Convertir a ASCII art (sin ImageMagick)
python3 - <<'EOF'
import sys, struct, zlib
f = "out/poc-subidos/luishino-1d042c6e-53a1-481d-85b6-e11a941fa61d.png"
import os
if not os.path.exists(f):
    print("No existe, ajusta el nombre"); sys.exit(1)
data = open(f, "rb").read()
# Parse PNG mínimo
pos = 8
w = h = None
idat = b""
while pos < len(data):
    ln = struct.unpack(">I", data[pos:pos+4])[0]
    typ = data[pos+4:pos+8]
    chunk = data[pos+8:pos+8+ln]
    if typ == b"IHDR":
        w, h = struct.unpack(">II", chunk[:8])
    elif typ == b"IDAT":
        idat += chunk
    pos += 12 + ln
raw = zlib.decompress(idat)
# ASCII art (downsample a 60x30)
step_x = max(1, w // 60)
step_y = max(1, h // 30)
line = b""
for y in range(0, h, step_y):
    row = raw[y*(w*3+1):(y+1)*(w*3+1)]
    for x in range(0, w, step_x):
        px = row[x*3:x*3+3] if x*3+3 <= len(row) else b"\x00\x00\x00"
        if len(px) < 3: px = b"\x00\x00\x00"
        r, g, b = px[0], px[1], px[2]
        lum = (r*299 + g*587 + b*114) // 1000
        line += b" " if lum > 200 else (b"." if lum > 100 else b"#")
    print(line.decode())
    line = b""
EOF
```

Verás algo como:

```
##############################################################
##############################################################
##############################################################

          #   #   #   #   #   #   #   #   #   #
          #   #   #   #   #   #   #   #   #   #
          #   #   #   #   #   #   #   #   #   #
          #   #   #   #   #   #   #   #   #   #
          #   #   #   #   #   #   #   #   #   #
          #   #   #   #   #   #   #   #   #   #

##############################################################
##############################################################
```

Las barras horizontales superiores = barra morada (convertida a negro en ASCII). Las 9 barras verticales = "LUISHINO".

---

## 5. Limpiar los archivos huérfanos (si quieres)

Si ya los descargaste y quieres limpiar el bucket:

```bash
# Intentar borrar
bash poc-5.sh --limpiar

# Verificar que se borraron
curl -sS -H "apikey: $KEY" -H "Authorization: Bearer $KEY" \
  -H "Content-Type: application/json" \
  --data '{"prefix":"f73e578b-d063-43eb-a7a6-c3faad98a3cc/","limit":100,"offset":0}' \
  "$SB/storage/v1/object/list/evidencias" | jq -r '.[].name'
```

Si `--limpiar` falla con `HTTP 403`, significa que **el bucket no permite `DELETE` a `anon`**. En ese caso:

- **Documenta como H-12** (archivos huérfanos no limpiables con `anon`)
- **Solo el GAD puede limpiar** con `service_role`
- **Incluye en el reporte** los nombres exactos de los archivos huérfanos para que el GAD los borre

---

## Resumen

| Acción | Comando |
|---|---|
| Listar archivos subidos | `curl ... --data '{"prefix":"f73e578b-..."}' .../list/evidencias` |
| Descargar todos | `bash descargar-poc-subidos.sh` |
| Ver imagen | `xdg-open out/poc-subidos/luishino-*.png` o `explorer.exe` |
| Ver ASCII art | script Python arriba |
| Limpiar | `bash poc-5.sh --limpiar` |
| Verificar limpieza | listar de nuevo con `prefix` |

**Pásame la salida del script de descarga** y te confirmo qué archivos quedaron, sus tamaños y hashes. Si `--limpiar` falla, lo documentamos como H-12.