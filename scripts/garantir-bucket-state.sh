#!/usr/bin/env bash
# Cria o bucket do state Terraform se ele ainda não existe na conta (conta nova do
# Lab), com versionamento, bloqueio público e criptografia. Se já existe, não mexe.
#
# Uso: scripts/garantir-bucket-state.sh "$(scripts/backend.sh)"
#      scripts/garantir-bucket-state.sh hck-fiapx-tfstate-<conta>
set -euo pipefail

BUCKET="${1:-}"
BUCKET="${BUCKET#bucket=}"
REGIAO="${AWS_REGION:-us-east-1}"
if [ -z "$BUCKET" ]; then
  echo "uso: garantir-bucket-state.sh <bucket | bucket=<bucket>>" >&2
  exit 2
fi

if erro="$(aws s3api head-bucket --bucket "$BUCKET" 2>&1)"; then
  echo "bucket de state $BUCKET já existe"
  exit 0
fi
if ! grep -qE '\(404\)|Not Found|NoSuchBucket' <<<"$erro"; then
  echo "garantir-bucket-state: não consegui conferir $BUCKET (403 = o nome é de outra conta ou falta permissão): $erro" >&2
  exit 1
fi

echo "criando bucket de state $BUCKET"
aws s3api create-bucket --bucket "$BUCKET" --region "$REGIAO" >/dev/null
aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3api put-bucket-encryption --bucket "$BUCKET" --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
echo "bucket de state $BUCKET criado"
