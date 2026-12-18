
import socket
import ssl
import json
from datetime import datetime, timezone

DOMAIN = "dominio.com"
TARGET_IP = "192.168.1.1"

print("=" * 60)
print("HOSP-01 | RECONOCIMIENTO PUBLICO")
print("=" * 60)

# 1. Resolución DNS
print("\n[1] DNS")

try:
    addresses = socket.getaddrinfo(DOMAIN, 443)
    ips = sorted(set(item[4][0] for item in addresses))

    for ip in ips:
        print("IP:", ip)

except Exception as error:
    print("Error DNS:", error)

# 2. Certificado TLS
print("\n[2] CERTIFICADO TLS")

try:
    context = ssl.create_default_context()

    with socket.create_connection((TARGET_IP, 443), timeout=10) as sock:
        with context.wrap_socket(
            sock,
            server_hostname=DOMAIN
        ) as tls:

            cert = tls.getpeercert()

            print("Versión:", tls.version())
            print("Cifrado:", tls.cipher()[0])
            print("Emisor:", cert.get("issuer"))
            print("Válido desde:", cert.get("notBefore"))
            print("Válido hasta:", cert.get("notAfter"))
            print("Nombres SAN:")

            for name in cert.get("subjectAltName", []):
                print(" ", name)

except Exception as error:
    print("Error TLS:", error)

# 3. Registro de ejecución
print("\n[3] FINAL")
print("Dominio:", DOMAIN)
print("IP evaluada:", TARGET_IP)
print("Fecha UTC:", datetime.now(timezone.utc).isoformat())
