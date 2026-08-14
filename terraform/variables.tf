variable "project_name" {
  description = "Short name used as a prefix on every resource."
  type        = string
  default     = "url-shortener-ai"
}

variable "aws_region" {
  description = "Primary AWS region for all resources except the Bedrock call."
  type        = string
  default     = "eu-west-2" # London
}

variable "alert_email" {
  description = "Email address that receives the weekly AI summary via SNS."
  type        = string
}

variable "bedrock_model_id" {
  description = <<-EOT
    Bedrock model (or cross-region inference profile) ID used to write the
    weekly summary. Haiku is not hosted directly in eu-west-2, so this should
    be an EU cross-region inference profile ID, e.g.
    "eu.anthropic.claude-haiku-4-5-20251001-v1:0".
    Check `aws bedrock list-inference-profiles --region eu-west-2` (or the
    Bedrock console -> Cross-region inference) for the exact current ID
    before you deploy — model IDs change as AWS ships new versions.
    Swap this for an Amazon Nova Micro model ID (hosted directly in
    eu-west-2, no cross-region profile needed) to run the AI leg at ~$0.
  EOT
  type    = string
  default = "eu.anthropic.claude-haiku-4-5-20251001-v1:0"
}

variable "short_code_length" {
  description = "Number of characters in a generated short code."
  type        = number
  default     = 7
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for all Lambda log groups (kept short deliberately — this is a portfolio project, not a system you want accumulating log storage charges)."
  type        = number
  default     = 14
}

variable "weekly_schedule_expression" {
  description = "EventBridge Scheduler cron/rate expression for the weekly summary job. Default: Monday 08:00 UTC."
  type        = string
  default     = "cron(0 8 ? * MON *)"
}
