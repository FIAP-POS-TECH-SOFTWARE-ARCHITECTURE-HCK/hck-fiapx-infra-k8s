# Mailpit em cada namespace de ambiente: SMTP 1025 para o notification-service e
# interface web 8025. Sem persistência e sem Ingress (acesso por port-forward):
# é a caixa de e-mail de teste do ambiente, não um servidor de envio real.
locals {
  mailpit_imagem = "axllent/mailpit:v1.35.1"
  mailpit_labels = {
    "app.kubernetes.io/name"       = "hck-fiapx-mailpit"
    "app.kubernetes.io/managed-by" = "terraform"
  }
}

resource "kubernetes_deployment_v1" "mailpit" {
  for_each = toset(var.environments)

  metadata {
    name      = "hck-fiapx-mailpit"
    namespace = kubernetes_namespace_v1.ns[each.key].metadata[0].name
    labels    = local.mailpit_labels
  }

  spec {
    replicas = 1

    selector {
      match_labels = local.mailpit_labels
    }

    template {
      metadata {
        labels = local.mailpit_labels
      }

      spec {
        container {
          name  = "mailpit"
          image = local.mailpit_imagem

          port {
            name           = "smtp"
            container_port = 1025
          }

          port {
            name           = "http"
            container_port = 8025
          }

          readiness_probe {
            http_get {
              path = "/readyz"
              port = 8025
            }
          }

          resources {
            requests = {
              cpu    = "10m"
              memory = "32Mi"
            }
            limits = {
              memory = "128Mi"
            }
          }

          security_context {
            run_as_non_root            = true
            run_as_user                = 1000
            allow_privilege_escalation = false
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "mailpit" {
  for_each = kubernetes_deployment_v1.mailpit

  metadata {
    name      = "hck-fiapx-mailpit"
    namespace = each.value.metadata[0].namespace
    labels    = local.mailpit_labels
  }

  spec {
    type     = "ClusterIP"
    selector = local.mailpit_labels

    port {
      name        = "smtp"
      port        = 1025
      target_port = 1025
    }

    port {
      name        = "http"
      port        = 8025
      target_port = 8025
    }
  }
}
