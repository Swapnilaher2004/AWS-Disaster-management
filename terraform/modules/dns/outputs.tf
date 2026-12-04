output "primary_health_check_id" {
  description = "Route 53 health check watching the Mumbai endpoint"
  value       = aws_route53_health_check.primary.id
}

output "dr_health_check_id" {
  description = "Route 53 health check watching the Hyderabad endpoint"
  value       = try(aws_route53_health_check.dr[0].id, null)
}

output "detection_seconds" {
  description = "Roughly how long Route 53 takes to declare the primary region down. The first component of the measured RTO."
  value       = local.detection_seconds
}

output "health_check_alarm_names" {
  description = "CloudWatch alarm names in us-east-1 that watch the health checks"
  value = compact([
    aws_cloudwatch_metric_alarm.primary_region_down.alarm_name,
    try(aws_cloudwatch_metric_alarm.dr_region_down[0].alarm_name, null)
  ])
}

output "dns_failover_enabled" {
  description = "Whether Route 53 failover records were created. False when the project runs without a domain."
  value       = local.dns_failover_enabled
}

output "hosted_zone_id" {
  description = "Hosted zone ID, or null when running without a domain"
  value       = local.zone_id
}

output "hosted_zone_name_servers" {
  description = "Name servers to set at your registrar after creating the zone"
  value       = try(aws_route53_zone.main[0].name_servers, null)
}

output "application_fqdn" {
  description = "Failover hostname, or null when running without a domain"
  value       = local.record_fqdn
}

output "active_record_fqdn" {
  description = "CNAME the failover script repoints during a drill"
  value       = try(aws_route53_record.active[0].fqdn, null)
}

output "endpoint_note" {
  description = "How to reach the application given the current DNS configuration"
  value = (
    local.dns_failover_enabled
    ? "Route 53 failover is active at http://${local.record_fqdn}"
    : "No domain configured. Use the ALB DNS name directly: http://${var.primary_alb_dns_name}"
  )
}
