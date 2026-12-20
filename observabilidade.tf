# Dashboards e alertas do Grafana/Prometheus (spec 12). Os arquivos ficam em observabilidade/.

# O sidecar do kube-prometheus-stack carrega todo ConfigMap com a label grafana_dashboard="1".
resource "kubernetes_config_map_v1" "dashboards" {
  for_each = fileset("${path.module}/observabilidade/dashboards", "*.json")

  metadata {
    name      = "fiapx-dashboard-${trimsuffix(each.key, ".json")}"
    namespace = kubernetes_namespace_v1.ns["monitoramento"].metadata[0].name
    labels = {
      grafana_dashboard = "1"
    }
  }

  data = {
    (each.key) = file("${path.module}/observabilidade/dashboards/${each.key}")
  }

  depends_on = [helm_release.kube_prometheus_stack]
}

# PrometheusRule via chart local (observabilidade/): o kubernetes_manifest exigiria o CRD já
# instalado no plan, e o CD faz um único apply numa conta limpa. O Helm só fala com o cluster
# no apply, depois do kube-prometheus-stack (que instala o CRD).
resource "helm_release" "alertas" {
  name      = "fiapx-observabilidade"
  chart     = "${path.module}/observabilidade"
  namespace = kubernetes_namespace_v1.ns["monitoramento"].metadata[0].name

  # Refaz o release quando o alertas.yaml muda (o chart não tem versão por regra).
  set {
    name  = "hash"
    value = filesha256("${path.module}/observabilidade/alertas.yaml")
  }

  depends_on = [helm_release.kube_prometheus_stack]
}
