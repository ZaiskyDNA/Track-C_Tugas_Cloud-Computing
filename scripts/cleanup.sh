#!/usr/bin/env bash
# Menghapus SEMUA resource proyek agar tidak ada biaya tersisa.
# Tabel DynamoDB memakai DeletionPolicy Retain, jadi dihapus terpisah di sini.
#
#   bash scripts/cleanup.sh          # minta konfirmasi
#   bash scripts/cleanup.sh --yes    # tanpa konfirmasi
source "$(dirname "$0")/lib.sh"

if ! aws cloudformation describe-stacks --stack-name "$STACK" >/dev/null 2>&1; then
  echo "Stack $STACK tidak ditemukan."
  TableName="$STACK-loans"
else
  load_outputs
fi

echo "Akan dihapus permanen (tidak bisa dibatalkan):"
echo "  - stack CloudFormation $STACK (Lambda, API, Cognito, CloudFront, S3, alarm, log)"
echo "  - tabel DynamoDB $TableName beserta seluruh datanya, dan tabel *-restored-*"
if [[ "${1:-}" != "--yes" ]]; then
  read -r -p "Ketik 'hapus' untuk lanjut: " ans
  [[ "$ans" == hapus ]] || { echo "Dibatalkan."; exit 1; }
fi

if [[ -n "${FrontendBucketName:-}" ]]; then
  echo "== Kosongkan bucket frontend"
  aws s3 rm "s3://$FrontendBucketName" --recursive --quiet || true
fi

if aws cloudformation describe-stacks --stack-name "$STACK" >/dev/null 2>&1; then
  echo "== Hapus stack (CloudFront butuh ±5–15 menit)"
  sam delete --stack-name "$STACK" --region "$AWS_REGION" --no-prompts
fi

echo "== Hapus tabel DynamoDB"
for t in $(aws dynamodb list-tables --query "TableNames[?starts_with(@, '$STACK-loans')]" --output text); do
  aws dynamodb delete-table --table-name "$t" --query 'TableDescription.TableName' --output text
done

rm -f frontend/config.js
sed -i '/^TEST_PASSWORD=/d' "$STATE"

echo "== Sisa resource bertag Project=peminjaman-alat (harus kosong):"
aws resourcegroupstaggingapi get-resources --tag-filters Key=Project,Values=peminjaman-alat \
  --query 'ResourceTagMappingList[].ResourceARN' --output text
echo
echo "Catatan: SAM juga membuat stack 'aws-sam-cli-managed-default' (bucket artefak deploy,"
echo "biaya mendekati nol). Hapus lewat console CloudFormation setelah bucket-nya dikosongkan."
