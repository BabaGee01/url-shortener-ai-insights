# Zip each Lambda's source on the fly so `terraform apply` is self-contained —
# no separate build step to forget before a deploy.

data "archive_file" "create_short_url" {
  type        = "zip"
  source_dir  = "${path.module}/../lambdas/create_short_url"
  output_path = "${path.module}/build/create_short_url.zip"
}

data "archive_file" "redirect" {
  type        = "zip"
  source_dir  = "${path.module}/../lambdas/redirect"
  output_path = "${path.module}/build/redirect.zip"
}

data "archive_file" "weekly_summary" {
  type        = "zip"
  source_dir  = "${path.module}/../lambdas/weekly_summary"
  output_path = "${path.module}/build/weekly_summary.zip"
}

data "aws_caller_identity" "current" {}
