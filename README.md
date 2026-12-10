# Peminjaman Alat Laboratorium (Track C - Serverless)

Proyek individu mata kuliah Cloud Computing. Aplikasi ini dipakai untuk
mencatat peminjaman alat di laboratorium: alat apa yang dipinjam, siapa
peminjamnya, tanggal pinjam, batas pengembalian, dan statusnya.

Saya memakai Track C (serverless) dan men-deploy-nya di akun AWS pribadi,
region ap-southeast-1 (Singapura). Semua resource ditulis dalam satu template
AWS SAM sehingga bisa dibuat dan dihapus lagi dengan skrip.

## Arsitektur

![Diagram arsitektur](docs/arsitektur/diagram-arsitektur.png)

File PDF dan SVG ada di folder `docs/arsitektur/`. Gambarnya dibuat dengan
`generate_diagram.py` di folder yang sama.

Alur singkatnya:

1. Pengguna membuka halaman web lewat CloudFront. File HTML/CSS/JS disimpan
   di bucket S3 yang tidak publik, dan hanya CloudFront yang bisa membacanya
   (Origin Access Control).
2. Pengguna login ke Cognito User Pool dan mendapat ID token (JWT).
3. Setiap request ke API membawa token tersebut di header `Authorization`.
   API Gateway memeriksa token dulu, baru meneruskan request ke Lambda.
4. Lambda memvalidasi input lalu membaca/menulis data di DynamoDB.
5. Log dan metrik masuk ke CloudWatch. Kalau ada error 5xx atau Lambda
   ter-throttle, alarm mengirim email lewat SNS.

### Layanan yang dipakai

| Layanan | Fungsi di proyek ini | Alasan dipilih / kekurangannya |
|---|---|---|
| CloudFront | Menyajikan frontend lewat HTTPS dan menambah header keamanan (CSP, HSTS, X-Frame-Options) | Dapat HTTPS tanpa perlu beli domain dan sertifikat. Bucket S3 tetap bisa privat |
| S3 | Menyimpan file frontend | Murah untuk file statis. Block Public Access tetap aktif |
| Cognito | Login dan menerbitkan JWT | Tidak perlu membuat sistem login sendiri. Pendaftaran mandiri dimatikan, akun dibuat oleh admin |
| API Gateway (HTTP API) | Route REST, JWT authorizer, CORS, throttling | Lebih murah dari REST API (di us-east-1 US$1,00 vs US$3,50 per juta request) dan sudah ada JWT authorizer bawaan. Kekurangannya, tidak ada API key/usage plan dan tidak bisa langsung dipasang WAF |
| Lambda (Python 3.12, arm64) | Logika CRUD dan validasi | Tidak ada server yang harus dirawat dan biaya dihitung per request. Kekurangannya ada cold start, di pengujian sekitar 250 ms |
| DynamoDB | Menyimpan data peminjaman | Mode on-demand, jadi tidak ada biaya kapasitas saat sepi. PITR dipakai untuk pemulihan data. Kekurangannya tidak bisa JOIN atau query bebas seperti SQL |
| IAM | Role khusus untuk Lambda | Hanya diberi 5 aksi DynamoDB untuk satu tabel ini, ditambah izin menulis log |
| CloudWatch + SNS | Log, metrik, dashboard, 3 alarm, notifikasi email | Dipakai untuk memantau dan sebagai bukti saat uji kegagalan |
| SAM / CloudFormation | Infrastructure as Code | Deploy bisa diulang dengan hasil yang sama, dan cleanup tidak meninggalkan resource |

Pada Week 12 saya sempat merancang versi EC2 + RDS (Track A). Untuk final
project saya pindah ke serverless karena pemakaian aplikasi ini kecil dan
hanya ramai di jam praktikum. EC2 dan RDS tetap ditagih per jam walaupun
tidak dipakai, sedangkan Lambda dan DynamoDB on-demand hanya ditagih saat ada
request. Konsekuensinya, aplikasi jadi lebih terikat ke layanan AWS dan
desain datanya harus mengikuti cara kerja DynamoDB.

## Data: `Loan`

Disimpan di tabel DynamoDB `peminjaman-alat-loans` dengan partition key `loanId`.

| Atribut | Tipe | Keterangan |
|---|---|---|
| `loanId` | string (UUID) | dibuat oleh server |
| `equipmentName` | string, maks 100 | nama alat |
| `borrowerName` | string, maks 100 | nama peminjam |
| `borrowerId` | string, maks 20 | NIU/NIM peminjam |
| `loanDate` | `YYYY-MM-DD` | tanggal pinjam |
| `dueDate` | `YYYY-MM-DD` | batas kembali, tidak boleh sebelum `loanDate` |
| `status` | `DIPINJAM`, `DIKEMBALIKAN`, `TERLAMBAT` | default `DIPINJAM` |
| `createdBy`, `updatedBy` | string | email pengguna yang diambil dari token |
| `createdAt`, `updatedAt` | ISO-8601 (UTC) | dibuat oleh server |

## Endpoint API

Base URL berasal dari output stack `ApiUrl`, formatnya
`https://<id>.execute-api.ap-southeast-1.amazonaws.com`. Semua endpoint
kecuali `/health` wajib memakai header `Authorization: <ID token>`.

| Method | Path | Respons sukses | Respons error |
|---|---|---|---|
| GET | `/health` (tanpa login) | 200 | 503 |
| POST | `/loans` | 201, data yang dibuat | 400, 401 |
| GET | `/loans` | 200, `{count, items}` maks. 100 data | 401 |
| GET | `/loans/{loanId}` | 200 | 401, 404 |
| PUT | `/loans/{loanId}` | 200, data setelah diubah (boleh sebagian field) | 400, 401, 404 |
| DELETE | `/loans/{loanId}` | 204 | 401, 404 |

Selain itu API bisa mengembalikan 429 kalau request terlalu banyak (burst 5,
rate 5 request/detik), dan 503 kalau database tidak bisa diakses. Detail
error tidak dikirim ke klien, hanya dicatat di CloudWatch Logs.

Contoh pemanggilan:

```bash
TOKEN=$(aws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH \
  --client-id "$CLIENT_ID" --auth-parameters USERNAME=$EMAIL,PASSWORD=$PASSWORD \
  --query AuthenticationResult.IdToken --output text)

curl -X POST "$API_URL/loans" -H "Authorization: $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"equipmentName":"Osiloskop Rigol DS1054Z","borrowerName":"Budi Santoso",
       "borrowerId":"512345","loanDate":"2026-12-10","dueDate":"2026-12-13"}'
```

## Isi repositori

```
template.yaml            template SAM untuk semua resource AWS
samconfig.toml           nama stack dan region untuk sam deploy
src/loans/handler.py     kode Lambda
frontend/                halaman web (HTML, CSS, JS biasa tanpa framework)
tests/test_handler.py    unit test, DynamoDB diganti moto
scripts/                 deploy, pengujian, dan cleanup
evidence/                hasil pengujian dan screenshot
docs/arsitektur/         diagram arsitektur
.github/workflows/ci.yml menjalankan pytest, cfn-lint, dan gitleaks setiap push
```

## Cara deploy

Yang dibutuhkan:

- Akun AWS dan IAM user dengan hak admin (jangan pakai root), sebaiknya
  dengan MFA.
- AWS CLI v2, AWS SAM CLI, Python 3.12, dan `curl`. Bisa juga langsung dari
  AWS CloudShell karena semuanya sudah terpasang di sana.
- Login CLI dengan `aws login` atau `aws configure sso`, supaya tidak perlu
  menyimpan access key.

Langkah-langkahnya:

```bash
git clone https://github.com/ZaiskyDNA/Track-C_Tugas_Cloud-Computing.git
cd Track-C_Tugas_Cloud-Computing

# unit test di lokal, tidak butuh akun AWS
python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
.venv/bin/pytest -q && .venv/bin/cfn-lint template.yaml

# deploy (5-8 menit, paling lama menunggu CloudFront)
ALARM_EMAIL=email@contoh.com TEST_EMAIL=email@contoh.com bash scripts/deploy.sh
```

`deploy.sh` akan menjalankan `sam build` dan `sam deploy`, mengunggah
frontend ke S3, membuat user di Cognito, lalu menampilkan URL web. Password
user tersebut dibuat acak dan hanya disimpan di file `.state` di komputer
sendiri. File ini ada di `.gitignore`.

Setelah deploy, cek inbox `ALARM_EMAIL` dan konfirmasi subscription dari
AWS Notifications supaya email alarm bisa masuk.

## Pengujian

```bash
bash scripts/smoke_test.sh                  # semua endpoint CRUD
bash scripts/security_test.sh               # auth, validasi, CORS, S3, header, IAM, throttling
bash scripts/persistence_test.sh            # data tetap ada setelah Lambda cold start
bash scripts/failure_test.sh db-permission  # izin DynamoDB dicabut lalu dipulihkan
bash scripts/failure_test.sh lambda-outage  # Lambda dimatikan lalu dinyalakan lagi
bash scripts/failure_test.sh pitr           # data terhapus lalu di-restore dengan PITR
```

Output setiap skrip disimpan di folder `evidence/`. Token dan account ID
disamarkan secara otomatis.

Beberapa hal yang saya temukan saat pengujian:

- Akun AWS yang masih baru hanya punya batas 10 eksekusi Lambda bersamaan.
  Awalnya burst API Gateway saya set 10. Saat uji beban kecil, sebagian
  request lolos ke Lambda lalu ditolak dengan 503. Burst kemudian saya
  turunkan ke 5. Karena throttling API Gateway tidak benar-benar presisi,
  sesekali masih ada 503. Solusi permanennya adalah meminta kenaikan kuota
  concurrency di Service Quotas.
- Perubahan policy IAM pada role Lambda tidak langsung berlaku. Di uji
  terakhir, setelah policy Deny dipasang API baru mengembalikan 503 sekitar
  290 detik kemudian, sedangkan setelah policy dihapus API pulih dalam 10
  detik. Pada percobaan pertama skrip hanya menunggu 90 detik, sehingga
  beberapa pengecekan gagal. Batas tunggunya sekarang 8 menit.

## Cleanup

```bash
bash scripts/cleanup.sh
```

Skrip ini mengosongkan bucket S3, menjalankan `sam delete`, lalu menghapus
tabel DynamoDB. Tabel perlu dihapus terpisah karena di template diberi
`DeletionPolicy: Retain` supaya tidak ikut terhapus kalau stack dihapus
secara tidak sengaja. Di akhir, skrip menampilkan resource bertag
`Project=peminjaman-alat` yang masih tersisa (seharusnya kosong).

## Catatan keamanan

- Tidak ada access key atau password di repo. Deploy memakai sesi dari
  `aws login`, dan password user uji hanya ada di `.state`. Nilai di
  `config.js` (ID user pool, client ID, URL API) memang bukan rahasia dan
  file itu dibuat saat deploy. gitleaks di CI ikut memeriksa setiap push.
- Request ke API tanpa token yang valid langsung ditolak API Gateway (401)
  sehingga tidak sampai ke Lambda.
- Role Lambda tidak bisa menghapus tabel, membuat backup, atau mengakses
  tabel dan layanan lain. Ini dicek dengan IAM policy simulator di
  `security_test.sh`.
- Bucket S3 menolak akses langsung dan koneksi tanpa TLS.
- Data terenkripsi saat disimpan (DynamoDB dengan KMS, S3 dengan SSE-S3)
  dan saat dikirim (HTTPS).
- Frontend menampilkan data dengan `textContent`, bukan `innerHTML`, dan CSP
  hanya mengizinkan script dari domain sendiri. CORS API hanya menerima
  origin dari domain CloudFront.

## Biaya

Pemakaian selama pengerjaan masih masuk free tier, jadi biayanya hampir nol.
Biaya yang berjalan terus hanya PITR DynamoDB (US$0,20 per GB per bulan,
sedangkan datanya kurang dari 1 MB). Sebelum deploy saya membuat AWS Budget
US$5 sebagai pengingat. Setelah video dan bukti selesai, semua resource
dihapus dengan `cleanup.sh`.
