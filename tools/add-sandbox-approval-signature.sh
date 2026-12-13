#!/usr/bin/env bash
# Añade (o reemplaza) TU firma sobre un approved.json existente, sin regenerarlo.
# Cada administrador firma con su propia clave; el PC cuenta firmantes distintos.
# Uso: add-sandbox-approval-signature.sh <approved.json> <approved.sigs> <clave.key> <certificado.cer|.pem>
# Si approved.sigs no existe se crea. Publica approved.json + approved.sigs juntos.
set -euo pipefail
json="${1:?approved.json}"; sigs="${2:?approved.sigs (entrada/salida)}"; key="${3:?clave privada}"; cert="${4:?certificado publico}"
[[ -f "$json" && -f "$key" && -f "$cert" ]] || { echo "Falta approved.json, clave o certificado." >&2; exit 1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
if openssl x509 -in "$cert" -outform DER -out "$work/c.der" 2>/dev/null; then :; else openssl x509 -inform DER -in "$cert" -outform DER -out "$work/c.der"; fi
keyid="$(openssl dgst -sha1 -r "$work/c.der" | cut -d' ' -f1 | tr 'a-f' 'A-F')"
openssl x509 -inform DER -in "$work/c.der" -noout -pubkey > "$work/pub.pem"
openssl dgst -sha256 -sign "$key" -out "$work/sig.bin" "$json"
openssl dgst -sha256 -verify "$work/pub.pem" -signature "$work/sig.bin" "$json" >/dev/null || { echo "La clave no corresponde al certificado." >&2; exit 1; }
sig="$(base64 < "$work/sig.bin" | tr -d '\n')"
KEYID="$keyid" SIG="$sig" python3 - "$sigs" <<'PY'
import json, os, sys
p = sys.argv[1]
d = json.load(open(p)) if os.path.exists(p) else {"signatures": []}
d["signatures"] = [e for e in d["signatures"] if e["keyId"].upper() != os.environ["KEYID"]]
d["signatures"].append({"keyId": os.environ["KEYID"], "sig": os.environ["SIG"]})
open(p, "w").write(json.dumps(d, separators=(",", ":")))
PY
echo "Firma añadida: keyId $keyid. Firmantes en $sigs: $(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["signatures"]))' "$sigs")"
