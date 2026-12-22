# Uma integração por ambiente: tudo vai para o ingress-nginx pelo VPC link, com o caminho
# intacto (os serviços usam o prefixo global /api). O Host escolhe o ambiente: os
# Ingress de homolog e prod usam os mesmos caminhos e só diferem pelo host.
resource "aws_apigatewayv2_integration" "ingress" {
  for_each = aws_apigatewayv2_api.api

  api_id                 = each.value.id
  integration_type       = "HTTP_PROXY"
  integration_method     = "ANY"
  connection_type        = "VPC_LINK"
  connection_id          = aws_apigatewayv2_vpc_link.ingress.id
  integration_uri        = data.aws_ssm_parameter.ingress_listener_arn.value
  payload_format_version = "1.0"

  # x-correlation-id fica com os serviços (geram quando ausente): um append aqui juntaria
  # dois valores com vírgula e o id do cliente se perderia. O id do gateway vai à parte
  # para cruzar com o access log.
  request_parameters = {
    "overwrite:header.host"              = "${each.key}.fiapx.interno"
    "append:header.x-gateway-request-id" = "$context.requestId"
  }
}

locals {
  # Rotas de /api/videos com e sem barra; login, cadastro e POST /api/videos explícitos
  # para terem throttling próprio. $default entrega a web (páginas e /bff/*).
  # A Swagger UI do video (/api/videos/docs) é pública: só é servida onde o serviço a liga
  # (homolog); em prod a rota cai no serviço e não há documentação. A do auth já é pública.
  rotas = {
    auth          = { chave = "ANY /api/auth/{proxy+}", jwt = false }
    login         = { chave = "POST /api/auth/login", jwt = false }
    cadastro      = { chave = "POST /api/auth/cadastro", jwt = false }
    videos        = { chave = "ANY /api/videos", jwt = true }
    videos_proxy  = { chave = "ANY /api/videos/{proxy+}", jwt = true }
    videos_enviar = { chave = "POST /api/videos", jwt = true }
    videos_docs   = { chave = "GET /api/videos/docs", jwt = false }
    videos_docs_p = { chave = "GET /api/videos/docs/{proxy+}", jwt = false }
    web           = { chave = "$default", jwt = false }
  }

  rotas_por_ambiente = merge([
    for env in var.environments : {
      for nome, r in local.rotas : "${env}|${nome}" => merge(r, { env = env })
    }
  ]...)

  throttling_rotas = {
    "POST /api/auth/login"    = { rate = 5, burst = 10 }
    "POST /api/auth/cadastro" = { rate = 5, burst = 10 }
    "POST /api/videos"        = { rate = 20, burst = 40 }
  }
}

resource "aws_apigatewayv2_route" "rota" {
  for_each = local.rotas_por_ambiente

  api_id    = aws_apigatewayv2_api.api[each.value.env].id
  route_key = each.value.chave
  target    = "integrations/${aws_apigatewayv2_integration.ingress[each.value.env].id}"

  authorization_type = each.value.jwt && var.authorizer_jwt ? "JWT" : "NONE"
  authorizer_id      = each.value.jwt && var.authorizer_jwt ? aws_apigatewayv2_authorizer.jwt[each.value.env].id : null
}
