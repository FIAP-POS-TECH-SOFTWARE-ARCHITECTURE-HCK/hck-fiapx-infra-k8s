# Lidos pelos CDs dos serviços (02-contratos §8): JWT_ISSUER do auth e do video,
# WEB_URL do notification, e o CORS do bucket no root principal.
locals {
  ssm_borda = merge([
    for env in var.environments : {
      "${env}/jwt-issuer" = "${aws_apigatewayv2_api.api[env].api_endpoint}/api/auth"
      "${env}/web-url"    = aws_apigatewayv2_api.api[env].api_endpoint
    }
  ]...)
}

resource "aws_ssm_parameter" "borda" {
  for_each = local.ssm_borda

  name  = "/fiapx/${each.key}"
  type  = "String"
  value = each.value
  tags  = { Ambiente = split("/", each.key)[0] }
}
