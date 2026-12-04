output "base_ami_id" {
  description = "Base Amazon Linux 2023 AMI the image was built from"
  value       = local.base_ami_id
}

output "image_builder_instance_id" {
  description = "Golden AMI builder instance ID"
  value       = aws_instance.image_builder.id
}

output "image_builder_private_ip" {
  description = "Private IP of the image builder"
  value       = aws_instance.image_builder.private_ip
}

output "golden_ami_id" {
  description = "Golden AMI ID used by the Auto Scaling launch template and copied to the DR region"
  value       = aws_ami_from_instance.golden.id
}

output "golden_ami_name" {
  description = "Golden AMI name"
  value       = aws_ami_from_instance.golden.name
}

output "bastion_instance_id" {
  description = "Bastion instance ID, or null when the bastion is disabled"
  value       = try(aws_instance.bastion[0].id, null)
}

output "bastion_public_ip" {
  description = "Bastion public IP address"
  value       = try(aws_instance.bastion[0].public_ip, null)
}

output "bastion_private_ip" {
  description = "Bastion private IP address"
  value       = try(aws_instance.bastion[0].private_ip, null)
}

output "bastion_availability_zone" {
  description = "Availability Zone of the bastion, which the EBS data volume must match"
  value       = try(aws_instance.bastion[0].availability_zone, null)
}

output "session_manager_command" {
  description = "Command to open a shell on the bastion without SSH"
  value       = try("aws ssm start-session --target ${aws_instance.bastion[0].id} --region ${var.aws_region}", null)
}
