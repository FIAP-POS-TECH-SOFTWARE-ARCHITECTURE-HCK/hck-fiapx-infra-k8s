resource "aws_eks_cluster" "main" {
  name     = local.cluster_name
  role_arn = data.aws_iam_role.lab_role.arn
  # Versão fixada. A 1.35 é a mais nova que os add-ons suportam: o ingress-nginx foi
  # aposentado em 03/2026 e a última versão (chart 4.15.1) vai até a 1.35. Suporte
  # padrão do EKS para a 1.35 até 03/2027. Subir de versão é um PR.
  version = "1.35"

  vpc_config {
    subnet_ids = aws_subnet.public[*].id
  }

  access_config {
    authentication_mode                         = "API_AND_CONFIG_MAP"
    bootstrap_cluster_creator_admin_permissions = true
  }
}

# Os pods (inclusive KEDA e cluster-autoscaler) usam a credencial da LabRole
# pelo IMDS do node. Com IMDSv2 e hop limit 1 (padrão do node group), a
# resposta não atravessa o salto da rede do pod e o SDK falha com
# "Could not load credentials from any providers".
resource "aws_launch_template" "nodes" {
  name_prefix = "hck-fiapx-nodes-"

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_eks_node_group" "main" {
  cluster_name           = aws_eks_cluster.main.name
  node_group_name_prefix = "hck-fiapx-nodes-"
  node_role_arn          = data.aws_iam_role.lab_role.arn
  subnet_ids             = aws_subnet.public[*].id
  ami_type               = "AL2023_x86_64_STANDARD"
  instance_types         = [var.eks_instance_type]

  launch_template {
    id      = aws_launch_template.nodes.id
    version = aws_launch_template.nodes.latest_version
  }

  scaling_config {
    desired_size = var.eks_desired_size
    min_size     = var.eks_min_size
    max_size     = var.eks_max_size
  }

  update_config {
    max_unavailable = 1
  }

  # Auto-discovery do cluster-autoscaler (o EKS também as copia para o ASG).
  tags = {
    "k8s.io/cluster-autoscaler/enabled"               = "true"
    "k8s.io/cluster-autoscaler/${local.cluster_name}" = "owned"
  }

  # O cluster-autoscaler muda o desired_size do ASG; sem isto, todo apply o
  # traria de volta ao valor da variável.
  lifecycle {
    create_before_destroy = true
    ignore_changes        = [scaling_config[0].desired_size]
  }

  # Os nodes só entram no cluster com saída para a internet. Sem esta
  # dependência, o apply com -target do CD (etapa 1) cria o node group antes
  # do internet gateway e das rotas, e ele fica preso em CREATING.
  depends_on = [aws_route_table_association.public]
}
