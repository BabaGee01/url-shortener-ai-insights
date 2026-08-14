# --- create-short-url: one POST route, one function, one DynamoDB write ---

resource "aws_iam_role" "create_short_url" {
  name = "${var.project_name}-create-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "create_short_url" {
  name = "${var.project_name}-create-policy"
  role = aws_iam_role.create_short_url.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem", "dynamodb:GetItem"]
        Resource = aws_dynamodb_table.links.arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"
      }
    ]
  })
}

resource "aws_lambda_function" "create_short_url" {
  function_name    = "${var.project_name}-create"
  role             = aws_iam_role.create_short_url.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  timeout          = 5
  memory_size      = 128
  filename         = data.archive_file.create_short_url.output_path
  source_code_hash = data.archive_file.create_short_url.output_base64sha256

  environment {
    variables = {
      TABLE_NAME        = aws_dynamodb_table.links.name
      SHORT_CODE_LENGTH = var.short_code_length
      # The short URL redirects through API Gateway (GET /{short_code} ->
      # redirect Lambda), which is a different domain from the CloudFront
      # front-end page (see frontend.tf). Point a Route 53 custom domain at
      # this API stage later if you want one clean domain for both.
      PUBLIC_BASE_URL = aws_apigatewayv2_stage.default.invoke_url
    }
  }

  tags = { Project = var.project_name }
}

resource "aws_cloudwatch_log_group" "create_short_url" {
  name              = "/aws/lambda/${aws_lambda_function.create_short_url.function_name}"
  retention_in_days = var.log_retention_days
}

resource "aws_apigatewayv2_api" "http_api" {
  name          = "${var.project_name}-api"
  protocol_type = "HTTP"

  cors_configuration {
    allow_origins = ["*"] # portfolio project — tighten to your CloudFront domain if you productionise this
    allow_methods = ["POST", "GET", "OPTIONS"]
    allow_headers = ["content-type"]
  }
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http_api.id
  name        = "$default"
  auto_deploy = true
}

resource "aws_apigatewayv2_integration" "create" {
  api_id                 = aws_apigatewayv2_api.http_api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.create_short_url.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "create" {
  api_id    = aws_apigatewayv2_api.http_api.id
  route_key = "POST /links"
  target    = "integrations/${aws_apigatewayv2_integration.create.id}"
}

resource "aws_lambda_permission" "apigw_create" {
  statement_id  = "AllowAPIGatewayInvokeCreate"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.create_short_url.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http_api.execution_arn}/*/*"
}
