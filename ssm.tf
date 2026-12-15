# Configuração que os CDs dos serviços leem (contratos/: tabela de configuração).
# Nenhum outro repositório lê o state deste: só estes parâmetros.
locals {
  ssm_plataforma = merge([
    for env in var.environments : {
      "${env}/s3-bucket-videos"          = aws_s3_bucket.videos[env].bucket
      "${env}/sns-eventos-arn"           = aws_sns_topic.eventos[env].arn
      "${env}/sqs-processamento-url"     = aws_sqs_queue.fila["${env}-processamento"].url
      "${env}/sqs-processamento-dlq-url" = aws_sqs_queue.dlq["${env}-processamento"].url
      "${env}/sqs-upload-eventos-url"    = aws_sqs_queue.fila["${env}-upload-eventos"].url
      "${env}/sqs-video-eventos-url"     = aws_sqs_queue.fila["${env}-video-eventos"].url
      "${env}/sqs-notificacao-url"       = aws_sqs_queue.fila["${env}-notificacao"].url
    }
  ]...)
}

resource "aws_ssm_parameter" "plataforma" {
  for_each = local.ssm_plataforma

  name  = "/fiapx/${each.key}"
  type  = "String"
  value = each.value
  tags  = { Ambiente = split("/", each.key)[0] }
}
