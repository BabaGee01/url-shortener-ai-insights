# --- the AI leg: a weekly cron reads the week's click files from S3,
# aggregates them in code (the model never sees raw events — it only
# narrates totals your code already computed), asks Bedrock for a short
# summary, and emails it out via SNS. ---

resource "aws_sns_topic" "weekly_summary" {
  name = "${var.project_name}-weekly-summary"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.weekly_summary.arn
  protocol  = "email"
  endpoint  = var.alert_email
  # AWS emails var.alert_email a confirmation link after `terraform apply` —
  # the subscription stays PendingConfirmation until you click it.
}

resource "aws_iam_role" "weekly_summary" {
  name = "${var.project_name}-weekly-summary-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "weekly_summary" {
  name = "${var.project_name}-weekly-summary-policy"
  role = aws_iam_role.weekly_summary.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:ListBucket"]
        Resource = [aws_s3_bucket.click_data.arn, "${aws_s3_bucket.click_data.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = aws_sns_topic.weekly_summary.arn
      },
      {
        # Cross-region inference profiles require naming BOTH the profile
        # ARN/ID and the underlying foundation model ARN(s) it routes to —
        # this is the one IAM gotcha in the whole build. Scoped broadly to
        # "anthropic.*" / "amazon.*" foundation models here for simplicity;
        # tighten to the specific model ARNs once you've picked one.
        Effect   = "Allow"
        Action   = ["bedrock:InvokeModel"]
        Resource = [
          "arn:aws:bedrock:${var.aws_region}:${data.aws_caller_identity.current.account_id}:inference-profile/*",
          "arn:aws:bedrock:*::foundation-model/anthropic.*",
          "arn:aws:bedrock:*::foundation-model/amazon.*"
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"
      }
    ]
  })
}

resource "aws_lambda_function" "weekly_summary" {
  function_name    = "${var.project_name}-weekly-summary"
  role             = aws_iam_role.weekly_summary.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  timeout          = 60
  memory_size      = 256
  filename         = data.archive_file.weekly_summary.output_path
  source_code_hash = data.archive_file.weekly_summary.output_base64sha256

  environment {
    variables = {
      CLICK_BUCKET     = aws_s3_bucket.click_data.bucket
      SNS_TOPIC_ARN    = aws_sns_topic.weekly_summary.arn
      BEDROCK_MODEL_ID = var.bedrock_model_id
      TABLE_NAME       = aws_dynamodb_table.links.name
    }
  }

  tags = { Project = var.project_name }
}

resource "aws_cloudwatch_log_group" "weekly_summary" {
  name              = "/aws/lambda/${aws_lambda_function.weekly_summary.function_name}"
  retention_in_days = var.log_retention_days
}

# EventBridge Scheduler (not a plain EventBridge rule) — purpose-built for
# "run this on a cron", with its own retry/dead-letter config instead of
# bolting that onto a bus rule.
resource "aws_scheduler_schedule" "weekly_summary" {
  name       = "${var.project_name}-weekly-summary"
  group_name = "default"

  flexible_time_window {
    mode = "OFF"
  }

  schedule_expression          = var.weekly_schedule_expression
  schedule_expression_timezone = "Europe/London"

  target {
    arn      = aws_lambda_function.weekly_summary.arn
    role_arn = aws_iam_role.scheduler_invoke.arn
  }
}

resource "aws_iam_role" "scheduler_invoke" {
  name = "${var.project_name}-scheduler-invoke-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "scheduler_invoke" {
  name = "${var.project_name}-scheduler-invoke-policy"
  role = aws_iam_role.scheduler_invoke.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.weekly_summary.arn
    }]
  })
}
