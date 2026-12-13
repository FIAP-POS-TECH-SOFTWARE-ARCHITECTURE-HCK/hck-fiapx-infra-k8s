#!/usr/bin/env bash
# Spike: JWT authorizer nativo do HTTP API com issuer = URL do próprio gateway (D11).
#
# Cria uma Lambda (role LabRole) que serve openid-configuration, JWKS e um token de teste em /api/auth/*,
# um HTTP API com ANY /api/auth/{proxy+} sem authorizer e GET /api/privado com JWT authorizer
# (issuer https://<api-id>.execute-api.<região>.amazonaws.com/api/auth, audience fiapx-api).
#
# Esperado: /api/privado sem token → 401; com o token de /api/auth/token → 200.
# Se o authorizer não for criado ou o 200 nunca vier: fallback D11 (o gateway só roteia; os serviços validam).
#
# Uso: bash scripts/spikes/jwt-authorizer.sh            # cria, testa e mostra o resultado
#      bash scripts/spikes/jwt-authorizer.sh --limpar   # apaga a API e a Lambda
# Requer: aws CLI v2, openssl, python3, curl, credenciais do Lab.
set -euo pipefail
AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-spike.sh
source "$AQUI/lib-spike.sh"

CONTA="$(conta_aws)"
FUNCAO="${PREFIXO}-oidc"
API_NOME="${PREFIXO}-jwt"

id_api() {
  aws apigatewayv2 get-apis --query "Items[?Name=='$API_NOME'].ApiId | [0]" --output text | tr -d '\r'
}

limpar() {
  info "limpando recursos do spike"
  api="$(id_api)"
  [ -z "$api" ] || [ "$api" = "None" ] || aws apigatewayv2 delete-api --api-id "$api"
  aws lambda delete-function --function-name "$FUNCAO" 2>/dev/null || true
  info "limpo"
}

if [ "${1:-}" = "--limpar" ]; then
  limpar
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$TMP/chave.pem" 2>/dev/null
python3 -c 'import sys, zipfile; z = zipfile.ZipFile(sys.argv[1], "w"); z.write(sys.argv[2], "index.mjs"); z.close()' \
  "$TMP/funcao.zip" "$AQUI/lambda-oidc/index.mjs"
python3 -c 'import json, sys; print(json.dumps({"Variables": {"PRIVATE_KEY_PEM": open(sys.argv[1]).read()}}))' \
  "$TMP/chave.pem" >"$TMP/ambiente.json"

info "criando a Lambda $FUNCAO"
FUNCAO_ARN="$(aws lambda create-function --function-name "$FUNCAO" --runtime nodejs22.x --handler index.handler \
  --role "arn:aws:iam::${CONTA}:role/LabRole" --zip-file "fileb://$TMP/funcao.zip" \
  --environment "file://$TMP/ambiente.json" --query FunctionArn --output text | tr -d '\r')"
aws lambda wait function-active-v2 --function-name "$FUNCAO"

info "criando o HTTP API $API_NOME"
API="$(aws apigatewayv2 create-api --name "$API_NOME" --protocol-type HTTP --query ApiId --output text | tr -d '\r')"
URL="https://${API}.execute-api.${AWS_REGION}.amazonaws.com"
ISSUER="${URL}/api/auth"

INTEGRACAO="$(aws apigatewayv2 create-integration --api-id "$API" --integration-type AWS_PROXY \
  --integration-uri "$FUNCAO_ARN" --payload-format-version 2.0 --query IntegrationId --output text | tr -d '\r')"
aws lambda add-permission --function-name "$FUNCAO" --statement-id apigateway --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:${AWS_REGION}:${CONTA}:${API}/*" >/dev/null

aws apigatewayv2 create-route --api-id "$API" --route-key 'ANY /api/auth/{proxy+}' --target "integrations/$INTEGRACAO" >/dev/null

AUTHORIZER=""
# shellcheck disable=SC2016 # $request... é a sintaxe literal da API Gateway, não variável do shell
if AUTHORIZER="$(aws apigatewayv2 create-authorizer --api-id "$API" --name "${PREFIXO}-jwt" --authorizer-type JWT \
  --identity-source '$request.header.Authorization' \
  --jwt-configuration "Audience=fiapx-api,Issuer=$ISSUER" --query AuthorizerId --output text | tr -d '\r')"; then
  aws apigatewayv2 create-route --api-id "$API" --route-key 'GET /api/privado' --target "integrations/$INTEGRACAO" \
    --authorization-type JWT --authorizer-id "$AUTHORIZER" >/dev/null
else
  erro "create-authorizer falhou"
fi
# shellcheck disable=SC2016 # $default é o nome literal do stage padrão do HTTP API
aws apigatewayv2 create-stage --api-id "$API" --stage-name '$default' --auto-deploy >/dev/null
info "API em $URL (issuer $ISSUER)"
sleep 10

info "openid-configuration: $(curl -s "$ISSUER/.well-known/openid-configuration")"
SEM_TOKEN="$(curl -s -o /dev/null -w '%{http_code}' "$URL/api/privado")"
TOKEN="$(curl -s "$URL/api/auth/token" | python3 -c 'import json, sys; print(json.load(sys.stdin)["accessToken"])')"
COM_TOKEN="000"
for _ in 1 2 3 4 5 6; do
  COM_TOKEN="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "$URL/api/privado")"
  [ "$COM_TOKEN" = "200" ] && break
  sleep 5
done

resultado "authorizer criado: ${AUTHORIZER:-não}"
resultado "/api/privado sem token: $SEM_TOKEN (esperado 401)"
resultado "/api/privado com token: $COM_TOKEN (esperado 200)"
if [ -n "$AUTHORIZER" ] && [ "$SEM_TOKEN" = "401" ] && [ "$COM_TOKEN" = "200" ]; then
  resultado "CONFIRMADO: JWT authorizer nativo aceita issuer = URL do gateway"
else
  resultado "FALLBACK D11: o gateway só roteia; os serviços validam o JWT"
fi
info "rode com --limpar no mesmo dia"
