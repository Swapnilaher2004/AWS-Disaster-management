variable "project_name" {
  description = "Project name"
  type        = string
  default     = "shopease"
}

variable "primary_alb_dns_name" {
  description = "Public DNS name of the primary region ALB"
  type        = string
}

variable "primary_alb_zone_id" {
  description = "Canonical hosted zone ID of the primary ALB, needed for an alias record"
  type        = string
  default     = null
  nullable    = true
}

variable "dr_alb_dns_name" {
  description = "Public DNS name of the DR region ALB. Leave null until the DR stack exists."
  type        = string
  default     = null
  nullable    = true
}

variable "dr_alb_zone_id" {
  description = "Canonical hosted zone ID of the DR ALB"
  type        = string
  default     = null
  nullable    = true
}

variable "health_check_path" {
  description = "Path Route 53 requests to decide whether a region is healthy"
  type        = string
  default     = "/health"
}

variable "health_check_port" {
  description = "Port Route 53 connects to"
  type        = number
  default     = 80
}

variable "health_check_protocol" {
  description = "Protocol Route 53 uses for the health check"
  type        = string
  default     = "HTTP"

  validation {
    condition     = contains(["HTTP", "HTTPS", "TCP"], var.health_check_protocol)
    error_message = "health_check_protocol must be HTTP, HTTPS or TCP."
  }
}

variable "health_check_interval" {
  description = "Seconds between health check requests. 10 detects an outage faster and costs more than 30."
  type        = number
  default     = 30

  validation {
    condition     = contains([10, 30], var.health_check_interval)
    error_message = "Route 53 allows a request interval of 10 or 30 seconds."
  }
}

variable "health_check_failure_threshold" {
  description = "Consecutive failed checks before Route 53 declares the endpoint unhealthy. Multiply by health_check_interval to get the detection time, which is the first component of your RTO."
  type        = number
  default     = 3

  validation {
    condition     = var.health_check_failure_threshold >= 1 && var.health_check_failure_threshold <= 10
    error_message = "The failure threshold must be between 1 and 10."
  }
}

variable "health_check_regions" {
  description = "Route 53 checker regions. Three is the minimum AWS accepts when the list is given explicitly."
  type        = list(string)

  default = [
    "ap-southeast-1",
    "eu-west-1",
    "us-east-1"
  ]

  validation {
    condition     = length(var.health_check_regions) >= 3
    error_message = "Route 53 requires at least three checker regions."
  }
}

# --------------------------------------------------
# Optional DNS failover
#
# This project runs without a registered domain, so DNS
# failover is off by default and the ALB DNS names are the
# endpoints. Set domain_name and the module builds a hosted
# zone with primary and secondary failover records, which is
# the only part of the design that needs a domain you own.
# --------------------------------------------------

variable "domain_name" {
  description = "Domain you control, for example shopease.in. Leave null to run without a domain: the health checks still work and failover is driven by the endpoint switch in the failover script."
  type        = string
  default     = null
  nullable    = true
}

variable "create_hosted_zone" {
  description = "Create the public hosted zone. Set it to false to add records to a zone you already have."
  type        = bool
  default     = true
}

variable "existing_hosted_zone_id" {
  description = "Hosted zone ID to add records to when create_hosted_zone is false"
  type        = string
  default     = null
  nullable    = true
}

variable "record_name" {
  description = "Record that fails over between regions, relative to the domain. Use an empty string for the domain apex."
  type        = string
  default     = "app"
}

variable "record_ttl" {
  description = "TTL in seconds for the failover records. Clients cache the old answer for up to this long after a failover, so it is the second component of your RTO."
  type        = number
  default     = 60
}

variable "sns_topic_arn" {
  description = "Optional SNS topic in us-east-1 notified when the primary region health check fails"
  type        = string
  default     = null
  nullable    = true
}

variable "common_tags" {
  description = "Common resource tags"
  type        = map(string)
  default     = {}
}
