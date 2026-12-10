#!/usr/bin/env bash
# Skenario kegagalan dan pemulihan.
#
#   bash scripts/failure_test.sh db-permission   # Lambda kehilangan akses DynamoDB
#   bash scripts/failure_test.sh lambda-outage   # Lambda dimatikan (concurrency 0)
#   bash scripts/failure_test.sh pitr            # data terhapus -> restore Point-in-Time
#
# Output: evidence/failure-<skenario>.txt
source "$(dirname "$0")/lib.sh"
SCENARIO="${1:-}"
[[ "$SCENARIO" =~ ^(db-permission|lambda-outage|pitr)$ ]] || { sed -n '2,8p' "$0"; exit 1; }
load_outputs
start_evidence "failure-$SCENARIO"

ts() { date -u +%H:%M:%S; }

# Polling sampai kode HTTP sesuai regex. Argumen: regex path [batas_detik, default 90]
wait_status() {
  local start=$SECONDS limit=${3:-90}
  while (( SECONDS - start < limit )); do
    STATUS=$(curl -s -o /dev/null -w '%{http_code}' "$ApiUrl$2")
    if [[ "$STATUS" =~ $1 ]]; then
      echo "  [$(ts)] status $STATUS setelah $((SECONDS - start)) detik"
      return 0
    fi
    sleep 5
  done
  echo "  [$(ts)] belum berubah setelah $limit detik (status terakhir $STATUS)"
  return 1
}

alarm_state() {
  aws cloudwatch describe-alarms --alarm-names "$1" --query 'MetricAlarms[0].StateValue' --output text
}

wait_alarm() {  # nama state  (maks 10 menit)
  echo "  [$(ts)] menunggu alarm $1 -> $2 ..."
  for _ in {1..60}; do
    [[ "$(alarm_state "$1")" == "$2" ]] && { echo "  [$(ts)] alarm $1 = $2"; return 0; }
    sleep 10
  done
  echo "  [$(ts)] alarm $1 masih $(alarm_state "$1") (cek lagi di console)"
}

case "$SCENARIO" in
# --------------------------------------------------------------------------
db-permission)
  TOKEN=$(get_token)
  ALARM="$STACK-api-5xx"
  echo "Skenario: kebijakan IAM salah konfigurasi sehingga Lambda tidak bisa mengakses DynamoDB."
  echo; echo "-- 1. Kondisi normal"
  req GET /health;                       expect 200 "$STATUS" "health normal"
  echo "  alarm $ALARM = $(alarm_state "$ALARM")"

  echo; echo "-- 2. [$(ts)] Injeksi kegagalan: tambah inline policy Deny dynamodb:* ke $FunctionRoleName"
  aws iam put-role-policy --role-name "$FunctionRoleName" --policy-name simulate-failure \
    --policy-document '{"Version":"2012-10-17","Statement":[{"Effect":"Deny","Action":"dynamodb:*","Resource":"*"}]}'
  # perubahan policy IAM tidak langsung berlaku (di pengujian saya sekitar 4-5 menit)
  wait_status '^5' /health 480 || true
  req GET /health;                       expect 503 "$STATUS" "health gagal tertangani (503)"
  req GET /loans "" "$TOKEN";            expect 503 "$STATUS" "list gagal tertangani (503)"
  echo "  Klien hanya menerima pesan umum, detail error tercatat di CloudWatch Logs:"
  sleep 5
  aws logs filter-log-events --log-group-name "/aws/lambda/$FunctionName" --start-time $(( ($(date +%s) - 120) * 1000 )) \
    --filter-pattern '"database_error"' --query 'events[-1].message' --output text | cut -c1-300 | sed 's/^/    /'
  for _ in 1 2 3; do curl -s -o /dev/null "$ApiUrl/health"; done   # pastikan metrik 5xx tercatat
  wait_alarm "$ALARM" ALARM

  echo; echo "-- 3. [$(ts)] Pemulihan: hapus policy yang salah"
  aws iam delete-role-policy --role-name "$FunctionRoleName" --policy-name simulate-failure
  wait_status '^200$' /health 480 || true
  req GET /health;                       expect 200 "$STATUS" "health pulih"
  req GET /loans "" "$TOKEN";            expect 200 "$STATUS" "list pulih, data tetap ada"
  echo "  jumlah data: $(echo "$BODY" | json_field '["count"]')"
  wait_alarm "$ALARM" OK
  ;;
# --------------------------------------------------------------------------
lambda-outage)
  ALARM="$STACK-lambda-throttles"
  echo "Skenario: fungsi Lambda tidak tersedia (reserved concurrency = 0)."
  echo; echo "-- 1. Kondisi normal"
  req GET /health;                       expect 200 "$STATUS" "health normal"

  echo; echo "-- 2. [$(ts)] Injeksi kegagalan: put-function-concurrency 0"
  aws lambda put-function-concurrency --function-name "$FunctionName" --reserved-concurrent-executions 0 --output text
  wait_status '^5' /health || true
  req GET /health;                       expect yes "$([[ $STATUS =~ ^5 ]] && echo yes || echo no)" "API mengembalikan 5xx saat Lambda mati"
  for _ in 1 2 3; do curl -s -o /dev/null "$ApiUrl/health"; done
  wait_alarm "$ALARM" ALARM

  echo; echo "-- 3. [$(ts)] Pemulihan: hapus batas concurrency"
  aws lambda delete-function-concurrency --function-name "$FunctionName"
  wait_status '^200$' /health || true
  req GET /health;                       expect 200 "$STATUS" "health pulih"
  wait_alarm "$ALARM" OK
  ;;
# --------------------------------------------------------------------------
pitr)
  TOKEN=$(get_token)
  echo "Skenario: data terhapus tidak sengaja, dipulihkan dengan DynamoDB Point-in-Time Recovery."
  echo; echo "-- 1. Buat data penting"
  req POST /loans '{"equipmentName":"Spektrum Analyzer Siglent SSA3021X","borrowerName":"Dewi Lestari","borrowerId":"545678","loanDate":"2026-12-10","dueDate":"2026-12-20"}' "$TOKEN"
  expect 201 "$STATUS" "data dibuat"
  ID=$(echo "$BODY" | json_field '["loanId"]')
  sleep 10
  RESTORE_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  sleep 10
  echo "  loanId = $ID, titik pemulihan = $RESTORE_TIME"

  echo; echo "-- 2. [$(ts)] Insiden: data dihapus"
  req DELETE "/loans/$ID" "" "$TOKEN";  expect 204 "$STATUS" "data terhapus"
  req GET "/loans/$ID" "" "$TOKEN";     expect 404 "$STATUS" "data hilang"

  echo; echo "-- 3. [$(ts)] Menunggu titik pemulihan tersedia (PITR tertinggal sekitar 5 menit)"
  for _ in {1..60}; do
    latest=$(aws dynamodb describe-continuous-backups --table-name "$TableName" \
      --query 'ContinuousBackupsDescription.PointInTimeRecoveryDescription.LatestRestorableDateTime' --output text)
    [[ $(date -d "$latest" +%s) -ge $(date -d "$RESTORE_TIME" +%s) ]] && break
    sleep 15
  done
  echo "  LatestRestorableDateTime = $latest"

  RESTORED="$TableName-restored-$(date -u +%H%M%S)"
  echo; echo "-- 4. [$(ts)] Restore ke tabel baru $RESTORED (biasanya beberapa menit)"
  aws dynamodb restore-table-to-point-in-time --source-table-name "$TableName" \
    --target-table-name "$RESTORED" --restore-date-time "$RESTORE_TIME" \
    --billing-mode-override PAY_PER_REQUEST --query 'TableDescription.TableStatus' --output text
  until [[ "$(aws dynamodb describe-table --table-name "$RESTORED" --query Table.TableStatus --output text)" == ACTIVE ]]; do
    sleep 30; echo "  [$(ts)] masih restoring ..."
  done
  echo "  [$(ts)] tabel $RESTORED ACTIVE"

  echo; echo "-- 5. Salin item yang hilang kembali ke tabel produksi"
  ITEM=$(aws dynamodb get-item --table-name "$RESTORED" --key "{\"loanId\":{\"S\":\"$ID\"}}" --query Item --output json)
  expect yes "$([[ "$ITEM" != null ]] && echo yes || echo no)" "item ditemukan di tabel hasil restore"
  aws dynamodb put-item --table-name "$TableName" --item "$ITEM" --condition-expression "attribute_not_exists(loanId)"
  req GET "/loans/$ID" "" "$TOKEN";     expect 200 "$STATUS" "data kembali bisa dibaca lewat API"

  echo; echo "-- 6. Bersihkan tabel sementara"
  aws dynamodb delete-table --table-name "$RESTORED" --query 'TableDescription.TableStatus' --output text
  ;;
esac

summary
