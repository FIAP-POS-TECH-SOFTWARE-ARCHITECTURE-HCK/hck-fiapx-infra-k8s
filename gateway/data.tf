data "aws_caller_identity" "current" {}

# Rede do cluster, lida do state do root principal no mesmo bucket (mesmo padrão do
# hck-fiapx-infra-db). Os nomes dos outputs são contrato de ../outputs.tf.
data "terraform_remote_state" "k8s" {
  backend = "s3"
  config = {
    bucket = "hck-fiapx-tfstate-${data.aws_caller_identity.current.account_id}"
    key    = "fiapx/infra-k8s.tfstate"
    region = var.aws_region
  }
}

# Listener 80 do NLB interno do ingress-nginx, gravado pelo root principal (addons.tf).
data "aws_ssm_parameter" "ingress_listener_arn" {
  name = "/fiapx/ingress-nlb-listener-arn"
}

locals {
  rede = data.terraform_remote_state.k8s.outputs
}
