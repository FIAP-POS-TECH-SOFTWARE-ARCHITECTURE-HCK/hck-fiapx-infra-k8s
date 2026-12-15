#!/usr/bin/env bash
# Testes da assinatura SigV4 do POST pré-assinado (scripts/lib/post-assinado.sh).
# O vetor esperado foi gerado pelo boto3 (generate_presigned_post, s3v4) com a
# data fixa 2026-12-14T12:00:00Z e as credenciais de exemplo da documentação AWS.
#
# Uso: bash scripts/test/post-assinado.test.sh
set -uo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/post-assinado.sh
source "$AQUI/../lib/post-assinado.sh"

falhas=0
total=0
ok()    { total=$((total + 1)); printf 'ok   - %s\n' "$1"; }
falha() { total=$((total + 1)); falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

SECRET="wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
POLICY_BOTO3="eyJleHBpcmF0aW9uIjogIjIwMjYtMTItMTRUMTI6MTU6MDBaIiwgImNvbmRpdGlvbnMiOiBbWyJzdGFydHMtd2l0aCIsICIkQ29udGVudC1UeXBlIiwgInZpZGVvLyJdLCBbImNvbnRlbnQtbGVuZ3RoLXJhbmdlIiwgMSwgNTI0Mjg4MDAwXSwgeyJidWNrZXQiOiAiaGNrLWZpYXB4LXZpZGVvcy1ob21vbG9nLTEyMzQ1Njc4OTAxMiJ9LCB7ImtleSI6ICJ1cGxvYWRzL2EvYi5tcDQifSwgeyJ4LWFtei1hbGdvcml0aG0iOiAiQVdTNC1ITUFDLVNIQTI1NiJ9LCB7IngtYW16LWNyZWRlbnRpYWwiOiAiQUtJQUlPU0ZPRE5ON0VYQU1QTEUvMjAyNjEyMTQvdXMtZWFzdC0xL3MzL2F3czRfcmVxdWVzdCJ9LCB7IngtYW16LWRhdGUiOiAiMjAyNjEyMTRUMTIwMDAwWiJ9LCB7IngtYW16LXNlY3VyaXR5LXRva2VuIjogIlRPS0VORVhFTVBMTyJ9XX0="
ASSINATURA_BOTO3="73391f6068d4a4e1eef850ea32c0e0ae0198a8be203985d3e60bb5e278bba0af"

# 1. mesma assinatura que o boto3 para a mesma policy
obtida="$(assinatura_post "$SECRET" 20261214 us-east-1 "$POLICY_BOTO3" 2>&1)"
if [ "$obtida" = "$ASSINATURA_BOTO3" ]; then
  ok "assinatura SigV4 igual à do boto3"
else
  falha "assinatura SigV4 igual à do boto3" "obtida='$obtida'"
fi

# 2. a policy montada é base64 de uma linha e traz as condições do contrato
policy="$(politica_post 2026-12-14T12:15:00Z meu-bucket uploads/a/b.mp4 "AKID/20261214/us-east-1/s3/aws4_request" 20261214T120000Z TOKEN 2>&1)"
decodificada="$(printf '%s' "$policy" | base64 -d 2>/dev/null)"
# shellcheck disable=SC2016 # $key e $Content-Type são literais da policy do S3
if [ "$(printf '%s' "$policy" | wc -l)" -eq 0 ] \
  && grep -qF '"bucket":"meu-bucket"' <<<"$decodificada" \
  && grep -qF '["eq","$key","uploads/a/b.mp4"]' <<<"$decodificada" \
  && grep -qF '["starts-with","$Content-Type","video/"]' <<<"$decodificada" \
  && grep -qF '["content-length-range",1,524288000]' <<<"$decodificada" \
  && grep -qF '"x-amz-security-token":"TOKEN"' <<<"$decodificada"; then
  ok "policy em base64 de uma linha com bucket, key, Content-Type video/, tamanho e token"
else
  falha "policy em base64 de uma linha com bucket, key, Content-Type video/, tamanho e token" "decodificada='$decodificada'"
fi

# 3. sem token de sessão, a condição do token não entra
policy="$(politica_post 2026-12-14T12:15:00Z b k cred 20261214T120000Z "" 2>&1)"
if ! grep -q 'x-amz-security-token' <<<"$(printf '%s' "$policy" | base64 -d 2>/dev/null)"; then
  ok "sem token de sessão a policy não exige x-amz-security-token"
else
  falha "sem token de sessão a policy não exige x-amz-security-token"
fi

printf '\n%d/%d passaram\n' "$((total - falhas))" "$total"
[ "$falhas" -eq 0 ]
