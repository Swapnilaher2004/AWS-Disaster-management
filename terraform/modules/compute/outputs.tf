
output "image_builder_instance_id" {
  description = "Golden AMI builder instance ID"
  value       = aws_instance.image_builder.id
}

output "golden_ami_id" {
  description = "Golden AMI ID"
  value       = aws_ami_from_instance.golden.id
}
