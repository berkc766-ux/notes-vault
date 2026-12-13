# ---------------------------------------------------------------------------
# Lambda execution role (least privilege)
# ---------------------------------------------------------------------------
resource "aws_iam_role" "lambda" {
  name = "${var.project}-process-upload"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "lambda" {
  name = "process-upload"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.process_upload.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${aws_s3_bucket.uploads.arn}/uploads/*"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:UpdateItem"]
        Resource = aws_dynamodb_table.notes.arn
      }
    ]
  })
}

# ---------------------------------------------------------------------------
# Identity used by the Azure-hosted API to reach S3 and DynamoDB.
# Its access key is stored in Azure Key Vault by the Azure stack, never in code.
# ---------------------------------------------------------------------------
resource "aws_iam_user" "azure_api" {
  name = "${var.project}-azure-api"
}

resource "aws_iam_user_policy" "azure_api" {
  name = "notes-api"
  user = aws_iam_user.azure_api.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.uploads.arn}/uploads/*"
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem", "dynamodb:GetItem", "dynamodb:Query", "dynamodb:DeleteItem"]
        Resource = aws_dynamodb_table.notes.arn
      }
    ]
  })
}

resource "aws_iam_access_key" "azure_api" {
  user = aws_iam_user.azure_api.name
}

# ---------------------------------------------------------------------------
# GitHub Actions -> AWS through OIDC (no stored AWS keys in GitHub)
# ---------------------------------------------------------------------------
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "github_actions" {
  name = "${var.project}-github-actions"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        }
        StringLike = {
          "token.actions.githubusercontent.com:sub" = ["repo:${var.github_repo}:*", "repo:${var.github_repo_subject}:*"]
        }
      }
    }]
  })
}

# Terraform in CI manages IAM, S3, DynamoDB and Lambda, so it needs broad rights.
# The account's own service control policy still limits it to free-tier services and one region.
resource "aws_iam_role_policy_attachment" "github_actions_admin" {
  role       = aws_iam_role.github_actions.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
