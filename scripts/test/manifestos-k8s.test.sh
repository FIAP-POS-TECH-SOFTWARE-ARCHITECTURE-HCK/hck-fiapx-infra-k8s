#!/usr/bin/env bash
# Valida os manifestos de teste (test/k8s/*.yaml) contra os schemas do Kubernetes 1.35
# e das CRDs (KEDA), com os marcadores __X__ trocados por valores de exemplo.
# Precisa de kubeconform e de acesso aos schemas.
# Uso: bash scripts/test/manifestos-k8s.test.sh
set -uo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$RAIZ" || exit 1
TMP="$(mktemp -d "$RAIZ/.manifestos-XXXX")"
trap 'rm -rf "$TMP"' EXIT

falhas=0
for manifesto in test/k8s/*.yaml; do
  destino="$TMP/$(basename "$manifesto")"
  sed -e 's|__FILA_URL__|https://sqs.us-east-1.amazonaws.com/123456789012/hck-fiapx-processamento-homolog|' \
    -e 's|__REGIAO__|us-east-1|' -e 's|__CPU__|10m|' "$manifesto" > "$destino"
  if grep -q '__[A-Z_]*__' "$destino"; then
    printf 'FAIL - %s tem marcador sem valor de exemplo\n' "$manifesto"
    falhas=$((falhas + 1))
    continue
  fi
  if saida="$(kubeconform -strict -summary -kubernetes-version 1.35.0 -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    "${destino#"$RAIZ"/}" 2>&1)" && grep -q 'Skipped: 0' <<<"$saida"; then
    printf 'ok   - %s válido (%s)\n' "$manifesto" "$(tail -n 1 <<<"$saida")"
  else
    printf 'FAIL - %s\n       %s\n' "$manifesto" "$saida"
    falhas=$((falhas + 1))
  fi
done
[ "$falhas" -eq 0 ]
