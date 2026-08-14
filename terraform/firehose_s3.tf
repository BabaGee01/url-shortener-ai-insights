# --- analytics path: click events land in S3, partitioned by date, via
# Firehose. Firehose does the buffering; we write no batching code. Landing
# one S3 object per click would be the anti-pattern this avoids. ---

resource "aws_s3_bucket" "click_data" {
  bucket = "${var.project_name}-clicks-${data.aws_caller_identity.current.account_id}"
  tags   = { Project = var.project_name }
}

resource "aws_s3_bucket_public_access_block" "click_data" {
  bucket                  = aws_s3_bucket.click_data.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "click_data" {
  bucket = aws_s3_bucket.click_data.id
  rule {
    id     = "expire-old-clicks"
    status = "Enabled"
    filter {}
    expiration {
      days = 180 # portfolio project — no reason to keep click data forever
    }
  }
}

resource "aws_iam_role" "firehose" {
  name = "${var.project_name}-firehose-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "firehose.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "firehose" {
  name = "${var.project_name}-firehose-policy"
  role = aws_iam_role.firehose.id
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "s3:AbortMultipartUpload", "s3:GetBucketLocation", "s3:GetObject",
          "s3:ListBucket", "s3:ListBucketMultipartUploads", "s3:PutObject"
        ]
        Resource = [aws_s3_bucket.click_data.arn, "${aws_s3_bucket.click_data.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:PutLogEvents"]
        Resource = "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/kinesisfirehose/*:*"
      }
    ]
  })
}

resource "aws_kinesis_firehose_delivery_stream" "clicks" {
  name        = "${var.project_name}-clicks"
  destination = "extended_s3"

  # The log group must exist before Firehose tries to write delivery errors
  # into it — Firehose does not create it for you.
  depends_on = [aws_cloudwatch_log_group.firehose]

  extended_s3_configuration {
    role_arn   = aws_iam_role.firehose.arn
    bucket_arn = aws_s3_bucket.click_data.arn

    # Date-partitioned prefix: clicks/dt=2026-08-04/...
    prefix              = "clicks/dt=!{timestamp:yyyy-MM-dd}/"
    error_output_prefix = "clicks-errors/!{firehose:error-output-type}/"

    # Buffer up to 5 MiB or 5 minutes, whichever comes first — this is the
    # knob that decides "one S3 object per click" vs. a sane batch size.
    buffering_size     = 5
    buffering_interval = 300

    cloudwatch_logging_options {
      enabled         = true
      log_group_name  = "/aws/kinesisfirehose/${var.project_name}-clicks"
      log_stream_name = "S3Delivery"
    }
  }
}

resource "aws_cloudwatch_log_group" "firehose" {
  name              = "/aws/kinesisfirehose/${var.project_name}-clicks"
  retention_in_days = var.log_retention_days
}
