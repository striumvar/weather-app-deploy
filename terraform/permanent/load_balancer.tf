locals {
  public_services = {
    gitlab = {
      host        = "gitlab.${var.domain_name}"
      port        = 80
      health_path = "/users/sign_in"
      priority    = 10
    }
    jenkins = {
      host        = "jenkins.${var.domain_name}"
      port        = 8080
      health_path = "/login"
      priority    = 20
    }
    grafana = {
      host        = "grafana.${var.domain_name}"
      port        = 3000
      health_path = "/api/health"
      priority    = 30
    }
  }

  edge_services = { for name, service in local.public_services : name => service if var.edge_enabled }
}

# Exception AWS-0053: this is the public entry point by design, behind the WAF and an IP allowlist.
#trivy:ignore:AWS-0053
resource "aws_lb" "services" {
  count = var.edge_enabled ? 1 : 0

  name               = substr("${var.project_prefix}-services", 0, 32)
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.public_alb.id]
  subnets            = aws_subnet.public[*].id

  # Reject requests with malformed header names instead of passing them to the services.
  drop_invalid_header_fields = true

  # Disposable with edge_enabled, so deletion protection would only block the switch.
  enable_deletion_protection = false

  tags = {
    Name = "${var.project_prefix}-services"
  }
}

resource "aws_lb_target_group" "service" {
  for_each = local.public_services

  name        = substr("${var.project_prefix}-${each.key}", 0, 32)
  port        = each.value.port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "instance"

  deregistration_delay = 30

  health_check {
    enabled             = true
    healthy_threshold   = 2
    unhealthy_threshold = 5
    interval            = 30
    timeout             = 10
    path                = each.value.health_path
    matcher             = "200-399"
    protocol            = "HTTP"
  }

  tags = {
    Name = "${var.project_prefix}-${each.key}"
  }
}

resource "aws_lb_target_group_attachment" "service" {
  for_each = local.public_services

  target_group_arn = aws_lb_target_group.service[each.key].arn
  target_id        = aws_instance.service[each.key == "grafana" ? "monitoring" : each.key].id
  port             = each.value.port
}

resource "aws_lb_listener" "http" {
  count = var.edge_enabled ? 1 : 0

  load_balancer_arn = aws_lb.services[0].arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type = "redirect"

    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

resource "aws_lb_listener" "https" {
  count = var.edge_enabled ? 1 : 0

  load_balancer_arn = aws_lb.services[0].arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = aws_acm_certificate_validation.public.certificate_arn

  default_action {
    type = "fixed-response"

    fixed_response {
      content_type = "text/plain"
      message_body = "Unknown service"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "service" {
  for_each = local.edge_services

  listener_arn = aws_lb_listener.https[0].arn
  priority     = each.value.priority

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.service[each.key].arn
  }

  condition {
    host_header {
      values = [each.value.host]
    }
  }
}

resource "aws_route53_record" "service" {
  for_each = local.edge_services

  zone_id = data.aws_route53_zone.public.zone_id
  name    = each.value.host
  type    = "A"

  alias {
    name                   = aws_lb.services[0].dns_name
    zone_id                = aws_lb.services[0].zone_id
    evaluate_target_health = true
  }
}
