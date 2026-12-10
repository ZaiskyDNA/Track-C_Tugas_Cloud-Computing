"""Uji unit handler dengan DynamoDB tiruan (moto). Tidak memakai akun AWS."""

import json
import os
import sys
from unittest import mock

import boto3
import pytest
from botocore.exceptions import ClientError
from moto import mock_aws

os.environ.setdefault("AWS_DEFAULT_REGION", "ap-southeast-1")
os.environ.setdefault("AWS_ACCESS_KEY_ID", "testing")
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "testing")
os.environ["TABLE_NAME"] = "Loans"
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "src", "loans"))

import handler  # noqa: E402

SAMPLE = {
    "equipmentName": "Osiloskop Rigol DS1054Z",
    "borrowerName": "Budi Santoso",
    "borrowerId": "512345",
    "loanDate": "2026-12-10",
    "dueDate": "2026-12-13",
}


@pytest.fixture(autouse=True)
def table():
    with mock_aws():
        ddb = boto3.resource("dynamodb", region_name="ap-southeast-1")
        ddb.create_table(
            TableName="Loans",
            KeySchema=[{"AttributeName": "loanId", "KeyType": "HASH"}],
            AttributeDefinitions=[{"AttributeName": "loanId", "AttributeType": "S"}],
            BillingMode="PAY_PER_REQUEST",
        )
        handler._table = None
        yield
        handler._table = None


def call(route, body=None, loan_id=None, email="tester@example.com", raw=None):
    event = {
        "routeKey": route,
        "requestContext": {"authorizer": {"jwt": {"claims": {"email": email}}}},
    }
    if raw is not None:
        event["body"] = raw
    elif body is not None:
        event["body"] = json.dumps(body)
    if loan_id:
        event["pathParameters"] = {"loanId": loan_id}
    res = handler.lambda_handler(event, None)
    return res["statusCode"], (json.loads(res["body"]) if res["body"] else None)


def create():
    status, item = call("POST /loans", SAMPLE)
    assert status == 201
    return item


def test_crud_lengkap():
    created = create()
    assert created["status"] == "DIPINJAM"
    assert created["createdBy"] == "tester@example.com"
    loan_id = created["loanId"]

    status, item = call("GET /loans/{loanId}", loan_id=loan_id)
    assert status == 200 and item["borrowerName"] == "Budi Santoso"

    status, item = call("PUT /loans/{loanId}", {"status": "DIKEMBALIKAN"}, loan_id)
    assert status == 200 and item["status"] == "DIKEMBALIKAN"
    assert item["updatedBy"] == "tester@example.com"

    status, listing = call("GET /loans")
    assert status == 200 and listing["count"] == 1

    status, body = call("DELETE /loans/{loanId}", loan_id=loan_id)
    assert status == 204 and body is None

    status, _ = call("GET /loans/{loanId}", loan_id=loan_id)
    assert status == 404


def test_health():
    status, body = call("GET /health")
    assert status == 200 and body["database"] == "connected"


@pytest.mark.parametrize("payload, pesan", [
    ({"equipmentName": "Multimeter"}, "borrowerName"),
    (dict(SAMPLE, dueDate="2026-12-01"), "dueDate tidak boleh"),
    (dict(SAMPLE, loanDate="10-12-2026"), "YYYY-MM-DD"),
    (dict(SAMPLE, status="HILANG"), "status harus"),
    (dict(SAMPLE, borrowerId="9" * 21), "maksimal 20"),
    (dict(SAMPLE, borrowerName=123), "teks"),
])
def test_validasi_create(payload, pesan):
    status, body = call("POST /loans", payload)
    assert status == 400
    assert pesan in body["message"]


def test_body_bukan_json():
    status, body = call("POST /loans", raw="{rusak")
    assert status == 400 and "JSON" in body["message"]


def test_update_validasi_silang_tanggal():
    loan_id = create()["loanId"]
    status, body = call("PUT /loans/{loanId}", {"dueDate": "2026-12-01"}, loan_id)
    assert status == 400 and "dueDate" in body["message"]


def test_update_tanpa_field_valid():
    loan_id = create()["loanId"]
    status, _ = call("PUT /loans/{loanId}", {"loanId": "palsu"}, loan_id)
    assert status == 400


def test_update_dan_delete_id_tidak_ada():
    assert call("PUT /loans/{loanId}", {"status": "TERLAMBAT"}, "tidak-ada")[0] == 404
    assert call("DELETE /loans/{loanId}", loan_id="tidak-ada")[0] == 404


def test_route_tidak_dikenal():
    assert call("PATCH /loans")[0] == 404


def test_error_database_tidak_membocorkan_detail():
    err = ClientError({"Error": {"Code": "AccessDeniedException", "Message": "arn:aws:iam::rahasia"}}, "GetItem")
    with mock.patch.object(handler, "get_table") as tbl:
        tbl.return_value.get_item.side_effect = err
        status, body = call("GET /loans/{loanId}", loan_id="x")
    assert status == 503
    assert "arn" not in body["message"]
