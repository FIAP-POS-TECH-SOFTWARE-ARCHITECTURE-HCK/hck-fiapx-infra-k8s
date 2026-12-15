# Os serviços leem a configuração pelo SSM (/fiapx/<env>/...), não por estes outputs.
# Eles existem para conferência manual e para o README.
output "cluster_name" {
  value = aws_eks_cluster.main.name
}

output "configure_kubectl" {
  value = "aws eks update-kubeconfig --region ${var.aws_region} --name ${aws_eks_cluster.main.name}"
}

output "ecr_repository_urls" {
  description = "URL do repositório ECR de cada serviço e da web"
  value       = { for nome, repo in aws_ecr_repository.servicos : nome => repo.repository_url }
}

# Contrato de remote state lido pelo hck-fiapx-infra-db (fiapx/infra-k8s.tfstate):
# renomear estes outputs quebra aquele repositório.
output "vpc_id" {
  value = aws_vpc.main.id
}

output "vpc_cidr_block" {
  value = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

# Security group que o EKS cria e põe nos nodes do node group gerenciado: o RDS e o
# Redis liberam a porta para ele.
output "cluster_security_group_id" {
  value = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
}
