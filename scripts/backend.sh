#!/usr/bin/env bash
# Imprime o backend-config do state Terraform da conta AWS da credencial atual:
#   bucket=hck-fiapx-tfstate-<conta>
# A conta é descoberta pelo sts em tempo de execução; nenhum id de conta fica no repo.
#
# Uso: terraform init -backend-config="$(scripts/backend.sh)"
set -euo pipefail

if ! conta="$(aws sts get-caller-identity --query Account --output text)"; then
  echo "backend.sh: não consegui ler a conta pelo sts (credencial ausente ou expirada? rode o aws-refresh)" >&2
  exit 1
fi
conta="$(printf '%s' "$conta" | tr -d '\r\n')"

if ! [[ "$conta" =~ ^[0-9]{12}$ ]]; then
  echo "backend.sh: resposta do sts não é um id de conta: '$conta'" >&2
  exit 1
fi

echo "bucket=hck-fiapx-tfstate-$conta"
