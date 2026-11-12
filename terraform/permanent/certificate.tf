resource "aws_acm_certificate" "public" {
  domain_name               = var.domain_name
  subject_alternative_names = ["*.${var.domain_name}"]
  validation_method         = "DNS"

  tags = {
    Name = "${var.project_prefix}-public-certificate"
  }

  lifecycle {
    create_before_destroy = true
    prevent_destroy       = true
  }
}

resource "aws_route53_record" "certificate_validation" {
  # ACM returns the same validation CNAME for an apex name and its wildcard.
  # A single fixed resource avoids two Terraform resources managing one record.
  zone_id = data.aws_route53_zone.public.zone_id
  name    = tolist(aws_acm_certificate.public.domain_validation_options)[0].resource_record_name
  type    = tolist(aws_acm_certificate.public.domain_validation_options)[0].resource_record_type
  ttl     = 300
  records = [tolist(aws_acm_certificate.public.domain_validation_options)[0].resource_record_value]
}

resource "aws_acm_certificate_validation" "public" {
  certificate_arn         = aws_acm_certificate.public.arn
  validation_record_fqdns = [aws_route53_record.certificate_validation.fqdn]
}
