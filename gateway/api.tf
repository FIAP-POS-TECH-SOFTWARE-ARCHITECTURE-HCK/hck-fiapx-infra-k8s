# Uma HTTP API por ambiente. A URL padrão (execute-api) é a URL pública do ambiente:
# serve a página da web e as APIs.
resource "aws_apigatewayv2_api" "api" {
  for_each = toset(var.environments)

  name          = "hck-fiapx-api-${each.key}"
  protocol_type = "HTTP"
  tags          = { Ambiente = each.key }
}

resource "aws_cloudwatch_log_group" "acesso" {
  for_each = toset(var.environments)

  name              = "/aws/apigateway/hck-fiapx-api-${each.key}"
  retention_in_days = 7
  tags              = { Ambiente = each.key }
}

resource "aws_apigatewayv2_stage" "default" {
  for_each = aws_apigatewayv2_api.api

  api_id      = each.value.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = 50
    throttling_burst_limit = 100
  }

  # O route_settings só aceita rotas que já existem.
  dynamic "route_settings" {
    for_each = local.throttling_rotas
    content {
      route_key              = route_settings.key
      throttling_rate_limit  = route_settings.value.rate
      throttling_burst_limit = route_settings.value.burst
    }
  }

  # Sem IP, user agent nem cabeçalhos (dado pessoal fica fora do log).
  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.acesso[each.key].arn
    format = jsonencode({
      requestId          = "$context.requestId"
      routeKey           = "$context.routeKey"
      status             = "$context.status"
      responseLatency    = "$context.responseLatency"
      integrationLatency = "$context.integrationLatency"
      requestTime        = "$context.requestTime"
    })
  }

  tags = { Ambiente = each.key }

  depends_on = [aws_apigatewayv2_route.rota]
}

# VPC link único (os dois ambientes passam pelo mesmo ingress-nginx; o Host separa).
resource "aws_security_group" "vpc_link" {
  name        = "hck-fiapx-vpc-link"
  description = "ENIs do VPC link do API Gateway ate o NLB interno do ingress"
  vpc_id      = local.rede.vpc_id

  egress {
    description = "HTTP ate o NLB do ingress"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = [local.rede.vpc_cidr_block]
  }

  tags = { Name = "hck-fiapx-vpc-link" }
}

resource "aws_apigatewayv2_vpc_link" "ingress" {
  name               = "hck-fiapx-vpc-link"
  subnet_ids         = local.rede.public_subnet_ids
  security_group_ids = [aws_security_group.vpc_link.id]
}
