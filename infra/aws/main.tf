data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
}

# ---------------------------------------------------------------------------
# Object storage: private bucket for uploaded notes
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "uploads" {
  bucket        = "${var.project}-uploads-${local.account_id}"
  force_destroy = true # lets `terraform destroy` remove it even when it holds files
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket                  = aws_s3_bucket.uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_cors_configuration" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  cors_rule {
    allowed_methods = ["PUT", "GET"]
    allowed_origins = var.allowed_origins
    allowed_headers = ["*"]
    expose_headers  = ["ETag"]
    max_age_seconds = 3000
  }
}

# ---------------------------------------------------------------------------
# Database: one item per note (userId + noteId)
# ---------------------------------------------------------------------------
resource "aws_dynamodb_table" "notes" {
  name         = "${var.project}-notes"
  billing_mode = "PAY_PER_REQUEST" # scales to zero, free tier friendly
  hash_key     = "userId"
  range_key    = "noteId"

  attribute {
    name = "userId"
    type = "S"
  }

  attribute {
    name = "noteId"
    type = "S"
  }
}

# ---------------------------------------------------------------------------
# Event-driven function: runs when a file lands in uploads/
# ---------------------------------------------------------------------------
data "archive_file" "process_upload" {
  type        = "zip"
  source_file = "${path.module}/../../lambda/process_upload.py"
  output_path = "${path.module}/build/process_upload.zip"
}

resource "aws_cloudwatch_log_group" "process_upload" {
  name              = "/aws/lambda/${var.project}-process-upload"
  retention_in_days = 7
}

resource "aws_lambda_function" "process_upload" {
  function_name    = "${var.project}-process-upload"
  role             = aws_iam_role.lambda.arn
  runtime          = "python3.13"
  handler          = "process_upload.handler"
  filename         = data.archive_file.process_upload.output_path
  source_code_hash = data.archive_file.process_upload.output_base64sha256
  timeout          = 10
  memory_size      = 128

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.notes.name
    }
  }

  depends_on = [aws_cloudwatch_log_group.process_upload]
}

resource "aws_lambda_permission" "allow_s3" {
  statement_id  = "AllowS3Invoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.process_upload.function_name
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.uploads.arn
}

resource "aws_s3_bucket_notification" "uploads" {
  bucket = aws_s3_bucket.uploads.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.process_upload.arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "uploads/"
  }

  depends_on = [aws_lambda_permission.allow_s3]
}
