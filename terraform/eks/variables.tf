variable "eks_version" {
  type    = string
  default = "1.34"
}

variable "weather_node_instance_type" {
  type    = string
  default = "t3.large"
}

# The non-production pool: CI builds, the environments and the developer portal (4 vCPU, 16 GiB).
variable "jenkins_agent_instance_type" {
  type    = string
  default = "t3.xlarge"
}
