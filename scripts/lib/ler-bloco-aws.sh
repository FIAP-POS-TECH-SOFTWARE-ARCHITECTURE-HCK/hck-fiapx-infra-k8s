#!/usr/bin/env bash
# Lê do stdin o bloco [default] copiado do AWS Details do Learner Lab e exporta
# AK, SK e ST. Tolera \r\n (colado do Windows) e o \x1A do Ctrl+Z.
# Devolve 2 e escreve "campo ausente: <nome>" no stderr se faltar algum campo.

_campo_aws() {
  local nome="$1" texto="$2"
  printf '%s\n' "$texto" \
    | sed -n "s/^[[:space:]]*${nome}[[:space:]]*=[[:space:]]*//p" \
    | head -n 1 \
    | sed 's/[[:space:]]*$//'
}

ler_bloco_aws() {
  local bloco
  bloco="$(cat | tr -d '\r\032')"

  AK="$(_campo_aws aws_access_key_id "$bloco")"
  SK="$(_campo_aws aws_secret_access_key "$bloco")"
  ST="$(_campo_aws aws_session_token "$bloco")"

  [ -n "$AK" ] || { echo "campo ausente: aws_access_key_id" >&2; return 2; }
  [ -n "$SK" ] || { echo "campo ausente: aws_secret_access_key" >&2; return 2; }
  [ -n "$ST" ] || { echo "campo ausente: aws_session_token" >&2; return 2; }

  export AK SK ST
}
