// Frontend peminjaman alat: login Cognito (USER_PASSWORD_AUTH) lalu CRUD ke API Gateway.
// Semua data pengguna dirender dengan textContent (bukan innerHTML) untuk mencegah XSS.
(() => {
  "use strict";
  const cfg = window.APP_CONFIG || {};
  const $ = (id) => document.getElementById(id);
  const STATUS_LABEL = { DIPINJAM: "Dipinjam", DIKEMBALIKAN: "Dikembalikan", TERLAMBAT: "Terlambat" };
  let loans = [];

  // ------------------------------------------------------------ sesi
  const session = {
    get token() { return sessionStorage.getItem("idToken"); },
    get email() { return sessionStorage.getItem("email"); },
    save(token, email) { sessionStorage.setItem("idToken", token); sessionStorage.setItem("email", email); },
    clear() { sessionStorage.clear(); },
    expired() {
      try {
        const payload = JSON.parse(atob(this.token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")));
        return payload.exp * 1000 < Date.now() + 30000;
      } catch { return true; }
    },
  };

  async function login(email, password) {
    const res = await fetch(`https://cognito-idp.${cfg.region}.amazonaws.com/`, {
      method: "POST",
      headers: {
        "Content-Type": "application/x-amz-json-1.1",
        "X-Amz-Target": "AWSCognitoIdentityProviderService.InitiateAuth",
      },
      body: JSON.stringify({
        AuthFlow: "USER_PASSWORD_AUTH",
        ClientId: cfg.userPoolClientId,
        AuthParameters: { USERNAME: email, PASSWORD: password },
      }),
    });
    const data = await res.json();
    if (!res.ok) throw new Error(data.message || "Login gagal");
    if (!data.AuthenticationResult) throw new Error("Akun memerlukan langkah tambahan (" + data.ChallengeName + "). Hubungi admin.");
    session.save(data.AuthenticationResult.IdToken, email);
  }

  // ------------------------------------------------------------- API
  async function api(method, path, body) {
    if (session.expired()) { logout("Sesi berakhir, silakan masuk lagi."); throw new Error("Sesi berakhir"); }
    const res = await fetch(cfg.apiUrl + path, {
      method,
      headers: { Authorization: session.token, ...(body ? { "Content-Type": "application/json" } : {}) },
      body: body ? JSON.stringify(body) : undefined,
    });
    if (res.status === 401) { logout("Token tidak valid, silakan masuk lagi."); throw new Error("Tidak terautentikasi"); }
    const data = res.status === 204 ? null : await res.json().catch(() => null);
    if (!res.ok) throw new Error((data && data.message) || `Error ${res.status}`);
    return data;
  }

  async function checkHealth() {
    const el = $("health");
    try {
      const res = await fetch(cfg.apiUrl + "/health");
      el.textContent = res.ok ? "API aktif" : `API error ${res.status}`;
      el.className = "health " + (res.ok ? "ok" : "bad");
    } catch {
      el.textContent = "API tidak terjangkau";
      el.className = "health bad";
    }
  }

  // ---------------------------------------------------------- tampilan
  function toast(msg, kind = "") {
    const t = $("toast");
    t.textContent = msg;
    t.className = "toast show " + kind;
    clearTimeout(toast.timer);
    toast.timer = setTimeout(() => { t.className = "toast"; }, 3200);
  }

  function showView() {
    const loggedIn = session.token && !session.expired();
    $("login-view").hidden = loggedIn;
    $("app-view").hidden = !loggedIn;
    $("session").hidden = !loggedIn;
    if (loggedIn) {
      $("who").textContent = session.email;
      checkHealth();
      load();
    }
  }

  function logout(msg) {
    session.clear();
    showView();
    if (msg) $("login-error").textContent = msg;
  }

  function cell(text, cls) {
    const td = document.createElement("td");
    td.textContent = text;
    if (cls) td.className = cls;
    return td;
  }

  function btn(label, cls, onClick) {
    const b = document.createElement("button");
    b.type = "button";
    b.className = "btn small " + cls;
    b.textContent = label;
    b.addEventListener("click", onClick);
    return b;
  }

  function isOverdue(l) {
    return l.status === "DIPINJAM" && l.dueDate < new Date().toISOString().slice(0, 10);
  }

  function renderStats() {
    const count = (s) => loans.filter((l) => l.status === s).length;
    const overdue = loans.filter(isOverdue).length;
    const stats = [
      ["Total", loans.length, ""],
      ["Dipinjam", count("DIPINJAM"), "s-dipinjam"],
      ["Dikembalikan", count("DIKEMBALIKAN"), "s-dikembalikan"],
      ["Terlambat", count("TERLAMBAT") + overdue, "s-terlambat"],
    ];
    const box = $("stats");
    box.replaceChildren(...stats.map(([label, value, cls]) => {
      const d = document.createElement("div");
      d.className = "stat " + cls;
      const v = document.createElement("strong");
      v.textContent = value;
      const l = document.createElement("span");
      l.textContent = label;
      d.append(v, l);
      return d;
    }));
  }

  function render() {
    renderStats();
    const q = $("search").value.trim().toLowerCase();
    const f = $("filter").value;
    const shown = loans.filter((l) =>
      (!f || l.status === f) &&
      (!q || [l.equipmentName, l.borrowerName, l.borrowerId].some((v) => String(v).toLowerCase().includes(q))));

    const rows = shown.map((l) => {
      const tr = document.createElement("tr");
      const who = cell(l.borrowerName);
      const id = document.createElement("small");
      id.textContent = l.borrowerId;
      who.append(document.createElement("br"), id);

      const status = document.createElement("td");
      const badge = document.createElement("span");
      badge.className = "badge s-" + l.status.toLowerCase();
      badge.textContent = STATUS_LABEL[l.status] || l.status;
      status.append(badge);
      if (isOverdue(l)) {
        const warn = document.createElement("span");
        warn.className = "badge s-terlambat";
        warn.textContent = "lewat batas";
        status.append(" ", warn);
      }

      const actions = document.createElement("td");
      actions.className = "row-actions";
      if (l.status !== "DIKEMBALIKAN") {
        actions.append(btn("Kembalikan", "ok", () => setStatus(l, "DIKEMBALIKAN")));
      }
      actions.append(btn("Edit", "ghost", () => startEdit(l)), btn("Hapus", "danger-ghost", () => remove(l)));

      tr.append(cell(l.equipmentName, "strong"), who, cell(l.loanDate), cell(l.dueDate), status, actions);
      return tr;
    });
    $("rows").replaceChildren(...rows);
    $("empty").hidden = shown.length > 0;
  }

  async function load() {
    try {
      const data = await api("GET", "/loans");
      loans = data.items;
      render();
    } catch (e) { toast(e.message, "bad"); }
  }

  // ------------------------------------------------------------ form
  const form = $("loan-form");

  function resetForm() {
    form.reset();
    form.loanId.value = "";
    const today = new Date().toISOString().slice(0, 10);
    form.loanDate.value = today;
    form.dueDate.value = new Date(Date.now() + 3 * 864e5).toISOString().slice(0, 10);
    $("form-title").textContent = "Catat peminjaman baru";
    $("submit-btn").textContent = "Simpan";
    $("cancel-edit").hidden = true;
    $("form-error").textContent = "";
  }

  function startEdit(l) {
    for (const k of ["loanId", "equipmentName", "borrowerName", "borrowerId", "loanDate", "dueDate", "status"]) {
      form[k].value = l[k];
    }
    $("form-title").textContent = "Edit peminjaman";
    $("submit-btn").textContent = "Simpan perubahan";
    $("cancel-edit").hidden = false;
    form.equipmentName.focus();
  }

  async function setStatus(l, status) {
    try {
      await api("PUT", `/loans/${encodeURIComponent(l.loanId)}`, { status });
      toast(`${l.equipmentName} ditandai ${STATUS_LABEL[status].toLowerCase()}`, "ok");
      load();
    } catch (e) { toast(e.message, "bad"); }
  }

  async function remove(l) {
    const dlg = $("confirm");
    $("confirm-text").textContent = `Hapus data peminjaman "${l.equipmentName}" oleh ${l.borrowerName}?`;
    dlg.returnValue = "";
    dlg.showModal();
    dlg.addEventListener("close", async () => {
      if (dlg.returnValue !== "ok") return;
      try {
        await api("DELETE", `/loans/${encodeURIComponent(l.loanId)}`);
        toast("Data dihapus", "ok");
        load();
      } catch (e) { toast(e.message, "bad"); }
    }, { once: true });
  }

  form.addEventListener("submit", async (ev) => {
    ev.preventDefault();
    $("form-error").textContent = "";
    const body = Object.fromEntries(new FormData(form));
    const id = body.loanId;
    delete body.loanId;
    try {
      if (id) {
        await api("PUT", `/loans/${encodeURIComponent(id)}`, body);
        toast("Perubahan disimpan", "ok");
      } else {
        await api("POST", "/loans", body);
        toast("Peminjaman dicatat", "ok");
      }
      resetForm();
      load();
    } catch (e) { $("form-error").textContent = e.message; }
  });

  $("cancel-edit").addEventListener("click", resetForm);
  $("refresh").addEventListener("click", load);
  $("search").addEventListener("input", render);
  $("filter").addEventListener("change", render);
  $("logout").addEventListener("click", () => logout());

  $("login-form").addEventListener("submit", async (ev) => {
    ev.preventDefault();
    const f = ev.target;
    $("login-error").textContent = "";
    f.querySelector("button").disabled = true;
    try {
      await login(f.email.value.trim(), f.password.value);
      f.reset();
      showView();
    } catch (e) {
      $("login-error").textContent = e.message;
    } finally {
      f.querySelector("button").disabled = false;
    }
  });

  if (!cfg.apiUrl) {
    document.body.prepend(Object.assign(document.createElement("p"), {
      className: "error center", textContent: "config.js belum dibuat. Jalankan scripts/deploy.sh.",
    }));
  }
  resetForm();
  showView();
})();
