#!/usr/bin/env bash
# Spike: notificação do S3 → SNS → 2 filas SQS, e POST pré-assinado com limite de tamanho, na AWS (Lab).
#
# Esperado:
#   - cada fila recebe primeiro o s3:TestEvent e depois o ObjectCreated:Post do arquivo de 10 bytes;
#   - o POST de 1 byte acima do limite (1024) responde 400 EntityTooLarge.
#
# Uso: bash scripts/spikes/s3-sns-sqs.sh            # cria, testa e mostra o resultado
#      bash scripts/spikes/s3-sns-sqs.sh --limpar   # apaga tudo o que o spike criou
# Requer: aws CLI v2, node 22, npm, credenciais do Lab (aws-refresh).
set -euo pipefail
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-spike.sh
source "$AQUI/lib-spike.sh"

CONTA="$(conta_aws)"
BUCKET="${PREFIXO}-${CONTA}"
TOPICO_NOME="${PREFIXO}-uploads"
FILAS=("${PREFIXO}-processamento" "${PREFIXO}-upload-eventos")
LIMITE=1024

url_fila() { aws sqs get-queue-url --queue-name "$1" --query QueueUrl --output text 2>/dev/null | tr -d '\r'; }
arn_fila() { aws sqs get-queue-attributes --queue-url "$1" --attribute-names QueueArn --query Attributes.QueueArn --output text | tr -d '\r'; }
arn_topico() { echo "arn:aws:sns:${AWS_REGION}:${CONTA}:${TOPICO_NOME}"; }

limpar() {
  info "limpando recursos do spike"
  aws s3api put-bucket-notification-configuration --bucket "$BUCKET" --notification-configuration '{}' 2>/dev/null || true
  aws s3 rb "s3://$BUCKET" --force >/dev/null 2>&1 || true
  for nome in "${FILAS[@]}"; do
    url="$(url_fila "$nome")"
    [ -z "$url" ] || aws sqs delete-queue --queue-url "$url"
  done
  aws sns delete-topic --topic-arn "$(arn_topico)" 2>/dev/null || true
  info "limpo"
}

if [ "${1:-}" = "--limpar" ]; then
  limpar
  exit 0
fi

info "conta $CONTA, bucket $BUCKET"
TOPICO="$(aws sns create-topic --name "$TOPICO_NOME" --query TopicArn --output text | tr -d '\r')"
aws sns set-topic-attributes --topic-arn "$TOPICO" --attribute-name Policy --attribute-value \
  "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Principal\":{\"Service\":\"s3.amazonaws.com\"},\"Action\":\"sns:Publish\",\"Resource\":\"$TOPICO\",\"Condition\":{\"ArnLike\":{\"aws:SourceArn\":\"arn:aws:s3:::$BUCKET\"},\"StringEquals\":{\"aws:SourceAccount\":\"$CONTA\"}}}]}"

URLS=()
for nome in "${FILAS[@]}"; do
  url="$(aws sqs create-queue --queue-name "$nome" --query QueueUrl --output text | tr -d '\r')"
  arn="$(arn_fila "$url")"
  aws sqs set-queue-attributes --queue-url "$url" --attributes \
    "{\"Policy\":\"{\\\"Version\\\":\\\"2012-10-17\\\",\\\"Statement\\\":[{\\\"Effect\\\":\\\"Allow\\\",\\\"Principal\\\":{\\\"Service\\\":\\\"sns.amazonaws.com\\\"},\\\"Action\\\":\\\"sqs:SendMessage\\\",\\\"Resource\\\":\\\"$arn\\\",\\\"Condition\\\":{\\\"ArnEquals\\\":{\\\"aws:SourceArn\\\":\\\"$TOPICO\\\"}}}]}\"}"
  aws sns subscribe --topic-arn "$TOPICO" --protocol sqs --notification-endpoint "$arn" \
    --attributes RawMessageDelivery=true >/dev/null
  URLS+=("$url")
done

aws s3api create-bucket --bucket "$BUCKET" >/dev/null 2>&1 || info "bucket já existe"
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-notification-configuration --bucket "$BUCKET" --notification-configuration \
  "{\"TopicConfigurations\":[{\"TopicArn\":\"$TOPICO\",\"Events\":[\"s3:ObjectCreated:*\"],\"Filter\":{\"Key\":{\"FilterRules\":[{\"Name\":\"prefix\",\"Value\":\"uploads/\"}]}}}]}"
info "recursos criados"

# POST pré-assinado com o SDK, num diretório temporário (sem dependência no repo).
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
(cd "$TMP" && npm init -y >/dev/null && npm install --silent @aws-sdk/client-s3@3 @aws-sdk/s3-presigned-post@3 >/dev/null)
cat >"$TMP/post.mjs" <<'NODE'
import { S3Client } from "@aws-sdk/client-s3";
import { createPresignedPost } from "@aws-sdk/s3-presigned-post";
import { randomUUID } from "node:crypto";
const [bucket, limite, bytes] = [process.argv[2], Number(process.argv[3]), Number(process.argv[4])];
const chave = `uploads/${randomUUID()}/${randomUUID()}.mp4`;
const { url, fields } = await createPresignedPost(new S3Client({}), {
  Bucket: bucket, Key: chave, Expires: 900,
  Conditions: [["content-length-range", 1, limite]], Fields: { "Content-Type": "video/mp4" },
});
const form = new FormData();
Object.entries(fields).forEach(([k, v]) => form.append(k, v));
form.append("file", new Blob([Buffer.alloc(bytes, 1)], { type: "video/mp4" }), "video.mp4");
const resposta = await fetch(url, { method: "POST", body: form });
const corpo = await resposta.text();
console.log(JSON.stringify({ chave, status: resposta.status, erro: (corpo.match(/<Code>(.*?)<\/Code>/) ?? [])[1] ?? null }));
NODE

info "POST de 10 bytes"
POST_OK="$(cd "$TMP" && node post.mjs "$BUCKET" "$LIMITE" 10)"
info "$POST_OK"
info "POST de $((LIMITE + 1)) bytes"
POST_GRANDE="$(cd "$TMP" && node post.mjs "$BUCKET" "$LIMITE" $((LIMITE + 1)))"
info "$POST_GRANDE"

for url in "${URLS[@]}"; do
  info "mensagens em $url"
  for _ in 1 2 3; do
    aws sqs receive-message --queue-url "$url" --wait-time-seconds 10 --max-number-of-messages 10 \
      --query 'Messages[].Body' --output text | tr -d '\r' | cut -c1-300
  done
done

resultado "POST ok: $POST_OK"
resultado "POST acima do limite (esperado 400 EntityTooLarge): $POST_GRANDE"
resultado "confira acima: cada fila com s3:TestEvent e depois ObjectCreated:Post da chave do POST ok"
info "rode com --limpar no mesmo dia"
