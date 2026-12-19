#!/usr/bin/env bash
# Renderiza os charts dos add-ons com os values do repo (helm template, sem cluster)
# e confere o que o resto da plataforma depende deles. As versões dos charts são
# lidas do addons.tf, para o teste usar exatamente o que o Terraform instala.
#
# Precisa de helm e de acesso aos repositórios de charts.
# Uso: bash scripts/test/values-helm.test.sh   (da raiz do repo ou de qualquer lugar)
set -uo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$RAIZ" || exit 1

falhas=0
total=0
ok()    { total=$((total + 1)); printf 'ok   - %s\n' "$1"; }
falha() { total=$((total + 1)); falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

# versao_chart <nome do helm_release no addons.tf>
versao_chart() {
  awk -v alvo="resource \"helm_release\" \"$1\"" '
    index($0, alvo) == 1 { dentro = 1; next }
    dentro && /^}/ { exit }
    dentro && $1 == "version" { gsub(/"/, "", $3); print $3; exit }
  ' addons.tf
}

# documento <kind> <nome> → o documento YAML com esse kind e metadata.name (stdin = manifesto)
documento() {
  awk -v kind="$1" -v nome="$2" 'BEGIN { RS = "\n---" }
    index($0, "\nkind: " kind "\n") && index($0, "\n  name: " nome "\n") { print; exit }'
}

# renderizar <repo> <chart> <release> <namespace> <values> <versão> → manifesto no stdout
renderizar() {
  helm template "$3" "$2" --repo "$1" --version "$6" --namespace "$4" -f "$5" 2>&1
}

# 1. ingress-nginx: Service do controller vira NLB interno
versao="$(versao_chart ingress_nginx)"
saida="$(renderizar https://kubernetes.github.io/ingress-nginx ingress-nginx ingress-nginx plataforma values/ingress-nginx.yaml "$versao")"
servico="$(documento Service ingress-nginx-controller <<<"$saida")"
if [ -n "$versao" ] \
  && grep -qE 'service.beta.kubernetes.io/aws-load-balancer-type: "?nlb"?' <<<"$servico" \
  && grep -qE 'service.beta.kubernetes.io/aws-load-balancer-internal: "?true"?' <<<"$servico" \
  && grep -q 'type: LoadBalancer' <<<"$servico"; then
  ok "ingress-nginx $versao: Service ingress-nginx-controller LoadBalancer NLB interno"
else
  falha "ingress-nginx ${versao:-?}: Service ingress-nginx-controller LoadBalancer NLB interno" "$(head -c 600 <<<"${servico:-$saida}")"
fi

# 1b. ingress-nginx: IP real do cliente (o API Gateway manda X-Forwarded-For; sem isto o
# limite de login por IP vira por e-mail); /metrics e /mailpit negados em qualquer host.
configmap="$(documento ConfigMap ingress-nginx-controller <<<"$saida")"
if grep -qE 'use-forwarded-headers: "true"' <<<"$configmap" \
  && grep -qE 'compute-full-forwarded-for: "true"' <<<"$configmap" \
  && grep -qE 'proxy-real-ip-cidr: "?10\.0\.0\.0/16"?' <<<"$configmap" \
  && grep -qE 'location = /metrics \{ *return 404; *\}' <<<"$configmap" \
  && grep -qE 'location \^~ /mailpit \{ *return 404; *\}' <<<"$configmap"; then
  ok "ingress-nginx: forwarded headers da VPC, /metrics e /mailpit negados"
else
  falha "ingress-nginx: forwarded headers da VPC, /metrics e /mailpit negados" "$(head -c 600 <<<"${configmap:-sem ConfigMap}")"
fi

# 2. kube-prometheus-stack: retenção 3d e ServiceMonitors de qualquer release
versao="$(versao_chart kube_prometheus_stack)"
saida="$(renderizar https://prometheus-community.github.io/helm-charts kube-prometheus-stack kube-prometheus-stack monitoramento values/kube-prometheus-stack.yaml "$versao")"
prometheus="$(documento Prometheus kube-prometheus-stack-prometheus <<<"$saida")"
if [ -n "$versao" ] && grep -qE '^  retention: "?3d"?' <<<"$prometheus" \
  && grep -qE '^  serviceMonitorSelector: \{\}' <<<"$prometheus" \
  && grep -qE '^  ruleSelector: \{\}' <<<"$prometheus"; then
  ok "kube-prometheus-stack $versao: retenção 3d, ServiceMonitor e PrometheusRule sem filtro de release"
else
  falha "kube-prometheus-stack ${versao:-?}: retenção 3d, ServiceMonitor e PrometheusRule sem filtro de release" "$(grep -E 'retention|Selector' <<<"$prometheus" | head -8)$(head -c 300 <<<"$saida")"
fi
if [ -n "$(documento Service kube-prometheus-stack-grafana <<<"$saida")" ]; then
  ok "Service do Grafana se chama kube-prometheus-stack-grafana (usado no port-forward do README)"
else
  falha "Service do Grafana se chama kube-prometheus-stack-grafana (usado no port-forward do README)"
fi

# 3. cluster-autoscaler: auto-discovery pelas tags do node group e imagem da linha do Kubernetes do cluster
versao="$(versao_chart cluster_autoscaler)"
saida="$(renderizar https://kubernetes.github.io/autoscaler cluster-autoscaler cluster-autoscaler plataforma values/cluster-autoscaler.yaml "$versao")"
implantacao="$(documento Deployment cluster-autoscaler-aws-cluster-autoscaler <<<"$saida")"
if [ -n "$versao" ] \
  && grep -qF -- '--node-group-auto-discovery=asg:tag=k8s.io/cluster-autoscaler/enabled,k8s.io/cluster-autoscaler/hck-fiapx-eks' <<<"$implantacao" \
  && grep -qE 'image: "?registry.k8s.io/autoscaling/cluster-autoscaler:v1\.35\.' <<<"$implantacao" \
  && grep -qE 'value: "?us-east-1"?' <<<"$implantacao"; then
  ok "cluster-autoscaler $versao: auto-discovery do hck-fiapx-eks, imagem v1.35.x, us-east-1"
else
  falha "cluster-autoscaler ${versao:-?}: auto-discovery do hck-fiapx-eks, imagem v1.35.x, us-east-1" "$(grep -E 'auto-discovery|image:|AWS_REGION' -A1 <<<"$implantacao" | head -8)$(head -c 300 <<<"$saida")"
fi

# 4. KEDA: sem IRSA (o operator usa a credencial do node pelo IMDS)
versao="$(versao_chart keda)"
saida="$(renderizar https://kedacore.github.io/charts keda keda plataforma values/keda.yaml "$versao")"
operador="$(documento Deployment keda-operator <<<"$saida")"
if [ -n "$versao" ] && [ -n "$operador" ] && ! grep -q 'eks.amazonaws.com/role-arn' <<<"$saida"; then
  ok "KEDA $versao: operator sem anotação de IRSA"
else
  falha "KEDA ${versao:-?}: operator sem anotação de IRSA" "$(head -c 300 <<<"$saida")"
fi

printf '\n%d/%d passaram\n' "$((total - falhas))" "$total"
[ "$falhas" -eq 0 ]
