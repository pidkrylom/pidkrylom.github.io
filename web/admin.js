/* Під Крилом — панель працівників. Усі права перевіряє база (функції staff_*), а не ця сторінка. */
(function () {
  "use strict";

  var CFG = window.PK_CONFIG || {};
  var root = document.getElementById("root");
  var who = document.getElementById("who");
  var toastEl = document.getElementById("toast");
  if (!window.supabase) { root.innerHTML = '<div class="wrap warn" style="margin-top:40px">Немає інтернету.</div>'; return; }
  var sb = window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, { auth: { persistSession: true, autoRefreshToken: true } });

  var S = { user: null, me: null, tab: "home", data: {}, chat: null, mfa: null, busy: false };
  var TABS = {
    owner: [["home", "Головна"], ["sales", "Продажі"], ["promos", "Промокоди"], ["chats", "Чати"], ["find", "Пошук батьків"], ["staff", "Працівники"], ["audit", "Журнал дій"]],
    sales: [["home", "Головна"], ["sales", "Продажі"], ["promos", "Промокоди"]],
    support: [["home", "Головна"], ["chats", "Чати"], ["find", "Пошук батьків"]]
  };
  var ROLE = { owner: "Власник", sales: "Продажі", support: "Підтримка" };
  var TIER = { premium: "Преміум", plus: "Преміум+", free: "Безкоштовний" };
  var SALE = { created: "Створено", delivered: "Передано покупцю", confirmed: "Покупець отримав", not_received: "Не отримав!" };

  function esc(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }
  var tt; function toast(m) { toastEl.innerHTML = '<div class="toast" role="status">' + esc(m) + "</div>"; clearTimeout(tt); tt = setTimeout(function () { toastEl.innerHTML = ""; }, 3500); }
  function dt(s) { return s ? new Date(s).toLocaleString("uk-UA", { day: "2-digit", month: "2-digit", year: "numeric", hour: "2-digit", minute: "2-digit" }) : "—"; }
  function money(n) { return (n || 0).toLocaleString("uk-UA") + " грн"; }
  async function rpc(fn, args) {
    var r = await sb.rpc(fn, args || {});
    if (r.error) { toast(/access denied/i.test(r.error.message) ? "Немає доступу" : "Помилка: " + r.error.message); throw r.error; }
    return r.data;
  }

  // ---------- Автовихід через 30 хвилин без дій ----------
  var idleAt = Date.now();
  ["click", "keydown", "mousemove", "touchstart"].forEach(function (e) { document.addEventListener(e, function () { idleAt = Date.now(); }, { passive: true }); });
  setInterval(function () {
    if (S.user && Date.now() - idleAt > 30 * 60 * 1000) { sb.auth.signOut(); toast("Вихід через 30 хвилин без дій"); }
  }, 30000);

  // ---------- Вхід ----------
  function renderLogin(msg) {
    who.innerHTML = "";
    root.innerHTML = '<main style="padding:56px 20px;display:flex;justify-content:center"><form class="card stack fade-in" id="login" style="width:100%;max-width:420px;padding:32px">' +
      '<h1 style="font-size:24px;font-weight:800">Вхід для працівників</h1>' +
      '<p class="muted" style="margin:0;font-size:14px">Лише для працівників «Під Крилом». Пароль той самий, що й у кабінеті на сайті. Новий працівник вводить у поле «Пароль» одноразовий код від власника.</p>' +
      '<div><label for="em">Робочий email</label><input class="field" id="em" type="email" required autocomplete="username"></div>' +
      '<div><label for="pw">Пароль або одноразовий код</label><input class="field" id="pw" type="password" required autocomplete="current-password"></div>' +
      '<button class="btn primary big" type="submit">Увійти</button>' + (msg ? '<div class="warn">' + esc(msg) + "</div>" : "") + "</form></main>";
  }

  /** Одноразовий код прийнято — створюємо пароль (або входимо в існуючий акаунт) */
  function renderCreatePassword() {
    var inv = S.invite, role = ROLE[inv.role] || inv.role;
    var body = inv.exists
      ? '<form class="stack" id="login-existing"><p style="margin:0">Цей email уже має акаунт на сайті. Введіть свій пароль від кабінету, і роль «' + role + '» додасться до нього.</p>' +
        '<div><label for="op">Ваш пароль</label><input class="field" id="op" type="password" required autocomplete="current-password"></div><button class="btn primary big" type="submit">Увійти й отримати доступ</button></form>'
      : '<form class="stack" id="create-pass"><div><label for="np1">Новий пароль</label><input class="field" id="np1" type="password" minlength="10" required autocomplete="new-password"></div>' +
        '<div><label for="np2">Повторіть пароль</label><input class="field" id="np2" type="password" minlength="10" required autocomplete="new-password"></div>' +
        '<p class="muted" style="margin:0;font-size:13px">Щонайменше 10 символів. Не використовуйте пароль від інших сайтів.</p><button class="btn primary big" type="submit">Створити пароль і увійти</button></form>';
    root.innerHTML = '<main style="padding:56px 20px;display:flex;justify-content:center"><div class="card stack fade-in" style="width:100%;max-width:440px;padding:32px">' +
      '<span class="pill green" style="align-self:flex-start">Одноразовий код прийнято</span>' +
      '<h1 style="font-size:24px;font-weight:800">Вітаємо' + (inv.name ? ", " + esc(inv.name) : "") + "!</h1>" +
      '<p class="muted" style="margin:0">Ваша роль: <b style="color:#121A2B">' + role + "</b> · " + esc(inv.email) + "</p>" + body +
      '<button class="btn" style="border:none" data-act="back-login">Назад</button></div></main>';
  }

  async function redeemInvite(code) {
    var rr = (await sb.rpc("staff_invite_redeem", { p_code: code })).data || {};
    S.invite = null; S.pendingInvite = null;
    if (!rr.ok) { toast("Код уже використано або він закінчився"); return; }
    toast("Готово! Доступ надано");
    await afterLogin();
  }

  async function afterLogin() {
    if (S.pendingInvite) { var pc = S.pendingInvite; S.pendingInvite = null; await sb.rpc("staff_invite_redeem", { p_code: pc }); }
    if (S.invite) return;
    var me = (await sb.rpc("staff_me")).data;
    if (!me) { renderLogin("Цей акаунт не має доступу до панелі. Зверніться до власника."); await sb.auth.signOut(); return; }
    S.me = me;
    S.tab = "home";
    render();
  }

  // ---------- Двоетапна перевірка (обов'язкова) ----------
  async function renderMfa() {
    who.innerHTML = '<button class="btn small" data-act="logout">Вийти</button>';
    var f = await sb.auth.mfa.listFactors();
    var verified = (f.data && f.data.totp || []).filter(function (x) { return x.status === "verified"; })[0];
    if (verified) {
      S.mfa = { factorId: verified.id, enroll: false };
      root.innerHTML = '<main style="padding:56px 20px;display:flex;justify-content:center"><form class="card stack fade-in" id="mfa" style="width:100%;max-width:420px;padding:32px">' +
        '<h1 style="font-size:24px;font-weight:800">Код з Google Authenticator</h1><p class="muted" style="margin:0">Відкрийте застосунок і введіть 6 цифр для «Під Крилом».</p>' +
        '<input class="field code-in" id="mfa-code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" required aria-label="Код">' +
        '<button class="btn primary big" type="submit">Підтвердити</button></form></main>';
    } else {
      // Прибрати недороблені спроби й почати налаштування
      (f.data && f.data.all || []).filter(function (x) { return x.status !== "verified"; }).forEach(function (x) { sb.auth.mfa.unenroll({ factorId: x.id }); });
      var e = await sb.auth.mfa.enroll({ factorType: "totp", friendlyName: "Під Крилом " + Date.now() });
      if (e.error) { root.innerHTML = '<div class="wrap warn" style="margin-top:40px">Не вдалося увімкнути 2FA: ' + esc(e.error.message) + "</div>"; return; }
      S.mfa = { factorId: e.data.id, enroll: true };
      root.innerHTML = '<main style="padding:40px 20px;display:flex;justify-content:center"><form class="card stack fade-in" id="mfa" style="width:100%;max-width:460px;padding:32px">' +
        '<h1 style="font-size:24px;font-weight:800">Увімкніть двоетапну перевірку</h1>' +
        '<ol style="margin:0;padding-left:20px;line-height:1.7"><li>Встановіть <b>Google Authenticator</b> на телефон.</li><li>Натисніть «+» → «Сканувати QR-код» і наведіть на код нижче.</li><li>Введіть 6 цифр, які покаже застосунок.</li></ol>' +
        '<img class="qr" alt="QR-код для Google Authenticator" src="' + esc(e.data.totp.qr_code) + '" style="align-self:center">' +
        '<details><summary class="muted" style="cursor:pointer">Не сканується? Ключ для ручного введення</summary><code style="word-break:break-all">' + esc(e.data.totp.secret) + "</code></details>" +
        '<input class="field code-in" id="mfa-code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" required aria-label="Код">' +
        '<button class="btn primary big" type="submit">Увімкнути</button></form></main>';
    }
    var i = document.getElementById("mfa-code"); if (i) i.focus();
  }

  // ---------- Панель ----------
  function render() {
    var tabs = TABS[S.me.role] || [];
    who.innerHTML = '<span class="muted" style="font-size:14px">' + esc(S.me.name || S.me.email) + " · " + ROLE[S.me.role] + '</span><button class="btn small" data-act="logout">Вийти</button>';
    root.innerHTML = '<main class="wrap stack" style="padding-top:24px;padding-bottom:56px"><nav class="adm-tabs" aria-label="Розділи">' +
      tabs.map(function (t) { return '<button data-act="tab" data-tab="' + t[0] + '" class="' + (S.tab === t[0] ? "on" : "") + '">' + t[1] + "</button>"; }).join("") +
      '</nav><section id="pane" class="stack fade-in"><p class="muted">Завантаження…</p></section></main>';
    loadTab();
  }

  async function loadTab() {
    var pane = document.getElementById("pane");
    try {
      if (S.tab === "home") {
        var st = await rpc("staff_stats");
        if (S.me.role === "owner") { try { st.stars = await rpc("staff_stars"); } catch (e) { st.stars = null; } }
        pane.innerHTML = homeHtml(st);
      }
      if (S.tab === "sales") pane.innerHTML = salesHtml(await rpc("staff_list_sales", { p_limit: 200 }));
      if (S.tab === "promos") pane.innerHTML = promosHtml(await rpc("staff_list_promos"));
      if (S.tab === "chats") { S.data.threads = await rpc("staff_threads"); pane.innerHTML = chatsHtml(); if (S.chat) openChat(S.chat, true); }
      if (S.tab === "find") pane.innerHTML = findHtml();
      if (S.tab === "staff") pane.innerHTML = staffHtml(await rpc("staff_list"));
      if (S.tab === "audit") pane.innerHTML = auditHtml(await rpc("staff_audit_log", { p_limit: 300 }));
    } catch (e) { pane.innerHTML = '<div class="warn">Не вдалося завантажити. Можливо, сесія закінчилась — увійдіть знову.</div>'; }
  }

  /** Красивий вибір замість випадного списку: кнопки + приховане поле з тим самим id */
  function choice(id, label, opts, value) {
    return '<div style="flex:1 1 200px"><span style="font-size:14px;font-weight:600;display:block;margin-bottom:6px" id="' + id + '-l">' + label + '</span>' +
      '<div class="choice" role="radiogroup" aria-labelledby="' + id + '-l">' + opts.map(function (o) {
        var on = String(o[0]) === String(value);
        return '<button type="button" role="radio" aria-checked="' + on + '" class="' + (on ? "on" : "") + '" data-act="pick" data-for="' + id + '" data-v="' + o[0] + '">' + o[1] + (o[2] ? "<small>" + o[2] + "</small>" : "") + "</button>";
      }).join("") + '</div><input type="hidden" id="' + id + '" value="' + value + '"></div>';
  }

  function homeHtml(st) {
    var h = '<div class="grid2">' +
      [["Батьків", st.parents], ["Дітей під'єднано", st.children], ["Преміум", st.premium], ["Преміум+", st.plus], ["Нових за тиждень", st.new_week], ["Відкритих чатів", st.open_chats + (st.flagged_chats ? " (" + st.flagged_chats + " термінових)" : "")]]
        .map(function (x) { return '<div class="card st">' + x[0] + "<b>" + esc(x[1]) + "</b></div>"; }).join("") + "</div>";
    if (st.revenue) {
      var r = st.revenue;
      h += '<h2 style="font-size:20px;font-weight:800;margin-top:8px">' + (S.me.role === "owner" ? "Заробіток" : "Мої продажі") + '</h2><div class="grid2">' +
        '<div class="card st">Усього<b>' + money(r.total) + '</b></div><div class="card st">Цього місяця<b>' + money(r.this_month) + "</b></div>" +
        '<div class="card st">Підтверджено покупцями<b>' + money(r.confirmed) + '</b></div><div class="card st">Проблемних продажів<b style="color:' + (r.problems ? "#B42318" : "#121A2B") + '">' + r.problems + "</b></div></div>";
      if (r.by_month && r.by_month.length) h += '<div class="card"><b>По місяцях</b><div class="tbl"><table class="t"><tr><th>Місяць</th><th>Сума</th></tr>' + r.by_month.map(function (m) { return "<tr><td>" + esc(m.month) + "</td><td>" + money(m.sum) + "</td></tr>"; }).join("") + "</table></div></div>";
      if (r.by_seller && r.by_seller.length) h += '<div class="card"><b>По працівниках</b><div class="tbl"><table class="t"><tr><th>Продавець</th><th>Продажів</th><th>Сума</th></tr>' + r.by_seller.map(function (m) { return "<tr><td>" + esc(m.seller) + "</td><td>" + m.count + "</td><td>" + money(m.sum) + "</td></tr>"; }).join("") + "</table></div></div>";
    }
    if (st.stars) {
      var z = st.stars;
      h += '<h2 style="font-size:20px;font-weight:800;margin-top:8px">Telegram ⭐</h2><div class="grid2">' +
        '<div class="card st">Усього зірок<b>' + z.total + ' ⭐</b></div><div class="card st">Цього місяця<b>' + z.this_month + ' ⭐</b></div>' +
        '<div class="card st">Оплат<b>' + z.count + '</b></div><div class="card st">Приблизно в гривнях<b>≈ ' + money(Math.round(z.total * 0.013 * 41)) + "</b></div></div>";
      if (z.last && z.last.length) h += '<div class="card"><b>Останні оплати</b><div class="tbl"><table class="t"><tr><th>Дата</th><th>Батьки</th><th>Тариф</th><th>Зірок</th></tr>' + z.last.map(function (p) {
        return "<tr><td>" + new Date(p.created_at).toLocaleString("uk-UA") + "</td><td>" + esc(p.email || "—") + "</td><td>" + (p.tier === "plus" ? "Преміум+" : "Преміум") + " · " + (p.months === 12 ? "рік" : "місяць") + "</td><td>" + p.stars + "</td></tr>";
      }).join("") + "</table></div></div>";
    }
    return h;
  }

  function salesHtml(list) {
    var h = '<form class="card stack" id="sale-form"><h2 style="font-size:20px;font-weight:800">Новий продаж</h2>' +
      '<p class="muted" style="margin:0;font-size:14px">Після оплати створіть промокод для покупця, передайте його і натисніть «Передав покупцю». Покупець у кабінеті підтвердить, чи отримав доступ.</p>' +
      '<div class="row"><div style="flex:2 1 240px"><label for="s-email">Email покупця (як у кабінеті)</label><input class="field" id="s-email" type="email" required></div>' +
      '</div><div class="row" style="align-items:flex-start">' + choice("s-tier", "Тариф", [["premium", "Преміум", "до 5 дітей"], ["plus", "Преміум+", "до 10 дітей, завдання"]], "premium") +
      choice("s-months", "Термін", [["1", "1 місяць"], ["12", "1 рік", "вигідніше"]], "1") + "</div>" +
      '<div class="muted" id="s-price" style="font-size:14px">Ціна: 99 грн</div><button class="btn primary" type="submit" style="align-self:flex-start">Створити промокод</button><div id="s-result"></div></form>';
    h += '<div class="card"><h2 style="font-size:20px;font-weight:800;margin-bottom:8px">Продажі</h2><div class="tbl"><table class="t"><tr><th>№</th><th>Покупець</th><th>Тариф</th><th>Ціна</th><th>Код</th><th>Статус</th><th>Продавець</th><th></th></tr>' +
      list.map(function (s) {
        return "<tr><td>" + s.id + "</td><td>" + esc(s.buyer_email) + "</td><td>" + TIER[s.tier] + " · " + (s.months === 12 ? "рік" : "місяць") + "</td><td>" + money(s.price_uah) + '</td><td class="mono">' + esc(s.promo_code) + (s.used ? " ✓" : "") + "</td>" +
          '<td style="color:' + (s.status === "not_received" ? "#B42318" : s.status === "confirmed" ? "#1E7B4F" : "#121A2B") + ';font-weight:600">' + SALE[s.status] + (s.reason ? '<div class="muted" style="font-weight:400">' + esc(s.reason) + "</div>" : "") + "</td>" +
          "<td>" + esc(s.seller_email || "—") + '<div class="muted">' + dt(s.created_at) + "</div></td><td>" + (s.status === "created" ? '<button class="btn small" data-act="deliver" data-id="' + s.id + '">Передав покупцю</button>' : "") + "</td></tr>";
      }).join("") + "</table></div>" + (list.length ? "" : '<p class="muted">Продажів ще немає.</p>') + "</div>";
    return h;
  }

  function promosHtml(list) {
    return '<form class="card stack" id="promo-form"><h2 style="font-size:20px;font-weight:800">Новий промокод</h2>' +
      '<p class="muted" style="margin:0;font-size:14px">Для акцій і подарунків. Для продажу конкретному покупцю краще використовувати «Продажі» — так видно, чи він отримав доступ.</p>' +
      '<div class="row"><div style="flex:2 1 200px"><label for="p-code">Код (A–Z, 0–9, -)</label><input class="field mono" id="p-code" required pattern="[A-Za-z0-9-]{4,30}" style="text-transform:uppercase"></div>' +
      '<div style="flex:1 1 110px"><label for="p-days">Днів</label><input class="field" id="p-days" type="number" min="1" max="730" value="30" required></div>' +
      '<div style="flex:1 1 110px"><label for="p-uses">Скільки людей</label><input class="field" id="p-uses" type="number" min="1" max="10000" value="1" required></div>' +
      "</div>" + choice("p-tier", "Тариф", [["premium", "Преміум"], ["plus", "Преміум+"]], "premium") +
      '<div><label for="p-note">Примітка</label><input class="field" id="p-note" maxlength="200"></div><button class="btn primary" type="submit" style="align-self:flex-start">Створити</button></form>' +
      '<div class="card"><div class="tbl"><table class="t"><tr><th>Код</th><th>Тариф</th><th>Днів</th><th>Використано</th><th>Примітка</th><th>Створено</th></tr>' +
      list.map(function (p) { return '<tr><td class="mono">' + esc(p.code) + "</td><td>" + TIER[p.tier] + "</td><td>" + p.days + "</td><td>" + p.used + " / " + p.max_uses + "</td><td>" + esc(p.note || "") + "</td><td>" + dt(p.created_at) + "</td></tr>"; }).join("") + "</table></div></div>";
  }

  function chatsHtml() {
    var list = S.data.threads || [];
    return '<div class="card"><div class="chat"><div class="chat-list" role="list">' +
      (list.length ? list.map(function (t) {
        return '<button role="listitem" data-act="open-chat" data-id="' + t.parent_id + '" class="' + (S.chat === t.parent_id ? "on" : "") + '">' +
          '<b>' + esc(t.name || t.email) + "</b>" + (t.flagged ? ' <span class="pill red">Терміново</span>' : "") + (t.staff_unread ? '<span class="badge">' + t.staff_unread + "</span>" : "") +
          '<div class="muted" style="font-size:13px">' + esc(t.email) + " · " + (t.status === "open" ? "відкрито" : "закрито") + '</div><div class="muted" style="font-size:13px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">' + esc(t.last || "") + "</div></button>";
      }).join("") : '<p class="muted">Повідомлень ще немає.</p>') +
      '</div><div class="chat-box" id="chat-box"><p class="muted">Оберіть розмову зліва.</p></div></div></div>';
  }

  async function openChat(parent, keepScroll) {
    S.chat = parent;
    var box = document.getElementById("chat-box");
    if (!box) return;
    var msgs = await rpc("staff_thread_messages", { p_parent: parent });
    var t = (S.data.threads || []).filter(function (x) { return x.parent_id === parent; })[0] || {};
    box.innerHTML = '<div style="display:flex;justify-content:space-between;align-items:center;gap:8px"><b>' + esc(t.name || "") + " · " + esc(t.email || "") + '</b><button class="btn small" data-act="close-chat">Закрити розмову</button></div>' +
      '<div class="msgs" id="msgs">' + msgs.map(function (m) {
        return '<div class="msg ' + (m.system ? "sys" : m.from_staff ? "me" : "them") + '">' + esc(m.body) + "<small>" + (m.from_staff ? esc(m.staff_name || "Підтримка") + " · " : "") + dt(m.created_at) + "</small></div>";
      }).join("") + "</div>" +
      '<form class="row" id="reply-form" style="flex-wrap:nowrap;gap:8px"><label for="reply" style="position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0)">Відповідь</label><textarea class="field" id="reply" rows="2" style="height:auto;padding:10px 14px;flex:1 1 auto;min-width:0" placeholder="Відповідь батькам…" required></textarea><button class="btn primary" type="submit">Надіслати</button></form>';
    var m = document.getElementById("msgs"); m.scrollTop = m.scrollHeight;
    document.querySelectorAll(".chat-list button").forEach(function (b) { b.classList.toggle("on", b.getAttribute("data-id") === parent); });
  }
  setInterval(async function () {
    if (!S.me || S.tab !== "chats" || document.activeElement && document.activeElement.id === "reply") return;
    try { S.data.threads = await rpc("staff_threads"); var pane = document.getElementById("pane"); if (pane) { pane.innerHTML = chatsHtml(); if (S.chat) openChat(S.chat); } } catch (e) {}
  }, 8000);

  function findHtml() {
    return '<form class="card row" id="find-form" style="gap:10px"><div style="flex:1 1 260px"><label for="f-email">Email батька</label><input class="field" id="f-email" type="email" required></div><button class="btn primary" type="submit" style="align-self:flex-end">Знайти</button></form><div id="found"></div>';
  }

  function foundHtml(p) {
    var h = '<div class="card stack"><h2 style="font-size:20px;font-weight:800">' + esc(p.name || "Без імені") + " · " + esc(p.email) + "</h2>" +
      '<div class="muted">' + (p.role === "mom" ? "Мама" : "Тато") + " · зареєстровано " + dt(p.created_at) + "</div>" +
      "<div><b>Тариф:</b> " + TIER[p.tier] + (p.premium_until ? " (до " + dt(p.premium_until) + ")" : "") + "</div>" +
      "<div><b>Доступ підтримки:</b> " + (p.support_access ? '<span style="color:#1E7B4F;font-weight:600">дозволено до ' + dt(p.support_until) + "</span>" : "не надано (попросіть батьків натиснути «Дати доступ підтримці» в кабінеті)") + "</div>" +
      '<div class="tbl"><table class="t"><tr><th>Дитина</th><th>Телефон</th><th>Був на зв\'язку</th><th>Захист</th><th>Батарея</th></tr>' +
      (p.children || []).map(function (c) { return "<tr><td>" + esc(c.name) + "</td><td>" + esc(c.device || "") + "</td><td>" + dt(c.last_seen) + "</td><td>" + (c.protection_ok ? "працює" : '<span style="color:#B42318">вимкнено</span>') + "</td><td>" + (c.battery != null ? c.battery + "%" : "—") + "</td></tr>"; }).join("") + "</table></div>";
    if (p.support_access) h += '<button class="btn" style="align-self:flex-start" data-act="child-details" data-id="' + p.id + '">Показати налаштування дітей</button><div id="child-details"></div>';
    h += '<form class="row" id="extend-form" data-id="' + p.id + '" style="gap:8px;align-items:flex-end"><div><label for="x-days">Продовжити на днів</label><input class="field" id="x-days" type="number" min="1" max="' + (S.me.role === "owner" ? 730 : 30) + '" value="7" style="width:120px"></div>' +
      choice("x-tier", "Тариф", [["premium", "Преміум"], ["plus", "Преміум+"]], "premium") + '<button class="btn" type="submit">Продовжити</button></form>' +
      (S.me.role !== "owner" ? '<p class="muted" style="margin:0;font-size:13px">Підтримка може продовжити максимум на 30 днів. Кожна дія записується в журнал.</p>' : "") + "</div>";
    return h;
  }

  function staffHtml(list) {
    return '<form class="card stack" id="staff-form"><h2 style="font-size:20px;font-weight:800">Додати працівника</h2>' +
      '<p class="muted" style="margin:0;font-size:14px">Спершу працівник реєструється на сайті (кабінет батьків) своєю робочою поштою. Потім ви додаєте його тут. При першому вході в панель він налаштує Google Authenticator.</p>' +
      '<div class="row"><div style="flex:2 1 220px"><label for="a-email">Email</label><input class="field" id="a-email" type="email" required></div><div style="flex:1 1 160px"><label for="a-name">Ім\'я</label><input class="field" id="a-name" maxlength="60" required></div>' +
      "</div>" + choice("a-role", "Роль", [["sales", "Продажі", "промокоди й продажі"], ["support", "Підтримка", "чати й допомога"]], "sales") +
      '<button class="btn primary" type="submit" style="align-self:flex-start">Додати</button></form>' +
      '<div class="card"><div class="tbl"><table class="t"><tr><th>Ім\'я</th><th>Email</th><th>Роль</th><th>Статус</th><th></th></tr>' +
      list.map(function (s) {
        return "<tr><td>" + esc(s.name) + "</td><td>" + esc(s.email) + "</td><td>" + ROLE[s.role] + "</td><td>" + (s.active ? "активний" : '<span style="color:#B42318">вимкнено</span>') + "</td><td>" +
          (s.role !== "owner" ? '<button class="btn small" data-act="staff-toggle" data-id="' + s.user_id + '" data-on="' + (s.active ? "0" : "1") + '">' + (s.active ? "Вимкнути доступ" : "Увімкнути") + "</button>" : "") + "</td></tr>";
      }).join("") + "</table></div></div>";
  }

  var ACT = { create_sale: "Створив продаж", sale_delivered: "Передав промокод", create_promo: "Створив промокод", chat_reply: "Відповів у чаті", chat_close: "Закрив чат",
    find_parent: "Шукав батька", view_child_settings: "Переглянув налаштування дітей", extend_premium: "Продовжив Преміум", staff_add: "Додав працівника",
    staff_enable: "Увімкнув працівника", staff_disable: "Вимкнув працівника" };
  function auditHtml(list) {
    return '<div class="card"><h2 style="font-size:20px;font-weight:800;margin-bottom:8px">Журнал дій</h2><p class="muted" style="margin:0 0 8px;font-size:14px">Записи не можна змінити чи видалити.</p><div class="tbl"><table class="t"><tr><th>Коли</th><th>Хто</th><th>Що</th><th>Деталі</th></tr>' +
      list.map(function (a) { return "<tr><td>" + dt(a.created_at) + "</td><td>" + esc(a.staff_email || "—") + "</td><td>" + esc(ACT[a.action] || a.action) + '</td><td class="mono" style="font-size:12px">' + esc(JSON.stringify(a.details)) + "</td></tr>"; }).join("") + "</table></div></div>";
  }

  // ---------- Дії ----------
  document.addEventListener("click", async function (e) {
    var el = e.target.closest("[data-act]"); if (!el) return;
    var a = el.getAttribute("data-act");
    try {
      if (a === "pick") {
        var id = el.getAttribute("data-for");
        document.getElementById(id).value = el.getAttribute("data-v");
        el.parentNode.querySelectorAll("button").forEach(function (b) { var on = b === el; b.classList.toggle("on", on); b.setAttribute("aria-checked", on); });
        if (id === "s-tier" || id === "s-months") updatePrice();
      }
      if (a === "logout") { await sb.auth.signOut(); }
      if (a === "back-login") { S.invite = null; renderLogin(); }
      if (a === "tab") { S.tab = el.getAttribute("data-tab"); render(); }
      if (a === "deliver") { await rpc("staff_mark_delivered", { p_id: +el.getAttribute("data-id") }); toast("Позначено. Покупець побачить у кабінеті питання «Чи отримали доступ?»"); loadTab(); }
      if (a === "open-chat") { openChat(el.getAttribute("data-id")); }
      if (a === "close-chat") { await rpc("staff_close_thread", { p_parent: S.chat }); toast("Розмову закрито"); S.data.threads = await rpc("staff_threads"); document.getElementById("pane").innerHTML = chatsHtml(); }
      if (a === "child-details") {
        var d = await rpc("staff_child_details", { p_parent: el.getAttribute("data-id") });
        var box = document.getElementById("child-details");
        if (d.error) { box.innerHTML = '<div class="warn">Батьки не надали доступ або він закінчився.</div>'; return; }
        box.innerHTML = '<div class="tbl"><table class="t"><tr><th>Дитина</th><th>Ліміт/день</th><th>Ніч</th><th>Школа</th><th>Нові додатки</th><th>Заблоковано</th><th>З лімітом</th><th>Сайтів</th><th>Захист</th></tr>' +
          d.map(function (c) { return "<tr><td>" + esc(c.name) + "</td><td>" + (c.weekly_limits ? "по днях" : (c.daily_limit_min ? c.daily_limit_min + " хв" : "—")) + "</td><td>" + (c.night_enabled ? esc(c.night) : "—") + "</td><td>" + (c.school_enabled ? esc(c.school) : "—") + "</td><td>" + (c.approve_installs ? "з дозволу" : "вільно") + "</td><td>" + c.blocked_apps + "</td><td>" + c.limited_apps + "</td><td>" + c.sites + "</td><td>" + (c.protection_ok ? "так" : "ні") + "</td></tr>"; }).join("") + "</table></div>";
      }
      if (a === "staff-toggle") { await rpc("staff_set_active", { p_user: el.getAttribute("data-id"), p_active: el.getAttribute("data-on") === "1" }); toast("Збережено"); loadTab(); }
    } catch (err) {}
  });

  function updatePrice() {
    var tier = document.getElementById("s-tier").value, m = +document.getElementById("s-months").value;
    var p = tier === "plus" ? (m === 12 ? 1199 : 149) : (m === 12 ? 799 : 99);
    document.getElementById("s-price").textContent = "Ціна: " + p + " грн";
  }

  document.addEventListener("submit", async function (e) {
    var f = e.target; e.preventDefault();
    try {
      if (f.id === "login") {
        var em = document.getElementById("em").value.trim(), pw = document.getElementById("pw").value;
        var r = await sb.auth.signInWithPassword({ email: em, password: pw });
        if (!r.error) return;
        // Пароль не підійшов — можливо, це одноразовий код від власника
        var inv = (await sb.rpc("staff_invite_check", { p_email: em, p_code: pw })).data || {};
        if (inv.ok) { S.invite = { email: em, code: pw, role: inv.role, name: inv.name, exists: inv.exists }; renderCreatePassword(); return; }
        renderLogin(inv.error === "locked" ? "Код заблоковано після 5 неправильних спроб. Попросіть у власника новий." : "Неправильний email, пароль або код.");
      }
      if (f.id === "create-pass") {
        var p1 = document.getElementById("np1").value, p2 = document.getElementById("np2").value;
        if (p1.length < 10) { toast("Пароль має бути не коротший за 10 символів"); return; }
        if (p1 !== p2) { toast("Паролі не збігаються"); return; }
        var su = await sb.auth.signUp({ email: S.invite.email, password: p1, options: { data: { name: S.invite.name, role: "dad" } } });
        if (su.error) { toast(/already/i.test(su.error.message) ? "Цей email уже зареєстровано" : "Помилка: " + su.error.message); return; }
        if (!su.data.session) { toast("Підтвердіть email у листі, потім увійдіть зі своїм паролем"); S.pendingInvite = S.invite.code; return; }
        await redeemInvite(S.invite.code);
      }
      if (f.id === "login-existing") {
        var le = await sb.auth.signInWithPassword({ email: S.invite.email, password: document.getElementById("op").value });
        if (le.error) { toast("Неправильний пароль"); return; }
        await redeemInvite(S.invite.code);
      }
      if (f.id === "mfa") {
        var code = document.getElementById("mfa-code").value.replace(/\D/g, "");
        var v = await sb.auth.mfa.challengeAndVerify({ factorId: S.mfa.factorId, code: code });
        if (v.error) { toast("Неправильний код. Спробуйте ще раз."); return; }
        await sb.auth.refreshSession();
        await afterLogin();
      }
      if (f.id === "sale-form") {
        var res = await rpc("staff_create_sale", { p_email: document.getElementById("s-email").value, p_tier: document.getElementById("s-tier").value, p_months: +document.getElementById("s-months").value });
        if (res.error) { toast(res.error === "bad_email" ? "Перевірте email" : "Помилка"); return; }
        document.getElementById("s-result").innerHTML = '<div class="warn"><b>Промокод: <span class="mono" style="font-size:20px">' + esc(res.code) + "</span></b> (" + res.price + ' грн)<br>Надішліть його покупцю, а потім натисніть «Передав покупцю» в таблиці нижче.</div>';
        var t = await rpc("staff_list_sales", { p_limit: 200 }); var keep = document.getElementById("s-result").innerHTML;
        document.getElementById("pane").innerHTML = salesHtml(t); document.getElementById("s-result").innerHTML = keep;
      }
      if (f.id === "promo-form") {
        var pr = await rpc("staff_create_promo", { p_code: document.getElementById("p-code").value, p_days: +document.getElementById("p-days").value, p_max_uses: +document.getElementById("p-uses").value, p_tier: document.getElementById("p-tier").value, p_note: document.getElementById("p-note").value });
        if (pr.error) { toast({ exists: "Такий код уже є", bad_code: "Код: 4–30 символів A–Z, 0–9, -", bad_numbers: "Перевірте дні й кількість" }[pr.error] || "Помилка"); return; }
        toast("Промокод " + pr.code + " створено"); loadTab();
      }
      if (f.id === "reply-form") {
        var body = document.getElementById("reply").value.trim(); if (!body) return;
        await rpc("staff_reply", { p_parent: S.chat, p_body: body }); openChat(S.chat);
      }
      if (f.id === "find-form") {
        var p = await rpc("staff_find_parent", { p_email: document.getElementById("f-email").value });
        document.getElementById("found").innerHTML = p.error ? '<div class="warn">Батька з такою поштою не знайдено.</div>' : foundHtml(p);
      }
      if (f.id === "extend-form") {
        var x = await rpc("staff_extend_premium", { p_parent: f.getAttribute("data-id"), p_days: +document.getElementById("x-days").value, p_tier: document.getElementById("x-tier").value });
        if (x.error) { toast(x.error === "too_many_days" ? "Забагато днів для вашої ролі" : "Помилка"); return; }
        toast("Продовжено до " + new Date(x.premium_until).toLocaleDateString("uk-UA"));
      }
      if (f.id === "staff-form") {
        var s = await rpc("staff_add", { p_email: document.getElementById("a-email").value, p_role: document.getElementById("a-role").value, p_name: document.getElementById("a-name").value });
        if (s.error) { toast(s.error === "no_account" ? "Спершу працівник має зареєструватися на сайті цією поштою" : "Помилка"); return; }
        toast("Працівника додано"); loadTab();
      }
    } catch (err) {}
  });

  sb.auth.onAuthStateChange(function (ev, session) {
    var u = session ? session.user : null;
    if (u && (!S.user || S.user.id !== u.id)) { S.user = u; setTimeout(afterLogin, 0); }
    else if (!u) { S.user = null; S.me = null; renderLogin(); }
  });
})();
