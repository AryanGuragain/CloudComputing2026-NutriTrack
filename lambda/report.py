"""Creates a report file in S3, records it in DynamoDB and lists past reports."""
import os
from datetime import datetime, timezone
from decimal import Decimal

import boto3
from botocore.config import Config

s3 = boto3.client("s3", config=Config(signature_version="s3v4"))
table = boto3.resource("dynamodb").Table(os.environ["TABLE"])
BUCKET = os.environ["BUCKET"]


def link(key):
    """A private download link that works for 15 minutes."""
    return s3.generate_presigned_url(
        "get_object", ExpiresIn=900,
        Params={"Bucket": BUCKET, "Key": key, "ResponseContentDisposition": "attachment"})


def create(items, totals):
    now = datetime.now(timezone.utc).isoformat()
    key = "reports/" + now.replace(":", "-") + ".txt"
    lines = ["NutriTrack daily report", "Created (UTC): " + now[:19], "", "Foods:"]
    lines += [f"- {i['food']}: {i['grams']} g" for i in items]
    lines += ["", "Totals:"] + [f"- {name}: {value}" for name, value in totals.items()]
    s3.put_object(Bucket=BUCKET, Key=key, Body="\n".join(lines).encode(), ContentType="text/plain")
    table.put_item(Item={"pk": "report", "created": now, "file": key,
                         "calories": Decimal(str(totals["calories"]))})
    return {"url": link(key)}


def history():
    rows = table.query(KeyConditionExpression="pk = :p", ExpressionAttributeValues={":p": "report"},
                       ScanIndexForward=False, Limit=10)["Items"]
    return [{"created": r["created"], "calories": float(r["calories"]), "url": link(r["file"])}
            for r in rows]


def handler(event, context):
    if event.get("action") == "create":
        return create(event["items"], event["totals"])
    return history()
