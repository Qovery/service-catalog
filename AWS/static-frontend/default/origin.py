"""Read-only preview origin; publication happens independently through CI."""

import base64
import os
import re

import boto3
from botocore.exceptions import ClientError

s3 = boto3.client("s3")
MAX_BYTES = 4 * 1024 * 1024
SEGMENT = re.compile(r"[a-zA-Z0-9_.@~-]+")
HASHED_ASSET = re.compile(r"^assets/.+-[a-zA-Z0-9_-]{8,}\.[a-zA-Z0-9]+$")


def response(status, body="", headers=None, binary=False):
    return {
        "statusCode": status,
        "headers": {
            "x-content-type-options": "nosniff",
            "cache-control": "no-store",
            **(headers or {}),
        },
        "body": body,
        "isBase64Encoded": binary,
    }


def handle(event, _context):
    method = event.get("requestContext", {}).get("http", {}).get("method")
    if method not in ("GET", "HEAD"):
        return response(405, headers={"allow": "GET, HEAD"})
    path = event.get("rawPath", "/").strip("/")
    segments = path.split("/") if path else []
    if len(path) > 1024 or any(
        not SEGMENT.fullmatch(s) or s.startswith(".") for s in segments
    ):
        return response(404)
    if path.lower().endswith(".map"):
        return response(404)
    if not segments or (not path.startswith("assets/") and "." not in segments[-1]):
        path = "index.html"
    args = {
        "Bucket": os.environ["BUCKET"],
        "ExpectedBucketOwner": os.environ["OWNER"],
        "Key": f'{os.environ["PREFIX"]}/{path}',
    }
    try:
        obj = s3.get_object(**args) if method == "GET" else s3.head_object(**args)
        if method == "GET":
            with obj["Body"] as stream:
                if obj["ContentLength"] > MAX_BYTES:
                    return response(413)
                body = base64.b64encode(stream.read()).decode("ascii")
        else:
            body = ""
    except ClientError as exc:
        code = exc.response["Error"]["Code"]
        if code in ("AccessDenied", "403", "404", "NoSuchKey", "NotFound"):
            return response(503 if path == "index.html" else 404)
        return response(502)
    cache = "public, max-age=31536000, immutable" if HASHED_ASSET.fullmatch(path) else "no-cache"
    return response(
        200,
        body,
        {"content-type": obj.get("ContentType", "application/octet-stream"),
         "cache-control": cache},
        binary=method == "GET",
    )
