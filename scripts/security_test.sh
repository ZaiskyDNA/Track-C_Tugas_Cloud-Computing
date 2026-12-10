#!/usr/bin/env bash
# Uji keamanan: autentikasi JWT, validasi input, CORS, throttling, S3 privat,
# header keamanan CloudFront, Cognito tanpa self sign-up, dan IAM least privilege.
# Output: evidence/security-test.txt
source "$(dirname "$0")/lib.sh"
load_outputs
start_evidence security-test
TOKEN=$(get_token)
SAMPLE='{"equipmentName":"Multimeter Sanwa CD800a","borrowerName":"Siti Aminah","borrowerId":"523456","loanDate":"2026-12-10","dueDate":"2026-12-12"}'

echo "-- A. Autentikasi (JWT authorizer API Gateway)"
req GET /loans;                                               expect 401 "$STATUS" "tanpa token"
req GET /loans "" "Bearer token-asal-asalan";                 expect 401 "$STATUS" "token palsu"
TAMPERED="${TOKEN%.*}.$(echo "${TOKEN##*.}" | rev)"
req GET /loans "" "$TAMPERED";                                expect 401 "$STATUS" "token dengan signature diubah"
req POST /loans "$SAMPLE";                                    expect 401 "$STATUS" "create tanpa token"
req DELETE /loans/apa-saja;                                   expect 401 "$STATUS" "delete tanpa token"
req GET /loans "" "$TOKEN";                                   expect 200 "$STATUS" "token valid"

echo; echo "-- B. Cognito"
out=$(aws cognito-idp sign-up --client-id "$UserPoolClientId" --username penyusup@example.com \
      --password 'Penyusup12345' 2>&1 || true)
echo "  sign-up publik: $(echo "$out" | grep -o 'NotAuthorizedException[^.]*' | head -1)"
expect yes "$(grep -q NotAuthorizedException <<<"$out" && echo yes || echo no)" "self sign-up ditolak"
out=$(aws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH --client-id "$UserPoolClientId" \
      --auth-parameters "USERNAME=$TEST_EMAIL,PASSWORD=PasswordSalah123" 2>&1 || true)
expect yes "$(grep -q NotAuthorizedException <<<"$out" && echo yes || echo no)" "password salah ditolak"

echo; echo "-- C. Validasi input"
req POST /loans '{rusak' "$TOKEN";                            expect 400 "$STATUS" "body bukan JSON"
req POST /loans '{"equipmentName":"Multimeter","borrowerName":"A","borrowerId":"1","loanDate":"2026-12-10","dueDate":"2026-12-01"}' "$TOKEN"
expect 400 "$STATUS" "dueDate < loanDate"
req POST /loans "{\"equipmentName\":\"$(head -c 150 /dev/zero | tr '\0' 'x')\",\"borrowerName\":\"A\",\"borrowerId\":\"1\",\"loanDate\":\"2026-12-10\",\"dueDate\":\"2026-12-11\"}" "$TOKEN"
expect 400 "$STATUS" "nama alat > 100 karakter"
req POST /loans '{"equipmentName":"<script>alert(1)</script>","borrowerName":"A","borrowerId":"1","loanDate":"2026-12-10","dueDate":"2026-12-11","status":"ADMIN"}' "$TOKEN"
expect 400 "$STATUS" "status di luar enum"

echo; echo "-- D. CORS"
cors() {
  curl -s -o /dev/null -D - -X OPTIONS "$ApiUrl/loans" -H "Origin: $1" \
    -H 'Access-Control-Request-Method: POST' -H 'Access-Control-Request-Headers: authorization' \
    | grep -i '^access-control-allow-origin' | tr -d '\r' || true
}
allowed=$(cors "$FrontendUrl"); evil=$(cors "https://situs-jahat.example")
echo "  Origin CloudFront  -> ${allowed:-(tidak ada header)}"
echo "  Origin situs lain  -> ${evil:-(tidak ada header)}"
expect yes "$([[ -n "$allowed" ]] && echo yes || echo no)" "origin frontend diizinkan"
expect yes "$([[ -z "$evil" ]] && echo yes || echo no)" "origin lain tidak diizinkan"

echo; echo "-- E. Frontend: S3 privat, HTTPS, header keamanan"
code=$(curl -s -o /dev/null -w '%{http_code}' "https://$FrontendBucketName.s3.$AWS_REGION.amazonaws.com/index.html")
expect 403 "$code" "akses langsung ke S3 ditolak"
code=$(curl -s -o /dev/null -w '%{http_code}' "http://${FrontendUrl#https://}/")
expect 301 "$code" "HTTP dialihkan ke HTTPS"
headers=$(curl -s -o /dev/null -D - "$FrontendUrl/" | tr -d '\r')
for h in content-security-policy strict-transport-security x-frame-options x-content-type-options; do
  line=$(grep -i "^$h:" <<<"$headers" | head -1 || true)
  echo "  ${line:-$h: (tidak ada)}" | cut -c1-140
  expect yes "$([[ -n "$line" ]] && echo yes || echo no)" "header $h"
done

echo; echo "-- F. IAM least privilege (role Lambda: $FunctionRoleName)"
ROLE_ARN=$(aws iam get-role --role-name "$FunctionRoleName" --query Role.Arn --output text)
TABLE_ARN="arn:aws:dynamodb:$AWS_REGION:$ACCOUNT_ID:table/$TableName"
OTHER_ARN="arn:aws:dynamodb:$AWS_REGION:$ACCOUNT_ID:table/tabel-lain"
sim() {  # resource action...
  local res=$1; shift
  aws iam simulate-principal-policy --policy-source-arn "$ROLE_ARN" --resource-arns "$res" \
    --action-names "$@" --query 'EvaluationResults[].[EvalActionName,EvalDecision]' --output text
}
while read -r action decision; do
  echo "  $action pada tabel loans -> $decision"
  case $action in
    dynamodb:GetItem|dynamodb:PutItem) expect allowed "$decision" "$action diizinkan" ;;
    *) expect implicitDeny "$decision" "$action ditolak" ;;
  esac
done < <(sim "$TABLE_ARN" dynamodb:GetItem dynamodb:PutItem dynamodb:DeleteTable dynamodb:CreateBackup dynamodb:UpdateTable)
while read -r action decision; do
  echo "  $action pada tabel lain -> $decision"; expect implicitDeny "$decision" "$action ke tabel lain ditolak"
done < <(sim "$OTHER_ARN" dynamodb:GetItem dynamodb:Scan)
while read -r action decision; do
  echo "  $action -> $decision"; expect implicitDeny "$decision" "$action ditolak"
done < <(sim "*" s3:ListAllMyBuckets iam:CreateUser)

echo; echo "-- G. Throttling (burst 5, rate 5 req/detik)"
codes=$(seq 1 60 | xargs -P 30 -I{} curl -s -o /dev/null -w '%{http_code}\n' "$ApiUrl/health" | sort | uniq -c)
echo "$codes" | sed 's/^/  /'
expect yes "$(grep -q ' 429$' <<<"$codes" && echo yes || echo no)" "request berlebih mendapat 429"

summary
