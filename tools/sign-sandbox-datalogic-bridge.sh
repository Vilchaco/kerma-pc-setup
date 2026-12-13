#!/usr/bin/env bash
# Crea una aprobación schema 2 para un bridge Datalogic inmutable por commit.
# Este script genera un manifiesto SOLO con Datalogic. Combina otros componentes aprobados antes de reemplazar approved.json.
# Uso: sign-sandbox-datalogic-bridge.sh <version X.Y.Z> <commit SHA completo> <salida> <clave.key> [certificado.cer|.pem]
set -euo pipefail
version="${1:?version X.Y.Z}"
commit="${2:?SHA completo del commit que contiene el bridge}"
out="${3:?carpeta de salida}"
key="${4:?clave privada de aprobación}"
cert="${5:-}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version invalida: $version" >&2; exit 1; }
[[ "$commit" =~ ^[A-Fa-f0-9]{40}$ ]] || { echo "Usa el SHA Git completo de 40 caracteres; no se firman ramas mutables." >&2; exit 1; }
commit="$(printf '%s' "$commit" | tr 'A-F' 'a-f')"
[[ -f "$key" ]] || { echo "No existe la clave privada: $key" >&2; exit 1; }
url="https://raw.githubusercontent.com/Vilchaco/kerma-pc-setup/${commit}/assets/Datalogic%20v2/Matrix120-Keyboard-Wedge.ps1"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
curl -fsSL "$url" -o "$work/Matrix120-Keyboard-Wedge.ps1"
grep -q 'COM3' "$work/Matrix120-Keyboard-Wedge.ps1" || { echo "El bridge no declara COM3." >&2; exit 1; }
grep -q '460800' "$work/Matrix120-Keyboard-Wedge.ps1" || { echo "El bridge no declara 460800 baud." >&2; exit 1; }
grep -q '750' "$work/Matrix120-Keyboard-Wedge.ps1" || { echo "El bridge no declara el rearme de 750 ms." >&2; exit 1; }
hash="$(openssl dgst -sha256 -r "$work/Matrix120-Keyboard-Wedge.ps1" | cut -d' ' -f1 | tr 'a-f' 'A-F')"
printf '{"schema":2,"components":[{"type":"datalogic-bridge","version":"%s","assetUrl":"%s","sha256":"%s"}]}' "$version" "$url" "$hash" > "$work/approved.json"
openssl dgst -sha256 -sign "$key" -out "$work/approved.bin" "$work/approved.json"
base64 < "$work/approved.bin" | tr -d '\n' > "$work/approved.sig"
if [[ -n "$cert" ]]; then
  if openssl x509 -in "$cert" -noout -pubkey >"$work/pub.pem" 2>/dev/null; then :; else openssl x509 -inform DER -in "$cert" -noout -pubkey >"$work/pub.pem"; fi
  openssl dgst -sha256 -verify "$work/pub.pem" -signature "$work/approved.bin" "$work/approved.json"
fi
mkdir -p "$out"
cp "$work/approved.json" "$work/approved.sig" "$out/"
echo "Aprobado Datalogic $version desde commit $commit (SHA-256 $hash) en $out"
echo "AVISO: approved.json contiene únicamente Datalogic; combina los demás componentes aprobados antes de publicarlo."
