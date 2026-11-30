# hck-fiapx-infra-k8s

VPC, EKS, ECR, S3, SNS/SQS, API Gateway e add-ons do cluster do FIAP X (Terraform).

## Credenciais AWS

O Learner Lab troca as credenciais a cada sessão. Os workflows de **todos** os repositórios da organização leem as mesmas três credenciais, que ficam como secrets **da organização**:

| Nome | Tipo | Conteúdo |
|---|---|---|
| `AWS_ACCESS_KEY_ID` | secret da org | chave de acesso da sessão do Lab |
| `AWS_SECRET_ACCESS_KEY` | secret da org | segredo da sessão |
| `AWS_SESSION_TOKEN` | secret da org | token da sessão |
| `AWS_ACCOUNT_ID` | variável da org | conta do Lab em uso |

O script `scripts/aws-refresh.ps1` (ou `scripts/aws-refresh.sh`) atualiza tudo de uma vez e funciona com o Lab de qualquer pessoa do grupo.

### Pré-requisitos

- `gh` autenticado com o escopo `admin:org` (uma vez só):

  ```bash
  gh auth refresh -h github.com -s admin:org
  ```

- AWS CLI v2 e, se o cluster existir, `kubectl`.

### Como rodar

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

### O que o script faz, em ordem

1. Lê o bloco e extrai os três campos (aceita `\r\n` e o `Ctrl+Z` do Windows).
2. Confere o escopo `admin:org` do `gh`.
3. **Valida as credenciais com `aws sts get-caller-identity` antes de gravar qualquer coisa.** Se o STS recusar, nada é alterado.
4. Grava o perfil `default` e a região `us-east-1` em `~/.aws/credentials` e `~/.aws/config` (os outros perfis ficam intactos).
5. Grava os três secrets e a variável `AWS_ACCOUNT_ID` na organização.
6. Avisa se a conta mudou.
7. Se o cluster `hck-fiapx-eks` existir, atualiza o kubeconfig e conta os nodes `Ready`.
8. Confere em `gh secret list --org` que os três secrets foram atualizados agora.

Nenhum valor de credencial aparece na saída.

### Códigos de saída

| Código | Significado |
|---|---|
| 0 | tudo gravado e conferido |
| 2 | faltou um campo no bloco (`campo ausente: <nome>`) |
| 3 | o `gh` não tem o escopo `admin:org` |
| 4 | o STS recusou as credenciais (Lab desligado ou bloco velho); nada foi gravado |
| 5 | algum secret não aparece atualizado na conferência final |
| 6 | falha ao gravar em `~/.aws`, num secret, na variável ou no kubeconfig |

### Quando aparece `CONTA MUDOU`

```text
CONTA MUDOU: 111111111111 -> 222222222222. O ambiente nesta conta pode não existir: rode hck-fiapx-infra-db/scripts/subir-tudo.sh
```

A variável `AWS_ACCOUNT_ID` apontava para outra conta (ou não existia), ou seja, os pipelines vão passar a rodar contra outro Lab. Cada Lab tem a própria infraestrutura. Se esta conta ainda não tem o ambiente, suba-o com `hck-fiapx-infra-db/scripts/subir-tudo.sh` antes de disparar os deploys.

### Nenhum node `Ready`

Se o Lab foi desligado com o cluster de pé, os nodes voltam sem entrar no cluster e o script mostra `nodes Ready: 0`. Reinicie as instâncias do node group:

```bash
aws ec2 reboot-instances --region us-east-1 --instance-ids $(aws ec2 describe-instances --region us-east-1 \
  --filters Name=tag:eks:cluster-name,Values=hck-fiapx-eks Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].InstanceId' --output text)
```

Depois de alguns minutos, `kubectl get nodes` deve listar os nodes como `Ready`.

### Testes do script

```bash
bash scripts/test/aws-refresh.test.sh
```

Roda sem rede: `aws`, `gh` e `kubectl` são substituídos por executáveis falsos e o `HOME` aponta para um diretório temporário.
