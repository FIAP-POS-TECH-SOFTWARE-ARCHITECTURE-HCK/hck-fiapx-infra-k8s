# Add-ons do cluster instalados pelo Helm. Versões fixadas: subir é um PR.

# metrics-server: requisito do HPA dos serviços de API.
resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = "3.12.2"
  namespace  = "kube-system"

  depends_on = [aws_eks_node_group.main]
}

# ingress-nginx com Service LoadBalancer = NLB interno (values/ingress-nginx.yaml).
# O projeto foi aposentado em 03/2026: 4.15.1 é a última versão e suporta até o
# Kubernetes 1.35 (por isso o cluster está na 1.35).
resource "helm_release" "ingress_nginx" {
  name       = "ingress-nginx"
  repository = "https://kubernetes.github.io/ingress-nginx"
  chart      = "ingress-nginx"
  version    = "4.15.1"
  namespace  = kubernetes_namespace_v1.ns["plataforma"].metadata[0].name
  values     = [file("${path.module}/values/ingress-nginx.yaml")]

  # O Helm espera o Service LoadBalancer receber endereço, ou seja, o NLB existir.
  wait    = true
  timeout = 900
}

# NLB criado pelo EKS para o Service do ingress, achado pela tag que o controlador
# de LoadBalancer põe nele. A leitura só acontece depois do Helm (depends_on), então
# o plan numa conta limpa não falha por o NLB ainda não existir.
data "aws_lb" "ingress" {
  tags = {
    "kubernetes.io/service-name" = "plataforma/ingress-nginx-controller"
  }

  depends_on = [helm_release.ingress_nginx]
}

data "aws_lb_listener" "ingress_http" {
  load_balancer_arn = data.aws_lb.ingress.arn
  port              = 80
}

# A integração HTTP_PROXY do API Gateway com VPC link exige o ARN do listener (não o hostname).
resource "aws_ssm_parameter" "ingress_nlb_listener_arn" {
  name  = "/fiapx/ingress-nlb-listener-arn"
  type  = "String"
  value = data.aws_lb_listener.ingress_http.arn
}

# Prometheus + Grafana (values/kube-prometheus-stack.yaml).
resource "random_password" "grafana" {
  length  = 24
  special = false
}

resource "aws_ssm_parameter" "grafana_admin_password" {
  name  = "/fiapx/grafana-admin-password"
  type  = "SecureString"
  value = random_password.grafana.result
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "kube-prometheus-stack"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = "96.2.1"
  namespace  = kubernetes_namespace_v1.ns["monitoramento"].metadata[0].name
  values     = [file("${path.module}/values/kube-prometheus-stack.yaml")]
  timeout    = 900

  set_sensitive {
    name  = "grafana.adminPassword"
    value = random_password.grafana.result
  }
}

# KEDA: escala o processor pela fila (values/keda.yaml).
resource "helm_release" "keda" {
  name       = "keda"
  repository = "https://kedacore.github.io/charts"
  chart      = "keda"
  version    = "2.21.1"
  namespace  = kubernetes_namespace_v1.ns["plataforma"].metadata[0].name
  values     = [file("${path.module}/values/keda.yaml")]
}

# cluster-autoscaler: chart 9.59.0 = Cluster Autoscaler 1.35 (values/cluster-autoscaler.yaml).
# Acha o ASG do node group pelas tags k8s.io/cluster-autoscaler/* (eks.tf); o teto é eks_max_size.
resource "helm_release" "cluster_autoscaler" {
  name       = "cluster-autoscaler"
  repository = "https://kubernetes.github.io/autoscaler"
  chart      = "cluster-autoscaler"
  version    = "9.59.0"
  namespace  = kubernetes_namespace_v1.ns["plataforma"].metadata[0].name
  values     = [file("${path.module}/values/cluster-autoscaler.yaml")]
}
