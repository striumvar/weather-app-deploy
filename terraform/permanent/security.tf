resource "aws_security_group" "public_alb" {
  name_prefix = "${var.project_prefix}-public-services-"
  description = "Public HTTPS entry point for GitLab, Jenkins, and Grafana"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project_prefix}-public-services-sg"
  }
}

resource "aws_security_group" "services" {
  name_prefix = "${var.project_prefix}-permanent-services-"
  description = "Private traffic for the four permanent service EC2 instances"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "${var.project_prefix}-permanent-services-sg"
  }
}

resource "aws_vpc_security_group_ingress_rule" "public_alb_http" {
  for_each = toset(var.public_ui_cidrs)

  security_group_id = aws_security_group.public_alb.id
  description       = "HTTP redirect entry"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "public_alb_https" {
  for_each = toset(var.public_ui_cidrs)

  security_group_id = aws_security_group.public_alb.id
  description       = "HTTPS service UI entry"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "public_alb_http_from_nat" {
  count = var.edge_enabled ? 1 : 0

  security_group_id = aws_security_group.public_alb.id
  description       = "HTTP redirect for internal workloads through the permanent NAT"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
  cidr_ipv4         = "${aws_eip.nat[0].public_ip}/32"
}

resource "aws_vpc_security_group_ingress_rule" "public_alb_https_from_nat" {
  count = var.edge_enabled ? 1 : 0

  security_group_id = aws_security_group.public_alb.id
  description       = "HTTPS for Argo CD, Jenkins agents, and GitLab webhooks through the permanent NAT"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
  cidr_ipv4         = "${aws_eip.nat[0].public_ip}/32"
}

locals {
  public_service_ports = toset(["80", "3000", "8080"])
  private_service_ports = toset([
    "80",
    "3000",
    "8080",
    "8200",
    "9090",
  ])
}

resource "aws_vpc_security_group_egress_rule" "public_alb_to_services" {
  for_each = local.public_service_ports

  security_group_id            = aws_security_group.public_alb.id
  description                  = "ALB to permanent service port ${each.value}"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.services.id
}

resource "aws_vpc_security_group_ingress_rule" "services_from_public_alb" {
  for_each = local.public_service_ports

  security_group_id            = aws_security_group.services.id
  description                  = "Permanent service port ${each.value} from the public ALB"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.public_alb.id
}

resource "aws_vpc_security_group_ingress_rule" "services_internal" {
  for_each = local.private_service_ports

  security_group_id            = aws_security_group.services.id
  description                  = "Service-to-service traffic on port ${each.value}"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  ip_protocol                  = "tcp"
  referenced_security_group_id = aws_security_group.services.id
}

# Exception AWS-0104: hosts need package and image downloads and AWS APIs through the NAT.
# Port-level tightening is on the list.
#trivy:ignore:AWS-0104
resource "aws_vpc_security_group_egress_rule" "services_outbound" {
  security_group_id = aws_security_group.services.id
  description       = "Package downloads, AWS APIs, Git traffic, and external monitoring targets"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
