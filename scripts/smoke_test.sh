#!/usr/bin/env bash
# Uji fungsional end-to-end seluruh endpoint lewat API Gateway.
# Output disimpan di evidence/smoke-test.txt (token & ID akun disamarkan).
source "$(dirname "$0")/lib.sh"
load_outputs
start_evidence smoke-test

TOKEN=$(get_token)
echo "API: $ApiUrl"; echo "Login Cognito sebagai $TEST_EMAIL -> ID token diperoleh"; echo

echo "-- 1. Health (publik)"
req GET /health;                                         expect 200 "$STATUS" "GET /health"

echo; echo "-- 2. Create"
req POST /loans '{"equipmentName":"Osiloskop Rigol DS1054Z","borrowerName":"Budi Santoso","borrowerId":"512345","loanDate":"2026-12-10","dueDate":"2026-12-13"}' "$TOKEN"
expect 201 "$STATUS" "POST /loans"
ID=$(echo "$BODY" | json_field '["loanId"]')
echo "  loanId = $ID"

echo; echo "-- 3. Read"
req GET "/loans/$ID" "" "$TOKEN";                        expect 200 "$STATUS" "GET /loans/{id}"
req GET /loans "" "$TOKEN";                              expect 200 "$STATUS" "GET /loans (list)"

echo; echo "-- 4. Update"
req PUT "/loans/$ID" '{"status":"DIKEMBALIKAN"}' "$TOKEN"; expect 200 "$STATUS" "PUT /loans/{id}"
expect DIKEMBALIKAN "$(echo "$BODY" | json_field '["status"]')" "status berubah"

echo; echo "-- 5. Delete"
req DELETE "/loans/$ID" "" "$TOKEN";                     expect 204 "$STATUS" "DELETE /loans/{id}"
req GET "/loans/$ID" "" "$TOKEN";                        expect 404 "$STATUS" "GET setelah dihapus"

echo; echo "-- 6. Validasi"
req POST /loans '{"equipmentName":"Multimeter"}' "$TOKEN"; expect 400 "$STATUS" "field wajib kosong"
req PUT /loans/tidak-ada '{"status":"TERLAMBAT"}' "$TOKEN"; expect 404 "$STATUS" "update ID tidak ada"

summary
