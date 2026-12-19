#!/usr/bin/env bash
# Smoke da borda: confere, pela URL pública de um ambiente, que o API Gateway entrega a
# web e as APIs como combinado (rotas, authorizer, limite de payload, nada interno exposto).
# Cria um usuário smoke+<timestamp>@fiapx.local e o apaga no fim, mesmo se algo falhar.
#
# Uso: gateway/test/smoke.sh <homolog|prod>
# A URL e o issuer vêm do SSM (/fiapx/<env>/web-url e /fiapx/<env>/jwt-issuer); BASE_URL e
# ISSUER no ambiente substituem o SSM (usado no teste com a borda falsa).
# Precisa de curl e node (JSON e JWT montados pelo node, por causa dos acentos).
set -uo pipefail

ENV_ALVO="${1:-}"
if [ "$ENV_ALVO" != "homolog" ] && [ "$ENV_ALVO" != "prod" ]; then
  echo "uso: smoke.sh <homolog|prod>" >&2
  exit 2
fi

ssm() {
  aws ssm get-parameter --region "${AWS_REGION:-us-east-1}" --name "$1" --query Parameter.Value --output text | tr -d '\r'
}
BASE_URL="${BASE_URL:-$(ssm "/fiapx/$ENV_ALVO/web-url")}"
ISSUER="${ISSUER:-$(ssm "/fiapx/$ENV_ALVO/jwt-issuer")}"
if [ -z "$BASE_URL" ] || [ -z "$ISSUER" ]; then
  echo "smoke: sem web-url ou jwt-issuer de $ENV_ALVO no SSM (o gateway já rodou?)" >&2
  exit 2
fi

TMP="$(mktemp -d)"
EMAIL="smoke+$(date +%s)$RANDOM@fiapx.local"
SENHA="Smoke-$RANDOM-$RANDOM"
TOKEN=""
falhas=0

ok()    { printf 'ok   - %s\n' "$1"; }
falha() { falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

limpar() {
  if [ -n "$TOKEN" ]; then
    local status
    status="$(curl -s -o /dev/null -w '%{http_code}' -X DELETE -H "Authorization: Bearer $TOKEN" "$BASE_URL/api/auth/me")"
    if [ "$status" = "204" ]; then ok "10. DELETE /api/auth/me apaga o usuário de smoke"; else falha "10. DELETE /api/auth/me apaga o usuário de smoke" "status $status"; fi
  fi
  rm -rf "$TMP"
}
trap limpar EXIT

# req <método> <caminho> [curl args...] → "status|content-type|location"; corpo em $TMP/corpo
req() {
  local metodo="$1" caminho="$2"
  shift 2
  curl -s -o "$TMP/corpo" -w '%{http_code}|%{content_type}|%{redirect_url}' -X "$metodo" "$@" "$BASE_URL$caminho"
}
status_de() { printf '%s' "${1%%|*}"; }

# campo_json <expressão js sobre j> < corpo
campo_json() {
  node -e 'let t="";process.stdin.on("data",d=>t+=d).on("end",()=>{try{const j=JSON.parse(t);const v=('"$1"');console.log(v===undefined?"":typeof v==="string"?v:JSON.stringify(v))}catch{console.log("")}})'
}

# Apaga o usuário antes do resumo, para a falha do DELETE contar no código de saída.
encerrar() {
  trap - EXIT
  limpar
  echo
  if [ "$falhas" -eq 0 ]; then echo "smoke $ENV_ALVO ok ($BASE_URL)"; exit 0; fi
  echo "smoke $ENV_ALVO: $falhas falha(s) ($BASE_URL)"
  exit 1
}

echo "smoke da borda: $ENV_ALVO ($BASE_URL)"

# 1. JWKS e openid-configuration primeiro: sem eles o authorizer falha fechado e todo
# /api/videos vira 401, então o erro precisa apontar a causa.
# Logo depois do apply a borda pode levar um tempo para responder: tenta por até
# SMOKE_TENTATIVAS × SMOKE_ESPERA_SEGUNDOS (padrão 24 × 5 s = 2 min).
for tentativa in $(seq 1 "${SMOKE_TENTATIVAS:-24}"); do
  r="$(req GET /api/auth/.well-known/jwks.json)"
  chaves="$(campo_json 'j.keys.length' <"$TMP/corpo")"
  [ "$(status_de "$r")" = "200" ] && break
  [ "$tentativa" -lt "${SMOKE_TENTATIVAS:-24}" ] && sleep "${SMOKE_ESPERA_SEGUNDOS:-5}"
done
if [ "$(status_de "$r")" = "200" ] && [ "${chaves:-0}" -ge 1 ] 2>/dev/null; then
  ok "1. jwks.json do auth responde pela borda"
else
  falha "1. jwks.json do auth responde pela borda (sem ele o authorizer recusa todo /api/videos)" "status $(status_de "$r")"
  encerrar
fi
r="$(req GET /api/auth/.well-known/openid-configuration)"
emitido="$(campo_json 'j.issuer' <"$TMP/corpo")"
if [ "$(status_de "$r")" = "200" ] && [ "$emitido" = "$ISSUER" ]; then
  ok "1. openid-configuration com issuer = SSM jwt-issuer"
else
  falha "1. openid-configuration com issuer = SSM jwt-issuer" "status $(status_de "$r"), issuer '$emitido', esperado '$ISSUER'"
  encerrar
fi

# 2. sem token, com e sem barra no fim
for caminho in /api/videos /api/videos/; do
  r="$(req GET "$caminho")"
  if [ "$(status_de "$r")" = "401" ]; then ok "2. GET $caminho sem token → 401"; else falha "2. GET $caminho sem token → 401" "status $(status_de "$r")"; fi
done

# 3. cadastro e login. JSON montado pelo node e só em ASCII (acento como \u00e7): UTF-8 em
# variável de ambiente ou argumento do curl chega corrompido no Windows (lição da Fase 4).
json_ascii() {
  node -e 'const o=JSON.parse(process.argv[1]);console.log(JSON.stringify(o).replace(/[\u007f-\uffff]/g,c=>"\\u"+c.charCodeAt(0).toString(16).padStart(4,"0")))' "$1"
}
cadastro="$(json_ascii "{\"nome\":\"Smoke A\\u00e7\\u00e3o\",\"email\":\"$EMAIL\",\"senha\":\"$SENHA\"}")"
login="$(json_ascii "{\"email\":\"$EMAIL\",\"senha\":\"$SENHA\"}")"
r="$(req POST /api/auth/cadastro -H 'content-type: application/json; charset=utf-8' --data-binary "$cadastro")"
if [ "$(status_de "$r")" != "201" ]; then
  falha "3. cadastro do usuário de smoke → 201" "status $(status_de "$r"): $(head -c 300 "$TMP/corpo")"
  encerrar
fi
r="$(req POST /api/auth/login -H 'content-type: application/json; charset=utf-8' --data-binary "$login")"
TOKEN="$(campo_json 'j.accessToken' <"$TMP/corpo")"
if [ "$(status_de "$r")" = "200" ] && [ -n "$TOKEN" ]; then
  ok "3. cadastro e login → token"
else
  TOKEN=""
  falha "3. cadastro e login → token" "status $(status_de "$r")"
  encerrar
fi

# 4. com token
for caminho in /api/videos /api/videos/; do
  r="$(req GET "$caminho" -H "Authorization: Bearer $TOKEN")"
  itens="$(campo_json 'j.itens' <"$TMP/corpo")"
  if [ "$(status_de "$r")" = "200" ] && [ "$itens" = "[]" ]; then
    ok "4. GET $caminho com token → 200 itens: []"
  else
    falha "4. GET $caminho com token → 200 itens: []" "status $(status_de "$r"), itens '$itens'"
  fi
done

# 5. mesmo issuer e audience, assinado por outra chave
forjado="$(ISSUER="$ISSUER" node -e '
const c=require("node:crypto");
const {privateKey}=c.generateKeyPairSync("rsa",{modulusLength:2048});
const b=(o)=>Buffer.from(JSON.stringify(o)).toString("base64url");
const agora=Math.floor(Date.now()/1000);
const corpo=b({alg:"RS256",typ:"JWT",kid:"forjado"})+"."+b({iss:process.env.ISSUER,aud:"fiapx-api",sub:c.randomUUID(),email:"x@fiapx.local",nome:"X",iat:agora,exp:agora+600});
console.log(corpo+"."+c.createSign("RSA-SHA256").update(corpo).sign(privateKey).toString("base64url"));')"
r="$(req GET /api/videos -H "Authorization: Bearer $forjado")"
if [ "$(status_de "$r")" = "401" ]; then ok "5. token assinado por outra chave → 401"; else falha "5. token assinado por outra chave → 401" "status $(status_de "$r")"; fi

# 6. o gateway corta corpo acima de 10 MB (vídeo nunca passa por aqui)
head -c $((11 * 1024 * 1024)) /dev/zero | tr '\0' 'a' >"$TMP/grande"
r="$(req POST /api/videos -H "Authorization: Bearer $TOKEN" -H 'content-type: application/json' --data-binary "@$TMP/grande")"
if [ "$(status_de "$r")" = "413" ]; then ok "6. POST /api/videos de 11 MB → 413"; else falha "6. POST /api/videos de 11 MB → 413" "status $(status_de "$r")"; fi

# 7. nada interno exposto
for caminho in /mailpit /metrics; do
  r="$(req GET "$caminho")"
  if [ "$(status_de "$r")" = "404" ]; then ok "7. GET $caminho → 404"; else falha "7. GET $caminho → 404" "status $(status_de "$r")"; fi
done

# 8. a página /videos é da web (HTML ou redirect para /entrar), não o JSON 401 da API
r="$(req GET /videos)"
IFS='|' read -r st tipo destino <<<"$r"
if { [ "$st" = "200" ] && [[ "$tipo" == text/html* ]]; } || { [[ "$st" == 30[0-9] ]] && [[ "$destino" == */entrar* ]]; }; then
  ok "8. GET /videos sem cookie → página da web ($st)"
else
  falha "8. GET /videos sem cookie → página da web, não a API" "status $st, content-type '$tipo', location '$destino'"
fi

# 9. BFF da web: login vira cookie de sessão, e o cookie lista os vídeos
r="$(req POST /bff/auth/entrar -H 'content-type: application/json; charset=utf-8' --data-binary "$login" -D "$TMP/cabecalhos")"
sessao="$(tr -d '\r' <"$TMP/cabecalhos" | sed -n 's/^[Ss]et-[Cc]ookie: *\(fiapx_sessao=[^;]*\).*/\1/p' | head -1)"
if [ "$(status_de "$r")" = "204" ] && [ -n "$sessao" ]; then
  r="$(req GET /bff/videos -H "Cookie: $sessao")"
  if [ "$(status_de "$r")" = "200" ]; then ok "9. /bff/auth/entrar → cookie fiapx_sessao, e /bff/videos com ele → 200"; else falha "9. GET /bff/videos com o cookie → 200" "status $(status_de "$r")"; fi
else
  falha "9. POST /bff/auth/entrar → 204 com Set-Cookie fiapx_sessao" "status $(status_de "$r")"
fi

encerrar
