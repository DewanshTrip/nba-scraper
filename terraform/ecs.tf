# ---------------------------------------------------------------------------
# Store the DATABASE_URL in Secrets Manager rather than baking it into the
# task definition in plaintext.
# ---------------------------------------------------------------------------
resource "aws_secretsmanager_secret" "db_url" {
  name = "${var.project}-database-url"
}

resource "aws_secretsmanager_secret_version" "db_url" {
  secret_id = aws_secretsmanager_secret.db_url.id
  secret_string = format(
    "postgresql+psycopg2://%s:%s@%s/%s",
    var.db_username,
    var.db_password,
    aws_db_instance.postgres.endpoint, # endpoint already includes :5432
    var.db_name,
  )
}

# ---------------------------------------------------------------------------
# ECS cluster + log group
# ---------------------------------------------------------------------------
resource "aws_ecs_cluster" "main" {
  name = var.project
}

resource "aws_cloudwatch_log_group" "scraper" {
  name              = "/ecs/${var.project}"
  retention_in_days = 30
}

# ---------------------------------------------------------------------------
# IAM: execution role (pull image, write logs, read secret) and a (here empty)
# task role for the app itself.
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "ecs_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  name               = "${var.project}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "execution_secrets" {
  name = "read-db-secret"
  role = aws_iam_role.execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = [aws_secretsmanager_secret.db_url.arn]
    }]
  })
}

resource "aws_iam_role" "task" {
  name               = "${var.project}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

# ---------------------------------------------------------------------------
# Task definition
# ---------------------------------------------------------------------------
resource "aws_ecs_task_definition" "scraper" {
  family                   = var.project
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  container_definitions = jsonencode([{
    name      = "scraper"
    image     = "${aws_ecr_repository.repo.repository_url}:latest"
    essential = true
    environment = [
      { name = "START_YEAR", value = tostring(var.start_year) },
      { name = "END_YEAR", value = tostring(var.end_year) },
      { name = "LOG_LEVEL", value = "INFO" },
    ]
    secrets = [
      { name = "DATABASE_URL", valueFrom = aws_secretsmanager_secret.db_url.arn },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.scraper.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "scraper"
      }
    }
  }])
}

# ---------------------------------------------------------------------------
# EventBridge schedule -> run the task on a cron. This is the "serverless"
# part: nothing runs (or costs) between scheduled invocations.
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "events_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "events" {
  name               = "${var.project}-events"
  assume_role_policy = data.aws_iam_policy_document.events_assume.json
}

resource "aws_iam_role_policy" "events_runtask" {
  name = "run-scraper-task"
  role = aws_iam_role.events.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["ecs:RunTask"]
        Resource = [aws_ecs_task_definition.scraper.arn]
      },
      {
        Effect   = "Allow"
        Action   = ["iam:PassRole"]
        Resource = [aws_iam_role.execution.arn, aws_iam_role.task.arn]
      },
    ]
  })
}

resource "aws_cloudwatch_event_rule" "schedule" {
  name                = "${var.project}-schedule"
  schedule_expression = var.schedule_expression
}

resource "aws_cloudwatch_event_target" "run_task" {
  rule     = aws_cloudwatch_event_rule.schedule.name
  arn      = aws_ecs_cluster.main.arn
  role_arn = aws_iam_role.events.arn

  ecs_target {
    task_definition_arn = aws_ecs_task_definition.scraper.arn
    task_count          = 1
    launch_type         = "FARGATE"
    network_configuration {
      subnets          = aws_subnet.public[*].id
      security_groups  = [aws_security_group.task.id]
      assign_public_ip = true
    }
  }
}
