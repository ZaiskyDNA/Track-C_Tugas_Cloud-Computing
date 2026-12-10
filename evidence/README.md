# Bukti pengujian

Semua file `.txt` di folder ini adalah output asli dari skrip di `scripts/`,
dijalankan ke stack yang sudah di-deploy di ap-southeast-1 pada 10 Desember
2026. Token JWT dan account ID AWS disamarkan otomatis oleh skrip
(`<JWT>`, `<ACCOUNT_ID>`).

| File | Skrip | Hasil |
|---|---|---|
| `deploy-output.txt` | `deploy.sh` | stack berhasil dibuat, `/health` mengembalikan `database: connected` |
| `smoke-test.txt` | `smoke_test.sh` | 10/10 lulus (create, read, list, update, delete, validasi) |
| `security-test.txt` | `security_test.sh` | 30/30 lulus |
| `persistence-test.txt` | `persistence_test.sh` | 3/3 lulus, data tetap ada setelah cold start (Init Duration sekitar 255 ms) |
| `failure-lambda-outage.txt` | `failure_test.sh lambda-outage` | 3/3 lulus |
| `failure-pitr.txt` | `failure_test.sh pitr` | 5/5 lulus |
| `failure-db-permission.txt` | `failure_test.sh db-permission` | 5/5 lulus |

Ringkasan uji kegagalan:

- **Lambda dimatikan** (reserved concurrency 0): API langsung mengembalikan
  503. Alarm `lambda-throttles` masuk ALARM sekitar 1 menit kemudian. Setelah
  concurrency dikembalikan, API normal lagi dan alarm kembali OK.
- **Izin DynamoDB dicabut** (inline policy Deny `dynamodb:*` pada role
  Lambda): API mengembalikan 503 dengan pesan umum setelah sekitar 290 detik
  (propagasi IAM). Alarm `api-5xx` berbunyi dan email terkirim. Setelah
  policy dihapus, API pulih dan data tidak berubah.
- **Data terhapus**: item dihapus lewat API, lalu tabel di-restore dengan
  PITR ke tabel baru sesuai waktu sebelum penghapusan. Restore selesai
  sekitar 3 menit, item disalin kembali ke tabel utama, dan bisa dibaca lagi
  lewat API.

Folder `screenshots/` berisi konfirmasi subscription SNS dan email notifikasi
alarm (ALARM dan OK) yang diterima saat uji kegagalan.
