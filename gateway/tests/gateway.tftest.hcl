# Testes do plan do gateway sem AWS: providers falsos e dados fixos.
# Rodar (dentro de gateway/): terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_ssm_parameter" {
    defaults = {
      value = "arn:aws:elasticloadbalancing:us-east-1:123456789012:listener/net/k8s-plataforma-ingressn/0123456789abcdef/fedcba9876543210"
    }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = {
      id           = "abc123"
      api_endpoint = "https://abc123.execute-api.us-east-1.amazonaws.com"
    }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = {
      arn = "arn:aws:logs:us-east-1:123456789012:log-group:/aws/apigateway/hck-fiapx-api"
    }
  }
}

override_data {
  target = data.terraform_remote_state.k8s
  values = {
    outputs = {
      vpc_id            = "vpc-0123456789abcdef0"
      vpc_cidr_block    = "10.0.0.0/16"
      public_subnet_ids = ["subnet-0aaaaaaaaaaaaaaa0", "subnet-0bbbbbbbbbbbbbbb0"]
    }
  }
}

run "api_vpc_link_e_ssm" {
  command = apply

  assert {
    condition     = toset([for api in aws_apigatewayv2_api.api : api.name]) == toset(["hck-fiapx-api-homolog", "hck-fiapx-api-prod"])
    error_message = "uma HTTP API hck-fiapx-api-<env> por ambiente"
  }

  assert {
    condition     = alltrue([for api in aws_apigatewayv2_api.api : api.protocol_type == "HTTP"])
    error_message = "a API é HTTP API (apigatewayv2 HTTP), não REST nem WebSocket"
  }

  assert {
    condition = alltrue([
      for env, st in aws_apigatewayv2_stage.default :
      st.name == "$default" && st.auto_deploy && st.api_id == aws_apigatewayv2_api.api[env].id
    ])
    error_message = "stage $default com auto-deploy em cada API"
  }

  # Access log com id da requisição, rota, status e latência, sem IP nem cabeçalhos.
  assert {
    condition = alltrue([
      for st in aws_apigatewayv2_stage.default :
      strcontains(st.access_log_settings[0].format, "$context.requestId")
      && strcontains(st.access_log_settings[0].format, "$context.routeKey")
      && strcontains(st.access_log_settings[0].format, "$context.status")
      && strcontains(st.access_log_settings[0].format, "$context.responseLatency")
      && !strcontains(st.access_log_settings[0].format, "sourceIp")
      && !strcontains(st.access_log_settings[0].format, "header")
      && !strcontains(st.access_log_settings[0].format, "userAgent")
    ])
    error_message = "access log precisa de requestId, routeKey, status e latência, e não pode ter IP, user agent nem cabeçalhos"
  }

  assert {
    condition     = toset([for g in aws_cloudwatch_log_group.acesso : g.name]) == toset(["/aws/apigateway/hck-fiapx-api-homolog", "/aws/apigateway/hck-fiapx-api-prod"]) && alltrue([for g in aws_cloudwatch_log_group.acesso : g.retention_in_days == 7])
    error_message = "log group /aws/apigateway/hck-fiapx-api-<env> com retenção de 7 dias"
  }

  assert {
    condition     = aws_apigatewayv2_vpc_link.ingress.name == "hck-fiapx-vpc-link" && toset(aws_apigatewayv2_vpc_link.ingress.subnet_ids) == toset(["subnet-0aaaaaaaaaaaaaaa0", "subnet-0bbbbbbbbbbbbbbb0"])
    error_message = "VPC link hck-fiapx-vpc-link nas subnets do cluster (remote state do infra-k8s)"
  }

  assert {
    condition     = aws_security_group.vpc_link.vpc_id == "vpc-0123456789abcdef0" && length(aws_apigatewayv2_vpc_link.ingress.security_group_ids) == 1
    error_message = "VPC link com security group próprio na VPC do cluster"
  }

  assert {
    condition     = aws_ssm_parameter.borda["homolog/jwt-issuer"].name == "/fiapx/homolog/jwt-issuer" && aws_ssm_parameter.borda["homolog/jwt-issuer"].value == "https://abc123.execute-api.us-east-1.amazonaws.com/api/auth"
    error_message = "jwt-issuer = <URL do gateway>/api/auth (02-contratos §7)"
  }

  assert {
    condition     = aws_ssm_parameter.borda["prod/web-url"].name == "/fiapx/prod/web-url" && aws_ssm_parameter.borda["prod/web-url"].value == "https://abc123.execute-api.us-east-1.amazonaws.com"
    error_message = "web-url = URL base do gateway, sem barra no fim (vira origem do CORS)"
  }

  assert {
    condition     = length(aws_ssm_parameter.borda) == 4 && alltrue([for p in aws_ssm_parameter.borda : p.type == "String"])
    error_message = "exatamente jwt-issuer e web-url por ambiente, como String"
  }

  assert {
    condition     = output.urls == { homolog = "https://abc123.execute-api.us-east-1.amazonaws.com", prod = "https://abc123.execute-api.us-east-1.amazonaws.com" }
    error_message = "output urls = mapa ambiente → URL"
  }
}

run "so_homolog" {
  command = plan

  variables {
    environments = ["homolog"]
  }

  assert {
    condition     = keys(aws_apigatewayv2_api.api) == ["homolog"] && length(aws_ssm_parameter.borda) == 2
    error_message = "environments controla quantas APIs e SSM existem"
  }
}

run "rotas_authorizer_throttling" {
  command = apply

  # Integração única por ambiente: HTTP_PROXY no VPC link, sem reescrever o caminho, com o
  # Host do ambiente (o ingress separa homolog e prod pelo host) e o id da requisição.
  assert {
    condition = alltrue([
      for env, i in aws_apigatewayv2_integration.ingress :
      i.integration_type == "HTTP_PROXY"
      && i.connection_type == "VPC_LINK"
      && i.connection_id == aws_apigatewayv2_vpc_link.ingress.id
      && i.integration_method == "ANY"
      && i.integration_uri == data.aws_ssm_parameter.ingress_listener_arn.value
      && i.request_parameters["overwrite:header.host"] == "${env}.fiapx.interno"
      && i.request_parameters["append:header.x-gateway-request-id"] == "$context.requestId"
      && !contains(keys(i.request_parameters), "overwrite:path")
    ])
    error_message = "integração HTTP_PROXY no VPC link, Host <env>.fiapx.interno, x-gateway-request-id e sem overwrite:path"
  }

  assert {
    condition = toset([for r in aws_apigatewayv2_route.rota : r.route_key if r.api_id == aws_apigatewayv2_api.api["homolog"].id]) == toset([
      "ANY /api/auth/{proxy+}",
      "POST /api/auth/login",
      "POST /api/auth/cadastro",
      "ANY /api/videos",
      "ANY /api/videos/{proxy+}",
      "POST /api/videos",
      "GET /api/videos/docs",
      "GET /api/videos/docs/{proxy+}",
      "$default",
    ])
    error_message = "rotas: auth pública (com login e cadastro explícitos), videos com e sem barra, POST /api/videos, Swagger do video público e $default"
  }

  assert {
    condition = alltrue([
      for k, r in aws_apigatewayv2_route.rota :
      r.target == "integrations/${aws_apigatewayv2_integration.ingress[split("|", k)[0]].id}"
    ])
    error_message = "toda rota aponta para a integração do próprio ambiente"
  }

  assert {
    condition = alltrue([
      for k, r in aws_apigatewayv2_route.rota :
      startswith(r.route_key, "ANY /api/videos") || r.route_key == "POST /api/videos"
      ? (r.authorization_type == "JWT" && r.authorizer_id == aws_apigatewayv2_authorizer.jwt[split("|", k)[0]].id)
      : r.authorization_type == "NONE"
    ])
    error_message = "só as rotas de /api/videos usam o authorizer JWT do próprio ambiente (o Swagger em /api/videos/docs é público)"
  }

  assert {
    condition = alltrue([
      for env, a in aws_apigatewayv2_authorizer.jwt :
      a.authorizer_type == "JWT"
      && a.identity_sources == toset(["$request.header.Authorization"])
      && a.jwt_configuration[0].issuer == "${aws_apigatewayv2_api.api[env].api_endpoint}/api/auth"
      && a.jwt_configuration[0].audience == toset(["fiapx-api"])
    ])
    error_message = "authorizer JWT com issuer <URL>/api/auth e audience fiapx-api (02-contratos §7)"
  }

  assert {
    condition = alltrue([
      for st in aws_apigatewayv2_stage.default :
      st.default_route_settings[0].throttling_rate_limit == 50 && st.default_route_settings[0].throttling_burst_limit == 100
    ])
    error_message = "throttling padrão 50 rps / burst 100"
  }

  assert {
    condition = alltrue([
      for st in aws_apigatewayv2_stage.default :
      { for rs in st.route_settings : rs.route_key => "${rs.throttling_rate_limit}/${rs.throttling_burst_limit}" } == {
        "POST /api/auth/login"    = "5/10"
        "POST /api/auth/cadastro" = "5/10"
        "POST /api/videos"        = "20/40"
      }
    ])
    error_message = "throttling: login e cadastro 5/10, POST /api/videos 20/40"
  }
}

run "fallback_sem_authorizer" {
  command = plan

  variables {
    authorizer_jwt = false
  }

  assert {
    condition     = length(aws_apigatewayv2_authorizer.jwt) == 0 && alltrue([for r in aws_apigatewayv2_route.rota : r.authorization_type == "NONE"])
    error_message = "fallback D11: sem authorizer, o gateway só roteia (o video valida o token)"
  }
}
