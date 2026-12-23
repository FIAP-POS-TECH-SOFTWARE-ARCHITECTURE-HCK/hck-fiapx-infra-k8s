#!/usr/bin/env bash
# Troca as credenciais AWS do Learner Lab em um passo só.
#
# Lê o bloco [default] do AWS Details pelo stdin, valida com o STS e só então
# grava ~/.aws/credentials, os secrets da organização (AWS_ACCESS_KEY_ID,
# AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN) e a variável da organização
# AWS_ACCOUNT_ID. Funciona com o Lab de qualquer pessoa do grupo.
#
# Uso:
#   ./scripts/aws-refresh.sh            # cola o bloco e termina com Ctrl+D
#   ./scripts/aws-refresh.sh < bloco.txt
#   HCK_ORG=minha-org ./scripts/aws-refresh.sh   # outra organização do GitHub
#
# Saídas: 0 ok | 2 campo ausente | 3 gh sem escopo admin:org |
#         4 credencial inválida | 5 secrets não conferem no fim | 6 falha ao gravar
set -euo pipefail
export MSYS_NO_PATHCONV=1

ORG="${HCK_ORG:-FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK}"
REGIAO="us-east-1"
CLUSTER="hck-fiapx-eks"
SECRETS=(AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN)

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/ler-bloco-aws.sh
source "$AQUI/lib/ler-bloco-aws.sh"

info() { printf '%s\n' "$*"; }
erro() { printf 'ERRO: %s\n' "$*" >&2; }

# 1-2. Bloco do stdin
if [ -t 0 ]; then
  info "Cole o bloco [default] do AWS Details e termine com Ctrl+D:"
fi
ler_bloco_aws || exit 2

# 3. Escopo do gh
# here-string em vez de pipe: com pipefail, grep -q no pipe pode dar falso negativo (SC2337)
if ! grep -q "admin:org" <<<"$(gh auth status 2>&1)"; then
  erro "o token do gh não tem o escopo admin:org. Rode: gh auth refresh -h github.com -s admin:org"
  exit 3
fi

# 4. Validar antes de gravar qualquer coisa
if ! CONTA="$(AWS_ACCESS_KEY_ID="$AK" AWS_SECRET_ACCESS_KEY="$SK" AWS_SESSION_TOKEN="$ST" \
  aws sts get-caller-identity --query Account --output text --region "$REGIAO" 2>/dev/null)" \
  || [ -z "$CONTA" ]; then
  erro "credenciais recusadas pelo STS. Confira se o Lab está ligado e copie o bloco de novo. Nada foi gravado."
  exit 4
fi
CONTA="$(printf '%s' "$CONTA" | tr -d '\r[:space:]')"
info "Credenciais válidas para a conta $CONTA."

# 5. Conta registrada hoje na organização
CONTA_ANTERIOR="$(gh variable get AWS_ACCOUNT_ID --org "$ORG" 2>/dev/null | tr -d '\r[:space:]' || true)"

# 6. ~/.aws/credentials e região (aws configure set preserva os outros perfis)
if ! { aws configure set aws_access_key_id "$AK" --profile default \
  && aws configure set aws_secret_access_key "$SK" --profile default \
  && aws configure set aws_session_token "$ST" --profile default \
  && aws configure set region "$REGIAO" --profile default; }; then
  erro "falha ao gravar ~/.aws/credentials"
  exit 6
fi
# shellcheck disable=SC2088 # o til é texto da mensagem, não caminho
info "~/.aws/credentials atualizado (perfil default, região $REGIAO)."

# 7. Secrets da organização (valor pelo stdin para não aparecer na lista de processos)
valor_do_secret() {
  case "$1" in
    AWS_ACCESS_KEY_ID) printf '%s' "$AK" ;;
    AWS_SECRET_ACCESS_KEY) printf '%s' "$SK" ;;
    AWS_SESSION_TOKEN) printf '%s' "$ST" ;;
  esac
}
for nome in "${SECRETS[@]}"; do
  if ! valor_do_secret "$nome" | gh secret set "$nome" --org "$ORG" --visibility all > /dev/null; then
    erro "falha ao gravar o secret $nome na organização"
    exit 6
  fi
  info "secret $nome gravado na organização."
done

# 8. Variável da organização com a conta
if ! gh variable set AWS_ACCOUNT_ID --org "$ORG" --visibility all --body "$CONTA" > /dev/null; then
  erro "falha ao gravar a variável AWS_ACCOUNT_ID na organização"
  exit 6
fi
info "variável AWS_ACCOUNT_ID = $CONTA."

# 9. Troca de conta
if [ "$CONTA_ANTERIOR" != "$CONTA" ]; then
  info "CONTA MUDOU: ${CONTA_ANTERIOR:-nenhuma} -> $CONTA. O ambiente nesta conta pode não existir: rode hck-fiapx-infra-db/scripts/subir-tudo.sh"
fi

# 10. Kubeconfig, se o cluster existir
if aws eks describe-cluster --name "$CLUSTER" --region "$REGIAO" --query cluster.status --output text > /dev/null 2>&1; then
  aws eks update-kubeconfig --name "$CLUSTER" --region "$REGIAO" > /dev/null
  info "kubeconfig atualizado para $CLUSTER."
  PRONTOS="$(kubectl get nodes --no-headers 2>/dev/null | awk '$2 == "Ready"' | wc -l | tr -d '[:space:]')"
  info "nodes Ready: $PRONTOS"
  if [ "${PRONTOS:-0}" -eq 0 ]; then
    info "Nenhum node Ready. Se o Lab foi desligado com o cluster de pé, os nodes voltam fora do cluster. Reinicie-os:"
    info "  aws ec2 reboot-instances --region $REGIAO --instance-ids \$(aws ec2 describe-instances --region $REGIAO --filters Name=tag:eks:cluster-name,Values=$CLUSTER Name=instance-state-name,Values=running --query 'Reservations[].Instances[].InstanceId' --output text)"
  fi
else
  info "cluster $CLUSTER não existe nesta conta; kubeconfig não alterado."
fi

# 11. Conferência final: os 3 secrets atualizados nos últimos 2 minutos
ATUALIZADOS="$(gh secret list --org "$ORG" --json name,updatedAt \
  --jq '.[] | select((.updatedAt | sub("[.][0-9]+"; "") | fromdateiso8601) > (now - 120)) | .name' 2>/dev/null || true)"
for nome in "${SECRETS[@]}"; do
  if ! grep -qx "$nome" <<< "$ATUALIZADOS"; then
    erro "o secret $nome não aparece atualizado em gh secret list --org $ORG"
    exit 5
  fi
done
info "Conferido: os 3 secrets da organização foram atualizados agora."
