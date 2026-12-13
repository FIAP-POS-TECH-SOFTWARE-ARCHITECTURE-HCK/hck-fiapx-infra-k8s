#!/usr/bin/env bash
# Spike: ElastiCache (Redis) e CloudFront estão liberados para a LabRole? (D12 e D18)
#
# Esperado: anotar "liberado" ou o AccessDenied de cada um.
#   - ElastiCache liberado → D12 Redis = ElastiCache; senão Redis no cluster.
#   - CloudFront liberado  → reavaliar D18 (site estático); senão Nuxt no EKS.
#
# Uso: bash scripts/spikes/elasticache-cloudfront.sh            # tenta criar os dois e mostra o resultado
#      bash scripts/spikes/elasticache-cloudfront.sh --limpar   # apaga (o CloudFront é desabilitado antes; o script espera)
# Requer: aws CLI v2, python3, credenciais do Lab.
set -euo pipefail
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-spike.sh
source "$AQUI/lib-spike.sh"

CONTA="$(conta_aws)"
CACHE="$PREFIXO"
BUCKET_ORIGEM="${PREFIXO}-cf-${CONTA}"
COMENTARIO="$PREFIXO"

id_distribuicao() {
  aws cloudfront list-distributions --query "DistributionList.Items[?Comment=='$COMENTARIO'].Id | [0]" --output text 2>/dev/null | tr -d '\r'
}

limpar() {
  info "limpando recursos do spike"
  aws elasticache delete-cache-cluster --cache-cluster-id "$CACHE" >/dev/null 2>&1 || true
  dist="$(id_distribuicao)"
  if [ -n "$dist" ] && [ "$dist" != "None" ]; then
    TMP="$(mktemp -d)"
    aws cloudfront get-distribution-config --id "$dist" >"$TMP/cfg.json"
    etag="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["ETag"])' "$TMP/cfg.json")"
    python3 -c 'import json, sys; c = json.load(open(sys.argv[1]))["DistributionConfig"]; c["Enabled"] = False; json.dump(c, open(sys.argv[2], "w"))' \
      "$TMP/cfg.json" "$TMP/desabilitada.json"
    etag="$(aws cloudfront update-distribution --id "$dist" --if-match "$etag" \
      --distribution-config "file://$TMP/desabilitada.json" --query ETag --output text | tr -d '\r')"
    info "aguardando o CloudFront desabilitar (pode levar ~15 min)"
    aws cloudfront wait distribution-deployed --id "$dist"
    aws cloudfront delete-distribution --id "$dist" --if-match "$etag"
    rm -rf "$TMP"
  fi
  aws s3 rb "s3://$BUCKET_ORIGEM" --force >/dev/null 2>&1 || true
  info "limpo"
}

if [ "${1:-}" = "--limpar" ]; then
  limpar
  exit 0
fi

info "ElastiCache: criando $CACHE (cache.t3.micro)"
if SAIDA_CACHE="$(aws elasticache create-cache-cluster --cache-cluster-id "$CACHE" --engine redis \
  --cache-node-type cache.t3.micro --num-cache-nodes 1 --query CacheCluster.CacheClusterStatus --output text 2>&1)"; then
  RES_CACHE="liberado (status ${SAIDA_CACHE//$'\r'/})"
else
  RES_CACHE="bloqueado: $SAIDA_CACHE"
fi

info "CloudFront: criando distribuição mínima com origem s3://$BUCKET_ORIGEM"
aws s3api create-bucket --bucket "$BUCKET_ORIGEM" >/dev/null 2>&1 || true
CONFIG="{\"CallerReference\":\"$PREFIXO-$(date +%s)\",\"Comment\":\"$COMENTARIO\",\"Enabled\":true,
\"Origins\":{\"Quantity\":1,\"Items\":[{\"Id\":\"s3\",\"DomainName\":\"$BUCKET_ORIGEM.s3.amazonaws.com\",\"S3OriginConfig\":{\"OriginAccessIdentity\":\"\"}}]},
\"DefaultCacheBehavior\":{\"TargetOriginId\":\"s3\",\"ViewerProtocolPolicy\":\"redirect-to-https\",
\"CachePolicyId\":\"658327ea-f89d-4fab-a63d-7e88639e58f6\"}}"
if SAIDA_CF="$(aws cloudfront create-distribution --distribution-config "$CONFIG" \
  --query Distribution.DomainName --output text 2>&1)"; then
  RES_CF="liberado (${SAIDA_CF//$'\r'/})"
else
  RES_CF="bloqueado: $SAIDA_CF"
fi

resultado "ElastiCache: $RES_CACHE"
resultado "CloudFront: $RES_CF"
info "rode com --limpar no mesmo dia"
