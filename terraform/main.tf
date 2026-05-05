data "aws_caller_identity" "current" {}

locals {
  name_prefix = "${var.project_name}-${var.environment}"
}

# ---------------------------------------------------------------------------
# DynamoDB — Orders table
# ---------------------------------------------------------------------------

resource "aws_dynamodb_table" "orders" {
  name         = "${local.name_prefix}-orders"
  billing_mode = "PAY_PER_REQUEST"   # on-demand — no capacity planning needed
  hash_key     = "order_id"

  attribute { name = "order_id";   type = "S" }
  attribute { name = "customer_id"; type = "S" }
  attribute { name = "created_at"; type = "S" }

  # GSI to query by customer (sort by creation time)
  global_secondary_index {
    name            = "customer-orders-index"
    hash_key        = "customer_id"
    range_key       = "created_at"
    projection_type = "ALL"
  }

  point_in_time_recovery { enabled = true }

  tags = { Name = "${local.name_prefix}-orders" }
}

# ---------------------------------------------------------------------------
# SNS — Order notifications
# ---------------------------------------------------------------------------

resource "aws_sns_topic" "order_notifications" {
  name = "${local.name_prefix}-order-notifications"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.order_notifications.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ---------------------------------------------------------------------------
# SQS FIFO Queue + Dead-Letter Queue
# ---------------------------------------------------------------------------

# DLQ: receives messages that fail processing after maxReceiveCount attempts
resource "aws_sqs_queue" "order_dlq" {
  name                      = "${local.name_prefix}-orders-dlq.fifo"
  fifo_queue                = true
  content_based_deduplication = true
  message_retention_seconds = 1209600   # 14 days — enough time to inspect failures
  tags = { Name = "${local.name_prefix}-orders-dlq" }
}

resource "aws_sqs_queue" "order_queue" {
  name                        = "${local.name_prefix}-orders.fifo"
  fifo_queue                  = true
  content_based_deduplication = true
  visibility_timeout_seconds  = 30    # must be >= Lambda timeout

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.order_dlq.arn
    maxReceiveCount     = 3           # retry 3x before sending to DLQ
  })

  tags = { Name = "${local.name_prefix}-orders" }
}

# SQS Queue Policy — allow Lambda to receive messages
resource "aws_sqs_queue_policy" "order_queue" {
  queue_url = aws_sqs_queue.order_queue.id
  policy    = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.order_queue.arn
    }]
  })
}

# ---------------------------------------------------------------------------
# IAM — Order Intake Lambda Role
# ---------------------------------------------------------------------------

resource "aws_iam_role" "order_intake" {
  name = "${local.name_prefix}-intake-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "intake_logs" {
  role       = aws_iam_role.order_intake.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "intake_sqs" {
  role = aws_iam_role.order_intake.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["sqs:SendMessage"]
      Resource = aws_sqs_queue.order_queue.arn
    }]
  })
}

# ---------------------------------------------------------------------------
# IAM — Order Processor Lambda Role
# ---------------------------------------------------------------------------

resource "aws_iam_role" "order_processor" {
  name = "${local.name_prefix}-processor-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "processor_logs" {
  role       = aws_iam_role.order_processor.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "processor_permissions" {
  role = aws_iam_role.order_processor.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.order_queue.arn
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem"]
        Resource = aws_dynamodb_table.orders.arn
      },
      {
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = aws_sns_topic.order_notifications.arn
      },
    ]
  })
}

# ---------------------------------------------------------------------------
# Lambda packaging
# ---------------------------------------------------------------------------

data "archive_file" "order_intake" {
  type        = "zip"
  source_file = "${path.module}/../lambda/order_intake/handler.py"
  output_path = "${path.module}/builds/order_intake.zip"
}

data "archive_file" "order_processor" {
  type        = "zip"
  source_file = "${path.module}/../lambda/order_processor/handler.py"
  output_path = "${path.module}/builds/order_processor.zip"
}

# ---------------------------------------------------------------------------
# CloudWatch Log Groups
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "order_intake" {
  name              = "/aws/lambda/${local.name_prefix}-order-intake"
  retention_in_days = 14
}

resource "aws_cloudwatch_log_group" "order_processor" {
  name              = "/aws/lambda/${local.name_prefix}-order-processor"
  retention_in_days = 14
}

# ---------------------------------------------------------------------------
# Lambda — Order Intake
# ---------------------------------------------------------------------------

resource "aws_lambda_function" "order_intake" {
  function_name    = "${local.name_prefix}-order-intake"
  filename         = data.archive_file.order_intake.output_path
  source_code_hash = data.archive_file.order_intake.output_base64sha256
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  role             = aws_iam_role.order_intake.arn
  timeout          = 10

  environment {
    variables = {
      ORDER_QUEUE_URL = aws_sqs_queue.order_queue.url
    }
  }

  depends_on = [aws_cloudwatch_log_group.order_intake]
}

# ---------------------------------------------------------------------------
# Lambda — Order Processor
# ---------------------------------------------------------------------------

resource "aws_lambda_function" "order_processor" {
  function_name    = "${local.name_prefix}-order-processor"
  filename         = data.archive_file.order_processor.output_path
  source_code_hash = data.archive_file.order_processor.output_base64sha256
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  role             = aws_iam_role.order_processor.arn
  timeout          = 30   # must be <= SQS visibility timeout

  environment {
    variables = {
      ORDERS_TABLE  = aws_dynamodb_table.orders.name
      SNS_TOPIC_ARN = aws_sns_topic.order_notifications.arn
    }
  }

  depends_on = [aws_cloudwatch_log_group.order_processor]
}

# SQS → Lambda event source mapping (with partial batch failure reporting)
resource "aws_lambda_event_source_mapping" "sqs_to_processor" {
  event_source_arn                   = aws_sqs_queue.order_queue.arn
  function_name                      = aws_lambda_function.order_processor.arn
  batch_size                         = 10
  function_response_types            = ["ReportBatchItemFailures"]  # partial batch retry
  maximum_batching_window_in_seconds = 5
}

# ---------------------------------------------------------------------------
# API Gateway — HTTP API (v2) fronting order-intake Lambda
# ---------------------------------------------------------------------------

resource "aws_apigatewayv2_api" "orders" {
  name          = "${local.name_prefix}-orders-api"
  protocol_type = "HTTP"
  description   = "Event-driven order intake API"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.orders.id
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.order_intake.arn
  }
}

resource "aws_apigatewayv2_integration" "order_intake" {
  api_id             = aws_apigatewayv2_api.orders.id
  integration_type   = "AWS_PROXY"
  integration_uri    = aws_lambda_function.order_intake.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "post_order" {
  api_id    = aws_apigatewayv2_api.orders.id
  route_key = "POST /orders"
  target    = "integrations/${aws_apigatewayv2_integration.order_intake.id}"
}

resource "aws_lambda_permission" "apigw_invoke_intake" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.order_intake.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.orders.execution_arn}/*/*"
}

# ---------------------------------------------------------------------------
# CloudWatch Alarm — DLQ depth (messages stuck in DLQ = processing failures)
# ---------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "dlq_depth" {
  alarm_name          = "${local.name_prefix}-dlq-depth"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ApproximateNumberOfMessagesVisible"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "Orders are failing processing and landing in DLQ"
  alarm_actions       = [aws_sns_topic.order_notifications.arn]

  dimensions = { QueueName = aws_sqs_queue.order_dlq.name }
}
