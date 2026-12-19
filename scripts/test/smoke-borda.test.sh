#!/usr/bin/env bash
# Testa o gateway/test/smoke.sh contra uma borda falsa (scripts/test/lib/borda-falsa.mjs):
# passa com a borda certa e falha com cada defeito que ele existe para pegar.
# Precisa de node e curl. Uso: bash scripts/test/smoke-borda.test.sh
set -uo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SMOKE="$RAIZ/gateway/test/smoke.sh"
FALSA="$RAIZ/scripts/test/lib/borda-falsa.mjs"
TMP="$(mktemp -d)"
trap 'kill "${PID:-}" 2>/dev/null; rm -rf "$TMP"' EXIT

falhas=0
total=0
ok()    { total=$((total + 1)); printf 'ok   - %s\n' "$1"; }
falha() { total=$((total + 1)); falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/       /' | tail -15; }

# subir <falha> → sobe a borda falsa numa porta livre e exporta BASE_URL/ISSUER
subir() {
  kill "${PID:-}" 2>/dev/null
  wait "${PID:-}" 2>/dev/null
  PORTA=$((20000 + RANDOM % 20000))
  FALHA="$1" node "$FALSA" "$PORTA" >"$TMP/falsa.log" 2>&1 &
  PID=$!
  for _ in $(seq 1 50); do
    grep -q pronto "$TMP/falsa.log" 2>/dev/null && break
    sleep 0.1
  done
  export BASE_URL="http://127.0.0.1:$PORTA" ISSUER="http://127.0.0.1:$PORTA/api/auth"
}

usuarios_restantes() {
  curl -s "$BASE_URL/__usuarios" | node -e 'let t="";process.stdin.on("data",d=>t+=d).on("end",()=>console.log(JSON.parse(t).total))'
}

# 1. borda certa → 0, e o usuário de smoke apagado
subir ""
if saida="$(bash "$SMOKE" homolog 2>&1)"; then
  if [ "$(usuarios_restantes)" = "0" ]; then
    ok "borda certa: smoke passa e apaga o usuário"
  else
    falha "borda certa: smoke passa e apaga o usuário" "sobrou usuário na borda falsa"
  fi
else
  falha "borda certa: smoke passa e apaga o usuário" "$saida"
fi

# 1b. borda recém-criada que demora a responder → o smoke espera (intervalo 0 no teste)
subir jwks-demora
if saida="$(SMOKE_ESPERA_SEGUNDOS=0 bash "$SMOKE" homolog 2>&1)"; then
  ok "borda que demora: smoke espera o jwks e passa"
else
  falha "borda que demora: smoke espera o jwks e passa" "$saida"
fi

# 2. cada defeito → smoke ≠ 0, citando o item
verificar_defeito() {
  local defeito="$1" trecho="$2"
  subir "$defeito"
  if saida="$(SMOKE_TENTATIVAS=2 SMOKE_ESPERA_SEGUNDOS=0 bash "$SMOKE" homolog 2>&1)"; then
    falha "$defeito: smoke falha" "$saida"
  elif ! grep -q -- "$trecho" <<<"$saida"; then
    falha "$defeito: smoke falha citando '$trecho'" "$saida"
  elif [ "$(usuarios_restantes)" != "0" ]; then
    falha "$defeito: smoke apaga o usuário mesmo falhando" "$saida"
  else
    ok "$defeito: smoke falha citando '$trecho' e apaga o usuário"
  fi
}

verificar_defeito jwks-fora "jwks"
verificar_defeito issuer-errado "issuer"
verificar_defeito videos-sem-auth "/api/videos/ sem token"
verificar_defeito aceita-token-forjado "outra chave"
verificar_defeito sem-413 "413"
verificar_defeito metrics-exposto "/metrics"
verificar_defeito videos-vira-api "/videos sem cookie"

# 3. uso errado
if bash "$SMOKE" 2>/dev/null; then falha "sem ambiente: sai com erro"; else ok "sem ambiente: sai com erro"; fi

echo
echo "$((total - falhas))/$total passaram"
[ "$falhas" -eq 0 ]
