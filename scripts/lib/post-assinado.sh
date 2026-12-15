#!/usr/bin/env bash
# POST pré-assinado do S3 (SigV4) só com openssl e base64, para scripts de teste
# rodarem sem SDK (o AWS CLI não gera POST pré-assinado). Usado com `source`.
# Mesmas condições que o video-service põe no presign: Content-Type video/ e
# tamanho de 1 byte a 500 MB.

# hmac_hex <chave em hex> <dado> → HMAC-SHA256 em hex
hmac_hex() {
  printf '%s' "$2" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$1" | sed 's/^.*= *//'
}

# assinatura_post <secret key> <AAAAMMDD> <região> <policy em base64> → assinatura hex
assinatura_post() {
  local chave
  chave="$(printf '%s' "AWS4$1" | od -An -v -tx1 | tr -d ' \n')"
  chave="$(hmac_hex "$chave" "$2")"
  chave="$(hmac_hex "$chave" "$3")"
  chave="$(hmac_hex "$chave" "s3")"
  chave="$(hmac_hex "$chave" "aws4_request")"
  hmac_hex "$chave" "$4"
}

# politica_post <expiração ISO> <bucket> <key> <x-amz-credential> <x-amz-date> <token ou vazio> → policy em base64 (uma linha)
politica_post() {
  local token=""
  [ -n "$6" ] && token=",{\"x-amz-security-token\":\"$6\"}"
  # shellcheck disable=SC2016 # $key e $Content-Type são literais da policy do S3
  printf '{"expiration":"%s","conditions":[{"bucket":"%s"},["eq","$key","%s"],["starts-with","$Content-Type","video/"],["content-length-range",1,524288000],{"x-amz-algorithm":"AWS4-HMAC-SHA256"},{"x-amz-credential":"%s"},{"x-amz-date":"%s"}%s]}' \
    "$1" "$2" "$3" "$4" "$5" "$token" | base64 | tr -d '\r\n'
}
