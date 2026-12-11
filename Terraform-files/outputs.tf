output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "alb_dns_name" {
  value = aws_lb.app.dns_name
}

output "api_url" {
  description = "Use this HTTPS URL as the API base URL in Amplify"
  value       = "https://${aws_cloudfront_distribution.app.domain_name}"
}

output "docker_push_commands" {
  value = <<-EOT
    aws ecr get-login-password --region ${var.region} | docker login --username AWS --password-stdin ${aws_ecr_repository.app.repository_url}
    docker build --platform linux/amd64 -t ${var.ecr_repo_name} .
    docker tag ${var.ecr_repo_name}:latest ${aws_ecr_repository.app.repository_url}:${var.image_tag}
    docker push ${aws_ecr_repository.app.repository_url}:${var.image_tag}
  EOT
}
