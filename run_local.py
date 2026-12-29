"""Run NutriTrack on your laptop with imitation S3 and DynamoDB. No AWS account is used."""
import json, os, sys

os.environ.update(AWS_ENDPOINT_URL="http://127.0.0.1:5001", AWS_DEFAULT_REGION="us-east-1",
                  AWS_ACCESS_KEY_ID="test", AWS_SECRET_ACCESS_KEY="test", AWS_SESSION_TOKEN="test",
                  BUCKET="local-reports", TABLE="local-reports", REPORT_FUNCTION="local")
here = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.join(here, "app"), os.path.join(here, "lambda")]

import boto3
from moto.server import ThreadedMotoServer

ThreadedMotoServer(port=5001, verbose=False).start()
boto3.client("s3").create_bucket(Bucket="local-reports")
boto3.client("dynamodb").create_table(
    TableName="local-reports", BillingMode="PAY_PER_REQUEST",
    KeySchema=[{"AttributeName": "pk", "KeyType": "HASH"}, {"AttributeName": "created", "KeyType": "RANGE"}],
    AttributeDefinitions=[{"AttributeName": "pk", "AttributeType": "S"}, {"AttributeName": "created", "AttributeType": "S"}])

import app, report
app.run_lambda = lambda payload: report.handler(json.loads(json.dumps(payload)), None)  # stands in for Lambda
print("Open http://127.0.0.1:5000")
app.app.run(port=5000)