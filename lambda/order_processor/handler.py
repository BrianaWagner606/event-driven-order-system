"""
Order Processor Lambda
Triggered by SQS FIFO queue. Processes each order: persists to DynamoDB,
publishes confirmation to SNS, and handles partial batch failures.
"""
import json
import os
import logging
import boto3
from datetime import datetime, timezone
from decimal import Decimal

logger = logging.getLogger()
logger.setLevel(logging.INFO)

dynamodb = boto3.resource("dynamodb")
sns      = boto3.client("sns")

TABLE_NAME   = os.environ["ORDERS_TABLE"]
SNS_TOPIC_ARN= os.environ["SNS_TOPIC_ARN"]

table = dynamodb.Table(TABLE_NAME)


def process_order(order: dict) -> None:
    """Persist order to DynamoDB and publish SNS notification."""
    order["status"]       = "CONFIRMED"
    order["processed_at"] = datetime.now(timezone.utc).isoformat()
    # DynamoDB requires Decimal for floats
    order["total_amount"] = Decimal(str(order["total_amount"]))

    table.put_item(Item=order)

    # SNS fan-out: email/webhook subscribers notified of confirmation
    sns.publish(
        TopicArn = SNS_TOPIC_ARN,
        Subject  = f"Order Confirmed: {order['order_id']}",
        Message  = json.dumps({
            "order_id":    order["order_id"],
            "customer_id": order["customer_id"],
            "total":       str(order["total_amount"]),
            "status":      "CONFIRMED",
        }),
    )

    logger.info({"order_id": order["order_id"], "action": "order_confirmed"})


def lambda_handler(event, context):
    """
    SQS batch processing with partial failure support.
    Returns itemIdentifier for any messages that failed so SQS
    retries only those — not the whole batch.
    """
    batch_item_failures = []

    for record in event["Records"]:
        message_id = record["messageId"]
        try:
            order = json.loads(record["body"])
            process_order(order)
        except Exception as exc:
            logger.error({"message_id": message_id, "error": str(exc)})
            batch_item_failures.append({"itemIdentifier": message_id})

    return {"batchItemFailures": batch_item_failures}
