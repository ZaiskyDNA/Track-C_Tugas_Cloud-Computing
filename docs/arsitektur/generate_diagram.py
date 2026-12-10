"""Membuat diagram arsitektur as-built (SVG) lalu merendernya ke PNG & PDF.

    python3 docs/arsitektur/generate_diagram.py

Butuh rsvg-convert (paket librsvg2-bin) untuk PNG/PDF.
"""

import pathlib
import shutil
import subprocess
from xml.sax.saxutils import escape

OUT = pathlib.Path(__file__).parent
W, H = 1740, 960

# warna kategori layanan mengikuti konvensi ikon AWS
C = {
    "net": "#8C4FFF", "storage": "#3F8624", "security": "#DD344C",
    "compute": "#ED7100", "db": "#C925D1", "mgmt": "#E7157B", "neutral": "#232F3E",
}

parts = []


def box(x, y, w, h, title, lines, color, sub=None):
    parts.append(
        f'<g><rect x="{x}" y="{y}" width="{w}" height="{h}" rx="8" fill="#fff" stroke="{color}" stroke-width="2"/>'
        f'<rect x="{x}" y="{y}" width="{w}" height="8" rx="3" fill="{color}"/>'
        f'<text x="{x + w / 2}" y="{y + 34}" class="t">{escape(title)}</text>'
    )
    if sub:
        parts.append(f'<text x="{x + w / 2}" y="{y + 54}" class="s" fill="{color}">{escape(sub)}</text>')
    start = y + (76 if sub else 58)
    for i, line in enumerate(lines):
        parts.append(f'<text x="{x + w / 2}" y="{start + i * 18}" class="d">{escape(line)}</text>')
    parts.append("</g>")


def arrow(points, label=None, at=None, dashed=False, color="#232F3E", num=None, anchor="middle"):
    d = "M " + " L ".join(f"{px} {py}" for px, py in points)
    dash = ' stroke-dasharray="7 5"' if dashed else ""
    parts.append(f'<path d="{d}" fill="none" stroke="{color}" stroke-width="2"{dash} marker-end="url(#arr)"/>')
    if label:
        lx, ly = at
        if num:
            width = len(label) * 6.6
            cx = lx - width / 2 - 16 if anchor == "middle" else lx
            parts.append(f'<circle cx="{cx}" cy="{ly - 4}" r="10" fill="{C["neutral"]}"/>'
                         f'<text x="{cx}" y="{ly + 0.5}" class="n">{num}</text>')
            if anchor == "start":
                lx += 16
        parts.append(f'<text x="{lx}" y="{ly}" class="l" text-anchor="{anchor}">{escape(label)}</text>')


# ------------------------------------------------------------------ batas
parts.append(f'<rect x="300" y="50" width="1400" height="880" rx="12" fill="#F7F8FA" stroke="#232F3E" stroke-width="1.5"/>')
parts.append('<text x="322" y="80" class="z">AWS Cloud · ap-southeast-1 (Singapura) · stack CloudFormation "peminjaman-alat"</text>')

# ------------------------------------------------------------------ node
box(40, 390, 180, 120, "Pengguna", ["Browser", "(petugas lab)"], C["neutral"])

box(470, 120, 250, 130, "Amazon CloudFront", ["HTTPS (TLS), cache edge", "CSP · HSTS · X-Frame DENY"], C["net"], "CDN frontend")
box(840, 120, 250, 130, "Amazon S3", ["Bucket privat (Block Public", "Access), SSE-S3, TLS only"], C["storage"], "HTML · CSS · JS")
box(1210, 120, 450, 130, "AWS SAM → AWS CloudFormation", ["template.yaml = seluruh resource (IaC)", "sam deploy / sam delete · repo GitHub + CI",
                                                           "(pytest, cfn-lint, gitleaks)"], C["mgmt"], "deploy & cleanup")

box(470, 380, 250, 140, "Amazon Cognito", ["User Pool (tier Lite)", "self sign-up dimatikan", "password ≥ 12, token 60 menit"], C["security"], "login → JWT")
box(840, 380, 250, 140, "IAM Role Lambda", ["Get/Put/Update/Delete/Scan", "hanya tabel loans", "+ tulis log sendiri"], C["security"], "least privilege")

box(470, 600, 250, 150, "API Gateway (HTTP API)", ["JWT authorizer (Cognito)", "CORS: hanya domain CloudFront", "throttling burst 5 / 5 rps", "access log JSON"], C["net"], "6 route REST")
box(840, 600, 250, 150, "AWS Lambda", ["Python 3.12 · arm64", "256 MB · timeout 10 s", "validasi input, CRUD", "X-Ray tracing"], C["compute"], "peminjaman-alat-loans")
box(1210, 600, 250, 150, "Amazon DynamoDB", ["on-demand · PK loanId", "PITR 35 hari · SSE-KMS", "DeletionPolicy: Retain"], C["db"], "tabel peminjaman-alat-loans")

box(840, 810, 250, 100, "Amazon CloudWatch", ["Logs · metrik · dashboard", "3 alarm: 5xx, Errors, Throttles"], C["mgmt"])
box(1210, 810, 250, 100, "Amazon SNS", ["topik peminjaman-alat-alarms", "→ email admin"], C["mgmt"])

# ------------------------------------------------------------------ alur
arrow([(130, 390), (130, 185), (466, 185)], "GET halaman (HTTPS)", (395, 172), num="1")
arrow([(720, 185), (836, 185)], "OAC (SigV4)", (778, 172))
arrow([(220, 430), (466, 430)], "email + password", (395, 418), num="2")
arrow([(466, 475), (224, 475)], "ID token (JWT)", (395, 497), dashed=True)
arrow([(130, 510), (130, 690), (466, 690)], "REST + JWT", (400, 677), num="3")
arrow([(595, 600), (595, 524)], "verifikasi JWT (JWKS)", (605, 566), dashed=True, color=C["security"], anchor="start")
arrow([(720, 675), (836, 675)], "invoke", (785, 662), num="4")
arrow([(1090, 675), (1206, 675)], "CRUD item", (1160, 662), num="5")
arrow([(965, 520), (965, 596)], "assume role", (975, 566), dashed=True, color=C["security"], anchor="start")
arrow([(965, 750), (965, 806)], "log & metrik", (975, 785), dashed=True, color=C["mgmt"], anchor="start")
arrow([(595, 750), (595, 860), (836, 860)], "access log & metrik", (610, 850), dashed=True, color=C["mgmt"], anchor="start")
arrow([(1090, 860), (1206, 860)], "ALARM / OK", (1148, 848), color=C["mgmt"])

# ------------------------------------------------------------------ legenda
lg = [("#232F3E", False, "alur request"), ("#232F3E", True, "respons / data pendukung"),
      (C["security"], True, "kontrol keamanan / IAM"), (C["mgmt"], True, "observability")]
parts.append('<text x="1250" y="405" class="lh">Legenda</text>')
for i, (col, dashed, text) in enumerate(lg):
    y = 430 + i * 24
    dash = ' stroke-dasharray="7 5"' if dashed else ""
    parts.append(f'<line x1="1250" y1="{y}" x2="1290" y2="{y}" stroke="{col}" stroke-width="2"{dash}/>'
                 f'<text x="1300" y="{y + 4}" class="l" text-anchor="start">{text}</text>')

svg = f"""<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">
<defs>
  <marker id="arr" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
    <path d="M0 0 L10 5 L0 10 z" fill="context-stroke"/>
  </marker>
  <style>
    text {{ font-family: 'Noto Sans', 'DejaVu Sans', sans-serif; fill: #1b1f24; }}
    .t {{ font-size: 17px; font-weight: 700; text-anchor: middle; }}
    .s {{ font-size: 13px; font-weight: 600; text-anchor: middle; }}
    .d {{ font-size: 13px; text-anchor: middle; fill: #3d4752; }}
    .l {{ font-size: 12.5px; fill: #2b333c; }}
    .n {{ font-size: 12px; font-weight: 700; fill: #fff; text-anchor: middle; }}
    .z {{ font-size: 15px; font-weight: 700; fill: #232F3E; }}
    .lh {{ font-size: 13px; font-weight: 700; }}
    .title {{ font-size: 22px; font-weight: 700; }}
  </style>
</defs>
<rect width="100%" height="100%" fill="#fff"/>
<text x="40" y="36" class="title">Arsitektur as-built: API Peminjaman Alat Laboratorium (Track C, serverless)</text>
{''.join(parts)}
</svg>
"""

(OUT / "diagram-arsitektur.svg").write_text(svg, encoding="utf-8")
if shutil.which("rsvg-convert"):
    for fmt in ("png", "pdf"):
        args = ["rsvg-convert", "-f", fmt, "-o", str(OUT / f"diagram-arsitektur.{fmt}")]
        if fmt == "png":
            args[1:1] = ["-z", "1.5"]
        subprocess.run(args + [str(OUT / "diagram-arsitektur.svg")], check=True)
print("Diagram ditulis ke", OUT)
