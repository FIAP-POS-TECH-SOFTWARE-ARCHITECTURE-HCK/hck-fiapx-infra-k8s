# Um namespace por ambiente no mesmo cluster (2 ambientes sem pagar 2 clusters),
# mais um para os add-ons da plataforma e um para Prometheus/Grafana.
locals {
  namespaces = concat(var.environments, ["plataforma", "monitoramento"])
}

resource "kubernetes_namespace_v1" "ns" {
  for_each = toset(local.namespaces)

  metadata {
    name = each.key
    labels = {
      "app.kubernetes.io/managed-by" = "terraform"
    }
  }

  depends_on = [aws_eks_node_group.main]
}
