"""Runs when a file is uploaded to s3://<bucket>/uploads/<userId>/<noteId>/<fileName>.

Reads the object's metadata and marks the note as processed in DynamoDB.
"""
import datetime
import os
import urllib.parse

import boto3

s3 = boto3.client("s3")
table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])


def handler(event, context):
    for record in event.get("Records", []):
        bucket = record["s3"]["bucket"]["name"]
        key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])

        parts = key.split("/", 3)
        if len(parts) != 4 or parts[0] != "uploads":
            print(f"Skipping unexpected key: {key}")
            continue
        _, user_id, note_id, file_name = parts

        head = s3.head_object(Bucket=bucket, Key=key)

        table.update_item(
            Key={"userId": user_id, "noteId": note_id},
            UpdateExpression=(
                "SET fileName = :f, s3Key = :k, sizeBytes = :s, "
                "contentType = :c, #st = :st, processedAt = :p"
            ),
            ExpressionAttributeNames={"#st": "status"},
            ExpressionAttributeValues={
                ":f": file_name,
                ":k": key,
                ":s": head["ContentLength"],
                ":c": head.get("ContentType", "application/octet-stream"),
                ":st": "processed",
                ":p": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            },
        )
        print(f"Processed {key} ({head['ContentLength']} bytes)")

    return {"ok": True}
