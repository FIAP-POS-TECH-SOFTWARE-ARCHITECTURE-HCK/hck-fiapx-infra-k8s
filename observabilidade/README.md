# Observabilidade (spec 12)

- `dashboards/processamento-videos.json`: dashboard "Processamento de vídeos" (9 painéis, variáveis `datasource` e `namespace`, uid `fiapx-processamento-videos`). O Terraform o publica em ConfigMap com a label `grafana_dashboard="1"` (sidecar do Grafana carrega sozinho).
- `alertas.yaml`: `PrometheusRule` com 4 alertas. Instalado como chart Helm local (esta pasta é o chart) para não exigir o CRD no `plan`; os `{{ $labels }}` passam sem interpretação (`.Files.Get`).
- Os `ServiceMonitor` já vêm nos manifestos de cada serviço (`k8s/base/servicemonitor.yaml`); nada a criar aqui.

## Testes sem cluster

```bash
pip install -r test/requirements.txt          # PyYAML
python test/validar-observabilidade.py        # dashboard (9 painéis, unidade, $namespace) e 4 alertas
terraform fmt -check -recursive && terraform validate && terraform test
# opcional: promtool (docker prom/prometheus) sobre o `spec` do alertas.yaml
```

## Runbook dos alertas (⏸ fase AWS: exigem o cluster)

Acesso: `kubectl -n monitoramento port-forward svc/kube-prometheus-stack-grafana 3000:80` (senha em SSM `/fiapx/grafana-admin-password`) e `svc/kube-prometheus-stack-alertmanager 9093`. Alertas também em Grafana → Alerting.

| Alerta | Como disparar (homolog) | Desfazer |
|---|---|---|
| `FiapxDlqComMensagens` (crítico, 1 min) | `aws sqs send-message --queue-url <url da hck-fiapx-processamento-homolog-dlq> --message-body teste` | `aws sqs purge-queue --queue-url <url da dlq>` |
| `FiapxTaxaFalhaAlta` (aviso, >20% em 10 min, ≥5 processamentos) | enviar **≥ 8** arquivos inválidos (ex.: `head -c 1000 /dev/urandom > x.mp4`) pela API (ver nota abaixo) | esperar a janela de 10 min fechar |
| `FiapxFilaParada` (crítico, 2 min) | `kubectl -n homolog annotate scaledobject hck-fiapx-processor autoscaling.keda.sh/paused=true`; `kubectl -n homolog scale deploy hck-fiapx-processor --replicas=0`; enviar 1 vídeo | `kubectl -n homolog annotate scaledobject hck-fiapx-processor autoscaling.keda.sh/paused-`; o KEDA reassume a escala |
| `FiapxProcessorSemReplica` (crítico, 3 min, só `prod`) | o mesmo da fila parada, em `prod` (ou só com fila > 0 e réplicas 0 por 3 min) | idem |

### Por que ≥ 8 arquivos inválidos na taxa de falha

Os contadores `fiapx_processamento_resultado_total` do processor não são inicializados em 0: a série só nasce no primeiro incremento, e o `increase()` do Prometheus não conta esse primeiro salto de uma série nova. Com 5 falhas, o Prometheus enxerga só 4 e a condição `≥ 5 processamentos` não fecha. Usar 8 dá margem. (Decisão: não mexer no processor.)

### FiapxFilaParada e vídeos longos

O alerta é suprimido enquanto algum pod do processor estiver processando (`fiapx_processamento_em_andamento > 0`), então um vídeo longo (mais de 5 min) não gera falso positivo. Para disparar em homolog, mantenha o processor em 0 réplicas, como na tabela.

### DLQ com mensagem antiga esquecida

O alerta mostra a contagem atual. Para inspecionar sem consumir de vez e depois limpar:

```bash
aws sqs get-queue-attributes --queue-url "$DLQ" --attribute-names ApproximateNumberOfMessages
aws sqs receive-message --queue-url "$DLQ" --max-number-of-messages 10 --visibility-timeout 0 --attribute-names All --message-attribute-names All
# se for lixo de teste ou já tratada:
aws sqs purge-queue --queue-url "$DLQ"     # só 1 purge por minuto; as métricas zeram em até 30 s
```

Se a mensagem for real, investigue pelo `correlacaoId` nos logs (`kubectl logs ... | grep <id>`) antes de limpar.

## Prints a tirar (⏸ fase AWS)

1. Dashboard completo com uma carga rodando (fila subindo, pods do processor subindo e voltando a 0).
2. Painel "Mensagens nas DLQs" com 1 mensagem e o alerta `FiapxDlqComMensagens` em `FIRING` (Alertmanager e Grafana).
3. Os outros 3 alertas em `FIRING`.
4. Correlação: enviar com `x-correlation-id: demo-correlacao-1` e mostrar `kubectl logs ... | grep demo-correlacao-1` em video, processor e notification.
