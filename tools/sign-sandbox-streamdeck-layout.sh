#!/usr/bin/env bash
# Firma una aprobacion schema 2 con el componente streamdeck-sandbox-layout (mover botones del perfil Sandbox).
# El manifiesto solo lleva datos: el perfil (fijo: Sandbox) y movimientos "col,fila>col,fila[@ActionID]". Nunca comandos.
# Uso: sign-sandbox-streamdeck-layout.sh <version X.Y.Z> <carpeta de salida> <clave.key> [certificado.cer|.pem] [movimientos]
# Sin movimientos: sube una fila los cuatro iconos de los perfiles de juego (0,1>0,0 1,1>1,0 2,1>2,0 3,1>3,0).
set -euo pipefail
version="${1:?version X.Y.Z}"
out="${2:?carpeta de salida}"
key="${3:?clave privada}"
cert="${4:-}"
moves="${5:-0,1>0,0 1,1>1,0 2,1>2,0 3,1>3,0}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version invalida: $version" >&2; exit 1; }
items=""; n=0
for mv in $moves; do
  [[ "$mv" =~ ^([0-4],[0-2])\>([0-4],[0-2])(@([a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}))?$ ]] || { echo "Movimiento invalido: $mv" >&2; exit 1; }
  from="${BASH_REMATCH[1]}"; to="${BASH_REMATCH[2]}"; id="${BASH_REMATCH[4]}"
  [[ "$from" != "$to" ]] || { echo "Origen y destino iguales: $mv" >&2; exit 1; }
  action_id=""
  [[ -z "$id" ]] || action_id=",\"actionId\":\"$id\""
  items+="${items:+,}{\"from\":\"$from\",\"to\":\"$to\"${action_id}}"; n=$((n+1))
done
(( n >= 1 && n <= 15 )) || { echo "Numero de movimientos invalido" >&2; exit 1; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
printf '{"schema":2,"components":[{"type":"streamdeck-sandbox-layout","version":"%s","profile":"Sandbox","moves":[%s]}]}' "$version" "$items" > "$work/approved.json"
openssl dgst -sha256 -sign "$key" -out "$work/approved.bin" "$work/approved.json"
base64 < "$work/approved.bin" | tr -d '\n' > "$work/approved.sig"
if [[ -n "$cert" ]]; then
  if openssl x509 -in "$cert" -noout -pubkey >"$work/pub.pem" 2>/dev/null; then :; else openssl x509 -inform DER -in "$cert" -noout -pubkey >"$work/pub.pem"; fi
  openssl dgst -sha256 -verify "$work/pub.pem" -signature "$work/approved.bin" "$work/approved.json"
fi
mkdir -p "$out"
cp "$work/approved.json" "$work/approved.sig" "$out/"
echo "Firmado el cambio de Stream Deck $version ($n movimiento(s)) en $out"
