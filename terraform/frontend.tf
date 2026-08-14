# --- front end: one static page (paste a long URL, get a short one) served
# from S3 through CloudFront with Origin Access Control — no public bucket,
# HTTPS by default, edge caching for free. ---

resource "aws_s3_bucket" "frontend" {
  bucket = "${var.project_name}-frontend-${data.aws_caller_identity.current.account_id}"
  tags   = { Project = var.project_name }
}

resource "aws_s3_bucket_public_access_block" "frontend" {
  bucket                  = aws_s3_bucket.frontend.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_cloudfront_origin_access_control" "frontend" {
  name                              = "${var.project_name}-oac"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_distribution" "frontend" {
  enabled             = true
  default_root_object = "index.html"
  price_class         = "PriceClass_100" # cheapest edge tier — a portfolio site doesn't need global PoPs

  origin {
    domain_name              = aws_s3_bucket.frontend.bucket_regional_domain_name
    origin_id                = "frontend-s3"
    origin_access_control_id = aws_cloudfront_origin_access_control.frontend.id
  }

  default_cache_behavior {
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    target_origin_id       = "frontend-s3"
    viewer_protocol_policy = "redirect-to-https"
    cache_policy_id        = "658327ea-f89d-4fab-a63d-7e88639e58f6" # AWS managed "CachingOptimized"
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true # swap for an ACM cert + Route 53 if you add a custom domain
  }

  tags = { Project = var.project_name }
}

resource "aws_s3_bucket_policy" "frontend" {
  bucket = aws_s3_bucket.frontend.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowCloudFrontServicePrincipal"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.frontend.arn}/*"
      Condition = {
        StringEquals = {
          "AWS:SourceArn" = aws_cloudfront_distribution.frontend.arn
        }
      }
    }]
  })
}

# Upload the page with the live API URL substituted in, so there is no
# "remember to paste the endpoint into the HTML" step after every apply.
locals {
  index_html = replace(
    file("${path.module}/../frontend/index.html"),
    "__API_BASE_URL__",
    trimsuffix(aws_apigatewayv2_stage.default.invoke_url, "/")
  )
}

resource "aws_s3_object" "index" {
  bucket        = aws_s3_bucket.frontend.id
  key           = "index.html"
  content       = local.index_html
  etag          = md5(local.index_html)
  content_type  = "text/html"
  cache_control = "public, max-age=60" # short TTL so redeploys show up fast
}

# Bust the CloudFront cache whenever the page content changes. Without this
# you'd be explaining to an interviewer why your own deploy didn't show up.
resource "null_resource" "invalidate_cache" {
  triggers = {
    index_md5 = md5(local.index_html)
  }

  provisioner "local-exec" {
    command = "aws cloudfront create-invalidation --distribution-id ${aws_cloudfront_distribution.frontend.id} --paths '/index.html' --region ${var.aws_region}"
  }

  depends_on = [aws_s3_object.index]
}
