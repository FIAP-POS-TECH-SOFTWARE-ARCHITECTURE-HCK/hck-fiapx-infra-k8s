#!/usr/bin/env bash
# Testes do aws-refresh.sh sem rede: aws, gh e kubectl são trocados por
# executáveis falsos num diretório que entra na frente do PATH.
#
# Variáveis que controlam os falsos:
#   AWS_FAKE_STS=ok|falha     resultado do sts get-caller-identity
#   AWS_FAKE_CONTA            conta devolvida pelo sts
#   AWS_FAKE_CLUSTER=sim|nao  se o describe-cluster encontra o cluster
#   KUBECTL_FAKE_READY        quantos nodes Ready o kubectl lista
#   GH_FAKE_ESCOPO=ok|sem     se o token do gh tem admin:org
#   GH_FAKE_CONTA_ATUAL       valor atual da variável AWS_ACCOUNT_ID (vazio = não existe)
#   GH_FAKE_LISTA=ok|vazia    se o secret list mostra os secrets gravados
#
# Uso: bash scripts/test/aws-refresh.test.sh
set -uo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$(cd "$AQUI/.." && pwd)"
SCRIPT="$SCRIPTS/aws-refresh.sh"

AK_TESTE="ASIATESTEACCESSKEY01"
SK_TESTE="segredoDeTesteNaoRealAbc123XYZ/+="
ST_TESTE="tokenDeSessaoDeTesteNaoReal//longo+++Zz9"

falhas=0
total=0

ok()    { total=$((total + 1)); printf 'ok   - %s\n' "$1"; }
falha() { total=$((total + 1)); falhas=$((falhas + 1)); printf 'FAIL - %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

bloco_valido() {
  printf '[default]\r\naws_access_key_id=%s\r\naws_secret_access_key=%s\r\naws_session_token=%s\r\n\032' \
    "$AK_TESTE" "$SK_TESTE" "$ST_TESTE"
}

bloco_sem_token() {
  printf '[default]\naws_access_key_id=%s\naws_secret_access_key=%s\n' "$AK_TESTE" "$SK_TESTE"
}

# Cria o diretório do caso: HOME isolado, bin com os falsos e log de chamadas.
preparar_caso() {
  CASO="$(mktemp -d)"
  mkdir -p "$CASO/home" "$CASO/bin"
  : > "$CASO/chamadas.log"

  cat > "$CASO/bin/aws" <<'FALSO'
#!/usr/bin/env bash
echo "aws $*" >> "$FAKE_LOG"
case "$1 $2" in
  "sts get-caller-identity")
    [ "${AWS_FAKE_STS:-ok}" = ok ] || { echo "An error occurred (InvalidClientTokenId)" >&2; exit 254; }
    echo "${AWS_FAKE_CONTA:-222222222222}" ;;
  "configure set")
    mkdir -p "$HOME/.aws"
    echo "$3" >> "$HOME/.aws/credentials" ;;
  "eks describe-cluster")
    [ "${AWS_FAKE_CLUSTER:-nao}" = sim ] || { echo "ResourceNotFoundException" >&2; exit 254; }
    echo ACTIVE ;;
  "eks update-kubeconfig")
    echo "Updated context" ;;
  *) ;;
esac
FALSO

  cat > "$CASO/bin/gh" <<'FALSO'
#!/usr/bin/env bash
echo "gh $*" >> "$FAKE_LOG"
case "$1 $2" in
  "auth status")
    if [ "${GH_FAKE_ESCOPO:-ok}" = ok ]; then
      echo "  - Token scopes: 'admin:org', 'gist', 'repo', 'workflow'"
    else
      echo "  - Token scopes: 'gist', 'repo', 'workflow'"
    fi ;;
  "variable get")
    [ -n "${GH_FAKE_CONTA_ATUAL:-}" ] || { echo "variable AWS_ACCOUNT_ID was not found" >&2; exit 1; }
    echo "$GH_FAKE_CONTA_ATUAL" ;;
  "secret set")
    cat > /dev/null ;;
  "secret list")
    [ "${GH_FAKE_LISTA:-ok}" = ok ] || exit 0
    grep -o '^gh secret set [A-Z_]*' "$FAKE_LOG" | awk '{print $4}' ;;
  *) ;;
esac
FALSO

  cat > "$CASO/bin/kubectl" <<'FALSO'
#!/usr/bin/env bash
echo "kubectl $*" >> "$FAKE_LOG"
n="${KUBECTL_FAKE_READY:-0}"
for ((i = 1; i <= n; i++)); do echo "ip-10-0-0-$i.ec2.internal   Ready    <none>   1d   v1.33"; done
FALSO

  chmod +x "$CASO/bin/"*
}

# Roda o script com o bloco no stdin. Define SAIDA e CODIGO.
rodar() {
  local bloco="$1"; shift
  SAIDA="$(printf '%s' "$bloco" | env HOME="$CASO/home" FAKE_LOG="$CASO/chamadas.log" \
    PATH="$CASO/bin:$PATH" "$@" bash "$SCRIPT" 2>&1)"
  CODIGO=$?
}

chamou() { grep -q -- "$1" "$CASO/chamadas.log"; }

limpar_caso() { rm -rf "$CASO"; }

# --- 1. parser: \r\n e \x1A no fim -------------------------------------------
# shellcheck source=../lib/ler-bloco-aws.sh
source "$SCRIPTS/lib/ler-bloco-aws.sh"
if ler_bloco_aws < <(bloco_valido) 2>/dev/null; then
  if [ "$AK" = "$AK_TESTE" ] && [ "$SK" = "$SK_TESTE" ] && [ "$ST" = "$ST_TESTE" ]; then
    ok "parser lê os 3 campos sem \\r e sem \\x1A"
  else
    falha "parser lê os 3 campos sem \\r e sem \\x1A" "valores lidos diferentes do bloco"
  fi
else
  falha "parser lê os 3 campos sem \\r e sem \\x1A" "ler_bloco_aws devolveu erro"
fi

# --- 2. campo ausente ---------------------------------------------------------
preparar_caso
rodar "$(bloco_sem_token)"
if [ "$CODIGO" -eq 2 ] && grep -q "campo ausente: aws_session_token" <<< "$SAIDA"; then
  ok "bloco sem aws_session_token sai 2 com a mensagem"
else
  falha "bloco sem aws_session_token sai 2 com a mensagem" "código $CODIGO; saída: $SAIDA"
fi
limpar_caso

# --- 3. sem escopo admin:org --------------------------------------------------
preparar_caso
rodar "$(bloco_valido)" GH_FAKE_ESCOPO=sem
if [ "$CODIGO" -eq 3 ] && ! chamou "gh secret set" && grep -q "gh auth refresh" <<< "$SAIDA"; then
  ok "sem admin:org sai 3, indica o refresh e não grava secret"
else
  falha "sem admin:org sai 3, indica o refresh e não grava secret" "código $CODIGO"
fi
limpar_caso

# --- 4. sts falha -------------------------------------------------------------
preparar_caso
rodar "$(bloco_valido)" AWS_FAKE_STS=falha
if [ "$CODIGO" -eq 4 ] && ! chamou "gh secret set" && ! chamou "aws configure" && [ ! -e "$CASO/home/.aws" ]; then
  ok "sts falhando sai 4 sem gravar nada"
else
  falha "sts falhando sai 4 sem gravar nada" "código $CODIGO"
fi
limpar_caso

# --- 5. conta mudou -----------------------------------------------------------
preparar_caso
rodar "$(bloco_valido)" GH_FAKE_CONTA_ATUAL=111111111111 AWS_FAKE_CONTA=222222222222
if [ "$CODIGO" -eq 0 ] && grep -q "CONTA MUDOU: 111111111111 -> 222222222222" <<< "$SAIDA"; then
  ok "conta diferente avisa CONTA MUDOU"
else
  falha "conta diferente avisa CONTA MUDOU" "código $CODIGO; saída: $SAIDA"
fi
for nome in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN; do
  if chamou "gh secret set $nome --org FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK --visibility all"; then
    ok "grava o secret de org $nome com visibilidade all"
  else
    falha "grava o secret de org $nome com visibilidade all"
  fi
done
if chamou "gh variable set AWS_ACCOUNT_ID --org FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK --visibility all --body 222222222222"; then
  ok "grava a variável de org AWS_ACCOUNT_ID"
else
  falha "grava a variável de org AWS_ACCOUNT_ID"
fi
if [ -s "$CASO/home/.aws/credentials" ] && chamou "aws configure set region us-east-1"; then
  ok "grava ~/.aws/credentials e a região"
else
  falha "grava ~/.aws/credentials e a região"
fi
limpar_caso

# --- 6. primeira vez ----------------------------------------------------------
preparar_caso
rodar "$(bloco_valido)" AWS_FAKE_CONTA=222222222222
if [ "$CODIGO" -eq 0 ] && grep -q "CONTA MUDOU: nenhuma -> 222222222222" <<< "$SAIDA"; then
  ok "primeira execução avisa CONTA MUDOU: nenhuma -> conta"
else
  falha "primeira execução avisa CONTA MUDOU: nenhuma -> conta" "código $CODIGO; saída: $SAIDA"
fi
limpar_caso

# --- 7. conta igual -----------------------------------------------------------
preparar_caso
rodar "$(bloco_valido)" GH_FAKE_CONTA_ATUAL=222222222222 AWS_FAKE_CONTA=222222222222
if [ "$CODIGO" -eq 0 ] && ! grep -q "CONTA MUDOU" <<< "$SAIDA"; then
  ok "conta igual não avisa CONTA MUDOU"
else
  falha "conta igual não avisa CONTA MUDOU" "código $CODIGO; saída: $SAIDA"
fi
limpar_caso

# --- 8. cluster com 0 nodes Ready ---------------------------------------------
preparar_caso
rodar "$(bloco_valido)" GH_FAKE_CONTA_ATUAL=222222222222 AWS_FAKE_CLUSTER=sim KUBECTL_FAKE_READY=0
if [ "$CODIGO" -eq 0 ] && chamou "aws eks update-kubeconfig --name hck-fiapx-eks" && grep -q "reboot-instances" <<< "$SAIDA"; then
  ok "cluster sem node Ready atualiza o kubeconfig e mostra a dica do reboot"
else
  falha "cluster sem node Ready atualiza o kubeconfig e mostra a dica do reboot" "código $CODIGO; saída: $SAIDA"
fi
limpar_caso

preparar_caso
rodar "$(bloco_valido)" GH_FAKE_CONTA_ATUAL=222222222222 AWS_FAKE_CLUSTER=sim KUBECTL_FAKE_READY=2
if [ "$CODIGO" -eq 0 ] && ! grep -q "reboot-instances" <<< "$SAIDA"; then
  ok "cluster com nodes Ready não mostra a dica do reboot"
else
  falha "cluster com nodes Ready não mostra a dica do reboot" "código $CODIGO; saída: $SAIDA"
fi
limpar_caso

# --- 9. conferência final falha -----------------------------------------------
preparar_caso
rodar "$(bloco_valido)" GH_FAKE_CONTA_ATUAL=222222222222 GH_FAKE_LISTA=vazia
if [ "$CODIGO" -eq 5 ] && grep -q "não aparece atualizado" <<< "$SAIDA"; then
  ok "secret ausente na conferência final sai 5"
else
  falha "secret ausente na conferência final sai 5" "código $CODIGO; saída: $SAIDA"
fi
limpar_caso

# --- 10. nenhum valor secreto na saída -----------------------------------------
preparar_caso
rodar "$(bloco_valido)" GH_FAKE_CONTA_ATUAL=111111111111
vazou=""
for v in "$AK_TESTE" "$SK_TESTE" "$ST_TESTE"; do
  grep -qF -- "$v" <<< "$SAIDA" && vazou="sim"
done
if [ -z "$vazou" ]; then
  ok "nenhuma linha da saída contém os valores do bloco"
else
  falha "nenhuma linha da saída contém os valores do bloco"
fi
limpar_caso

# --- 11. outra organização (HCK_ORG) ------------------------------------------
preparar_caso
rodar "$(bloco_valido)" GH_FAKE_CONTA_ATUAL=222222222222 AWS_FAKE_CONTA=222222222222 HCK_ORG=minha-org
if [ "$CODIGO" -eq 0 ] && chamou "gh secret set AWS_SESSION_TOKEN --org minha-org --visibility all" \
  && chamou "gh variable set AWS_ACCOUNT_ID --org minha-org --visibility all --body 222222222222" \
  && ! chamou "--org FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK"; then
  ok "HCK_ORG troca a organização dos secrets e da variável"
else
  falha "HCK_ORG troca a organização dos secrets e da variável" "código $CODIGO; saída: $SAIDA"
fi
limpar_caso

printf '\n%d testes, %d falhas\n' "$total" "$falhas"
[ "$falhas" -eq 0 ]
