#!/usr/bin/env bash
# Uji persistensi: data yang ditulis lewat API tetap ada setelah seluruh
# lingkungan eksekusi Lambda diganti (cold start paksa), dan bisa dibaca
# langsung dari DynamoDB tanpa melewati Lambda.
# Output: evidence/persistence-test.txt
source "$(dirname "$0")/lib.sh"
load_outputs
start_evidence persistence-test
TOKEN=$(get_token)

echo "-- 1. Tulis data lewat API"
req POST /loans '{"equipmentName":"Logic Analyzer Saleae Logic 8","borrowerName":"Rina Wulandari","borrowerId":"534567","loanDate":"2026-12-10","dueDate":"2026-12-17"}' "$TOKEN"
expect 201 "$STATUS" "data dibuat"
ID=$(echo "$BODY" | json_field '["loanId"]')
BEFORE="$BODY"
echo "  loanId = $ID"

echo; echo "-- 2. Paksa cold start: ubah konfigurasi Lambda agar semua instance lama dibuang"
START_MS=$(( $(date +%s) * 1000 ))
ENV_JSON=$(aws lambda get-function-configuration --function-name "$FunctionName" --query Environment.Variables --output json \
  | python3 -c "import json,sys,time; v=json.load(sys.stdin); v['COLD_START_MARKER']=str(int(time.time())); print(json.dumps({'Variables': v}))")
aws lambda update-function-configuration --function-name "$FunctionName" --environment "$ENV_JSON" \
  --query '[LastUpdateStatus,State]' --output text
aws lambda wait function-updated-v2 --function-name "$FunctionName"
echo "  Konfigurasi baru aktif."

echo; echo "-- 3. Baca ulang lewat API (instance Lambda baru)"
req GET "/loans/$ID" "" "$TOKEN"
expect 200 "$STATUS" "data masih ada setelah cold start"
same=$(python3 -c "import json,sys; a,b=json.loads(sys.argv[1]),json.loads(sys.argv[2]); print('yes' if a==b else 'no')" "$BEFORE" "$BODY")
expect yes "$same" "isi data identik"

init=""
for _ in {1..12}; do   # log CloudWatch bisa tertunda beberapa detik
  sleep 5
  init=$(aws logs filter-log-events --log-group-name "/aws/lambda/$FunctionName" --start-time "$START_MS" \
    --filter-pattern '"Init Duration"' --query 'events[0].message' --output text 2>/dev/null | tr -s ' \t' ' ' || true)
  [[ -n "$init" && "$init" != None ]] && break
done
echo "  Log REPORT: ${init:-(log belum tersedia, cek CloudWatch)}"

echo; echo "-- 4. Baca langsung dari DynamoDB (tanpa Lambda)"
aws dynamodb get-item --table-name "$TableName" --key "{\"loanId\":{\"S\":\"$ID\"}}" \
  --query 'Item.{loanId:loanId.S,alat:equipmentName.S,peminjam:borrowerName.S,status:status.S,dibuat:createdAt.S}' --output table
echo "  Jumlah item di tabel: $(aws dynamodb scan --table-name "$TableName" --select COUNT --query Count --output text)"
echo "  PITR: $(aws dynamodb describe-continuous-backups --table-name "$TableName" \
  --query 'ContinuousBackupsDescription.PointInTimeRecoveryDescription.PointInTimeRecoveryStatus' --output text)"
echo "  DeletionPolicy tabel di template: Retain (tabel tidak ikut terhapus bila stack dihapus)"

echo; echo "Data uji ($ID) sengaja tidak dihapus agar bisa dilihat di console & frontend."
summary
