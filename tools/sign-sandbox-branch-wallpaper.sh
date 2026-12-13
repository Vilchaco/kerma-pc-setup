#!/usr/bin/env bash
# Firma una aprobacion schema 2 con el componente wallpaper-branch-template.
# La plantilla se lee de la rama de pruebas (sin release ni tag) y la firma cubre su SHA-256 exacto.
# Uso: sign-sandbox-branch-wallpaper.sh <version X.Y.Z> <carpeta de salida> [clave.key] [certificado.cer|.pem]
set -euo pipefail
version="${1:?version X.Y.Z}"
out="${2:?carpeta de salida}"
key="${3:-$HOME/Kerma-Sandbox-Firma/Kerma-Sandbox-Approval.key}"
cert="${4:-}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version invalida: $version" >&2; exit 1; }
url='https://raw.githubusercontent.com/Vilchaco/kerma-pc-setup/refs/heads/codex/sandbox-integrated-test/assets/wallpaper/base.jpg'
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
# KERMA_HASH_URL (opcional): URL por commit para calcular el hash sin depender de la cache de la rama.
hash_url="${KERMA_HASH_URL:-$url}"
curl -fsSL "$hash_url" -o "$work/base.jpg"
[[ "$(head -c3 "$work/base.jpg" | od -An -tx1 | tr -d ' \n')" == "ffd8ff" ]] || { echo "La plantilla no es un JPEG." >&2; exit 1; }
hash="$(openssl dgst -sha256 -r "$work/base.jpg" | cut -d' ' -f1 | tr 'a-f' 'A-F')"
printf '{"schema":2,"components":[{"type":"wallpaper-branch-template","version":"%s","assetUrl":"%s","sha256":"%s"}]}' "$version" "$url" "$hash" > "$work/approved.json"
openssl dgst -sha256 -sign "$key" -out "$work/approved.bin" "$work/approved.json"
base64 < "$work/approved.bin" | tr -d '\n' > "$work/approved.sig"
if [[ -n "$cert" ]]; then
  if openssl x509 -in "$cert" -noout -pubkey >"$work/pub.pem" 2>/dev/null; then :; else openssl x509 -inform DER -in "$cert" -noout -pubkey >"$work/pub.pem"; fi
  openssl dgst -sha256 -verify "$work/pub.pem" -signature "$work/approved.bin" "$work/approved.json"
fi
mkdir -p "$out"
cp "$work/approved.json" "$work/approved.sig" "$out/"
echo "Firmada la plantilla $version (sha256 $hash) en $out"
