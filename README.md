# hck-fiapx-infra-k8s

## O que é

VPC, EKS, ECR, S3, SNS/SQS, API Gateway e add-ons do cluster do FIAP X (Terraform).

Sobe, em qualquer conta do AWS Academy, tudo o que os serviços precisam para rodar. Nenhum id de conta fica no repositório: a conta é descoberta pela credencial (`sts`) em tempo de execução.

Responsabilidade, entradas, saídas e decisões locais em [docs/arquitetura.md](docs/arquitetura.md).

### O que sobe

| Arquivo | Recursos |
|---|---|
| `network.tf` | VPC `hck-fiapx-vpc` com 2 subnets públicas em 2 AZs (sem NAT, para economizar no Lab) |
| `eks.tf` | cluster `hck-fiapx-eks` (Kubernetes 1.35) e node group `hck-fiapx-nodes-*` (`t3.large`, 2 a 5 nodes, IMDSv2 com hop limit 2) |
| `ecr.tf` | `hck-fiapx-{auth-service,video-service,processor,notification-service,web}`, scan on push, 20 imagens por repositório |
| `namespaces.tf` | `homolog`, `prod`, `plataforma` (add-ons) e `monitoramento` |
| `s3.tf` | por ambiente, `hck-fiapx-videos-<env>-<conta>`: bloqueio público, SSE-S3, CORS (a URL do gateway, lida de `/fiapx/<env>/web-url`; antes de o gateway existir, `web_origens`), `uploads/` 2 dias, `zips/` 7 dias, notificação `ObjectCreated` de `uploads/` |
| `mensageria.tf` | por ambiente, tópicos `hck-fiapx-uploads-<env>` e `hck-fiapx-eventos-<env>`, 4 filas com DLQ, assinaturas raw e `FilterPolicy` |
| `ssm.tf` | por ambiente, `/fiapx/<env>/{s3-bucket-videos,sns-eventos-arn,sqs-*-url}`, lidos pelos CDs dos serviços |
| `addons.tf` | metrics-server, ingress-nginx (NLB interno; confia no `X-Forwarded-For` vindo da VPC e devolve 404 em `/metrics` e `/mailpit`), kube-prometheus-stack, KEDA, cluster-autoscaler, SSM `/fiapx/ingress-nlb-listener-arn` e `/fiapx/grafana-admin-password` |
| `mailpit.tf` | Mailpit `hck-fiapx-mailpit` em `homolog` e `prod` (SMTP 1025, interface 8025) |
| `outputs.tf` | `vpc_id`, `vpc_cidr_block`, `public_subnet_ids` e `cluster_security_group_id`, lidos pelo `hck-fiapx-infra-db` no remote state |

O **API Gateway** fica em `gateway/`, um root module à parte (state `fiapx/gateway.tfstate`), descrito em [Gateway](#gateway).

Os nomes seguem o contrato em `contratos/` do `hck-fiapx-video-service`. Os pods (KEDA, cluster-autoscaler, serviços) usam a credencial da `LabRole` pelo IMDS do node: o Academy não deixa criar roles, então não há IRSA.

> **ingress-nginx:** o projeto foi aposentado em março de 2026 e não recebe mais correções. A última versão (chart 4.15.1) suporta até o Kubernetes 1.35, e é por isso que o cluster está na 1.35 (suporte padrão do EKS até março de 2027).

### Gateway

`gateway/` cria, por ambiente, a HTTP API `hck-fiapx-api-<env>`. A URL padrão dela (`https://<id>.execute-api.us-east-1.amazonaws.com`) é a URL pública do ambiente:

| Rota | Destino | Autenticação | Throttling |
|---|---|---|---|
| `ANY /api/auth/{proxy+}` | auth | pública | 50 rps / burst 100 |
| `POST /api/auth/login`, `POST /api/auth/cadastro` | auth | pública | 5 rps / burst 10 |
| `ANY /api/videos`, `ANY /api/videos/{proxy+}` | video | JWT authorizer | 50 rps / burst 100 |
| `POST /api/videos` | video | JWT authorizer | 20 rps / burst 40 |
| `GET /api/videos/docs`, `GET /api/videos/docs/{proxy+}` | video (Swagger UI, servida só em homolog) | pública | 50 rps / burst 100 |
| `$default` | web (páginas e `/bff/*`) | pública | 50 rps / burst 100 |

- Tudo passa por um VPC link até o NLB interno do ingress-nginx, com o caminho intacto (os serviços usam o prefixo `/api`).
- Homolog e prod dividem o mesmo ingress. Os Ingress de cada serviço têm host `<env>.fiapx.interno` (overlays de auth, video e web), e a API do ambiente manda esse `Host`.
- O authorizer confere `iss` = `<URL>/api/auth` e `aud` = `fiapx-api`, buscando as chaves no próprio auth pela mesma URL. Se ele não funcionar no Lab, `authorizer_jwt = false` volta ao fallback: o gateway só roteia e o video-service valida o token.
- O gateway grava `/fiapx/<env>/jwt-issuer` e `/fiapx/<env>/web-url`. O id da requisição vai em `x-gateway-request-id` (o `x-correlation-id` é dos serviços).
- Access log em `/aws/apigateway/hck-fiapx-api-<env>` (7 dias), sem IP nem cabeçalhos.

Pelo workflow `gateway.yml` (só com `AWS_HABILITADO`):

```bash
gh workflow run gateway.yml --ref develop -f ref=develop -f alvo=api       # só APIs e SSM
gh workflow run gateway.yml --ref develop -f ref=develop -f alvo=completo  # tudo + smoke
gh workflow run gateway.yml --ref main -f ref=main -f alvo=completo -f acao=destroy
```

Depois do apply, o workflow reaplica o CORS do bucket (root principal, `-target`) com a URL nova. No `alvo=completo`, ele roda `gateway/test/smoke.sh` nos ambientes do input `smoke` (padrão `homolog,prod`; deixe só os que têm serviços no ar).

O smoke cria um usuário `smoke+<timestamp>@fiapx.local` e o apaga no fim. Ele confere o JWKS e o issuer, 401 sem token e com token de outra chave, 200 com token, 413 acima de 10 MB, 404 em `/metrics` e `/mailpit`, a página `/videos` da web e o login do BFF. Para rodar à mão: `bash gateway/test/smoke.sh homolog`.

### Autoscaling pela fila (KEDA)

O processor escala pela fila `hck-fiapx-processamento-<env>`, de 0 (homolog) ou 1 (prod) até 10 pods, e o cluster-autoscaler sobe nodes até `eks_max_size` quando os pods não cabem. O scaler lê a fila com a credencial do operator do KEDA (`podIdentity.provider: aws` sem `roleArn`):

```yaml
apiVersion: keda.sh/v1alpha1
kind: TriggerAuthentication
metadata:
  name: hck-fiapx-processor-aws
spec:
  podIdentity:
    provider: aws
---
apiVersion: keda.sh/v1alpha1
kind: ScaledObject
metadata:
  name: hck-fiapx-processor
spec:
  scaleTargetRef:
    name: hck-fiapx-processor
  minReplicaCount: 0        # 1 em prod
  maxReplicaCount: 10
  cooldownPeriod: 120
  triggers:
    - type: aws-sqs-queue
      authenticationRef:
        name: hck-fiapx-processor-aws
      metadata:
        queueURL: <SSM /fiapx/<env>/sqs-processamento-url>
        queueLength: "1"
        awsRegion: us-east-1
```

Se o operator não conseguir ler a fila sem IRSA (`AccessDenied` ou `NoCredentialProviders` em `kubectl logs -n plataforma deploy/keda-operator`), o fallback é `identityOwner: operator` na trigger (descontinuado, mas ainda aceito na 2.x) ou HPA por CPU no processor.

### Acessos

**Grafana** (usuário `admin`, senha no SSM):

```bash
aws ssm get-parameter --name /fiapx/grafana-admin-password --with-decryption --query Parameter.Value --output text
kubectl port-forward svc/kube-prometheus-stack-grafana 3005:80 -n monitoramento
# http://localhost:3005
```

**Mailpit** (caixa de e-mail de teste de cada ambiente; sem persistência):

```bash
kubectl port-forward svc/hck-fiapx-mailpit 8025:8025 -n homolog
# http://localhost:8025
```

Os serviços enviam para `hck-fiapx-mailpit:1025` no próprio namespace.

### Custo aproximado

Preços on-demand em `us-east-1`, por hora, com o Lab ligado:

| Item | US$/h |
|---|---|
| control plane do EKS | 0,10 |
| 2 nodes `t3.large` | 0,17 |
| NLB interno do ingress | 0,02 |
| IPs públicos, discos, S3, SNS, SQS e SSM em uso de teste | ~0,02 |
| **Total com 2 nodes** | **~0,31** |

Cada node a mais que o cluster-autoscaler sobe custa cerca de US$ 0,09/h (até 5 nodes, ~US$ 0,56/h). Desligar o Lab para as instâncias dos nodes; o control plane do EKS continua cobrando enquanto o cluster existir.

## Como rodar localmente

> Primeira vez no projeto? O [guia de execução](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-infra-db/blob/main/docs/guia-de-execucao.md) mostra o passo a passo do zero: clonar os repositórios, rodar
> tudo localmente e subir numa conta do AWS Academy.

Este repositório não tem processo para subir na máquina: o que dá para rodar sem AWS são os testes do Terraform (providers falsos) e dos scripts, descritos em [Testes e cobertura](#testes-e-cobertura). O `test/verificar-upload.sh` também roda contra o MiniStack (`AWS_ENDPOINT_URL=http://localhost:4566`).

O sistema inteiro (os 4 serviços e a web, com MiniStack, Postgres, Redis e Mailpit no lugar da AWS) sobe com o script da web, com os repositórios clonados lado a lado:

```bash
cd ../hck-fiapx-web
npm run e2e:ambiente            # http://localhost:3000
npm run e2e:ambiente -- --parar
```

Para aplicar na AWS:

### Como aplicar

**Pelo CD** (`.github/workflows/cd.yml`): roda em push na `main` e por `workflow_dispatch`, só quando a variável da organização `AWS_HABILITADO` vale `true`. Antes, rode o `aws-refresh` (seção [Credenciais AWS](#credenciais-aws)).

```bash
gh workflow run cd.yml --ref develop -f ref=develop
```

O CD calcula o bucket de state pela conta, cria esse bucket se ele não existir, aplica primeiro o cluster e os nodes (`-target=aws_eks_node_group.main`, porque os providers kubernetes e helm precisam do cluster de pé) e depois o resto, e termina com `test/verificar-upload.sh homolog`.

**Localmente** (AWS CLI v2, Terraform >= 1.11, credencial do Lab no perfil `default`):

```bash
bash scripts/garantir-bucket-state.sh "$(bash scripts/backend.sh)"
terraform init -backend-config="$(bash scripts/backend.sh)"
terraform apply -target=aws_eks_node_group.main
terraform apply
aws eks update-kubeconfig --region us-east-1 --name hck-fiapx-eks
```

O state fica em `s3://hck-fiapx-tfstate-<conta>/fiapx/infra-k8s.tfstate`, com lock nativo do S3 (`use_lockfile`).

### Ordem de subida

1. `hck-fiapx-infra-k8s` (este repositório);
2. `hck-fiapx-infra-db` (RDS, Redis, DynamoDB), que usa a VPC daqui;
3. o gateway só com as APIs e os SSM (`alvo=api`): o auth precisa do `jwt-issuer`, que depende do id da API;
4. os serviços, cujos CDs leem os SSM `/fiapx/<env>/...`;
5. o gateway completo (`alvo=completo`), que liga as rotas ao ingress e termina com o smoke.

Numa conta nova, `hck-fiapx-infra-db/scripts/subir-tudo.sh` faz essa sequência.

### Como derrubar

Pelo CD, depois do destroy do gateway (`gateway.yml` com `acao=destroy`) e do `hck-fiapx-infra-db` (que vive nesta VPC):

```bash
gh workflow run cd.yml -R FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-infra-k8s --ref main -f ref=main -f acao=destroy
```

Ou tudo de uma vez, na ordem certa: `hck-fiapx-infra-db/scripts/derrubar-tudo.sh`. Localmente:

```bash
terraform destroy
```

Os buckets de vídeos (`force_destroy`) e os repositórios ECR (`force_delete`) são esvaziados pelo próprio destroy. Antes, remova os serviços do cluster (`kubectl delete namespace homolog prod`, ou o destroy deles), para que nada fique preso aos nodes. Se o destroy da VPC falhar por dependência, é o NLB do ingress ainda sendo apagado pelo EKS: espere um ou dois minutos e rode `terraform destroy` de novo. O bucket de state não é apagado.

## Testes e cobertura

| Comando | O que confere | Precisa de |
|---|---|---|
| `terraform init -backend=false && terraform test` | nomes dos recursos, filas, filtros, policies, SSM, add-ons e node group, com providers falsos | nada (sem AWS) |
| `cd gateway && terraform init -backend=false && terraform test` | APIs, VPC link, rotas, authorizer (e o fallback), throttling, access log e SSM do gateway | nada (sem AWS) |
| `bash scripts/test/*.test.sh` | `backend.sh`, guard do bucket de state, assinatura do POST pré-assinado, `aws-refresh`, values do Helm (`helm template`), manifestos de teste (`kubeconform`) e o smoke da borda contra uma borda falsa | `helm`, `kubeconform`, `node` e rede para os charts e schemas |
| `bash gateway/test/smoke.sh homolog` | a borda pela URL pública | gateway completo e serviços no ar |
| `bash test/verificar-upload.sh homolog` | upload por POST pré-assinado → filas, evento de exemplo → filas filtradas, CORS | ambiente aplicado |
| `bash test/verificar-keda.sh homolog` | mensagens na fila → réplicas → volta a 0 | cluster com KEDA |
| `MENSAGENS=15 CPU_POR_POD=1 REPLICAS_MINIMAS=3 NODES_MINIMOS=3 bash test/verificar-keda.sh homolog` | pods pendentes → cluster-autoscaler sobe nodes | cluster com KEDA e autoscaler |

`verificar-upload.sh` também roda contra o MiniStack (`AWS_ENDPOINT_URL=http://localhost:4566`). Os dois `verificar-*` usam as filas reais: rode-os logo depois do apply, antes de os serviços estarem consumindo.

No PR, o CI roda os jobs `terraform` e `gateway` (fmt, validate, test e, com `AWS_HABILITADO`, um plan best effort) e `scripts`.

Repositório só de Terraform e scripts shell: não passa pelo SonarQube.

## CI/CD

- **CI** (`.github/workflows/ci.yml`) em todo PR e push na `develop`: jobs `terraform` e `gateway` (`fmt`, `validate`, `terraform test` e, com `AWS_HABILITADO`, um `plan` best effort) e `scripts` (testes dos scripts e shellcheck).
- **CD** (`.github/workflows/cd.yml`, push na `main` ou `workflow_dispatch`, só com `AWS_HABILITADO`): aplica ou destrói o cluster, descrito em [Como aplicar](#como-aplicar). O gateway tem o próprio workflow, `gateway.yml` (inputs `ref`, `alvo` e `acao`).

## Configuração

Variáveis do Terraform (todas com padrão):

| Variável | Padrão | Para quê |
|---|---|---|
| `aws_region` | `us-east-1` | região |
| `environments` | `["homolog", "prod"]` | ambientes com bucket, mensageria, SSM e namespace próprios |
| `eks_instance_type` | `t3.large` | tipo dos nodes |
| `eks_min_size`, `eks_desired_size`, `eks_max_size` | `2`, `2`, `5` | tamanho do node group |
| `web_origens` | por ambiente | origens do CORS do bucket antes de o gateway existir |
| `authorizer_jwt` (em `gateway/`) | `true` | authorizer JWT do API Gateway nas rotas de `/api/videos` |

Nenhuma variável leva id de conta: a conta vem da credencial em tempo de execução.

### Credenciais AWS

O Learner Lab troca as credenciais a cada sessão. Os workflows de **todos** os repositórios da organização leem as mesmas três credenciais, que ficam como secrets **da organização**:

| Nome | Tipo | Conteúdo |
|---|---|---|
| `AWS_ACCESS_KEY_ID` | secret da org | chave de acesso da sessão do Lab |
| `AWS_SECRET_ACCESS_KEY` | secret da org | segredo da sessão |
| `AWS_SESSION_TOKEN` | secret da org | token da sessão |
| `AWS_ACCOUNT_ID` | variável da org | conta do Lab em uso |

O script `scripts/aws-refresh.ps1` (ou `scripts/aws-refresh.sh`) atualiza tudo de uma vez e funciona com o Lab de qualquer pessoa do grupo.

#### Pré-requisitos

- `gh` autenticado com o escopo `admin:org` (uma vez só):

  ```bash
  gh auth refresh -h github.com -s admin:org
  ```

- AWS CLI v2 e, se o cluster existir, `kubectl`.

#### Como rodar

1. Ligue o Lab (**Start Lab**) e abra **AWS Details → AWS CLI → Show**.
2. Copie o bloco inteiro, a partir de `[default]`.
3. Rode o script e cole o bloco:

   **PowerShell 7**

   ```powershell
   .\scripts\aws-refresh.ps1
   # cole o bloco, Enter, Ctrl+Z, Enter
   ```

   **bash** (Linux, macOS ou Git Bash)

   ```bash
   ./scripts/aws-refresh.sh
   # cole o bloco e termine com Ctrl+D
   ```

   Os dois também aceitam o bloco de um arquivo, `Get-Content bloco.txt -Raw | .\scripts\aws-refresh.ps1` ou `./scripts/aws-refresh.sh < bloco.txt`. Apague o arquivo depois.

#### O que o script faz, em ordem

1. Lê o bloco e extrai os três campos (aceita `\r\n` e o `Ctrl+Z` do Windows).
2. Confere o escopo `admin:org` do `gh`.
3. **Valida as credenciais com `aws sts get-caller-identity` antes de gravar qualquer coisa.** Se o STS recusar, nada é alterado.
4. Grava o perfil `default` e a região `us-east-1` em `~/.aws/credentials` e `~/.aws/config` (os outros perfis ficam intactos).
5. Grava os três secrets e a variável `AWS_ACCOUNT_ID` na organização.
6. Avisa se a conta mudou.
7. Se o cluster `hck-fiapx-eks` existir, atualiza o kubeconfig e conta os nodes `Ready`.
8. Confere em `gh secret list --org` que os três secrets foram atualizados agora.

Nenhum valor de credencial aparece na saída.

#### Códigos de saída

| Código | Significado |
|---|---|
| 0 | tudo gravado e conferido |
| 2 | faltou um campo no bloco (`campo ausente: <nome>`) |
| 3 | o `gh` não tem o escopo `admin:org` |
| 4 | o STS recusou as credenciais (Lab desligado ou bloco velho); nada foi gravado |
| 5 | algum secret não aparece atualizado na conferência final |
| 6 | falha ao gravar em `~/.aws`, num secret, na variável ou no kubeconfig |

#### Quando aparece `CONTA MUDOU`

```text
CONTA MUDOU: 111111111111 -> 222222222222. O ambiente nesta conta pode não existir: rode hck-fiapx-infra-db/scripts/subir-tudo.sh
```

A variável `AWS_ACCOUNT_ID` apontava para outra conta (ou não existia), ou seja, os pipelines vão passar a rodar contra outro Lab. Cada Lab tem a própria infraestrutura. Se esta conta ainda não tem o ambiente, suba-o com `hck-fiapx-infra-db/scripts/subir-tudo.sh` antes de disparar os deploys.

#### Nenhum node `Ready`

Se o Lab foi desligado com o cluster de pé, os nodes voltam sem entrar no cluster e o script mostra `nodes Ready: 0`. Reinicie as instâncias do node group:

```bash
aws ec2 reboot-instances --region us-east-1 --instance-ids $(aws ec2 describe-instances --region us-east-1 \
  --filters Name=tag:eks:cluster-name,Values=hck-fiapx-eks Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].InstanceId' --output text)
```

Depois de alguns minutos, `kubectl get nodes` deve listar os nodes como `Ready`.

#### Testes do script

```bash
bash scripts/test/aws-refresh.test.sh
```

Roda sem rede: `aws`, `gh` e `kubectl` são substituídos por executáveis falsos e o `HOME` aponta para um diretório temporário.

## Links

- [Arquitetura deste repositório](docs/arquitetura.md)
- [Visão geral da arquitetura do FIAP X](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-video-service/blob/main/docs/arquitetura/visao-geral.md)
- [hck-fiapx-infra-db](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK/hck-fiapx-infra-db) (sobe depois deste)
- Organização: [FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK](https://github.com/FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK)
