resource "aws_secretsmanager_secret" "db" {
  name                    = var.secret_name
  recovery_window_in_days = 0 # delete immediately on destroy so the name can be reused
}

# Stored as JSON so ECS can pick the key with ":DATABASE_URL::"
resource "aws_secretsmanager_secret_version" "db" {
  secret_id     = aws_secretsmanager_secret.db.id
  secret_string = jsonencode({ DATABASE_URL = var.database_url })
}
