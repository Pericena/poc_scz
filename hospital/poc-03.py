
import json
import hashlib
from pathlib import Path

BASE = Path(__file__).resolve().parent
EVIDENCE = BASE / "evidencia" / "HOSP-01"

print("=" * 65)
print(" HOSP-01 | SECURITY EVIDENCE ANALYZER")
print("=" * 65)

# 1. Archivos disponibles
print("\n[1] ARCHIVOS DE EVIDENCIA")

for file in sorted(EVIDENCE.glob("*")):
    if file.is_file():
        digest = hashlib.sha256(file.read_bytes()).hexdigest()
        print(f"\nArchivo: {file.name}")
        print(f"Tamaño: {file.stat().st_size} bytes")
        print(f"SHA256: {digest}")

# 2. Analizar cabeceras
print("\n[2] ANALISIS DE CABECERAS")

header_files = [
    "headers.txt",
    "security_headers.txt",
    "get_repeat_headers.txt",
    "cache_headers.txt"
]

security_headers = [
    "strict-transport-security",
    "content-security-policy",
    "x-frame-options",
    "x-content-type-options",
    "referrer-policy",
    "permissions-policy",
    "cache-control",
    "pragma",
    "expires",
    "set-cookie",
    "vary"
]

for name in header_files:
    path = EVIDENCE / name

    if not path.exists():
        print(f"\n[NO DISPONIBLE] {name}")
        continue

    print(f"\n--- {name} ---")

    lines = path.read_text(
        encoding="utf-8",
        errors="replace"
    ).splitlines()

    for line in lines:
        if ":" not in line:
            print(line)
            continue

        key, value = line.split(":", 1)

        if key.lower().strip() in security_headers:
            print(f"{key.strip()}: {value.strip()}")

# 3. Analizar JSON original
print("\n[3] DATOS JSON")

for name in ["respuesta.json", "get_repeat.json", "cache_body.json"]:
    path = EVIDENCE / name

    if not path.exists():
        continue

    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        print(f"\n{name}: JSON válido")

        if isinstance(data, dict):
            print("Campos:", ", ".join(data.keys()))
            print("Contenido:", json.dumps(
                data, ensure_ascii=False
            ))

    except json.JSONDecodeError:
        print(f"{name}: JSON no válido")

print("\n[4] FINAL")
print("Análisis local completado.")
