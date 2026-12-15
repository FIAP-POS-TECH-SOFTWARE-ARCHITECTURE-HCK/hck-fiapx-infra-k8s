#!/usr/bin/env bash
# Teste de aceite da plataforma de um ambiente, de ponta a ponta:
#   1. lê os SSM /fiapx/<env>/... (falha se a infra não foi aplicada);
#   2. sobe 10 bytes por POST pré-assinado em uploads/<uuid>/<uuid>.mp4 e espera o
#      ObjectCreated nas filas processamento e upload-eventos (S3 → SNS uploads → SQS);
#   3. publica um VideoFalhou de exemplo no tópico de eventos e espera nas filas
#      video-eventos e notificacao (FilterPolicy por tipo/origem);
#   4. faz OPTIONS no bucket com uma Origin do CORS e espera Access-Control-Allow-Origin;
#   5. apaga o que criou. Sai com 0 se tudo passou.
#
# Uso: bash test/verificar-upload.sh <homolog|prod>
#   AWS_ENDPOINT_URL=http://localhost:4566   para rodar contra o MiniStack
#   EXEMPLO_VIDEO_FALHOU=<arquivo>           exemplo do evento (padrão: contratos/ do video-service@develop)
#
# Com os serviços já no ar, o processor e o video-service disputam as mensagens
# com este teste: ele é feito para rodar logo após o apply da infra.
set -euo pipefail

AMBIENTE="${1:?uso: verificar-upload.sh <homolog|prod>}"
REGIAO="${AWS_REGION:-us-east-1}"
ESPERA_MAXIMA="${ESPERA_MAXIMA:-90}"
URL_EXEMPLO="https://raw.githubusercontent.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/develop/contratos/exemplos/VideoFalhou.json"

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib/post-assinado.sh
source "$AQUI/../scripts/lib/post-assinado.sh"

ENDPOINT=()
[ -n "${AWS_ENDPOINT_URL:-}" ] && ENDPOINT=(--endpoint-url "$AWS_ENDPOINT_URL")
awsx() { aws --region "$REGIAO" "${ENDPOINT[@]}" --output text "$@" | tr -d '\r'; }

falhas=0
ok()    { printf 'ok   - %s\n' "$1"; }
falha() { falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; return 0; }

uuid() {
  local h
  h="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
  printf '%s-%s-4%s-a%s-%s' "${h:0:8}" "${h:8:4}" "${h:13:3}" "${h:17:3}" "${h:20:12}"
}

TMP="$(mktemp -d)"
CHAVE=""
limpar() {
  [ -n "$CHAVE" ] && awsx s3api delete-object --bucket "$BUCKET" --key "$CHAVE" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap limpar EXIT

# esperar_mensagem <url da fila> <trecho do corpo> → 0 se achou (e apagou) a mensagem.
# Apaga o s3:TestEvent que a AWS manda ao configurar a notificação; as demais
# mensagens voltam a ficar visíveis em 5 s.
esperar_mensagem() {
  local fila="$1" trecho="$2" limite=$((SECONDS + ESPERA_MAXIMA)) handle corpo
  while [ "$SECONDS" -lt "$limite" ]; do
    while IFS=$'\t' read -r handle corpo; do
      [ -z "$handle" ] || [ "$handle" = "None" ] && continue
      if grep -qF -- "$trecho" <<<"$corpo"; then
        awsx sqs delete-message --queue-url "$fila" --receipt-handle "$handle" >/dev/null
        return 0
      fi
      if grep -qF 's3:TestEvent' <<<"$corpo"; then
        awsx sqs delete-message --queue-url "$fila" --receipt-handle "$handle" >/dev/null
      fi
    done < <(awsx sqs receive-message --queue-url "$fila" --max-number-of-messages 10 --wait-time-seconds 5 \
      --visibility-timeout 5 --query 'Messages[].[ReceiptHandle,Body]')
  done
  return 1
}

# 1. SSM do ambiente
ssm() { awsx ssm get-parameter --name "/fiapx/$AMBIENTE/$1" --query Parameter.Value; }
if ! BUCKET="$(ssm s3-bucket-videos 2>/dev/null)" || [ -z "$BUCKET" ]; then
  echo "FAIL - SSM /fiapx/$AMBIENTE/s3-bucket-videos não existe: a infra deste ambiente não foi aplicada"
  exit 1
fi
TOPICO_EVENTOS="$(ssm sns-eventos-arn)"
FILA_PROCESSAMENTO="$(ssm sqs-processamento-url)"
FILA_UPLOAD_EVENTOS="$(ssm sqs-upload-eventos-url)"
FILA_VIDEO_EVENTOS="$(ssm sqs-video-eventos-url)"
FILA_NOTIFICACAO="$(ssm sqs-notificacao-url)"
ssm sqs-processamento-dlq-url >/dev/null
ok "SSM de /fiapx/$AMBIENTE lidos (bucket $BUCKET)"

# 2. Upload por POST pré-assinado → ObjectCreated nas duas filas do tópico uploads
AK="${AWS_ACCESS_KEY_ID:-$(aws configure get aws_access_key_id | tr -d '\r')}"
SK="${AWS_SECRET_ACCESS_KEY:-$(aws configure get aws_secret_access_key | tr -d '\r')}"
ST="${AWS_SESSION_TOKEN:-$(aws configure get aws_session_token 2>/dev/null | tr -d '\r' || true)}"
CHAVE="uploads/$(uuid)/$(uuid).mp4"
AGORA="$(date -u +%Y%m%dT%H%M%SZ)"
CREDENCIAL="$AK/${AGORA:0:8}/$REGIAO/s3/aws4_request"
POLICY="$(politica_post "$(date -u -d '+15 minutes' +%Y-%m-%dT%H:%M:%SZ)" "$BUCKET" "$CHAVE" "$CREDENCIAL" "$AGORA" "$ST")"
ASSINATURA="$(assinatura_post "$SK" "${AGORA:0:8}" "$REGIAO" "$POLICY")"
if [ -n "${AWS_ENDPOINT_URL:-}" ]; then URL_BUCKET="$AWS_ENDPOINT_URL/$BUCKET"; else URL_BUCKET="https://$BUCKET.s3.$REGIAO.amazonaws.com"; fi

printf '0123456789' > "$TMP/video.mp4"
CAMPOS=(--form-string "key=$CHAVE" --form-string "Content-Type=video/mp4"
  --form-string "x-amz-algorithm=AWS4-HMAC-SHA256" --form-string "x-amz-credential=$CREDENCIAL"
  --form-string "x-amz-date=$AGORA" --form-string "policy=$POLICY" --form-string "x-amz-signature=$ASSINATURA")
[ -n "$ST" ] && CAMPOS+=(--form-string "x-amz-security-token=$ST")
# curl roda dentro de $TMP com caminhos relativos (o curl nativo do Windows não entende /tmp do Git Bash).
STATUS="$(cd "$TMP" && curl -sS -o resposta -w '%{http_code}' "${CAMPOS[@]}" -F "file=@video.mp4;type=video/mp4" "$URL_BUCKET/")"
if [ "$STATUS" = "204" ]; then
  ok "POST pré-assinado de 10 bytes aceito em $CHAVE"
else
  falha "POST pré-assinado de 10 bytes aceito em $CHAVE" "HTTP $STATUS: $(head -c 400 "$TMP/resposta")"
fi

for fila in "$FILA_PROCESSAMENTO" "$FILA_UPLOAD_EVENTOS"; do
  if esperar_mensagem "$fila" "$CHAVE"; then
    ok "ObjectCreated de $CHAVE chegou em ${fila##*/}"
  else
    falha "ObjectCreated de $CHAVE chegou em ${fila##*/}" "nada em ${ESPERA_MAXIMA}s"
  fi
done

# 3. VideoFalhou de exemplo no tópico de eventos → video-eventos e notificacao
if [ -n "${EXEMPLO_VIDEO_FALHOU:-}" ]; then
  cp "$EXEMPLO_VIDEO_FALHOU" "$TMP/evento.json"
else
  (cd "$TMP" && curl -sSfL -o evento.json "$URL_EXEMPLO")
fi
EVENTO_ID="$(uuid)"
# Uma linha só (como os produtores publicam): o receive em modo texto lê um corpo por linha.
tr -d '\r\n' < "$TMP/evento.json" | sed -E "s/(\"eventoId\"[[:space:]]*:[[:space:]]*\")[^\"]*\"/\1$EVENTO_ID\"/" > "$TMP/evento-novo.json"
if ! grep -qF "$EVENTO_ID" "$TMP/evento-novo.json"; then
  falha "exemplo VideoFalhou com eventoId" "campo eventoId não encontrado no exemplo"
fi
awsx sns publish --topic-arn "$TOPICO_EVENTOS" --message "$(cat "$TMP/evento-novo.json")" --message-attributes \
  '{"tipo":{"DataType":"String","StringValue":"VideoFalhou"},"origem":{"DataType":"String","StringValue":"processor"}}' >/dev/null
for fila in "$FILA_VIDEO_EVENTOS" "$FILA_NOTIFICACAO"; do
  if esperar_mensagem "$fila" "$EVENTO_ID"; then
    ok "VideoFalhou $EVENTO_ID chegou em ${fila##*/}"
  else
    falha "VideoFalhou $EVENTO_ID chegou em ${fila##*/}" "nada em ${ESPERA_MAXIMA}s"
  fi
done

# 4. CORS: OPTIONS com uma origem configurada no bucket
ORIGEM="$(awsx s3api get-bucket-cors --bucket "$BUCKET" --query 'CORSRules[0].AllowedOrigins[0]' 2>/dev/null || true)"
[ "$ORIGEM" = "*" ] && ORIGEM="https://verificacao.fiapx.local"
if [ -z "$ORIGEM" ] || [ "$ORIGEM" = "None" ]; then
  falha "CORS do bucket configurado" "get-bucket-cors sem AllowedOrigins"
else
  CABECALHOS="$(cd "$TMP" && curl -sS -o corpo-cors -D - -X OPTIONS -H "Origin: $ORIGEM" -H "Access-Control-Request-Method: POST" "$URL_BUCKET/uploads/cors" | tr -d '\r')"
  if grep -qiE '^access-control-allow-origin: *(\*|'"$ORIGEM"')$' <<<"$CABECALHOS"; then
    ok "CORS responde Access-Control-Allow-Origin para $ORIGEM"
  else
    falha "CORS responde Access-Control-Allow-Origin para $ORIGEM" "$(head -n 1 <<<"$CABECALHOS")"
  fi
fi

if [ "$falhas" -eq 0 ]; then
  echo "verificar-upload: $AMBIENTE ok"
else
  echo "verificar-upload: $falhas falha(s) em $AMBIENTE"
  exit 1
fi
