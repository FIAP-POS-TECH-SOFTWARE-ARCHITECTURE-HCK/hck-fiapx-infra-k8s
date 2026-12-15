locals {
  # Descoberta em execução: nenhum id de conta fica escrito no repo.
  conta        = data.aws_caller_identity.current.account_id
  cluster_name = "hck-fiapx-eks"

  tags = {
    Projeto     = "fiapx"
    Repositorio = "hck-fiapx-infra-k8s"
  }
}
