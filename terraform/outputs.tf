output "api_endpoint" {
  description = "POST /orders endpoint — submit orders here"
  value       = "${aws_apigatewayv2_api.orders.api_endpoint}/orders"
}

output "order_queue_url" {
  description = "SQS FIFO queue URL"
  value       = aws_sqs_queue.order_queue.url
}

output "dlq_url" {
  description = "Dead-letter queue URL — check here for failed orders"
  value       = aws_sqs_queue.order_dlq.url
}

output "orders_table" {
  description = "DynamoDB orders table name"
  value       = aws_dynamodb_table.orders.name
}

output "sns_topic_arn" {
  description = "SNS topic ARN for order notifications"
  value       = aws_sns_topic.order_notifications.arn
}

output "test_command" {
  description = "Example curl command to submit a test order"
  value       = <<-EOT
    curl -X POST ${aws_apigatewayv2_api.orders.api_endpoint}/orders \
      -H "Content-Type: application/json" \
      -d '{
        "customer_id": "cust-123",
        "items": [
          {"product_id": "prod-abc", "quantity": 2, "unit_price": 29.99},
          {"product_id": "prod-xyz", "quantity": 1, "unit_price": 9.99}
        ]
      }'
  EOT
}
