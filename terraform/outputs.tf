output "ecr_repository_url" {
  value       = aws_ecr_repository.repo.repository_url
  description = "Push your image here"
}

output "rds_endpoint" {
  value       = aws_db_instance.postgres.endpoint
  description = "Postgres endpoint (private)"
}

output "cluster_name" {
  value = aws_ecs_cluster.main.name
}

output "manual_run_command" {
  description = "Trigger an on-demand run without waiting for the schedule"
  value = "aws ecs run-task --cluster ${aws_ecs_cluster.main.name} --task-definition ${var.project} --launch-type FARGATE --network-configuration 'awsvpcConfiguration={subnets=[${join(",", aws_subnet.public[*].id)}],securityGroups=[${aws_security_group.task.id}],assignPublicIp=ENABLED}'"
}
