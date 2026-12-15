#!/usr/bin/env bash
# Teste de aceite do autoscaling pela fila no cluster:
#   1. confere que o KEDA está instalado;
#   2. aplica test/k8s/keda-teste.yaml (Deployment sleep + ScaledObject na fila
#      hck-fiapx-processamento-<env>) no namespace do ambiente;
#   3. manda MENSAGENS mensagens e espera >= REPLICAS_MINIMAS réplicas em até 3 min
#      (e, se NODES_MINIMOS for dado, >= NODES_MINIMOS nodes Ready em até 10 min);
#   4. apaga as mensagens e espera voltar a 0 réplicas;
#   5. remove o teste. Sai com 0 se tudo passou.
#
# Uso: bash test/verificar-keda.sh <homolog|prod>
#   Escala de pods:  (padrão) MENSAGENS=6 CPU_POR_POD=10m REPLICAS_MINIMAS=2
#   Escala de nodes: MENSAGENS=15 CPU_POR_POD=1 REPLICAS_MINIMAS=3 NODES_MINIMOS=3 bash test/verificar-keda.sh homolog
# Precisa de aws e kubectl apontando para o hck-fiapx-eks (aws eks update-kubeconfig).
# Usa a fila real do processor: rodar antes de o processor estar no ar.
set -euo pipefail

AMBIENTE="${1:?uso: verificar-keda.sh <homolog|prod>}"
REGIAO="${AWS_REGION:-us-east-1}"
MENSAGENS="${MENSAGENS:-6}"
CPU_POR_POD="${CPU_POR_POD:-10m}"
REPLICAS_MINIMAS="${REPLICAS_MINIMAS:-2}"
NODES_MINIMOS="${NODES_MINIMOS:-}"
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

awsx() { aws --region "$REGIAO" --output text "$@" | tr -d '\r'; }
kc() { kubectl -n "$AMBIENTE" "$@"; }

falhas=0
ok()    { printf 'ok   - %s\n' "$1"; }
falha() { falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; return 0; }

replicas() { kc get deployment hck-fiapx-keda-teste -o jsonpath='{.status.replicas}' 2>/dev/null | tr -d '\r' || true; }
nodes_ready() { kubectl get nodes --no-headers 2>/dev/null | awk '$2 == "Ready"' | wc -l | tr -d ' '; }

# esperar <segundos> <descrição> <comando de teste...>
esperar() {
  local duracao="$1" limite=$((SECONDS + $1)) descricao="$2"
  shift 2
  while [ "$SECONDS" -lt "$limite" ]; do
    "$@" && { ok "$descricao"; return 0; }
    sleep 5
  done
  falha "$descricao" "não aconteceu em ${duracao}s"
  return 1
}
tem_replicas_minimas() { [ "${1:-$(replicas)}" -ge "$REPLICAS_MINIMAS" ] 2>/dev/null; }
tem_zero_replicas() { [ "$(replicas)" = "0" ] || [ -z "$(replicas)" ]; }
tem_nodes_minimos() { [ "$(nodes_ready)" -ge "$NODES_MINIMOS" ]; }

# 1. KEDA instalado
if ! kubectl get crd scaledobjects.keda.sh >/dev/null 2>&1; then
  echo "FAIL - CRD scaledobjects.keda.sh não existe: o KEDA não está instalado no cluster"
  exit 1
fi
ok "KEDA instalado (CRD scaledobjects.keda.sh)"

# 2. Carga de teste
FILA="$(awsx sqs get-queue-url --queue-name "hck-fiapx-processamento-$AMBIENTE" --query QueueUrl)"
MANIFESTO="$(sed -e "s|__FILA_URL__|$FILA|" -e "s|__REGIAO__|$REGIAO|" -e "s|__CPU__|$CPU_POR_POD|" "$AQUI/k8s/keda-teste.yaml")"
limpar() {
  awsx sqs purge-queue --queue-url "$FILA" >/dev/null 2>&1 || true
  kc delete --ignore-not-found --wait=false -f - <<<"$MANIFESTO" >/dev/null 2>&1 || true
}
trap limpar EXIT
kc apply -f - <<<"$MANIFESTO" >/dev/null
ok "carga de teste aplicada em $AMBIENTE (fila ${FILA##*/})"

# 3. Mensagens → réplicas (→ nodes)
NODES_ANTES="$(nodes_ready)"
for i in $(seq 1 "$MENSAGENS"); do
  awsx sqs send-message --queue-url "$FILA" --message-body "{\"teste\":\"keda\",\"n\":$i}" >/dev/null
done
ok "$MENSAGENS mensagens enviadas"
esperar 180 "KEDA escalou para >= $REPLICAS_MINIMAS réplicas" tem_replicas_minimas || \
  kubectl -n plataforma logs deployment/keda-operator --tail=20 2>/dev/null | grep -iE 'AccessDenied|NoCredentialProviders|error' | tail -5 || true
if [ -n "$NODES_MINIMOS" ]; then
  esperar 600 "cluster-autoscaler subiu os nodes de $NODES_ANTES para >= $NODES_MINIMOS" tem_nodes_minimos || \
    kubectl -n plataforma logs deployment/cluster-autoscaler-aws-cluster-autoscaler --tail=20 2>/dev/null | grep -iE 'AccessDenied|error' | tail -5 || true
fi

# 4. Fila vazia → volta a 0
awsx sqs purge-queue --queue-url "$FILA" >/dev/null
esperar 300 "sem mensagens, voltou a 0 réplicas" tem_zero_replicas || true

if [ "$falhas" -eq 0 ]; then
  echo "verificar-keda: $AMBIENTE ok"
else
  echo "verificar-keda: $falhas falha(s) em $AMBIENTE"
  exit 1
fi
