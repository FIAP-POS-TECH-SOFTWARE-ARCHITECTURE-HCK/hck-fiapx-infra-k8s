# Bucket de vídeos por ambiente (layout em contratos/: uploads/ e zips/).
# O navegador sobe direto por POST pré-assinado; o S3 avisa o tópico uploads.
resource "aws_s3_bucket" "videos" {
  for_each = toset(var.environments)

  bucket = "hck-fiapx-videos-${each.key}-${local.conta}"
  # Lab descartável: o destroy esvazia o bucket em vez de travar.
  force_destroy = true
  tags          = { Ambiente = each.key }
}

resource "aws_s3_bucket_public_access_block" "videos" {
  for_each = aws_s3_bucket.videos

  bucket                  = each.value.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "videos" {
  for_each = aws_s3_bucket.videos

  bucket = each.value.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_cors_configuration" "videos" {
  for_each = aws_s3_bucket.videos

  bucket = each.value.id
  cors_rule {
    allowed_methods = ["POST", "GET"]
    allowed_origins = var.web_origens[each.key]
    allowed_headers = ["*"]
    expose_headers  = ["ETag"]
    max_age_seconds = 3000
  }
}

# O processor apaga o original depois de processar; o lifecycle cobre o que sobrar.
# Zips ficam 7 dias (minimização de dados).
resource "aws_s3_bucket_lifecycle_configuration" "videos" {
  for_each = aws_s3_bucket.videos

  bucket = each.value.id

  rule {
    id     = "uploads-2-dias"
    status = "Enabled"
    filter {
      prefix = "uploads/"
    }
    expiration {
      days = 2
    }
  }

  rule {
    id     = "zips-7-dias"
    status = "Enabled"
    filter {
      prefix = "zips/"
    }
    expiration {
      days = 7
    }
  }
}

# Destino único (tópico), porque duas filas precisam do evento.
# A AWS testa a permissão ao gravar a notificação: sem a policy do tópico, falha.
resource "aws_s3_bucket_notification" "videos" {
  for_each = aws_s3_bucket.videos

  bucket = each.value.id
  topic {
    id            = "uploads"
    topic_arn     = aws_sns_topic.uploads[each.key].arn
    events        = ["s3:ObjectCreated:*"]
    filter_prefix = "uploads/"
  }

  depends_on = [aws_sns_topic_policy.uploads]
}
