"""
Lambda handler untuk API Peminjaman Alat Laboratorium (Track C, serverless).

Satu fungsi menangani seluruh route. Routing memakai `routeKey` dari
API Gateway HTTP API (payload format 2.0), misalnya "POST /loans" atau
"GET /loans/{loanId}". Autentikasi sudah divalidasi oleh JWT authorizer
API Gateway sebelum request sampai ke fungsi ini; identitas pengguna
dibaca dari klaim token di requestContext.
"""

import base64
import json
import logging
import os
import uuid
from datetime import datetime, timezone
from decimal import Decimal

import boto3
from botocore.exceptions import BotoCoreError, ClientError

TABLE_NAME = os.environ.get("TABLE_NAME", "Loans")

REQUIRED_FIELDS = ("equipmentName", "borrowerName", "borrowerId", "loanDate", "dueDate")
UPDATABLE_FIELDS = REQUIRED_FIELDS + ("status",)
VALID_STATUS = ("DIPINJAM", "DIKEMBALIKAN", "TERLAMBAT")
MAX_LENGTH = {"equipmentName": 100, "borrowerName": 100, "borrowerId": 20}
LIST_LIMIT = 100

logger = logging.getLogger()
logger.setLevel(logging.INFO)

_table = None


def get_table():
    global _table
    if _table is None:
        _table = boto3.resource("dynamodb").Table(TABLE_NAME)
    return _table


def _json_default(value):
    if isinstance(value, Decimal):
        return int(value) if value % 1 == 0 else float(value)
    raise TypeError(f"Tipe tidak dapat diserialisasi: {type(value)}")


def response(status_code, body=None):
    return {
        "statusCode": status_code,
        "headers": {"Content-Type": "application/json"},
        "body": json.dumps(body, default=_json_default) if body is not None else "",
    }


def _now():
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def _log(level, message, **fields):
    logger.log(level, json.dumps({"message": message, **fields}, default=str))


def _caller(event):
    """Email/sub pengguna dari klaim JWT Cognito (kosong bila route publik)."""
    claims = (
        event.get("requestContext", {})
        .get("authorizer", {})
        .get("jwt", {})
        .get("claims", {})
    )
    return claims.get("email") or claims.get("username") or claims.get("sub") or "anonim"


def _parse_body(event):
    raw = event.get("body") or "{}"
    if event.get("isBase64Encoded"):
        raw = base64.b64decode(raw).decode("utf-8")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return None, "Body bukan JSON yang valid"
    if not isinstance(data, dict):
        return None, "Body harus berupa objek JSON"
    return data, None


def _valid_date(value):
    try:
        datetime.strptime(value, "%Y-%m-%d")
        return True
    except (TypeError, ValueError):
        return False


def _validate(data, partial=False):
    if not partial:
        missing = [f for f in REQUIRED_FIELDS if not data.get(f)]
        if missing:
            return "Field wajib belum diisi: " + ", ".join(missing)
    for field, limit in MAX_LENGTH.items():
        if field in data:
            if not isinstance(data[field], str) or not data[field].strip():
                return f"{field} harus berupa teks yang tidak kosong"
            if len(data[field]) > limit:
                return f"{field} maksimal {limit} karakter"
    for field in ("loanDate", "dueDate"):
        if field in data and not _valid_date(data[field]):
            return f"{field} harus berformat YYYY-MM-DD"
    if "loanDate" in data and "dueDate" in data and data["dueDate"] < data["loanDate"]:
        return "dueDate tidak boleh lebih awal dari loanDate"
    if "status" in data and data["status"] not in VALID_STATUS:
        return "status harus salah satu dari: " + ", ".join(VALID_STATUS)
    return None


def _not_found(loan_id):
    return response(404, {"message": f"Peminjaman {loan_id} tidak ditemukan"})


# --------------------------------------------------------------- operasi CRUD

def create_loan(event):
    data, err = _parse_body(event)
    if err:
        return response(400, {"message": err})
    err = _validate(data)
    if err:
        return response(400, {"message": err})

    timestamp = _now()
    item = {f: data[f].strip() for f in REQUIRED_FIELDS}
    item.update({
        "loanId": str(uuid.uuid4()),
        "status": data.get("status", "DIPINJAM"),
        "createdBy": _caller(event),
        "createdAt": timestamp,
        "updatedAt": timestamp,
    })
    if item["status"] not in VALID_STATUS:
        return response(400, {"message": "status harus salah satu dari: " + ", ".join(VALID_STATUS)})

    get_table().put_item(Item=item, ConditionExpression="attribute_not_exists(loanId)")
    _log(logging.INFO, "loan_created", loanId=item["loanId"], by=item["createdBy"])
    return response(201, item)


def list_loans(event):
    items, kwargs = [], {}
    while len(items) < LIST_LIMIT:
        result = get_table().scan(**kwargs)
        items.extend(result.get("Items", []))
        if "LastEvaluatedKey" not in result:
            break
        kwargs["ExclusiveStartKey"] = result["LastEvaluatedKey"]
    items = sorted(items, key=lambda i: i.get("createdAt", ""), reverse=True)[:LIST_LIMIT]
    return response(200, {"count": len(items), "items": items})


def get_loan(event, loan_id):
    item = get_table().get_item(Key={"loanId": loan_id}).get("Item")
    if not item:
        return _not_found(loan_id)
    return response(200, item)


def update_loan(event, loan_id):
    data, err = _parse_body(event)
    if err:
        return response(400, {"message": err})
    changes = {k: v for k, v in data.items() if k in UPDATABLE_FIELDS}
    if not changes:
        return response(400, {"message": "Tidak ada field yang dapat diperbarui"})
    err = _validate(changes, partial=True)
    if err:
        return response(400, {"message": err})

    table = get_table()
    # Validasi silang tanggal bila hanya salah satu yang diubah.
    if ("loanDate" in changes) != ("dueDate" in changes):
        current = table.get_item(Key={"loanId": loan_id}).get("Item")
        if not current:
            return _not_found(loan_id)
        merged = {"loanDate": current["loanDate"], "dueDate": current["dueDate"], **changes}
        if merged["dueDate"] < merged["loanDate"]:
            return response(400, {"message": "dueDate tidak boleh lebih awal dari loanDate"})

    changes = {k: v.strip() if isinstance(v, str) else v for k, v in changes.items()}
    changes["updatedAt"] = _now()
    changes["updatedBy"] = _caller(event)
    names = {f"#{k}": k for k in changes}
    values = {f":{k}": v for k, v in changes.items()}
    expression = "SET " + ", ".join(f"#{k} = :{k}" for k in changes)

    try:
        result = table.update_item(
            Key={"loanId": loan_id},
            UpdateExpression=expression,
            ExpressionAttributeNames=names,
            ExpressionAttributeValues=values,
            ConditionExpression="attribute_exists(loanId)",
            ReturnValues="ALL_NEW",
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return _not_found(loan_id)
        raise
    _log(logging.INFO, "loan_updated", loanId=loan_id, fields=sorted(changes))
    return response(200, result["Attributes"])


def delete_loan(event, loan_id):
    try:
        get_table().delete_item(
            Key={"loanId": loan_id},
            ConditionExpression="attribute_exists(loanId)",
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return _not_found(loan_id)
        raise
    _log(logging.INFO, "loan_deleted", loanId=loan_id, by=_caller(event))
    return response(204)


def health(event):
    """Route publik: memastikan Lambda bisa membaca tabel DynamoDB."""
    get_table().get_item(Key={"loanId": "__health__"})
    return response(200, {"status": "ok", "database": "connected", "time": _now()})


# ---------------------------------------------------------------- entry point

ROUTES = {
    "GET /health": lambda e, _id: health(e),
    "POST /loans": lambda e, _id: create_loan(e),
    "GET /loans": lambda e, _id: list_loans(e),
    "GET /loans/{loanId}": get_loan,
    "PUT /loans/{loanId}": update_loan,
    "DELETE /loans/{loanId}": delete_loan,
}


def lambda_handler(event, context):
    route = event.get("routeKey", "")
    loan_id = (event.get("pathParameters") or {}).get("loanId")
    handler = ROUTES.get(route)
    if handler is None:
        return response(404, {"message": f"Route tidak dikenal: {route}"})

    try:
        return handler(event, loan_id)
    except (ClientError, BotoCoreError) as exc:
        code = getattr(exc, "response", {}).get("Error", {}).get("Code", type(exc).__name__)
        _log(logging.ERROR, "database_error", route=route, code=code, error=str(exc))
        return response(503 if code in ("AccessDeniedException", "ResourceNotFoundException") else 500,
                        {"message": "Gagal mengakses database, coba lagi nanti"})
