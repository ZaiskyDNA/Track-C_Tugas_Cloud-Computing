#!/usr/bin/env bash
# Fungsi bersama untuk skrip deploy & pengujian. Di-source, bukan dijalankan.
set -euo pipefail

export AWS_REGION="${AWS_REGION:-ap-southeast-1}"
export AWS_DEFAULT_REGION="$AWS_REGION"
export AWS_PAGER=""
STACK="${STACK:-peminjaman-alat}"
STATE=.state
EVIDENCE=evidence

cd "$(dirname "${BASH_SOURCE[0]}")/.."
touch "$STATE"; chmod 600 "$STATE"
# shellcheck disable=SC1090
source "$STATE"

save_state() {  # nama nilai
  grep -v "^$1=" "$STATE" > "$STATE.tmp" || true
  printf '%s=%q\n' "$1" "$2" >> "$STATE.tmp"
  mv "$STATE.tmp" "$STATE"; chmod 600 "$STATE"
  printf -v "$1" '%s' "$2"
}

# Memuat output CloudFormation menjadi variabel shell (ApiUrl, TableName, ...).
load_outputs() {
  local k v
  while read -r k v; do
    [[ -n "$k" ]] && printf -v "$k" '%s' "$v"
  done < <(aws cloudformation describe-stacks --stack-name "$STACK" \
            --query 'Stacks[0].Outputs[].[OutputKey,OutputValue]' --output text)
  ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
}

# Menyamarkan ID akun & token di bukti yang disimpan.
redact() {
  sed -u -E -e "s/${ACCOUNT_ID:-NOACCOUNT}/<ACCOUNT_ID>/g" \
            -e 's/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/<JWT>/g'
}

# Mulai merekam output ke evidence/<nama>.txt (sekaligus tampil di terminal).
start_evidence() {
  mkdir -p "$EVIDENCE"
  EVIDENCE_FILE="$EVIDENCE/$1.txt"
  exec > >(redact | tee "$EVIDENCE_FILE") 2>&1
  echo "# $1 - $(date -u +%Y-%m-%dT%H:%M:%SZ) - stack $STACK ($AWS_REGION)"
}

get_token() {
  [[ -n "${TEST_EMAIL:-}" && -n "${TEST_PASSWORD:-}" ]] || { echo "User uji belum dibuat. Jalankan scripts/deploy.sh" >&2; exit 1; }
  aws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH \
    --client-id "$UserPoolClientId" \
    --auth-parameters "USERNAME=$TEST_EMAIL,PASSWORD=$TEST_PASSWORD" \
    --query AuthenticationResult.IdToken --output text
}

# req METHOD PATH [BODY] [TOKEN]  -> mengisi STATUS dan BODY
req() {
  local method=$1 path=$2 data=${3:-} token=${4:-}
  local args=(-s -o /tmp/.resp.$$ -w '%{http_code}' -X "$method")
  [[ -n "$token" ]] && args+=(-H "Authorization: $token")
  [[ -n "$data" ]] && args+=(-H 'Content-Type: application/json' -d "$data")
  STATUS=$(curl "${args[@]}" "$ApiUrl$path")
  BODY=$(cat /tmp/.resp.$$); rm -f /tmp/.resp.$$
  echo "-> $method $path${data:+  $data}"
  echo "<- HTTP $STATUS  $(echo "$BODY" | head -c 400)"
}

PASS=0; FAIL=0
expect() {  # nilai_harapan nilai_aktual keterangan
  if [[ "$1" == "$2" ]]; then PASS=$((PASS+1)); echo "  [LULUS] $3 (harapan $1)";
  else FAIL=$((FAIL+1)); echo "  [GAGAL] $3 (harapan $1, didapat $2)"; fi
}

summary() {
  echo; echo "== Ringkasan: $PASS lulus, $FAIL gagal =="
  [[ $FAIL -eq 0 ]]
}

json_field() { python3 -c "import json,sys; print(json.load(sys.stdin)$1)"; }
