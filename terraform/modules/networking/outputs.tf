# Subnets are declared with for_each, so each resource is a map.
# Sorting the keys ("app-1", "app-2", ...) returns the IDs in
# Availability Zone order, which the database subnet group, the
# ALB and the Auto Scaling Group all rely on.

locals {
  public_subnet_ids_ordered = [
    for key in sort(keys(aws_subnet.public)) : aws_subnet.public[key].id
  ]

  app_subnet_ids_ordered = [
    for key in sort(keys(aws_subnet.app)) : aws_subnet.app[key].id
  ]

  database_subnet_ids_ordered = [
    for key in sort(keys(aws_subnet.database)) : aws_subnet.database[key].id
  ]
}

output "vpc_id" {
  description = "ID of the ShopEase VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "CIDR block of the ShopEase VPC"
  value       = aws_vpc.main.cidr_block
}

output "vpc_arn" {
  description = "ARN of the ShopEase VPC"
  value       = aws_vpc.main.arn
}

output "availability_zones" {
  description = "Availability Zones used by the VPC"
  value       = local.availability_zones
}

output "public_subnet_ids" {
  description = "IDs of public subnets, in Availability Zone order"
  value       = local.public_subnet_ids_ordered
}

output "app_subnet_ids" {
  description = "IDs of private application subnets, in Availability Zone order"
  value       = local.app_subnet_ids_ordered
}

output "database_subnet_ids" {
  description = "IDs of isolated database subnets, in Availability Zone order"
  value       = local.database_subnet_ids_ordered
}

output "public_subnet_cidrs" {
  description = "CIDR blocks of the public subnets"
  value       = [for key in sort(keys(aws_subnet.public)) : aws_subnet.public[key].cidr_block]
}

output "app_subnet_cidrs" {
  description = "CIDR blocks of the private application subnets"
  value       = [for key in sort(keys(aws_subnet.app)) : aws_subnet.app[key].cidr_block]
}

output "nat_gateway_ids" {
  description = "IDs of the NAT Gateways"
  value       = [for key in sort(keys(aws_nat_gateway.main)) : aws_nat_gateway.main[key].id]
}

output "nat_gateway_public_ips" {
  description = "Public IP addresses of the NAT Gateways"
  value       = [for key in sort(keys(aws_eip.nat)) : aws_eip.nat[key].public_ip]
}

output "internet_gateway_id" {
  description = "ID of the Internet Gateway"
  value       = aws_internet_gateway.main.id
}

output "flow_log_group_name" {
  description = "CloudWatch log group receiving VPC Flow Logs"
  value       = try(aws_cloudwatch_log_group.flow_logs[0].name, null)
}

output "flow_log_id" {
  description = "VPC Flow Log ID"
  value       = try(aws_flow_log.main[0].id, null)
}

output "network_acl_ids" {
  description = "Network ACL IDs by tier"
  value = {
    public   = try(aws_network_acl.public[0].id, null)
    app      = try(aws_network_acl.app[0].id, null)
    database = try(aws_network_acl.database[0].id, null)
  }
}
