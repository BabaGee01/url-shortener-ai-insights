# --- redirect: the hot path. Read DynamoDB, bump the counter, drop a click
# event onto Firehose, return a 302. Kept separate from the analytics write
# so a slow S3/Firehose moment never adds latency to someone's redirect. ---

resource "aws_iam_role" "redirect" {
  name = "${var.project_name}-redirect-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "redirect" {
  name = "${var.project_name}-redirect-policy"
  role = aws_iam_role.redirect.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
        Resource = aws_dynamodb_table.links.arn
      },
      {
        Effect   = "Allow"
        Action   = ["firehose:PutRecord"]
        Resource = aws_kinesis_firehose_delivery_stream.clicks.arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"
      }
    ]
  })
}

resource "aws_lambda_function" "redirect" {
  function_name    = "${var.project_name}-redirect"
  role             = aws_iam_role.redirect.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  timeout          = 3
  memory_size      = 128
  filename         = data.archive_file.redirect.output_path
  source_code_hash = data.archive_file.redirect.output_base64sha256

  environment {
    variables = {
      TABLE_NAME           = aws_dynamodb_table.links.name
      FIREHOSE_STREAM_NAME = aws_kinesis_firehose_delivery_stream.clicks.name
    }
  }

  tags = { Project = var.project_name }
}

resource "aws_cloudwatch_log_group" "redirect" {
  name              = "/aws/lambda/${aws_lambda_function.redirect.function_name}"
  retention_in_days = var.log_retention_days
}

resource "aws_apigatewayv2_integration" "redirect" {
  api_id                 = aws_apigatewayv2_api.http_api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.redirect.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "redirect" {
  api_id    = aws_apigatewayv2_api.http_api.id
  route_key = "GET /{short_code}"
  target    = "integrations/${aws_apigatewayv2_integration.redirect.id}"
}

resource "aws_lambda_permission" "apigw_redirect" {
  statement_id  = "AllowAPIGatewayInvokeRedirect"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.redirect.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http_api.execution_arn}/*/*"
}
