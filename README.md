# Peminjaman Alat Laboratorium: Serverless di AWS (Track C)

Proyek individu mata kuliah Cloud Computing. Aplikasi web untuk mencatat
peminjaman alat laboratorium (siapa meminjam alat apa, kapan, sampai kapan,
dan statusnya). Dibangun sepenuhnya serverless di akun AWS pribadi, region
**ap-southeast-1 (Singapura)**, dan dideploy dengan **AWS SAM**
(Infrastructure as Code).

## Arsitektur (as-built)

```mermaid
flowchart LR
  U([Pengguna / browser])
  subgraph AWS["AWS ap-southeast-1"]
    CF["CloudFront<br/>HTTPS + security headers"]
    S3[("S3 bucket privat<br/>frontend statis")]
    COG["Cognito User Pool<br/>login → JWT"]
    APIGW["API Gateway HTTP API<br/>JWT authorizer · CORS · throttling"]
    L["Lambda Python 3.12<br/>arm64 · X-Ray"]
    DDB[("DynamoDB loans<br/>on-demand · PITR · SSE")]
    IAM{{"IAM role least privilege"}}
    CW["CloudWatch<br/>Logs · Metrics · Alarms · Dashboard"]
    SNS["SNS → email"]
  end
  U -->|"1. GET halaman (HTTPS)"| CF
  CF -->|"OAC (SigV4)"| S3
  U -->|"2. email + password"| COG
  COG -.->|"ID token (JWT)"| U
  U -->|"3. REST + Authorization: JWT"| APIGW
  APIGW -.->|"verifikasi JWT (JWKS)"| COG
  APIGW -->|"4. invoke"| L
  L -->|"5. Get/Put/Update/Delete/Scan"| DDB
  IAM -.->|"assume role"| L
  L -.->|"logs"| CW
  APIGW -.->|"access log + metrik"| CW
  CW -->|"alarm"| SNS
```

![Diagram arsitektur as-built](docs/arsitektur/diagram-arsitektur.png)

Versi PDF/SVG ada di [`docs/arsitektur/`](docs/arsitektur/) dan dibuat oleh
`docs/arsitektur/generate_diagram.py`. Diagram Mermaid di atas adalah versi
ringkas yang dirender langsung oleh GitHub.

### Layanan AWS yang dipakai

| Layanan | Peran | Alasan pemilihan / trade-off |
|---|---|---|
| **Amazon CloudFront** | CDN + HTTPS untuk frontend; menambahkan header CSP, HSTS, X-Frame-Options | HTTPS gratis dengan domain `*.cloudfront.net`; bucket S3 tetap privat lewat Origin Access Control |
| **Amazon S3** | Menyimpan file HTML/JS/CSS | Murah dan tahan lama; *Block Public Access* aktif, hanya CloudFront yang boleh membaca |
| **Amazon Cognito** (User Pool, tier Lite) | Login dan penerbitan JWT | Autentikasi terkelola (hash password, kebijakan password); self sign-up dimatikan. Gratis sampai 10 ribu MAU |
| **API Gateway HTTP API** | Routing REST, JWT authorizer, CORS, throttling, access log | ±70% lebih murah dan latensi lebih rendah dibanding REST API. Trade-off: tidak ada API key/usage plan dan WAF native |
| **AWS Lambda** (Python 3.12, arm64) | Logika CRUD dan validasi | Tanpa server yang perlu dikelola, bayar per request, skala otomatis. Trade-off: cold start ±300–500 ms; arm64 (Graviton) ±20% lebih murah |
| **Amazon DynamoDB** | Menyimpan entitas `Loan` | Serverless, latensi milidetik, on-demand (tanpa kapasitas idle). PITR untuk pemulihan; `DeletionPolicy: Retain`. Trade-off: tidak ada JOIN/query ad-hoc seperti SQL |
| **AWS IAM** | Role khusus untuk Lambda | Least privilege: hanya 5 aksi DynamoDB pada satu tabel, plus menulis log sendiri |
| **Amazon CloudWatch** | Log, metrik, 3 alarm, dashboard; X-Ray untuk tracing | Observability bawaan, dipakai sebagai bukti di uji kegagalan |
| **Amazon SNS** | Notifikasi email saat alarm berbunyi | Respons insiden tanpa harus memantau console |
| **AWS SAM / CloudFormation** | IaC: satu `template.yaml` untuk seluruh resource | Deploy bisa diulang, review lewat Git, cleanup dengan satu perintah |

**Mengapa serverless (Track C) dan bukan EC2 + RDS (Track A)?** Beban aplikasi
peminjaman alat kecil dan tidak merata (ramai di jam praktikum). Dengan
serverless tidak ada biaya saat idle, tidak ada patch OS, dan tidak perlu
mengelola VPC/NAT. Konsekuensinya adalah *vendor lock-in*, cold start, dan
model data NoSQL yang harus dirancang berdasarkan pola akses.

## Entitas data: `Loan`

Tabel DynamoDB `peminjaman-alat-loans`, partition key `loanId`.

| Atribut | Tipe | Keterangan |
|---|---|---|
| `loanId` | String (UUID) | Dibuat server |
| `equipmentName` | String ≤100 | Nama alat |
| `borrowerName` | String ≤100 | Nama peminjam |
| `borrowerId` | String ≤20 | NIU/NIM peminjam |
| `loanDate` | String `YYYY-MM-DD` | Tanggal pinjam |
| `dueDate` | String `YYYY-MM-DD` | Batas kembali, tidak boleh lebih awal dari `loanDate` |
| `status` | `DIPINJAM` \| `DIKEMBALIKAN` \| `TERLAMBAT` | Default `DIPINJAM` |
| `createdBy` / `updatedBy` | String | Email pengguna dari klaim JWT (jejak audit) |
| `createdAt` / `updatedAt` | ISO-8601 UTC | Dibuat server |

## Endpoint API

Base URL: output `ApiUrl` dari stack (`https://<id>.execute-api.ap-southeast-1.amazonaws.com`).
Semua route kecuali `/health` membutuhkan header `Authorization: <ID token Cognito>`.

| Method & path | Auth | Sukses | Error |
|---|---|---|---|
| `GET /health` | publik | `200` status API & koneksi DynamoDB | `503` |
| `POST /loans` | JWT | `201` + item baru | `400` validasi, `401` |
| `GET /loans` | JWT | `200` `{count, items}` (maks 100, terbaru dulu) | `401` |
| `GET /loans/{loanId}` | JWT | `200` + item | `404`, `401` |
| `PUT /loans/{loanId}` | JWT | `200` + item setelah diubah (update parsial) | `400`, `404`, `401` |
| `DELETE /loans/{loanId}` | JWT | `204` | `404`, `401` |

Lainnya: `429` bila melebihi throttling (burst 5, 5 req/detik), `503` bila
database tidak bisa diakses (detail error hanya ada di CloudWatch Logs).

```bash
TOKEN=$(aws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH --client-id "$CLIENT_ID" \
  --auth-parameters USERNAME=$EMAIL,PASSWORD=$PASSWORD --query AuthenticationResult.IdToken --output text)

curl -X POST "$API_URL/loans" -H "Authorization: $TOKEN" -H 'Content-Type: application/json' -d '{
  "equipmentName": "Osiloskop Rigol DS1054Z", "borrowerName": "Budi Santoso",
  "borrowerId": "512345", "loanDate": "2026-12-10", "dueDate": "2026-12-13"}'
```

## Struktur repositori

```
├── template.yaml            IaC: seluruh resource AWS (SAM)
├── samconfig.toml           Konfigurasi deploy (nama stack, region)
├── src/loans/handler.py     Fungsi Lambda (routing, validasi, CRUD DynamoDB)
├── frontend/                Web app statis (HTML/CSS/JS, tanpa framework)
├── tests/test_handler.py    Unit test dengan DynamoDB tiruan (moto)
├── scripts/
│   ├── deploy.sh            sam build + deploy, upload frontend, buat user uji
│   ├── smoke_test.sh        Uji fungsional semua endpoint
│   ├── security_test.sh     Uji auth, validasi, CORS, throttling, S3, header, IAM
│   ├── persistence_test.sh  Uji persistensi data setelah cold start
│   ├── failure_test.sh      Skenario kegagalan & pemulihan
│   └── cleanup.sh           Menghapus semua resource
├── evidence/                Output pengujian + screenshot (token & ID akun disamarkan)
├── docs/                    Diagram arsitektur, ringkasan pengujian
└── .github/workflows/ci.yml Unit test, cfn-lint, pemindaian kredensial (gitleaks)
```

## Deployment

### Prasyarat

- Akun AWS dengan IAM user/role berhak admin (bukan root) dan MFA aktif.
- [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
  dan [AWS SAM CLI](https://docs.aws.amazon.com/serverless-application-model/latest/developerguide/install-sam-cli.html),
  Python 3.12, `curl`. Atau cukup pakai **AWS CloudShell**, yang sudah berisi semuanya.
- Login CLI tanpa access key permanen: `aws login` (CLI ≥ 2.32) atau `aws configure sso`.

### Langkah

```bash
git clone https://github.com/ZaiskyDNA/Track-C_Tugas_Cloud-Computing.git
cd Track-C_Tugas_Cloud-Computing

# Uji lokal (tanpa AWS)
python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
.venv/bin/pytest -q && .venv/bin/cfn-lint template.yaml

# Deploy (±5–8 menit, sebagian besar menunggu CloudFront)
ALARM_EMAIL=email@anda.com TEST_EMAIL=email@anda.com bash scripts/deploy.sh

# Pengujian (hasil tersimpan di evidence/)
bash scripts/smoke_test.sh
bash scripts/security_test.sh
bash scripts/persistence_test.sh
bash scripts/failure_test.sh db-permission
bash scripts/failure_test.sh lambda-outage
bash scripts/failure_test.sh pitr
```

`deploy.sh` mencetak URL aplikasi web (CloudFront). Login memakai `TEST_EMAIL`
dan password acak yang disimpan di file lokal `.state`. File ini masuk
`.gitignore` dan tidak pernah di-commit.

### Cleanup

```bash
bash scripts/cleanup.sh
```

Skrip mengosongkan bucket, menjalankan `sam delete`, menghapus tabel DynamoDB
(yang sengaja di-*retain* oleh template) dan tabel hasil restore, lalu
menampilkan sisa resource bertag `Project=peminjaman-alat` (harus kosong).

## Keamanan

- **Tidak ada kredensial di repo.** Deploy memakai sesi CLI sementara.
  Password user uji dibuat acak di `.state`. ID Cognito/API di `config.js`
  bersifat publik dan dibuat saat deploy. CI menjalankan gitleaks di setiap push.
- **Autentikasi**: JWT Cognito divalidasi oleh API Gateway sebelum Lambda
  dipanggil. Self sign-up dimatikan, password minimal 12 karakter, token
  berlaku 60 menit.
- **Otorisasi IAM**: role Lambda hanya `GetItem/PutItem/UpdateItem/DeleteItem/Scan`
  pada satu tabel. Bucket S3 hanya bisa dibaca CloudFront (OAC + `aws:SourceArn`)
  dan menolak koneksi non-TLS.
- **Data**: enkripsi at-rest (DynamoDB SSE-KMS, S3 SSE-S3), in-transit (HTTPS),
  PITR 35 hari, tabel di-*retain*.
- **Aplikasi**: validasi input di Lambda, frontend merender data dengan
  `textContent` (anti-XSS) dan CSP ketat, CORS hanya untuk domain CloudFront,
  throttling, pesan error tidak membocorkan detail internal.

## Biaya

Seluruh layanan dihitung per pemakaian dan masuk free tier untuk beban
proyek ini. Perkiraan selama pengerjaan di bawah US$1. Satu-satunya biaya
tetap adalah PITR DynamoDB (US$0,20/GB-bulan, data di sini < 1 MB).
Disarankan membuat AWS Budget US$5 sebelum deploy.
