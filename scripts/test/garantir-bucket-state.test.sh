#!/usr/bin/env bash
# Testes do garantir-bucket-state.sh sem rede: o aws é trocado por um executável
# falso que registra as chamadas.
#
# Variáveis que controlam o falso:
#   AWS_FAKE_HEAD=existe|ausente|proibido   resposta do s3api head-bucket (404 / 403)
#   AWS_FAKE_CRIAR=ok|falha                 resultado do create-bucket
#
# Uso: bash scripts/test/garantir-bucket-state.test.sh
set -uo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$(cd "$AQUI/.." && pwd)/garantir-bucket-state.sh"

falhas=0
total=0
ok()    { total=$((total + 1)); printf 'ok   - %s\n' "$1"; }
falha() { total=$((total + 1)); falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

FALSOS="$(mktemp -d)"
trap 'rm -rf "$FALSOS"' EXIT
cat > "$FALSOS/aws" <<'FALSO'
#!/usr/bin/env bash
echo "aws $*" >> "$FAKE_LOG"
case "$1 $2" in
  "s3api head-bucket")
    case "${AWS_FAKE_HEAD:-existe}" in
      existe) exit 0 ;;
      ausente) echo "An error occurred (404) when calling the HeadBucket operation: Not Found" >&2; exit 254 ;;
      proibido) echo "An error occurred (403) when calling the HeadBucket operation: Forbidden" >&2; exit 254 ;;
    esac ;;
  "s3api create-bucket")
    [ "${AWS_FAKE_CRIAR:-ok}" = "ok" ] && exit 0
    echo "An error occurred (BucketAlreadyExists)" >&2; exit 254 ;;
  "s3api put-bucket-versioning"|"s3api put-public-access-block"|"s3api put-bucket-encryption") exit 0 ;;
esac
echo "chamada inesperada: aws $*" >&2
exit 99
FALSO
chmod +x "$FALSOS/aws"

rodar() {
  export FAKE_LOG="$FALSOS/chamadas.log"
  : > "$FAKE_LOG"
  SAIDA="$(PATH="$FALSOS:$PATH" bash "$SCRIPT" "$@" 2>&1)"
  STATUS=$?
  CHAMADAS="$(cat "$FAKE_LOG")"
}

# 1. bucket já existe → não cria nem altera nada
AWS_FAKE_HEAD=existe rodar hck-fiapx-tfstate-123456789012
if [ "$STATUS" -eq 0 ] && ! grep -q 'create-bucket\|put-' <<<"$CHAMADAS"; then
  ok "bucket existente: nada é criado nem alterado"
else
  falha "bucket existente: nada é criado nem alterado" "status=$STATUS chamadas=$CHAMADAS"
fi

# 2. bucket ausente → cria com versionamento, bloqueio público e criptografia
AWS_FAKE_HEAD=ausente rodar hck-fiapx-tfstate-123456789012
if [ "$STATUS" -eq 0 ] \
  && grep -q 's3api create-bucket --bucket hck-fiapx-tfstate-123456789012' <<<"$CHAMADAS" \
  && grep -q 'put-bucket-versioning --bucket hck-fiapx-tfstate-123456789012 --versioning-configuration Status=Enabled' <<<"$CHAMADAS" \
  && grep -q 'put-public-access-block --bucket hck-fiapx-tfstate-123456789012 .*BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true' <<<"$CHAMADAS" \
  && grep -q 'put-bucket-encryption --bucket hck-fiapx-tfstate-123456789012' <<<"$CHAMADAS"; then
  ok "bucket ausente: cria com versionamento, bloqueio público e criptografia"
else
  falha "bucket ausente: cria com versionamento, bloqueio público e criptografia" "status=$STATUS chamadas=$CHAMADAS"
fi

# 3. aceita a saída do backend.sh ("bucket=<nome>") como argumento
AWS_FAKE_HEAD=existe rodar bucket=hck-fiapx-tfstate-123456789012
if [ "$STATUS" -eq 0 ] && grep -q 'head-bucket --bucket hck-fiapx-tfstate-123456789012$' <<<"$CHAMADAS"; then
  ok "aceita bucket=<nome> (saída do backend.sh)"
else
  falha "aceita bucket=<nome> (saída do backend.sh)" "status=$STATUS chamadas=$CHAMADAS"
fi

# 4. 403: o nome pertence a outra conta → erro, sem tentar criar
AWS_FAKE_HEAD=proibido rodar hck-fiapx-tfstate-123456789012
if [ "$STATUS" -ne 0 ] && ! grep -q 'create-bucket' <<<"$CHAMADAS" && grep -qi '403\|outra conta' <<<"$SAIDA"; then
  ok "403 no head-bucket: falha sem tentar criar"
else
  falha "403 no head-bucket: falha sem tentar criar" "status=$STATUS saida=$SAIDA chamadas=$CHAMADAS"
fi

# 5. falha ao criar → erro
AWS_FAKE_HEAD=ausente AWS_FAKE_CRIAR=falha rodar hck-fiapx-tfstate-123456789012
if [ "$STATUS" -ne 0 ] && ! grep -q 'put-bucket-versioning' <<<"$CHAMADAS"; then
  ok "falha no create-bucket: sai com erro"
else
  falha "falha no create-bucket: sai com erro" "status=$STATUS chamadas=$CHAMADAS"
fi

# 6. sem argumento → uso
rodar
if [ "$STATUS" -ne 0 ] && [ -z "$CHAMADAS" ]; then
  ok "sem argumento: mostra o uso e não chama a AWS"
else
  falha "sem argumento: mostra o uso e não chama a AWS" "status=$STATUS"
fi

printf '\n%d/%d passaram\n' "$((total - falhas))" "$total"
[ "$falhas" -eq 0 ]
