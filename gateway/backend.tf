# Root module separado do principal: roda depois dos serviços (o VPC link aponta para o
# ingress que os expõe). Mesmo bucket, outro state:
#   terraform -chdir=gateway init -backend-config="$(scripts/backend.sh)"
terraform {
  backend "s3" {
    key          = "fiapx/gateway.tfstate"
    region       = "us-east-1"
    use_lockfile = true
  }
}
