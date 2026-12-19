terraform {
  # Mesma versão mínima do root principal (use_lockfile no backend S3). CI e CD fixam a 1.15.9.
  required_version = ">= 1.11.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      Projeto     = "fiapx"
      Repositorio = "hck-fiapx-infra-k8s"
      Modulo      = "gateway"
    }
  }
}
