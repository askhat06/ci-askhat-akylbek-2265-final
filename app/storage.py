"""Object storage for attachments: local directory, Amazon S3 or Google Cloud Storage.

Credentials are never read here: boto3 and google-cloud-storage use their
default chains (instance role / service account / env), which is what the
project requires. boto3 also honours AWS_ENDPOINT_URL (moto, MinIO...).

All keys the app writes live under one prefix (STORAGE_PREFIX, default
"attachments/"), so the cloud IAM policy can grant access to that prefix only.
"""

from datetime import timedelta
from pathlib import Path


class LocalStorage:
    def __init__(self, directory: str, prefix: str = ""):
        self.root = Path(directory)
        self.prefix = prefix
        self.root.mkdir(parents=True, exist_ok=True)

    def put(self, key: str, data: bytes, content_type: str) -> None:
        path = self.root / key
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def get(self, key: str) -> bytes:
        return (self.root / key).read_bytes()

    def check(self) -> bool:
        return self.root.is_dir()

    def signed_url(self, key: str, ttl: int) -> str | None:
        return None  # no signing locally: the API streams the file itself


class S3Storage:
    def __init__(self, bucket: str, prefix: str = ""):
        import boto3

        self.bucket = bucket
        self.prefix = prefix
        self.client = boto3.client("s3")

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.client.put_object(Bucket=self.bucket, Key=key, Body=data, ContentType=content_type)

    def get(self, key: str) -> bytes:
        return self.client.get_object(Bucket=self.bucket, Key=key)["Body"].read()

    def check(self) -> bool:
        try:
            self.client.head_bucket(Bucket=self.bucket)
            return True
        except Exception:
            return False

    def signed_url(self, key: str, ttl: int) -> str | None:
        return self.client.generate_presigned_url(
            "get_object", Params={"Bucket": self.bucket, "Key": key}, ExpiresIn=ttl
        )


class GCSStorage:
    def __init__(self, bucket: str, prefix: str = ""):
        from google.cloud import storage

        self.prefix = prefix
        self.bucket = storage.Client().bucket(bucket)

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.bucket.blob(key).upload_from_string(data, content_type=content_type)

    def get(self, key: str) -> bytes:
        return self.bucket.blob(key).download_as_bytes()

    def check(self) -> bool:
        """Object-level probe inside our prefix.

        bucket.exists() needs storage.buckets.get, which the least-privilege
        role (objectUser on attachments/ only) does not have. A HEAD on a key
        under the prefix answers 404 (= reachable and allowed) or raises 403.
        """
        try:
            self.bucket.blob(f"{self.prefix}.readyz").exists()
            return True
        except Exception:
            return False

    def signed_url(self, key: str, ttl: int) -> str | None:
        """V4 signed URL without a key file: signs through the IAM Credentials API.

        Needs roles/iam.serviceAccountTokenCreator for the node service account
        on itself (granted in Terraform) and iamcredentials.googleapis.com.
        """
        import google.auth
        from google.auth.transport.requests import Request

        credentials, _ = google.auth.default()
        if not credentials.valid:
            credentials.refresh(Request())
        return self.bucket.blob(key).generate_signed_url(
            version="v4",
            expiration=timedelta(seconds=ttl),
            method="GET",
            service_account_email=getattr(credentials, "service_account_email", None),
            access_token=credentials.token,
        )


def make_storage(backend: str, bucket: str, prefix: str = ""):
    return {"local": LocalStorage, "s3": S3Storage, "gcs": GCSStorage}[backend](bucket, prefix)
