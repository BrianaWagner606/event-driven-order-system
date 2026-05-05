"""
Order Intake Lambda
Receives HTTP POST /orders from API Gateway, validates the payload,
and enqueues the order to SQS FIFO for asynchronous processing.
"""
import json
import os
import uuid
import logging
import boto3
from datetime import datetime, timezone

logger = logging.getLogger()
logger.setLevel(logging.INFO)

sqs = boto3.client("sqs")
QUEUE_URL = os.environ["ORDER_QUEUE_URL"]


def validate_order(body: dict) -> list[str]:
    """Return list of validation errors, or empty list if valid."""
    errors = []
    if "customer_id" not in body:
        errors.append("customer_id is required")
    if "items" not in body or not isinstance(body["items"], list) or len(body["items"]) == 0:
        errors.append("items must be a non-empty list")
    for i, item in enumerate(body.get("items", [])):
        if "product_id" not in item:
            errors.append(f"items[{i}].product_id is required")
        if "quantity" not in item or not isinstance(item["quantity"], int) or item["quantity"] < 1:
            errors.append(f"items[{i}].quantity must be a positive integer")
        if "unit_price" not in item or not isinstance(item["unit_price"], (int, float)) or item["unit_price"] <= 0:
            errors.append(f"items[{i}].unit_price must be a positive number")
    return errors


def lambda_handler(event, context):
    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return {"statusCode": 400, "body": json.dumps({"error": "Invalid JSON"})}

    errors = validate_order(body)
    if errors:
        return {"statusCode": 400, "body": json.dumps({"errors": errors})}

    order_id = str(uuid.uuid4())
    total_amount = sum(
        item["quantity"] * item["unit_price"]
        for item in body["items"]
    )

    order = {
        "order_id":     order_id,
        "customer_id":  body["customer_id"],
        "items":        body["items"],
        "total_amount": round(total_amount, 2),
        "status":       "PENDING",
        "created_at":   datetime.now(timezone.utc).isoformat(),
    }

    # SQS FIFO — MessageGroupId ensures ordering per customer
    sqs.send_message(
        QueueUrl              = QUEUE_URL,
        MessageBody           = json.dumps(order),
        MessageGroupId        = body["customer_id"],
        MessageDeduplicationId= order_id,  # idempotency: same order_id = dedup
    )

    logger.info({"order_id": order_id, "customer_id": body["customer_id"],
                 "total": total_amount, "action": "order_enqueued"})

    return {
        "statusCode": 201,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps({
            "order_id": order_id,
            "status":   "PENDING",
            "message":  "Order accepted and queued for processing",
        }),
    }
