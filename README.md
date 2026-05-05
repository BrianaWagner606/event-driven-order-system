# Event-Driven Order Processing System

A fully serverless, event-driven order processing pipeline on AWS. Orders arrive via API Gateway, are asynchronously queued in SQS FIFO, processed by a second Lambda, persisted to DynamoDB, and confirmed via SNS — all without any servers or polling loops.

## Architecture

```
[Client]
    │ POST /orders
    ▼
[API Gateway HTTP API]
    │ Lambda proxy integration
    ▼
[Lambda: order-intake]   ← validates order, assigns order_id, enqueues
    │ MessageGroupId = customer_id (ordering per customer)
    │ MessageDeduplicationId = order_id (idempotency)
    ▼
[SQS FIFO Queue]
    │ batch_size=10, partial batch failure reporting
    │ visibility_timeout=30s
    │ maxReceiveCount=3 → then →
    ├──────────────────────┐
    ▼                      ▼
[Lambda: order-processor] [SQS Dead-Letter Queue]
    │ processes order      CloudWatch alarm triggers
    ├── DynamoDB PutItem   if any message lands here
    └── SNS Publish
              │
              ▼
        [Email / Webhook subscribers]
```

## Event Flow

1. `POST /orders` arrives at API Gateway
2. `order-intake` Lambda validates payload, assigns UUID, calculates total
3. Order sent to **SQS FIFO** — FIFO guarantees per-customer ordering; deduplication prevents duplicate orders
4. **SQS triggers** `order-processor` Lambda in batches of up to 10
5. Processor persists order to **DynamoDB** (status=CONFIRMED) and publishes to **SNS**
6. If processing fails 3 times, message moves to **DLQ** — CloudWatch alarm fires

## What This Demonstrates

- **Decoupled architecture** — intake and processing are independent; intake never blocks on DB writes
- **SQS FIFO** — strict ordering per customer via `MessageGroupId`; exactly-once delivery via `MessageDeduplicationId`
- **Dead-letter queue** — failed orders isolated for inspection without losing data; CloudWatch alarm on DLQ depth
- **Partial batch failure** — `ReportBatchItemFailures` lets SQS retry only failed records in a batch, not the whole batch
- **Least-privilege IAM** — intake role: `sqs:SendMessage` only; processor role: `sqs:ReceiveMessage/DeleteMessage`, `dynamodb:PutItem`, `sns:Publish` only
- **DynamoDB GSI** — `customer-orders-index` enables efficient queries by customer + time range
- **Point-in-time recovery** — DynamoDB PITR enabled (restore to any second in the last 35 days)
- **Idempotent processor** — `PutItem` with `order_id` partition key is safe to retry

## Technologies

![Python](https://img.shields.io/badge/Python-3.12-3776AB?style=flat&logo=python&logoColor=white)
![AWS Lambda](https://img.shields.io/badge/Lambda-FF9900?style=flat&logo=aws-lambda&logoColor=white)
![SQS](https://img.shields.io/badge/SQS_FIFO-FF9900?style=flat&logo=amazon-aws&logoColor=white)
![DynamoDB](https://img.shields.io/badge/DynamoDB-4053D6?style=flat&logo=amazon-dynamodb&logoColor=white)
![Terraform](https://img.shields.io/badge/Terraform-7B42BC?style=flat&logo=terraform&logoColor=white)

## Deploy

```bash
# 1. Create terraform.tfvars
echo 'alert_email = "your@email.com"' > terraform/terraform.tfvars

# 2. Deploy
cd terraform/
terraform init
terraform apply

# 3. Submit a test order (from Terraform output)
terraform output test_command | bash
```

## File Structure

```
event-driven-order-system/
├── lambda/
│   ├── order_intake/
│   │   └── handler.py    # validates, assigns order_id, enqueues to SQS FIFO
│   └── order_processor/
│       └── handler.py    # consumes SQS, writes DynamoDB, publishes SNS
└── terraform/
    ├── providers.tf
    ├── variables.tf
    ├── main.tf           # API GW, Lambda x2, SQS FIFO + DLQ, DynamoDB, SNS, IAM, CloudWatch
    └── outputs.tf        # API endpoint, test curl command, queue URLs
```

## Tear Down

```bash
cd terraform && terraform destroy
```
