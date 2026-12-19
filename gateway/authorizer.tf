# Valida o token antes de chegar ao cluster: issuer do próprio ambiente, então um token de
# homolog é recusado em prod. O API Gateway busca as chaves em
# <issuer>/.well-known/openid-configuration, servido pelo auth através desta mesma API.
resource "aws_apigatewayv2_authorizer" "jwt" {
  for_each = var.authorizer_jwt ? aws_apigatewayv2_api.api : {}

  api_id           = each.value.id
  name             = "hck-fiapx-jwt-${each.key}"
  authorizer_type  = "JWT"
  identity_sources = ["$request.header.Authorization"]

  jwt_configuration {
    issuer   = "${each.value.api_endpoint}/api/auth"
    audience = ["fiapx-api"]
  }
}
