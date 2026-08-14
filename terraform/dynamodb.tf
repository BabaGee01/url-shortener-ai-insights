# Single-table design: short code as partition key, everything else as
# attributes. No RDS — at portfolio (and honestly most real) scale, a
# key-value lookup on the hot path doesn't need a relational engine.
resource "aws_dynamodb_table" "links" {
  name         = "${var.project_name}-links"
  billing_mode = "PAY_PER_REQUEST" # on-demand: right call at zero-to-low traffic
  hash_key     = "short_code"

  attribute {
    name = "short_code"
    type = "S"
  }

  point_in_time_recovery {
    enabled = false # skip for a portfolio project; call this out as a v2 item
  }

  tags = {
    Project = var.project_name
  }
}
