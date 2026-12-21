# Testes do plan sem AWS: providers falsos (mock_provider) e dados fixos.
# Conferem nomes do contrato e as configurações que já deram problema no Lab.
# Rodar: terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-east-1a", "us-east-1b", "us-east-1c"]
    }
  }
  mock_data "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/LabRole"
    }
  }
  mock_resource "aws_launch_template" {
    defaults = {
      id = "lt-0123456789abcdef0"
    }
  }
  mock_data "aws_lb" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/k8s-plataforma-ingressn/0123456789abcdef"
    }
  }
  mock_data "aws_lb_listener" {
    defaults = {
      arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/net/k8s-plataforma-ingressn/0123456789abcdef/fedcba9876543210"
    }
  }
  mock_resource "aws_eks_cluster" {
    defaults = {
      endpoint = "https://exemplo.eks.amazonaws.com"
      certificate_authority = [{
        data = "Y2VydGlmaWNhZG8="
      }]
    }
  }
}

mock_provider "kubernetes" {}
mock_provider "helm" {}
mock_provider "random" {}

run "rede_eks_ecr_namespaces" {
  command = plan

  assert {
    condition     = aws_eks_cluster.main.name == "hck-fiapx-eks" && aws_eks_cluster.main.version == "1.35"
    error_message = "cluster precisa ser hck-fiapx-eks na versão fixada 1.35"
  }

  assert {
    condition     = length(aws_subnet.public) == 2 && aws_subnet.public[0].availability_zone != aws_subnet.public[1].availability_zone
    error_message = "VPC precisa de 2 subnets públicas em AZs diferentes"
  }

  assert {
    condition     = aws_launch_template.nodes.metadata_options[0].http_put_response_hop_limit == 2 && aws_launch_template.nodes.metadata_options[0].http_tokens == "required"
    error_message = "launch template precisa de IMDSv2 com hop limit 2 (pods usam a credencial do node)"
  }

  assert {
    condition = (
      aws_eks_node_group.main.node_group_name_prefix == "hck-fiapx-nodes-"
      && aws_eks_node_group.main.scaling_config[0].min_size == 2
      && aws_eks_node_group.main.scaling_config[0].desired_size == 2
      && aws_eks_node_group.main.scaling_config[0].max_size == 5
      && aws_eks_node_group.main.instance_types == tolist(["t3.large"])
    )
    error_message = "node group hck-fiapx-nodes-* com t3.large e escala 2/2/5"
  }

  assert {
    condition = (
      aws_eks_node_group.main.tags["k8s.io/cluster-autoscaler/enabled"] == "true"
      && aws_eks_node_group.main.tags["k8s.io/cluster-autoscaler/hck-fiapx-eks"] == "owned"
    )
    error_message = "node group precisa das tags de auto-discovery do cluster-autoscaler"
  }

  assert {
    condition = toset([for repo in aws_ecr_repository.servicos : repo.name]) == toset([
      "hck-fiapx-auth-service",
      "hck-fiapx-video-service",
      "hck-fiapx-processor",
      "hck-fiapx-notification-service",
      "hck-fiapx-web",
    ])
    error_message = "ECR precisa de um repositório por serviço e um para a web"
  }

  assert {
    condition     = alltrue([for repo in aws_ecr_repository.servicos : repo.image_scanning_configuration[0].scan_on_push])
    error_message = "todo ECR com scan on push"
  }

  assert {
    condition = alltrue([
      for politica in aws_ecr_lifecycle_policy.servicos :
      jsondecode(politica.policy).rules[0].selection.countNumber == 20
    ])
    error_message = "lifecycle do ECR mantém 20 imagens"
  }

  assert {
    condition     = toset([for ns in kubernetes_namespace_v1.ns : ns.metadata[0].name]) == toset(["homolog", "prod", "plataforma", "monitoramento"])
    error_message = "namespaces homolog, prod, plataforma e monitoramento"
  }
}

# apply com providers falsos: os ARNs/URLs ganham valores e as policies podem ser conferidas.
run "s3_mensageria_ssm" {
  command = apply

  # ARNs distintos e válidos por tópico (o provider valida topic_arn mesmo com mock).
  override_resource {
    target = aws_sns_topic.uploads["homolog"]
    values = { arn = "arn:aws:sns:us-east-1:123456789012:hck-fiapx-uploads-homolog" }
  }

  override_resource {
    target = aws_sns_topic.uploads["prod"]
    values = { arn = "arn:aws:sns:us-east-1:123456789012:hck-fiapx-uploads-prod" }
  }

  override_resource {
    target = aws_sns_topic.eventos["homolog"]
    values = { arn = "arn:aws:sns:us-east-1:123456789012:hck-fiapx-eventos-homolog" }
  }

  override_resource {
    target = aws_sns_topic.eventos["prod"]
    values = { arn = "arn:aws:sns:us-east-1:123456789012:hck-fiapx-eventos-prod" }
  }

  # --- S3 (02-contratos §4) ---
  assert {
    condition     = aws_s3_bucket.videos["homolog"].bucket == "hck-fiapx-videos-homolog-123456789012" && aws_s3_bucket.videos["prod"].bucket == "hck-fiapx-videos-prod-123456789012"
    error_message = "bucket hck-fiapx-videos-<env>-<conta> por ambiente"
  }

  assert {
    condition = alltrue([for b in aws_s3_bucket_public_access_block.videos :
    b.block_public_acls && b.block_public_policy && b.ignore_public_acls && b.restrict_public_buckets])
    error_message = "bloqueio público completo no bucket de vídeos"
  }

  assert {
    condition = alltrue([for c in aws_s3_bucket_server_side_encryption_configuration.videos :
    one(c.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"])
    error_message = "SSE-S3 (AES256) no bucket de vídeos"
  }

  assert {
    condition = alltrue([for env, c in aws_s3_bucket_cors_configuration.videos :
      toset(one(c.cors_rule).allowed_origins) == toset(var.web_origens[env])
      && toset(one(c.cors_rule).allowed_methods) == toset(["POST", "GET"])
      && toset(one(c.cors_rule).expose_headers) == toset(["ETag"])
    ])
    error_message = "CORS: POST e GET das origens de web_origens[env], expondo ETag"
  }

  assert {
    condition = alltrue([for c in aws_s3_bucket_lifecycle_configuration.videos :
      toset([for r in c.rule : "${r.filter[0].prefix}=${r.expiration[0].days}" if r.status == "Enabled"]) == toset(["uploads/=2", "zips/=7"])
    ])
    error_message = "lifecycle: uploads/ em 2 dias e zips/ em 7 dias"
  }

  assert {
    condition = alltrue([for env, n in aws_s3_bucket_notification.videos :
      length(n.topic) == 1
      && n.topic[0].topic_arn == aws_sns_topic.uploads[env].arn
      && toset(n.topic[0].events) == toset(["s3:ObjectCreated:*"])
      && n.topic[0].filter_prefix == "uploads/"
    ])
    error_message = "notificação ObjectCreated de uploads/ para o tópico uploads do mesmo ambiente"
  }

  # --- Tópicos e policy do tópico uploads ---
  assert {
    condition = (
      aws_sns_topic.uploads["homolog"].name == "hck-fiapx-uploads-homolog"
      && aws_sns_topic.eventos["homolog"].name == "hck-fiapx-eventos-homolog"
      && aws_sns_topic.uploads["prod"].name == "hck-fiapx-uploads-prod"
      && aws_sns_topic.eventos["prod"].name == "hck-fiapx-eventos-prod"
    )
    error_message = "tópicos hck-fiapx-uploads-<env> e hck-fiapx-eventos-<env>"
  }

  assert {
    condition = alltrue([for env, p in aws_sns_topic_policy.uploads :
      jsondecode(p.policy).Statement[0].Principal.Service == "s3.amazonaws.com"
      && jsondecode(p.policy).Statement[0].Condition.ArnLike["aws:SourceArn"] == aws_s3_bucket.videos[env].arn
      && jsondecode(p.policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "123456789012"
    ])
    error_message = "tópico uploads aceita só o S3 do bucket do ambiente (SourceArn) e da conta (SourceAccount)"
  }

  # --- Filas (02-contratos §1) ---
  assert {
    condition = toset([for q in aws_sqs_queue.fila : q.name]) == toset(flatten([for env in ["homolog", "prod"] : [
      "hck-fiapx-processamento-${env}", "hck-fiapx-upload-eventos-${env}", "hck-fiapx-video-eventos-${env}", "hck-fiapx-notificacao-${env}",
    ]]))
    error_message = "4 filas por ambiente com os nomes do contrato"
  }

  assert {
    condition     = alltrue([for k, q in aws_sqs_queue.dlq : q.name == "${aws_sqs_queue.fila[k].name}-dlq" && q.message_retention_seconds == 1209600])
    error_message = "cada fila tem <nome>-dlq com retenção de 14 dias"
  }

  assert {
    condition = (
      aws_sqs_queue.fila["homolog-processamento"].visibility_timeout_seconds == 300
      && aws_sqs_queue.fila["homolog-processamento"].receive_wait_time_seconds == 20
      && jsondecode(aws_sqs_queue.fila["homolog-processamento"].redrive_policy).maxReceiveCount == 3
      && jsondecode(aws_sqs_queue.fila["homolog-upload-eventos"].redrive_policy).maxReceiveCount == 5
      && jsondecode(aws_sqs_queue.fila["homolog-video-eventos"].redrive_policy).maxReceiveCount == 5
      && jsondecode(aws_sqs_queue.fila["homolog-notificacao"].redrive_policy).maxReceiveCount == 3
      && aws_sqs_queue.fila["homolog-notificacao"].visibility_timeout_seconds == 60
    )
    error_message = "visibility/long polling/maxReceiveCount diferentes do contrato"
  }

  assert {
    condition = alltrue([for k, q in aws_sqs_queue.fila :
      q.message_retention_seconds == 345600 && jsondecode(q.redrive_policy).deadLetterTargetArn == aws_sqs_queue.dlq[k].arn
    ])
    error_message = "filas com retenção de 4 dias e redrive para a própria DLQ"
  }

  assert {
    condition = alltrue([for k, p in aws_sqs_queue_policy.fila :
      jsondecode(p.policy).Statement[0].Action == "sqs:SendMessage"
      && jsondecode(p.policy).Statement[0].Condition.ArnEquals["aws:SourceArn"] == aws_sns_topic_subscription.fila[k].topic_arn
    ])
    error_message = "policy de cada fila aceita SendMessage só do tópico que ela assina"
  }

  assert {
    condition = (
      aws_sns_topic_subscription.fila["homolog-processamento"].topic_arn == aws_sns_topic.uploads["homolog"].arn
      && aws_sns_topic_subscription.fila["homolog-upload-eventos"].topic_arn == aws_sns_topic.uploads["homolog"].arn
      && aws_sns_topic_subscription.fila["homolog-video-eventos"].topic_arn == aws_sns_topic.eventos["homolog"].arn
      && aws_sns_topic_subscription.fila["homolog-notificacao"].topic_arn == aws_sns_topic.eventos["homolog"].arn
      && alltrue([for s in aws_sns_topic_subscription.fila : s.raw_message_delivery && s.protocol == "sqs"])
    )
    error_message = "assinaturas raw: processamento/upload-eventos no uploads, video-eventos/notificacao no eventos"
  }

  assert {
    condition = (
      jsondecode(aws_sns_topic_subscription.fila["homolog-video-eventos"].filter_policy) == {
        tipo   = ["ProcessamentoIniciado", "VideoProcessado", "VideoFalhou", "UsuarioExcluido"]
        origem = ["processor", "auth"]
      }
      && jsondecode(aws_sns_topic_subscription.fila["homolog-notificacao"].filter_policy) == { tipo = ["VideoFalhou", "VideoProcessado"] }
      && (aws_sns_topic_subscription.fila["homolog-processamento"].filter_policy == null || aws_sns_topic_subscription.fila["homolog-processamento"].filter_policy == "")
    )
    error_message = "FilterPolicy de video-eventos e notificacao diferente do contrato"
  }

  # --- SSM (02-contratos §8) ---
  assert {
    condition = toset([for p in aws_ssm_parameter.plataforma : p.name]) == toset(flatten([for env in ["homolog", "prod"] : [
      for chave in ["s3-bucket-videos", "sns-eventos-arn", "sqs-processamento-url", "sqs-processamento-dlq-url", "sqs-upload-eventos-url", "sqs-video-eventos-url", "sqs-notificacao-url"] :
      "/fiapx/${env}/${chave}"
    ]]))
    error_message = "os 7 SSM de plataforma por ambiente"
  }

  assert {
    condition = (
      alltrue([for p in aws_ssm_parameter.plataforma : p.type == "String"])
      && aws_ssm_parameter.plataforma["homolog/s3-bucket-videos"].value == "hck-fiapx-videos-homolog-123456789012"
      && aws_ssm_parameter.plataforma["homolog/sns-eventos-arn"].value == aws_sns_topic.eventos["homolog"].arn
      && aws_ssm_parameter.plataforma["prod/sqs-processamento-dlq-url"].value == aws_sqs_queue.dlq["prod-processamento"].url
      && aws_ssm_parameter.plataforma["prod/sqs-notificacao-url"].value == aws_sqs_queue.fila["prod-notificacao"].url
    )
    error_message = "valores dos SSM não apontam para os recursos do ambiente"
  }
}

run "addons" {
  command = apply

  assert {
    condition = (
      helm_release.metrics_server.chart == "metrics-server" && helm_release.metrics_server.version == "3.12.2"
      && helm_release.metrics_server.namespace == "kube-system"
    )
    error_message = "metrics-server 3.12.2 no kube-system"
  }

  assert {
    condition = (
      helm_release.ingress_nginx.chart == "ingress-nginx" && helm_release.ingress_nginx.version == "4.15.1"
      && helm_release.ingress_nginx.namespace == "plataforma"
      && length(helm_release.ingress_nginx.values) == 1
    )
    error_message = "ingress-nginx 4.15.1 no namespace plataforma com values/ingress-nginx.yaml"
  }

  assert {
    condition     = data.aws_lb.ingress.tags["kubernetes.io/service-name"] == "plataforma/ingress-nginx-controller" && data.aws_lb_listener.ingress_http.port == 80
    error_message = "NLB do ingress achado pela tag do Service e listener da porta 80"
  }

  assert {
    condition = (
      aws_ssm_parameter.ingress_nlb_listener_arn.name == "/fiapx/ingress-nlb-listener-arn"
      && aws_ssm_parameter.ingress_nlb_listener_arn.type == "String"
      && aws_ssm_parameter.ingress_nlb_listener_arn.value == data.aws_lb_listener.ingress_http.arn
    )
    error_message = "SSM /fiapx/ingress-nlb-listener-arn com o ARN do listener 80"
  }

  assert {
    condition = (
      helm_release.kube_prometheus_stack.chart == "kube-prometheus-stack" && helm_release.kube_prometheus_stack.version == "96.2.1"
      && helm_release.kube_prometheus_stack.namespace == "monitoramento"
      && length(helm_release.kube_prometheus_stack.values) == 1
      && anytrue([for s in helm_release.kube_prometheus_stack.set_sensitive : s.name == "grafana.adminPassword"])
    )
    error_message = "kube-prometheus-stack 96.2.1 no monitoramento com senha do Grafana gerada"
  }

  assert {
    condition = (
      aws_ssm_parameter.grafana_admin_password.name == "/fiapx/grafana-admin-password"
      && aws_ssm_parameter.grafana_admin_password.type == "SecureString"
      && aws_ssm_parameter.grafana_admin_password.value == random_password.grafana.result
      && random_password.grafana.length >= 20
    )
    error_message = "senha do Grafana gerada pelo Terraform e guardada em SecureString"
  }

  assert {
    condition     = toset([for d in kubernetes_deployment_v1.mailpit : "${d.metadata[0].namespace}/${d.metadata[0].name}"]) == toset(["homolog/hck-fiapx-mailpit", "prod/hck-fiapx-mailpit"])
    error_message = "Mailpit hck-fiapx-mailpit em cada namespace de ambiente"
  }

  assert {
    condition = alltrue([for d in kubernetes_deployment_v1.mailpit :
      d.spec[0].replicas == "1"
      && d.spec[0].template[0].spec[0].container[0].image == "axllent/mailpit:v1.35.1"
      && toset([for p in d.spec[0].template[0].spec[0].container[0].port : p.container_port]) == toset([1025, 8025])
    ])
    error_message = "Mailpit com 1 réplica, imagem fixada e portas 1025/8025"
  }

  assert {
    condition = alltrue([for s in kubernetes_service_v1.mailpit :
      s.metadata[0].name == "hck-fiapx-mailpit" && s.spec[0].type == "ClusterIP"
      && toset([for p in s.spec[0].port : p.port]) == toset([1025, 8025])
    ])
    error_message = "Service hck-fiapx-mailpit ClusterIP (acesso só por port-forward) com 1025/8025"
  }
}

run "autoscaling" {
  command = plan

  assert {
    condition = (
      helm_release.keda.chart == "keda" && helm_release.keda.version == "2.21.1"
      && helm_release.keda.namespace == "plataforma" && length(helm_release.keda.values) == 1
    )
    error_message = "KEDA 2.21.1 no namespace plataforma com values/keda.yaml"
  }

  assert {
    condition = (
      helm_release.cluster_autoscaler.chart == "cluster-autoscaler" && helm_release.cluster_autoscaler.version == "9.59.0"
      && helm_release.cluster_autoscaler.namespace == "plataforma" && length(helm_release.cluster_autoscaler.values) == 1
    )
    error_message = "cluster-autoscaler 9.59.0 (Cluster Autoscaler 1.35) no namespace plataforma"
  }
}

run "observabilidade" {
  command = plan

  assert {
    condition = (
      toset(keys(kubernetes_config_map_v1.dashboards)) == toset(["processamento-videos.json"])
      && kubernetes_config_map_v1.dashboards["processamento-videos.json"].metadata[0].labels.grafana_dashboard == "1"
      && kubernetes_config_map_v1.dashboards["processamento-videos.json"].metadata[0].namespace == "monitoramento"
    )
    error_message = "dashboard precisa virar ConfigMap com label grafana_dashboard=1 no namespace monitoramento"
  }

  assert {
    condition     = helm_release.alertas.namespace == "monitoramento" && endswith(helm_release.alertas.chart, "/observabilidade")
    error_message = "alertas (PrometheusRule) saem do chart local observabilidade/ no namespace monitoramento"
  }
}

run "outputs_remote_state" {
  command = apply

  # Contrato de remote state lido pelo hck-fiapx-infra-db: renomear quebra aquele repositório.
  assert {
    condition = (
      output.vpc_id == aws_vpc.main.id
      && output.vpc_cidr_block == "10.0.0.0/16"
      && length(output.public_subnet_ids) == 2
      && output.cluster_security_group_id == aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
    )
    error_message = "outputs vpc_id, vpc_cidr_block, public_subnet_ids e cluster_security_group_id para o infra-db"
  }
}

# Depois que o gateway grava /fiapx/<env>/web-url, o CORS aceita só a URL dele.
run "cors_com_url_do_gateway" {
  command = plan

  override_data {
    target = data.aws_ssm_parameters_by_path.borda["homolog"]
    values = {
      names  = ["/fiapx/homolog/jwt-issuer", "/fiapx/homolog/web-url"]
      values = ["https://abc123.execute-api.us-east-1.amazonaws.com/api/auth", "https://abc123.execute-api.us-east-1.amazonaws.com"]
    }
  }

  override_data {
    target = data.aws_ssm_parameters_by_path.borda["prod"]
    values = {
      names  = ["/fiapx/prod/s3-bucket-videos"]
      values = ["hck-fiapx-videos-prod-123456789012"]
    }
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.videos["homolog"].cors_rule).allowed_origins == toset(["https://abc123.execute-api.us-east-1.amazonaws.com"])
    error_message = "com web-url no SSM, o CORS de homolog aceita só a URL do gateway"
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.videos["prod"].cors_rule).allowed_origins == toset(var.web_origens["prod"])
    error_message = "sem web-url no SSM (gateway ainda não rodou), o CORS usa web_origens"
  }
}
