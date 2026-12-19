variable "aws_region" {
  description = "Região AWS"
  type        = string
  default     = "us-east-1"
}

# Mesma lista usada pelo hck-fiapx-infra-db (bancos por ambiente): manter em sincronia.
variable "environments" {
  description = "Ambientes que ganham bucket, mensageria e SSM próprios (namespace de mesmo nome no cluster)"
  type        = list(string)
  default     = ["homolog", "prod"]

  validation {
    condition     = length(var.environments) > 0 && alltrue([for env in var.environments : contains(["homolog", "prod"], env)])
    error_message = "environments aceita só \"homolog\" e \"prod\"."
  }
}

variable "eks_instance_type" {
  description = "Tipo de instância do node group"
  type        = string
  default     = "t3.large"
}

variable "eks_min_size" {
  type    = number
  default = 2
}

variable "eks_desired_size" {
  type    = number
  default = 2
}

# Teto do cluster-autoscaler quando o KEDA sobe pods do processor além do que cabe nos nodes fixos.
variable "eks_max_size" {
  type    = number
  default = 5

  validation {
    condition     = var.eks_max_size >= var.eks_desired_size && var.eks_desired_size >= var.eks_min_size
    error_message = "Precisa valer eks_min_size <= eks_desired_size <= eks_max_size."
  }
}

# Origens que o CORS do bucket de vídeos aceita (upload direto do navegador por POST pré-assinado)
# enquanto o gateway não gravou /fiapx/<env>/web-url; depois disso vale só a URL dele (s3.tf).
variable "web_origens" {
  description = "Origens aceitas pelo CORS do bucket de vídeos, por ambiente"
  type        = map(list(string))
  default = {
    homolog = ["*"]
    prod    = ["*"]
  }

  validation {
    condition     = alltrue([for origens in values(var.web_origens) : length(origens) > 0])
    error_message = "Cada ambiente de web_origens precisa de pelo menos uma origem."
  }
}
