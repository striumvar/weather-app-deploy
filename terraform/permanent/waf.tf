locals {
  weather_hosts = [var.domain_name, "www.${var.domain_name}"]
  portal_host   = "dev.${var.domain_name}"
  gitlab_host   = "gitlab.${var.domain_name}"
}

# Who may reach the non-production hosts: the operators, and the cluster itself through the NAT (the
# environments' status checks, while the edge exists). Still named staging_clients: a new AWS name
# would replace the set, and the web ACL references it.
resource "aws_wafv2_ip_set" "staging_clients" {
  name               = "${var.project_prefix}-staging-clients"
  description        = "Operator IPs and the NAT IP, the only clients of the non-production hosts"
  scope              = "REGIONAL"
  ip_address_version = "IPV4"
  addresses          = concat(var.public_ui_cidrs, [for eip in aws_eip.nat : "${eip.public_ip}/32"])

  tags = {
    Name = "${var.project_prefix}-staging-clients"
  }
}

# Permanent, unlike the rest of the edge: the Gateway API load balancer takes the web ACL by ARN
# (gitops/manifests/weather-gateway.yaml), and a web ACL created per bring-up would get a new ARN each
# time. About 10 USD a month (the web ACL and its five rules); its associations still come and go
# with the edge.
resource "aws_wafv2_web_acl" "edge" {
  name        = "${var.project_prefix}-edge"
  description = "Shared web ACL for the services ALB and the Weather App ALB"
  scope       = "REGIONAL"

  default_action {
    allow {}
  }

  rule {
    name     = "block-metrics"
    priority = 0

    action {
      block {}
    }

    statement {
      byte_match_statement {
        search_string         = "/metrics"
        positional_constraint = "STARTS_WITH"

        field_to_match {
          uri_path {}
        }

        text_transformation {
          priority = 0
          type     = "LOWERCASE"
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "block-metrics"
      sampled_requests_enabled   = true
    }
  }

  rule {
    # Non-production hosts (the environments env-<name>, the developer portal) only for the
    # operator IPs and the NAT IP (the cluster's own smoke checks).
    name     = "non-production-clients-only"
    priority = 1

    action {
      block {}
    }

    statement {
      and_statement {
        statement {
          or_statement {

            statement {
              byte_match_statement {
                search_string         = local.portal_host
                positional_constraint = "EXACTLY"

                field_to_match {
                  single_header {
                    name = "host"
                  }
                }

                text_transformation {
                  priority = 0
                  type     = "LOWERCASE"
                }
              }
            }

            statement {
              byte_match_statement {
                search_string         = "env-"
                positional_constraint = "STARTS_WITH"

                field_to_match {
                  single_header {
                    name = "host"
                  }
                }

                text_transformation {
                  priority = 0
                  type     = "LOWERCASE"
                }
              }
            }
          }
        }

        statement {
          not_statement {
            statement {
              ip_set_reference_statement {
                arn = aws_wafv2_ip_set.staging_clients.arn
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "non-production-clients-only"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "rate-limit-forecast"
    priority = 2

    action {
      block {}
    }

    statement {
      rate_based_statement {
        limit                 = var.waf_forecast_rate_limit
        aggregate_key_type    = "IP"
        evaluation_window_sec = 300

        scope_down_statement {
          and_statement {
            statement {
              byte_match_statement {
                search_string         = "/forecast"
                positional_constraint = "STARTS_WITH"

                field_to_match {
                  uri_path {}
                }

                text_transformation {
                  priority = 0
                  type     = "LOWERCASE"
                }
              }
            }

            statement {
              or_statement {
                dynamic "statement" {
                  for_each = local.weather_hosts

                  content {
                    byte_match_statement {
                      search_string         = statement.value
                      positional_constraint = "EXACTLY"

                      field_to_match {
                        single_header {
                          name = "host"
                        }
                      }

                      text_transformation {
                        priority = 0
                        type     = "LOWERCASE"
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "rate-limit-forecast"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "aws-common"
    priority = 3

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesCommonRuleSet"

        # Jenkins and Grafana settings forms can exceed the 8 KB body limit.
        rule_action_override {
          name = "SizeRestrictions_BODY"

          action_to_use {
            count {}
          }
        }

        # The Jenkins agent WebSocket client (/wsagents/) sends no User-Agent header.
        rule_action_override {
          name = "NoUserAgent_HEADER"

          action_to_use {
            count {}
          }
        }

        # GitLab content (pushes, code, large bodies) triggers false positives.
        scope_down_statement {
          not_statement {
            statement {
              byte_match_statement {
                search_string         = local.gitlab_host
                positional_constraint = "EXACTLY"

                field_to_match {
                  single_header {
                    name = "host"
                  }
                }

                text_transformation {
                  priority = 0
                  type     = "LOWERCASE"
                }
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "aws-common"
      sampled_requests_enabled   = true
    }
  }

  rule {
    name     = "aws-known-bad-inputs"
    priority = 4

    override_action {
      none {}
    }

    statement {
      managed_rule_group_statement {
        vendor_name = "AWS"
        name        = "AWSManagedRulesKnownBadInputsRuleSet"

        scope_down_statement {
          not_statement {
            statement {
              byte_match_statement {
                search_string         = local.gitlab_host
                positional_constraint = "EXACTLY"

                field_to_match {
                  single_header {
                    name = "host"
                  }
                }

                text_transformation {
                  priority = 0
                  type     = "LOWERCASE"
                }
              }
            }
          }
        }
      }
    }

    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "aws-known-bad-inputs"
      sampled_requests_enabled   = true
    }
  }

  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project_prefix}-edge"
    sampled_requests_enabled   = true
  }

  tags = {
    Name = "${var.project_prefix}-edge"
  }
}

resource "aws_wafv2_web_acl_association" "services" {
  count = var.edge_enabled ? 1 : 0

  resource_arn = aws_lb.services[0].arn
  web_acl_arn  = aws_wafv2_web_acl.edge.arn
}
