output "api_base_url" {
  description = "Base URL for the shortener API (POST /links, GET /{short_code})."
  value       = aws_apigatewayv2_stage.default.invoke_url
}

output "frontend_url" {
  description = "CloudFront URL for the front-end page — this is the one to put on your CV."
  value       = "https://${aws_cloudfront_distribution.frontend.domain_name}"
}

output "frontend_bucket" {
  description = "S3 bucket serving the static page (empty this before terraform destroy)."
  value       = aws_s3_bucket.frontend.bucket
}

output "click_data_bucket" {
  description = "S3 bucket holding raw click events, partitioned by date."
  value       = aws_s3_bucket.click_data.bucket
}

output "links_table" {
  description = "DynamoDB table name."
  value       = aws_dynamodb_table.links.name
}

output "sns_topic_arn" {
  description = "SNS topic the weekly AI summary is published to. Confirm the email subscription after first apply."
  value       = aws_sns_topic.weekly_summary.arn
}
