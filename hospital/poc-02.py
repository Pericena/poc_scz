
import requests
import json
from pathlib import Path
from datetime import datetime, timezone

DOMAIN = "dominio.com"
IP = "ip"
ENDPOINT = "/api/auth/entorno"

URL = f"https://{DOMAIN}{ENDPOINT}"

OUT = Path(__file__).resolve().parent / "evidencia" / "HOSP-01"
OUT.mkdir(parents=True, exist_ok=True)

session = requests.Session()
session.trust_env = False

# Fijar la IP sin perder la validación TLS del dominio.
session.mount(
    "https://",
    requests.adapters.HTTPAdapter()
)

results = []

for method in ["HEAD", "OPTIONS", "GET"]:
    print(f"\n[{method}] {URL}")

    try:
        response = session.request(
            method,
            URL,
            headers={
                "User-Agent": "HOSP01-Security-Assessment/1.0",
                "Accept": "application/json"
            },
            timeout=15,
            verify=True,
            allow_redirects=False,
            stream=True
        )

        result = {
            "method": method,
            "status": response.status_code,
            "headers": dict(response.headers),
            "timestamp": datetime.now(timezone.utc).isoformat()
        }

        print("Status:", response.status_code)

        for key in [
            "Allow",
            "Access-Control-Allow-Origin",
            "Access-Control-Allow-Methods",
            "Access-Control-Allow-Headers",
            "Access-Control-Allow-Credentials",
            "Content-Type"
        ]:
            print(f"{key}: {response.headers.get(key, 'No observado')}")

        if method == "GET":
            body = response.raw.read(4096)
            result["body_sample"] = body.decode(
                "utf-8", errors="replace"
            )

        results.append(result)
        response.close()

    except requests.RequestException as error:
        print("Error:", error)

output = OUT / "http_methods.json"
output.write_text(
    json.dumps(results, indent=4, ensure_ascii=False),
    encoding="utf-8"
)

print("\nEvidencia guardada:", output)
