# Topologia por ambiente (contratos/README, seção de mensageria):
# - hck-fiapx-uploads-<env>: recebe o ObjectCreated do bucket e entrega às filas
#   processamento (processor) e upload-eventos (video-service);
# - hck-fiapx-eventos-<env>: eventos de domínio, entregues às filas video-eventos
#   e notificacao com FilterPolicy pelos atributos tipo/origem.
# Toda fila tem DLQ <nome>-dlq (14 dias) e assinatura com RawMessageDelivery.
locals {
  filas_contrato = {
    processamento = {
      topico          = "uploads"
      visibilidade    = 300
      espera_longa    = 20
      max_recebimento = 3
      filtro          = null
    }
    upload-eventos = {
      topico          = "uploads"
      visibilidade    = 60
      espera_longa    = 0
      max_recebimento = 5
      filtro          = null
    }
    video-eventos = {
      topico          = "eventos"
      visibilidade    = 60
      espera_longa    = 0
      max_recebimento = 5
      filtro = {
        tipo   = ["ProcessamentoIniciado", "VideoProcessado", "VideoFalhou", "UsuarioExcluido"]
        origem = ["processor", "auth"]
      }
    }
    notificacao = {
      topico          = "eventos"
      visibilidade    = 60
      espera_longa    = 0
      max_recebimento = 3
      filtro = {
        tipo = ["VideoFalhou", "VideoProcessado"]
      }
    }
  }

  # Chave "<ambiente>-<fila>", ex.: "homolog-processamento"
  filas = merge([
    for env in var.environments : {
      for fila, config in local.filas_contrato : "${env}-${fila}" => merge(config, { ambiente = env, fila = fila })
    }
  ]...)

  topicos = {
    uploads = aws_sns_topic.uploads
    eventos = aws_sns_topic.eventos
  }
}

resource "aws_sns_topic" "uploads" {
  for_each = toset(var.environments)

  name = "hck-fiapx-uploads-${each.key}"
  tags = { Ambiente = each.key }
}

resource "aws_sns_topic" "eventos" {
  for_each = toset(var.environments)

  name = "hck-fiapx-eventos-${each.key}"
  tags = { Ambiente = each.key }
}

# Só o S3 do bucket deste ambiente, nesta conta, publica no tópico uploads.
resource "aws_sns_topic_policy" "uploads" {
  for_each = aws_sns_topic.uploads

  arn = each.value.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PermiteNotificacaoDoBucket"
      Effect    = "Allow"
      Principal = { Service = "s3.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = each.value.arn
      Condition = {
        ArnLike      = { "aws:SourceArn" = aws_s3_bucket.videos[each.key].arn }
        StringEquals = { "aws:SourceAccount" = local.conta }
      }
    }]
  })
}

resource "aws_sqs_queue" "dlq" {
  for_each = local.filas

  name                      = "hck-fiapx-${each.value.fila}-${each.value.ambiente}-dlq"
  message_retention_seconds = 1209600 # 14 dias: tempo para analisar e reprocessar
  tags                      = { Ambiente = each.value.ambiente }
}

resource "aws_sqs_queue" "fila" {
  for_each = local.filas

  name                       = "hck-fiapx-${each.value.fila}-${each.value.ambiente}"
  visibility_timeout_seconds = each.value.visibilidade
  message_retention_seconds  = 345600 # 4 dias
  receive_wait_time_seconds  = each.value.espera_longa
  tags                       = { Ambiente = each.value.ambiente }

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq[each.key].arn
    maxReceiveCount     = each.value.max_recebimento
  })
}

# Recurso separado (e não atributo da DLQ) para evitar ciclo:
# a fila referencia a DLQ no redrive e a DLQ referencia a fila aqui.
resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  for_each = local.filas

  queue_url = aws_sqs_queue.dlq[each.key].id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.fila[each.key].arn]
  })
}

# Cada fila aceita mensagens só do tópico que ela assina.
resource "aws_sqs_queue_policy" "fila" {
  for_each = local.filas

  queue_url = aws_sqs_queue.fila[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PermiteTopico"
      Effect    = "Allow"
      Principal = { Service = "sns.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.fila[each.key].arn
      Condition = {
        ArnEquals = { "aws:SourceArn" = local.topicos[each.value.topico][each.value.ambiente].arn }
      }
    }]
  })
}

# Entrega raw: o corpo na fila é o JSON publicado (ou o evento do S3), sem o
# invólucro do SNS, e os atributos tipo/origem chegam como atributos SQS.
resource "aws_sns_topic_subscription" "fila" {
  for_each = local.filas

  topic_arn            = local.topicos[each.value.topico][each.value.ambiente].arn
  protocol             = "sqs"
  endpoint             = aws_sqs_queue.fila[each.key].arn
  raw_message_delivery = true
  filter_policy_scope  = each.value.filtro == null ? null : "MessageAttributes"
  filter_policy        = each.value.filtro == null ? null : jsonencode(each.value.filtro)

  depends_on = [aws_sqs_queue_policy.fila]
}
