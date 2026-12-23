#Requires -Version 7
<#
.SYNOPSIS
  Troca as credenciais AWS do Learner Lab em um passo só.

.DESCRIPTION
  Lê o bloco [default] do AWS Details, valida com o STS e só então grava
  ~/.aws/credentials, os secrets da organização (AWS_ACCESS_KEY_ID,
  AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN) e a variável da organização
  AWS_ACCOUNT_ID. Funciona com o Lab de qualquer pessoa do grupo.

  Mesma ordem, mensagens e códigos de saída do aws-refresh.sh:
  0 ok | 2 campo ausente | 3 gh sem escopo admin:org |
  4 credencial inválida | 5 secrets não conferem no fim | 6 falha ao gravar

.EXAMPLE
  .\scripts\aws-refresh.ps1
  # cola o bloco, Enter, Ctrl+Z, Enter

.EXAMPLE
  Get-Content bloco.txt -Raw | .\scripts\aws-refresh.ps1

.EXAMPLE
  $env:HCK_ORG = 'minha-org'; .\scripts\aws-refresh.ps1   # outra organização do GitHub
#>
# Sem [CmdletBinding()]/param(): assim o script aceita o bloco pelo pipeline ($input).

$ErrorActionPreference = 'Stop'
$env:MSYS_NO_PATHCONV = '1'

$Org = if ($env:HCK_ORG) { $env:HCK_ORG } else { 'FIAP-POS-TECH-SOFTWARE-ARCHITECTURE-HCK' }
$Regiao = 'us-east-1'
$Cluster = 'hck-fiapx-eks'
$Secrets = @('AWS_ACCESS_KEY_ID', 'AWS_SECRET_ACCESS_KEY', 'AWS_SESSION_TOKEN')

function Write-Info([string]$Texto) { Write-Host $Texto }
function Stop-ComErro([string]$Texto, [int]$Codigo) {
  [Console]::Error.WriteLine("ERRO: $Texto")
  exit $Codigo
}

function Get-CampoAws([string]$Nome, [string]$Texto) {
  foreach ($linha in $Texto -split "`n") {
    if ($linha -match "^\s*$([regex]::Escape($Nome))\s*=\s*(.*?)\s*$") { return $Matches[1] }
  }
  return ''
}

# 1-2. Bloco (pipeline ou teclado até EOF)
if ($MyInvocation.ExpectingInput) {
  $bloco = ($input | Out-String)
} else {
  if (-not [Console]::IsInputRedirected) {
    Write-Info 'Cole o bloco [default] do AWS Details e termine com Enter, Ctrl+Z, Enter:'
  }
  $bloco = [Console]::In.ReadToEnd()
}
$bloco = $bloco -replace "`r", '' -replace [char]0x1A, ''

$ak = Get-CampoAws 'aws_access_key_id' $bloco
$sk = Get-CampoAws 'aws_secret_access_key' $bloco
$st = Get-CampoAws 'aws_session_token' $bloco
if (-not $ak) { [Console]::Error.WriteLine('campo ausente: aws_access_key_id'); exit 2 }
if (-not $sk) { [Console]::Error.WriteLine('campo ausente: aws_secret_access_key'); exit 2 }
if (-not $st) { [Console]::Error.WriteLine('campo ausente: aws_session_token'); exit 2 }

# 3. Escopo do gh
$status = (gh auth status 2>&1 | Out-String)
if ($status -notmatch 'admin:org') {
  Stop-ComErro 'o token do gh não tem o escopo admin:org. Rode: gh auth refresh -h github.com -s admin:org' 3
}

# 4. Validar antes de gravar qualquer coisa
$antes = @{
  AWS_ACCESS_KEY_ID     = $env:AWS_ACCESS_KEY_ID
  AWS_SECRET_ACCESS_KEY = $env:AWS_SECRET_ACCESS_KEY
  AWS_SESSION_TOKEN     = $env:AWS_SESSION_TOKEN
}
try {
  $env:AWS_ACCESS_KEY_ID = $ak
  $env:AWS_SECRET_ACCESS_KEY = $sk
  $env:AWS_SESSION_TOKEN = $st
  $conta = (aws sts get-caller-identity --query Account --output text --region $Regiao 2>$null)
  $codigoSts = $LASTEXITCODE
} finally {
  foreach ($k in $antes.Keys) { [Environment]::SetEnvironmentVariable($k, $antes[$k]) }
}
$conta = "$conta".Trim()
if ($codigoSts -ne 0 -or -not $conta) {
  Stop-ComErro 'credenciais recusadas pelo STS. Confira se o Lab está ligado e copie o bloco de novo. Nada foi gravado.' 4
}
Write-Info "Credenciais válidas para a conta $conta."

# 5. Conta registrada hoje na organização
$contaAnterior = (gh variable get AWS_ACCOUNT_ID --org $Org 2>$null)
if ($LASTEXITCODE -ne 0) { $contaAnterior = '' }
$contaAnterior = "$contaAnterior".Trim()

# 6. ~/.aws/credentials e região (aws configure set preserva os outros perfis)
$pares = [ordered]@{
  aws_access_key_id     = $ak
  aws_secret_access_key = $sk
  aws_session_token     = $st
  region                = $Regiao
}
foreach ($chave in $pares.Keys) {
  aws configure set $chave $pares[$chave] --profile default
  if ($LASTEXITCODE -ne 0) { Stop-ComErro 'falha ao gravar ~/.aws/credentials' 6 }
}
Write-Info "~/.aws/credentials atualizado (perfil default, região $Regiao)."

# 7. Secrets da organização
$valores = @{ AWS_ACCESS_KEY_ID = $ak; AWS_SECRET_ACCESS_KEY = $sk; AWS_SESSION_TOKEN = $st }
foreach ($nome in $Secrets) {
  gh secret set $nome --org $Org --visibility all --body $valores[$nome] | Out-Null
  if ($LASTEXITCODE -ne 0) { Stop-ComErro "falha ao gravar o secret $nome na organização" 6 }
  Write-Info "secret $nome gravado na organização."
}

# 8. Variável da organização com a conta
gh variable set AWS_ACCOUNT_ID --org $Org --visibility all --body $conta | Out-Null
if ($LASTEXITCODE -ne 0) { Stop-ComErro 'falha ao gravar a variável AWS_ACCOUNT_ID na organização' 6 }
Write-Info "variável AWS_ACCOUNT_ID = $conta."

# 9. Troca de conta
if ($contaAnterior -ne $conta) {
  $de = if ($contaAnterior) { $contaAnterior } else { 'nenhuma' }
  Write-Info "CONTA MUDOU: $de -> $conta. O ambiente nesta conta pode não existir: rode hck-fiapx-infra-db/scripts/subir-tudo.sh"
}

# 10. Kubeconfig, se o cluster existir
aws eks describe-cluster --name $Cluster --region $Regiao --query cluster.status --output text 2>$null | Out-Null
if ($LASTEXITCODE -eq 0) {
  aws eks update-kubeconfig --name $Cluster --region $Regiao | Out-Null
  if ($LASTEXITCODE -ne 0) { Stop-ComErro 'falha ao atualizar o kubeconfig' 6 }
  Write-Info "kubeconfig atualizado para $Cluster."
  $nodes = @(kubectl get nodes --no-headers 2>$null)
  $prontos = @($nodes | Where-Object { ($_ -split '\s+')[1] -eq 'Ready' }).Count
  Write-Info "nodes Ready: $prontos"
  if ($prontos -eq 0) {
    Write-Info 'Nenhum node Ready. Se o Lab foi desligado com o cluster de pé, os nodes voltam fora do cluster. Reinicie-os:'
    Write-Info "  aws ec2 reboot-instances --region $Regiao --instance-ids (aws ec2 describe-instances --region $Regiao --filters Name=tag:eks:cluster-name,Values=$Cluster Name=instance-state-name,Values=running --query 'Reservations[].Instances[].InstanceId' --output text).Split()"
  }
} else {
  Write-Info "cluster $Cluster não existe nesta conta; kubeconfig não alterado."
}

# 11. Conferência final: os 3 secrets atualizados nos últimos 2 minutos
$filtro = '.[] | select((.updatedAt | sub("[.][0-9]+"; "") | fromdateiso8601) > (now - 120)) | .name'
$atualizados = @(gh secret list --org $Org --json name,updatedAt --jq $filtro 2>$null)
foreach ($nome in $Secrets) {
  if ($atualizados -notcontains $nome) {
    Stop-ComErro "o secret $nome não aparece atualizado em gh secret list --org $Org" 5
  }
}
Write-Info 'Conferido: os 3 secrets da organização foram atualizados agora.'
exit 0
