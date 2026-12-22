# Arquitetura do hck-fiapx-infra-k8s

Parte do FIAP X. A visão do sistema inteiro (containers, fluxos, ADRs) está na [visão geral da arquitetura](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/blob/main/docs/arquitetura/visao-geral.md).

## Responsabilidade

A plataforma onde os serviços rodam e a borda pública: rede, cluster, registros de imagem, bucket de vídeos, mensageria, add-ons do cluster e API Gateway. Também guarda o script de credenciais do Lab.

## Entradas

| Origem | O quê |
| --- | --- |
| Credencial do Lab (`LabRole`) | conta descoberta pelo STS; nenhum id de conta no repositório |
| Secrets e variáveis da organização | `AWS_*`, `AWS_ACCOUNT_ID`, `AWS_HABILITADO` |
| SSM `/fiapx/<env>/web-url` | origem do CORS do bucket, depois que o gateway existe |

## Saídas

| Destino | O quê |
| --- | --- |
| AWS | VPC, EKS `hck-fiapx-eks`, ECR, S3 `hck-fiapx-videos-<env>-<conta>`, tópicos SNS e filas SQS com DLQ, API Gateway `hck-fiapx-api-<env>` |
| Cluster | namespaces, ingress-nginx, KEDA, cluster-autoscaler, kube-prometheus-stack (dashboard e alertas), Mailpit, metrics-server |
| SSM | `/fiapx/<env>/{s3-bucket-videos,sns-eventos-arn,sqs-*-url,jwt-issuer,web-url}`, `/fiapx/ingress-nlb-listener-arn`, `/fiapx/grafana-admin-password` |
| Remote state | `vpc_id`, subnets e security group do cluster, lidos pelo `hck-fiapx-infra-db` |

## Decisões locais

- **Sem NAT:** subnets públicas em 2 AZs, para economizar crédito do Lab.
- **IMDSv2 com hop limit 2** nos nodes: os pods (KEDA, cluster-autoscaler, serviços) usam a credencial da `LabRole`, porque o Academy não deixa criar roles para IRSA.
- **Kubernetes 1.35** por causa do ingress-nginx (aposentado em março de 2026; a última versão suporta até a 1.35).
- **Um ingress para homolog e prod**, separados pelo host `<env>.fiapx.interno`, que o gateway de cada ambiente envia.
- **Gateway num root module à parte** (`gateway/`), aplicado em duas etapas: só a API e os SSM (o issuer do JWT depende do id da API) e depois as rotas ligadas ao ingress.
- **Rotas públicas só onde precisam:** `/api/auth/*`, a Swagger UI do video e a web; `/api/videos*` com JWT authorizer (fallback `authorizer_jwt = false`). Throttling por rota e access log sem IP.
- **Bucket de state por conta**, criado pelo próprio pipeline se não existir, com lock nativo do S3.

ADRs relacionadas: [0001 AWS Academy com EKS](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/blob/main/docs/arquitetura/adr/0001-aws-academy-com-eks.md), [0006 SNS e SQS](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/blob/main/docs/arquitetura/adr/0006-sns-e-sqs-com-dlq.md), [0007 KEDA](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/blob/main/docs/arquitetura/adr/0007-escala-do-processor-pelo-keda.md), [0012 Prometheus e Grafana](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/blob/main/docs/arquitetura/adr/0012-prometheus-e-grafana.md), [0015 infra sem conta fixa](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/blob/main/docs/arquitetura/adr/0015-infra-sem-conta-fixa.md).
