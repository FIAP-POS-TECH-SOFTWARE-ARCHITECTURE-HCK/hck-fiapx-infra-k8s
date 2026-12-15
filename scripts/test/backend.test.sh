#!/usr/bin/env bash
# Testes do backend.sh sem rede: o aws é trocado por um executável falso
# num diretório que entra na frente do PATH.
#
# Variáveis que controlam o falso:
#   AWS_FAKE_STS=ok|falha   resultado do sts get-caller-identity
#   AWS_FAKE_CONTA          conta devolvida pelo sts (pode vir com \r, como no Windows)
#
# Uso: bash scripts/test/backend.test.sh
set -uo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$(cd "$AQUI/.." && pwd)/backend.sh"

falhas=0
total=0

ok()    { total=$((total + 1)); printf 'ok   - %s\n' "$1"; }
falha() { total=$((total + 1)); falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

FALSOS="$(mktemp -d)"
trap 'rm -rf "$FALSOS"' EXIT
cat > "$FALSOS/aws" <<'FALSO'
#!/usr/bin/env bash
if [ "$1 $2" = "sts get-caller-identity" ]; then
  if [ "${AWS_FAKE_STS:-ok}" = "ok" ]; then
    printf '%s\n' "$AWS_FAKE_CONTA"
    exit 0
  fi
  echo "An error occurred (ExpiredToken)" >&2
  exit 255
fi
echo "chamada inesperada: aws $*" >&2
exit 99
FALSO
chmod +x "$FALSOS/aws"

rodar() {
  SAIDA="$(PATH="$FALSOS:$PATH" bash "$SCRIPT" 2>"$FALSOS/stderr")"
  STATUS=$?
  ERRO="$(cat "$FALSOS/stderr")"
}

# 1. conta válida → linha do backend-config
AWS_FAKE_STS=ok AWS_FAKE_CONTA=123456789012 rodar
if [ "$STATUS" -eq 0 ] && [ "$SAIDA" = "bucket=hck-fiapx-tfstate-123456789012" ]; then
  ok "imprime bucket=hck-fiapx-tfstate-<conta> com a conta do sts"
else
  falha "imprime bucket=hck-fiapx-tfstate-<conta> com a conta do sts" "status=$STATUS saida='$SAIDA' erro='$ERRO'"
fi

# 2. conta com \r (aws.exe no Git Bash) → sem \r na saída
export AWS_FAKE_CONTA=$'123456789012\r'
AWS_FAKE_STS=ok rodar
if [ "$STATUS" -eq 0 ] && [ "$SAIDA" = "bucket=hck-fiapx-tfstate-123456789012" ]; then
  ok "remove o \\r que o aws do Windows devolve"
else
  falha "remove o \\r que o aws do Windows devolve" "status=$STATUS saida=$(printf '%q' "$SAIDA")"
fi

# 3. sts falha (credencial expirada) → sai com erro e não imprime nada no stdout
AWS_FAKE_STS=falha AWS_FAKE_CONTA=123456789012 rodar
if [ "$STATUS" -ne 0 ] && [ -z "$SAIDA" ] && [ -n "$ERRO" ]; then
  ok "credencial inválida: status != 0, stdout vazio e mensagem no stderr"
else
  falha "credencial inválida: status != 0, stdout vazio e mensagem no stderr" "status=$STATUS saida='$SAIDA' erro='$ERRO'"
fi

# 4. resposta que não é uma conta (12 dígitos) → erro, não gera bucket estranho
AWS_FAKE_STS=ok AWS_FAKE_CONTA=None rodar
if [ "$STATUS" -ne 0 ] && [ -z "$SAIDA" ]; then
  ok "conta fora do formato de 12 dígitos é recusada"
else
  falha "conta fora do formato de 12 dígitos é recusada" "status=$STATUS saida='$SAIDA'"
fi

printf '\n%d/%d passaram\n' "$((total - falhas))" "$total"
[ "$falhas" -eq 0 ]
