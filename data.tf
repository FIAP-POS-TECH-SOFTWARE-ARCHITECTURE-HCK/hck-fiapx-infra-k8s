data "aws_caller_identity" "current" {}

# Role pré-existente do AWS Academy: o Lab não deixa criar roles.
data "aws_iam_role" "lab_role" {
  name = "LabRole"
}

data "aws_availability_zones" "available" {
  state = "available"
}
