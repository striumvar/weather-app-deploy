# The two image repositories, created by hand, then imported into this state.
# Both immutable: a tag never moves. Candidate tags (candidate-<commit>) are kept: a released image
# carries its candidate tag too, so expiring candidate tags by prefix would expire releases.
locals {
  image_repositories = {
    weather_app = "${var.project_prefix}-weather-app"
    jenkins     = "${var.project_prefix}-jenkins"
  }
}

resource "aws_ecr_repository" "image" {
  for_each = local.image_repositories

  name                 = each.value
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  # Releases (weather-app) and the CI images the Jenkinsfiles pin by digest (jenkins).
  lifecycle {
    prevent_destroy = true
  }

  tags = {
    Name = each.value
  }
}
