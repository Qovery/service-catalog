data "aws_caller_identity" "current" {}
data "aws_s3_bucket" "assets" {
  bucket = var.bucket_name

  lifecycle {
    postcondition {
      condition     = self.region == var.region
      error_message = "The bucket and preview endpoint must be in the same region."
    }
  }
}

locals {
  name = "qovery-static-${var.name}"
}

resource "aws_iam_role" "reader" {
  name = local.name
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_cloudwatch_log_group" "origin" {
  name              = "/aws/lambda/${local.name}"
  retention_in_days = 7
}

resource "aws_iam_role_policy" "reader" {
  name = "read-preview-assets"
  role = aws_iam_role.reader.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "s3:GetObject", Resource = "${data.aws_s3_bucket.assets.arn}/${var.release_prefix}/*" },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.origin.arn}:*" }
    ]
  })
}

data "archive_file" "origin" {
  type        = "zip"
  source_file = "${path.module}/origin.py"
  output_path = "${path.module}/origin.zip"
}

resource "aws_lambda_function" "origin" {
  function_name    = local.name
  role             = aws_iam_role.reader.arn
  handler          = "origin.handle"
  runtime          = "python3.13"
  filename         = data.archive_file.origin.output_path
  source_code_hash = data.archive_file.origin.output_base64sha256
  timeout          = 10
  memory_size      = 256
  environment {
    variables = {
      BUCKET = data.aws_s3_bucket.assets.id
      OWNER  = data.aws_caller_identity.current.account_id
      PREFIX = var.release_prefix
    }
  }
  depends_on = [aws_iam_role_policy.reader]
}

resource "aws_apigatewayv2_api" "preview" {
  name          = local.name
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "preview" {
  api_id                 = aws_apigatewayv2_api.preview.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.origin.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "preview" {
  api_id    = aws_apigatewayv2_api.preview.id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.preview.id}"
}

resource "aws_apigatewayv2_stage" "preview" {
  api_id      = aws_apigatewayv2_api.preview.id
  name        = "$default"
  auto_deploy = true
  default_route_settings {
    throttling_burst_limit = 100
    throttling_rate_limit  = 50
  }
}

resource "aws_lambda_permission" "preview" {
  statement_id  = "AllowPreviewGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.origin.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.preview.execution_arn}/*/*"
}
