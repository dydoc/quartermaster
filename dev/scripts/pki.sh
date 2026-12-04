#!/usr/bin/env bash
# Generate the dev-only CA and the Keycloak server certificate into .pki/ (git-ignored).
# Idempotent: does nothing if the files exist. Throwaway material, local development only.
set -euo pipefail
HOST="${1:-qm-keycloak}"
DIR="$(cd "$(dirname "$0")/.." && pwd)/.pki"
[ -f "$DIR/ca.crt" ] && [ -f "$DIR/keycloak.crt" ] && [ -f "$DIR/keycloak.key" ] && exit 0
umask 077; mkdir -p "$DIR"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=quartermaster dev CA" \
  -keyout "$DIR/ca.key" -out "$DIR/ca.crt" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj "/CN=$HOST" -keyout "$DIR/keycloak.key" -out "$DIR/keycloak.csr" 2>/dev/null
printf 'subjectAltName=DNS:%s,DNS:localhost\nextendedKeyUsage=serverAuth\n' "$HOST" > "$DIR/ext.cnf"
openssl x509 -req -in "$DIR/keycloak.csr" -CA "$DIR/ca.crt" -CAkey "$DIR/ca.key" -CAcreateserial \
  -days 30 -extfile "$DIR/ext.cnf" -out "$DIR/keycloak.crt" 2>/dev/null
rm -f "$DIR/keycloak.csr" "$DIR/ext.cnf" "$DIR/ca.srl"
# The Keycloak container runs as a non-root user and must read the key (throwaway dev key).
chmod 644 "$DIR/keycloak.key" "$DIR/keycloak.crt" "$DIR/ca.crt"
echo "pki: generated dev CA and certificate for $HOST in $DIR"
