# Um repositório por serviço e um para a web (imagens com tag "<ambiente>-<sha>").
locals {
  repositorios_ecr = ["auth-service", "video-service", "processor", "notification-service", "web"]
}

resource "aws_ecr_repository" "servicos" {
  for_each = toset(local.repositorios_ecr)

  name                 = "hck-fiapx-${each.key}"
  image_tag_mutability = "MUTABLE"
  # O Lab é descartável: o destroy não pode travar por imagem dentro do repositório.
  force_delete = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

resource "aws_ecr_lifecycle_policy" "servicos" {
  for_each = aws_ecr_repository.servicos

  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Mantém as 20 imagens mais recentes"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 20
      }
      action = { type = "expire" }
    }]
  })
}
