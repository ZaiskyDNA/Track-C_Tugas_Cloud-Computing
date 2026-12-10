#!/usr/bin/env bash
# Deploy seluruh stack (SAM), unggah frontend ke S3, dan siapkan user uji Cognito.
#
#   ALARM_EMAIL=nama@contoh.com TEST_EMAIL=nama@contoh.com bash scripts/deploy.sh
#
# Password user uji dibuat acak dan hanya disimpan di file .state (tidak di-commit).
source "$(dirname "$0")/lib.sh"

[[ -n "${ALARM_EMAIL:-}" ]] && save_state ALARM_EMAIL "$ALARM_EMAIL"
[[ -n "${TEST_EMAIL:-}" ]] && save_state TEST_EMAIL "$TEST_EMAIL"

echo "== 1. Build & deploy stack $STACK ($AWS_REGION)"
sam build
sam deploy --stack-name "$STACK" --region "$AWS_REGION" \
  --parameter-overrides "AlarmEmail=${ALARM_EMAIL:-}"

load_outputs

echo "== 2. Frontend -> s3://$FrontendBucketName"
cat > frontend/config.js <<EOF
window.APP_CONFIG = {
  region: "$AWS_REGION",
  apiUrl: "$ApiUrl",
  userPoolId: "$UserPoolId",
  userPoolClientId: "$UserPoolClientId",
};
EOF
aws s3 sync frontend/ "s3://$FrontendBucketName/" --delete --exclude "config.example.js"
aws cloudfront create-invalidation --distribution-id "$DistributionId" --paths "/*" \
  --query Invalidation.Id --output text >/dev/null

echo "== 3. User uji Cognito"
if [[ -z "${TEST_EMAIL:-}" ]]; then
  echo "TEST_EMAIL belum diisi, lewati pembuatan user uji."
else
  if [[ -z "${TEST_PASSWORD:-}" ]]; then
    save_state TEST_PASSWORD "Lab$(openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | head -c 16)9x"
  fi
  if ! aws cognito-idp admin-get-user --user-pool-id "$UserPoolId" --username "$TEST_EMAIL" >/dev/null 2>&1; then
    aws cognito-idp admin-create-user --user-pool-id "$UserPoolId" --username "$TEST_EMAIL" \
      --user-attributes Name=email,Value="$TEST_EMAIL" Name=email_verified,Value=true \
      --message-action SUPPRESS >/dev/null
  fi
  aws cognito-idp admin-set-user-password --user-pool-id "$UserPoolId" --username "$TEST_EMAIL" \
    --password "$TEST_PASSWORD" --permanent
  echo "User uji: $TEST_EMAIL (password tersimpan di .state)"
fi

echo "== 4. Health check"
for _ in {1..10}; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$ApiUrl/health") && [[ $code == 200 ]] && break
  sleep 3
done
curl -s "$ApiUrl/health"; echo

cat <<EOF

Selesai.
  Aplikasi web : $FrontendUrl   (CloudFront butuh sekitar 5 menit saat pertama kali dibuat)
  API          : $ApiUrl
  Tabel        : $TableName
EOF
[[ -n "${ALARM_EMAIL:-}" ]] && echo "  Cek inbox $ALARM_EMAIL dan klik 'Confirm subscription' dari AWS Notifications."
exit 0
