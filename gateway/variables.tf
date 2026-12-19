variable "aws_region" {
  description = "Região AWS"
  type        = string
  default     = "us-east-1"
}

# Mesma lista do root principal e do hck-fiapx-infra-db: manter em sincronia.
variable "environments" {
  description = "Ambientes que ganham uma HTTP API própria"
  type        = list(string)
  default     = ["homolog", "prod"]

  validation {
    condition     = length(var.environments) > 0 && alltrue([for env in var.environments : contains(["homolog", "prod"], env)])
    error_message = "environments aceita só \"homolog\" e \"prod\"."
  }
}

# Authorizer JWT nativo do API Gateway. false = fallback D11: o gateway só roteia e o
# video-service valida o token (ele valida de qualquer jeito).
variable "authorizer_jwt" {
  description = "Usar o authorizer JWT do API Gateway nas rotas de /api/videos"
  type        = bool
  default     = true
}
