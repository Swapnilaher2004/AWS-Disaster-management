output "alb_arn" {
  description = "Application Load Balancer ARN"
  value       = aws_lb.main.arn
}

output "alb_name" {
  description = "Application Load Balancer name"
  value       = aws_lb.main.name
}

output "alb_dns_name" {
  description = "Public DNS name of the load balancer. This is the application endpoint, since the project runs without a custom domain."
  value       = aws_lb.main.dns_name
}

output "alb_zone_id" {
  description = "Canonical hosted zone ID of the ALB, needed for Route 53 alias records"
  value       = aws_lb.main.zone_id
}

output "alb_url" {
  description = "Ready-to-open application URL"
  value       = "http://${aws_lb.main.dns_name}"
}

output "target_group_arn" {
  description = "Application target group ARN"
  value       = aws_lb_target_group.app.arn
}

output "target_group_name" {
  description = "Application target group name"
  value       = aws_lb_target_group.app.name
}

output "alb_arn_suffix" {
  description = "Load balancer ARN suffix for CloudWatch dimensions"
  value       = aws_lb.main.arn_suffix
}

output "target_group_arn_suffix" {
  description = "Target group ARN suffix for CloudWatch dimensions"
  value       = aws_lb_target_group.app.arn_suffix
}

output "http_listener_arn" {
  description = "HTTP listener ARN"
  value       = aws_lb_listener.http.arn
}

output "https_listener_arn" {
  description = "HTTPS listener ARN, or null when no certificate was supplied"
  value       = try(aws_lb_listener.https[0].arn, null)
}
