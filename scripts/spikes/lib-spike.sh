#!/usr/bin/env bash
# Funções comuns dos spikes na AWS. Usado com `source`.
# Todo recurso criado leva o prefixo hck-fiapx-spike- e é removido pelo --limpar do próprio script.

export MSYS_NO_PATHCONV=1
export AWS_REGION="${AWS_REGION:-us-east-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
# shellcheck disable=SC2034 # usado pelos scripts que fazem source desta lib
PREFIXO="hck-fiapx-spike"

info() { printf '[spike] %s\n' "$*"; }
erro() { printf '[spike] ERRO: %s\n' "$*" >&2; }
resultado() { printf '[spike] RESULTADO: %s\n' "$*"; }

# Conta descoberta em tempo de execução (nunca escrita em arquivo versionado).
conta_aws() {
  aws sts get-caller-identity --query Account --output text | tr -d '\r'
}
