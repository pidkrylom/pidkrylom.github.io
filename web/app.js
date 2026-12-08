/* Під Крилом — кабінет батьків (сайт і режим батьків у додатку) */
(function () {
  "use strict";

  var CFG = window.PK_CONFIG || {};
  var params = new URLSearchParams(location.search);
  var IN_APP = params.get("app") === "1";
  var root = document.getElementById("root");
  var who = document.getElementById("who");
  var modalEl = document.getElementById("modal");
  var toastEl = document.getElementById("toast");

  if (IN_APP) document.getElementById("logo").removeAttribute("href");

  if (!CFG.SUPABASE_URL || CFG.SUPABASE_URL.indexOf("PASTE") === 0 || !window.supabase) {
    root.innerHTML = '<div class="wrap" style="padding-top:40px"><div class="warn">Сайт ще не під\'єднано до бази даних (немає налаштувань Supabase у config.js) або немає інтернету.</div></div>';
    return;
  }

  var sb = window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true }
  });

  // ---------- Стан ----------
  var S = {
    user: null, profile: null, children: [], cur: null, tab: "overview",
    apps: [], sites: [], events: [], requests: [],
    authMode: params.get("mode") === "reg" ? "reg" : "login",
    regName: params.get("name") || "", regRole: params.get("role") === "mom" ? "mom" : "dad",
    authMsg: "", add: null, lock: null, pin: null, plans: null, plan: { premium: true, tier: "premium" }, tasks: [], sales: [], chat: { open: false, msgs: [], unread: 0 }, saleNo: null, tipIndex: Math.floor(Math.random() * 12), guide: null, hasPin: true, confirmDelete: false, busy: false, animate: true
  };

  // ---------- Допоміжні ----------
  function esc(s) {
    return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
    });
  }
  var toastTimer;
  function toast(msg) {
    toastEl.innerHTML = '<div class="toast" role="status">' + esc(msg) + "</div>";
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { toastEl.innerHTML = ""; }, 3200);
  }
  function fmtMin(m) {
    if (m == null) return "без ліміту";
    m = Math.round(m);
    if (m < 60) return m + " хв";
    return Math.floor(m / 60) + " год" + (m % 60 ? " " + (m % 60) + " хв" : "");
  }
  function hhmm(d) { return d.toLocaleTimeString("uk-UA", { hour: "2-digit", minute: "2-digit" }); }
  function ago(ts) {
    if (!ts) return "ще не виходив на зв'язок";
    var s = (Date.now() - new Date(ts).getTime()) / 1000;
    if (s < 120) return "на зв'язку";
    if (s < 3600) return "був на зв'язку " + Math.round(s / 60) + " хв тому";
    if (s < 86400) return "був на зв'язку " + Math.round(s / 3600) + " год тому";
    return "був на зв'язку " + new Date(ts).toLocaleDateString("uk-UA");
  }
  function genPass() {
    var words = ["Sova", "Krylo", "Zirka", "Lis", "Mist", "Hora", "Sonce", "Richka"];
    return words[Math.floor(Math.random() * words.length)] + "-" + (1000 + Math.floor(Math.random() * 9000));
  }
  function translit(s) {
    var m = { а:"a",б:"b",в:"v",г:"h",ґ:"g",д:"d",е:"e",є:"ie",ж:"zh",з:"z",и:"y",і:"i",ї:"i",й:"i",к:"k",л:"l",м:"m",н:"n",о:"o",п:"p",р:"r",с:"s",т:"t",у:"u",ф:"f",х:"kh",ц:"ts",ч:"ch",ш:"sh",щ:"shch",ь:"",ю:"iu",я:"ia","'":"","’":"" };
    return String(s).toLowerCase().split("").map(function (c) { return m[c] != null ? m[c] : c; }).join("").replace(/[^a-z0-9]/g, "") || "dytyna";
  }
  function cleanDomain(s) {
    s = String(s || "").trim().toLowerCase();
    s = s.replace(/^[a-z]+:\/\//, "").replace(/^www\./, "");
    s = s.split(/[\/?#:]/)[0];
    return /^[a-z0-9.-]+\.[a-z]{2,}$/.test(s) ? s : "";
  }
  function fmtCode(c) { return c && c.length === 6 ? c.slice(0, 3) + " " + c.slice(3) : c; }
  function curChild() {
    for (var i = 0; i < S.children.length; i++) if (S.children[i].id === S.cur) return S.children[i];
    return null;
  }
  /** Чи заблоковано зараз (з урахуванням часу) */
  function isLocked(k) {
    return !!(k && k.locked && (!k.locked_until || new Date(k.locked_until).getTime() > Date.now()));
  }
  var DAYS = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Нд"];
  function isoDay() { var d = new Date().getDay(); return d === 0 ? 7 : d; }
  /** Ліміт на сьогодні з урахуванням днів тижня */
  function todayLimit(k) {
    if (k.weekly_limits) { var v = k.weekly_limits[String(isoDay())]; return v == null ? null : v; }
    return k.daily_limit_min;
  }
  function reqsFor(id) { return S.requests.filter(function (r) { return r.child_id === id; }); }
  function fail(err) {
    console.error(err);
    toast("Помилка: " + (err && err.message ? err.message : "немає зв'язку"));
  }

  // ---------- Завантаження даних ----------
  async function loadAll() {
    var p = await sb.from("profiles").select("*").eq("id", S.user.id).maybeSingle();
    if (p.error) return fail(p.error);
    S.profile = p.data || { name: "", role: "dad" };
    var c = await sb.from("children").select("*").order("created_at");
    if (c.error) return fail(c.error);
    S.children = c.data || [];
    if (!curChild()) S.cur = S.children.length ? S.children[0].id : null;
    await loadRequests();
    await loadChild();
    var ps = await sb.rpc("parent_pending_sales");
    S.sales = ps.error ? [] : (ps.data || []);
    var pl = await sb.rpc("parent_plan");
    if (!pl.error && pl.data) S.plan = pl.data;
    var hp = await sb.rpc("parent_has_pin");
    S.hasPin = hp.error ? true : !!hp.data;
    S.animate = true;
    render();
    var un = await sb.rpc("parent_unread"); if (!un.error) S.chat.unread = un.data || 0;
    renderChat();
    // Перший вхід — коротка екскурсія
    var seen = false;
    try { seen = localStorage.getItem("pk_guide_seen") === "1"; } catch (e) {}
    if (!seen) { S.guide = { step: 0 }; renderModal(); }
  }

  async function loadRequests() {
    var r = await sb.from("requests").select("*").eq("status", "pending").order("created_at", { ascending: false });
    S.requests = r.error ? [] : (r.data || []);
  }

  async function loadChild() {
    if (!S.cur) { S.apps = []; S.sites = []; S.events = []; return; }
    var res = await Promise.all([
      sb.from("child_apps").select("*").eq("child_id", S.cur).order("used_today_min", { ascending: false }),
      sb.from("blocked_sites").select("*").eq("child_id", S.cur).order("created_at", { ascending: false }),
      sb.from("events").select("*").eq("child_id", S.cur).order("created_at", { ascending: false }).limit(8)
    ]);
    S.apps = res[0].data || [];
    S.sites = res[1].data || [];
    S.events = res[2].data || [];
    var tk = await sb.from("tasks").select("*").eq("child_id", S.cur).order("id", { ascending: false }).limit(50);
    S.tasks = tk.error ? [] : (tk.data || []);
  }

  async function refresh() {
    if (!S.user || S.add || S.lock || S.pin || S.guide || S.plans) return;
    var a = document.activeElement;
    if (a && /INPUT|SELECT|TEXTAREA/.test(a.tagName)) return;
    var c = await sb.from("children").select("*").order("created_at");
    if (!c.error) S.children = c.data || [];
    if (!curChild()) S.cur = S.children.length ? S.children[0].id : null;
    await loadRequests();
    await loadChild();
    S.animate = false;
    render();
  }
  setInterval(refresh, 15000);

  // Зворотний відлік блокування в заголовку
  setInterval(function () {
    var el = document.getElementById("lock-left");
    var k = curChild();
    if (!el || !k || !k.locked_until) return;
    var left = Math.max(0, Math.round((new Date(k.locked_until).getTime() - Date.now()) / 1000));
    if (left === 0) { refresh(); return; }
    var h = Math.floor(left / 3600), m = Math.floor(left % 3600 / 60), s = left % 60;
    el.textContent = (h ? h + ":" + String(m).padStart(2, "0") : m) + ":" + String(s).padStart(2, "0");
  }, 1000);

  // ---------- Вхід і реєстрація ----------
  function renderAuth() {
    who.innerHTML = IN_APP ? "" : '<a class="btn" href="./">На головну</a>';
    var reg = S.authMode === "reg";
    var h = '<main style="padding:48px 20px;display:flex;justify-content:center">' +
      '<form class="card stack fade-in" id="auth-form" style="width:100%;max-width:440px;padding:32px">' +
      '<div class="seg"><button type="button" data-act="auth-login" class="' + (reg ? "" : "on") + '">Вхід</button>' +
      '<button type="button" data-act="auth-reg" class="' + (reg ? "on" : "") + '">Реєстрація</button></div>' +
      "<h1 style=\"font-size:26px;font-weight:800\">" + (reg ? "Реєстрація батьків" : "Вхід для батьків") + "</h1>";
    if (reg) {
      h += '<p class="muted" style="margin:0;font-size:14px">Реєстрація лише для батьків. Акаунт дитини ви створите після того, як введете код з її телефону.</p>' +
        '<div><label for="r-name">Ваше ім\'я</label><input class="field" id="r-name" required maxlength="40" value="' + esc(S.regName) + '" placeholder="Олег"></div>' +
        '<div><label>Хто ви для дитини</label><div style="display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px">' +
        '<button type="button" class="btn ' + (S.regRole === "dad" ? "on" : "") + '" data-act="role-dad" aria-pressed="' + (S.regRole === "dad") + '">Тато</button>' +
        '<button type="button" class="btn ' + (S.regRole === "mom" ? "on" : "") + '" data-act="role-mom" aria-pressed="' + (S.regRole === "mom") + '">Мама</button></div></div>';
    }
    h += '<div><label for="a-email">Email</label><input class="field" id="a-email" type="email" required autocomplete="email" placeholder="you@gmail.com"></div>' +
      '<div><label for="a-pass">Пароль</label><input class="field" id="a-pass" type="password" required minlength="8" autocomplete="' + (reg ? "new-password" : "current-password") + '" placeholder="Мінімум 8 символів"></div>' +
      '<button class="btn primary big" type="submit"' + (S.busy ? " disabled" : "") + ">" + (reg ? "Зареєструватися" : "Увійти") + "</button>";
    if (reg) h += '<p class="muted" style="margin:0;font-size:13px">Реєструючись, ви погоджуєтеся з <a href="privacy.html" target="_blank" rel="noopener">Політикою конфіденційності</a>.</p>';
    if (!reg) h += '<button type="button" class="btn small" style="align-self:flex-start;border:none;padding:0" data-act="forgot">Забули пароль?</button>';
    if (S.authMsg) h += '<div class="warn">' + esc(S.authMsg) + "</div>";
    if (IN_APP) h += '<button type="button" class="btn small" style="border:none" data-act="child-phone">Це телефон дитини? Повернутися до Бубо</button>';
    h += "</form></main>";
    root.innerHTML = h;
  }

  async function submitAuth() {
    var email = document.getElementById("a-email").value.trim();
    var pass = document.getElementById("a-pass").value;
    S.busy = true; S.authMsg = "";
    try {
      if (S.authMode === "reg") {
        S.regName = document.getElementById("r-name").value.trim();
        var r = await sb.auth.signUp({
          email: email, password: pass,
          options: {
            data: { name: S.regName, role: S.regRole },
            emailRedirectTo: IN_APP ? undefined : location.origin + location.pathname
          }
        });
        if (r.error) throw r.error;
        if (!r.data.session) {
          S.authMsg = "Майже готово! Ми надіслали лист на " + email + ". Натисніть посилання в ньому, а потім увійдіть.";
          S.authMode = "login";
        }
      } else {
        var l = await sb.auth.signInWithPassword({ email: email, password: pass });
        if (l.error) throw l.error;
      }
    } catch (e) {
      var m = e.message || "";
      if (/Invalid login/i.test(m)) m = "Неправильний email або пароль.";
      else if (/already registered/i.test(m)) m = "Цей email вже зареєстровано. Увійдіть.";
      else if (/Email not confirmed/i.test(m)) m = "Підтвердіть email: відкрийте лист, який ми надіслали.";
      else if (/at least/i.test(m)) m = "Пароль закороткий: мінімум 8 символів.";
      S.authMsg = m || "Не вдалося. Перевірте інтернет.";
    }
    S.busy = false;
    if (!S.user) renderAuth();
  }

  // ---------- Кабінет ----------
  function render() {
    if (!S.user) return renderAuth();
    var roleLabel = S.profile && S.profile.role === "mom" ? "Мама" : "Тато";
    who.innerHTML = '<button class="btn small" data-act="guide">Як це працює?</button><span class="muted" style="font-size:15px">' + esc(roleLabel + " " + ((S.profile && S.profile.name) || "")) + '</span><button class="btn small" data-act="logout">Вийти</button>';

    var k = curChild();
    var anim = S.animate ? " fade-in" : "";
    var h = '<main class="wrap" style="padding-top:28px;padding-bottom:56px;display:flex;flex-wrap:wrap;gap:24px;align-items:flex-start">';
    // Бокове меню
    h += '<aside class="side' + anim + '"><div class="card" style="padding:14px;display:flex;flex-direction:column;gap:6px"><div class="muted" style="font-size:13px;font-weight:700;padding:4px 8px">ДІТИ</div>';
    S.children.forEach(function (c) {
      var n = reqsFor(c.id).length;
      h += '<button class="kid ' + (c.id === S.cur ? "on" : "") + '" data-act="pick-kid" data-id="' + c.id + '"><b style="font-size:15px">' + esc(c.name) + "</b>" +
        (n ? '<span class="badge" aria-label="запитів: ' + n + '">' + n + "</span>" : "") +
        '<div class="muted" style="font-size:13px">' + esc(c.device_model || "Android") + (isLocked(c) ? " · заблоковано" : "") + "</div></button>";
    });
    h += '<button class="btn small" style="margin-top:4px;border-style:dashed" data-act="add-start">+ Додати дитину</button></div>';
    if (k) {
      var nReq = reqsFor(k.id).length;
      var tabs = [["overview", "Огляд"], ["tasks", "Завдання"], ["apps", "Додатки"], ["limits", "Ліміти часу"], ["sites", "Сайти"], ["account", "Акаунт дитини"]];
      h += '<nav class="card nav" style="padding:8px">' + tabs.map(function (t) {
        return '<button class="' + (S.tab === t[0] ? "on" : "") + '" data-act="tab" data-tab="' + t[0] + '">' + t[1] +
          (t[0] === "overview" && nReq ? '<span class="badge">' + nReq + "</span>" : "") + "</button>";
      }).join("") + "</nav>";
    }
    var pu = S.plan && S.plan.premium_until ? new Date(S.plan.premium_until) : null;
    var daysLeft = pu ? Math.ceil((pu - Date.now()) / 86400000) : 0;
    h += '<div class="card" style="padding:16px;display:flex;flex-direction:column;gap:8px' + (S.plan.premium ? ';border:2px solid #1B2A4A' : "") + '"><b style="font-size:15px">Тариф: ' + (S.plan.tier === "plus" ? "Преміум+" : S.plan.premium ? "Преміум" : "Безкоштовний") + "</b>" +
      '<span class="muted" style="font-size:13px">' + (S.plan.premium ? "Діє до " + pu.toLocaleDateString("uk-UA") + (daysLeft <= 3 ? " (залишилось днів: " + daysLeft + ")" : "") : "1 дитина й базові функції. Преміум — 99 грн/міс.") + "</span>" +
      '<button class="btn small' + (S.plan.premium ? "" : " primary") + '" data-act="plans">' + (S.plan.premium ? "Тарифи й промокод" : "Отримати Преміум") + "</button></div>";
    h += '<div class="card" style="padding:16px;display:flex;flex-direction:column;gap:8px"><b style="font-size:15px">Код батьків</b>' +
      '<span class="muted" style="font-size:13px">' + (S.hasPin ? "Створено. Його вводять на телефоні дитини, щоб дозволити новий додаток або вимкнути контроль." : "Ще не створено. Придумайте свій код, щоб давати дозволи дитині.") + "</span>" +
      '<button class="btn small' + (S.hasPin ? "" : " primary") + '" data-act="pin-start">' + (S.hasPin ? "Змінити код" : "Створити код") + "</button></div>";
    h += '</aside><section class="content' + anim + '">';

    if (!k) {
      h += '<div class="card stack" style="align-items:flex-start"><img src="bubo.svg" alt="" width="72" height="72" class="float"><h1 style="font-size:26px;font-weight:800">Додайте першу дитину</h1>' +
        '<p class="muted" style="margin:0">Встановіть «Під Крилом» на Android-телефон дитини, оберіть «Я дитина», і Бубо покаже код. Введіть його тут.</p>' +
        '<div class="row"><button class="btn primary" data-act="add-start">Ввести код</button>' + (IN_APP ? "" : '<a class="btn" href="' + esc(CFG.APK_URL) + '">Завантажити APK</a>') + "</div></div>";
    } else {
      var online = k.last_seen && (Date.now() - new Date(k.last_seen).getTime()) < 120000;
      var locked = isLocked(k);
      h += '<div style="display:flex;flex-wrap:wrap;justify-content:space-between;align-items:center;gap:12px"><div>' +
        '<h1 style="font-size:30px;font-weight:800">' + esc(k.name) + "</h1>" +
        '<div class="row" style="gap:8px;margin-top:6px"><span class="muted" style="font-size:15px">' + esc(k.device_model || "Android") + " · " + ago(k.last_seen) + "</span>" +
        (k.last_seen && !k.protection_ok ? '<span class="pill red">Захист не налаштовано</span>' : (online ? '<span class="pill green">Захист працює</span>' : "")) +
        (k.battery != null ? '<span class="pill" title="Заряд батареї телефону дитини"><svg width="18" height="12" viewBox="0 0 26 14" aria-hidden="true"><rect x="1" y="1" width="21" height="12" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.6"/><rect x="23" y="4.5" width="2" height="5" rx="1" fill="currentColor"/><rect x="3" y="3" width="' + Math.max(1, Math.round(17 * k.battery / 100)) + '" height="8" rx="1.2" fill="' + (k.battery <= 15 ? "#B42318" : k.battery <= 35 ? "#C27C0E" : "#1E7B4F") + '"/></svg>' + k.battery + "%" + (k.charging ? " · заряджається" : "") + "</span>" : "") +
        (k.free_until && new Date(k.free_until) > new Date() ? '<span class="pill">Додатковий час до ' + hhmm(new Date(k.free_until)) + "</span>" : "") +
        (k.install_until && new Date(k.install_until) > new Date() ? '<span class="pill">Можна встановлювати до ' + hhmm(new Date(k.install_until)) + "</span>" : "") +
        "</div></div>" +
        (locked ? '<button class="btn ok big" data-act="unlock">Розблокувати телефон</button>' : '<button class="btn danger big" data-act="lock-start">Заблокувати телефон</button>') +
        "</div>";
      if (locked) {
        h += '<div class="lockbar"><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><rect x="4" y="11" width="16" height="10" rx="2"/><path d="M8 11V7a4 4 0 0 1 8 0v4"/></svg>' +
          (k.locked_until
            ? "Телефон заблоковано до " + hhmm(new Date(k.locked_until)) + ' · залишилось <span id="lock-left">…</span>'
            : "Телефон заблоковано, поки ви не розблокуєте") + "</div>";
      }
      h += renderTab(k);
    }
    h += "</section></main>";
    root.innerHTML = h;
    renderModal();
  }

  function renderRequests(k) {
    var list = reqsFor(k.id);
    if (!list.length) return "";
    var h = '<div class="card stack" style="border:1px solid #F2C46B;background:rgba(255,246,229,.9)"><h3 style="font-size:17px">Запити дитини (' + esc(k.name) + ')<span class="badge">' + list.length + "</span></h3>";
    if (!S.hasPin) h += '<div class="warn">Щоб дитина могла ввести код на своєму телефоні, спершу <button class="btn small" data-act="pin-start">створіть код батьків</button></div>';
    list.forEach(function (r) {
      h += '<div class="req" style="padding-top:12px;border-top:1px solid #F5E1BC">';
      var msg = r.message ? '<div style="background:#fff;border-radius:10px;padding:10px 12px">' + esc(k.name) + " пише: «" + esc(r.message) + "»</div>" : "";
      if (r.kind === "install") {
        h += "<div><b>" + esc(r.label || r.package) + "</b> — новий додаток, уже встановлений, але заблокований до вашого дозволу</div>" + msg +
          '<div class="muted" style="font-size:14px">Натисніть «Дозволити» тут або введіть свій код батьків на телефоні дитини.</div>' +
          '<div class="row"><button class="btn ok" data-act="req-yes" data-id="' + r.id + '">Дозволити</button><button class="btn" data-act="req-no" data-id="' + r.id + '">Заборонити</button></div>';
      } else if (r.kind === "store") {
        h += "<div><b>" + esc(k.name) + " хоче встановити «" + esc(r.label) + "»</b></div>" + msg +
          '<div class="muted" style="font-size:14px">Якщо дозволите, у дитини буде 30 хвилин, щоб встановити додаток з магазину.</div>' +
          '<div class="row"><button class="btn ok" data-act="req-yes" data-id="' + r.id + '">Дозволити встановлення</button><button class="btn" data-act="req-no" data-id="' + r.id + '">Не дозволяти</button></div>';
      } else if (r.kind === "time") {
        h += "<div><b>" + esc(k.name) + " просить ще " + fmtMin(r.minutes) + "</b> " + (r.package ? "для " + esc(r.label || r.package) : "для всього телефону") + "</div>" + msg +
          '<div class="row"><button class="btn ok" data-act="req-yes" data-id="' + r.id + '">Дати ' + fmtMin(r.minutes) + '</button><button class="btn" data-act="req-no" data-id="' + r.id + '">Відмовити</button></div>';
      } else {
        h += "<div><b>" + esc(k.name) + " просить вимкнути батьківський контроль</b></div>" +
          '<div class="muted" style="font-size:14px">Якщо згодні, натисніть «Вимкнути зараз» або введіть свій код батьків на телефоні дитини. Захист вимкнеться, а дані дитини буде видалено.</div>' +
          '<div class="row"><button class="btn" data-act="req-no" data-id="' + r.id + '">Відхилити</button><button class="btn danger" data-act="req-yes" data-id="' + r.id + '">Вимкнути зараз</button></div>';
      }
      h += "</div>";
    });
    return h + "</div>";
  }


  // ---------- Поради від Бубо ----------
  var GENERAL_TIPS = [
    "Домовтеся про правила разом з дитиною. Коли дитина розуміє, навіщо ліміт, вона рідше намагається його обійти.",
    "Телефон краще не брати в ліжко. Нічний режим допоможе, а зарядку можна поставити в іншій кімнаті.",
    "Будьте прикладом: діти копіюють, скільки часу в телефоні проводять дорослі.",
    "Позначте навчальні додатки зірочкою «Завжди дозволено», щоб вони не з'їдали час на ігри.",
    "Раз на тиждень разом подивіться вкладку «Огляд»: де пішло найбільше часу і чи всім підходять правила.",
    "Хваліть дитину, коли вона сама відкладає телефон до кінця ліміту.",
    "Коли дитина просить ще часу, читайте повідомлення: іноді причина справді важлива, наприклад домашка.",
    "Замість повної заборони спробуйте ліміт: 30 хвилин на улюблену гру часто працюють краще.",
    "У вихідні можна дати більше часу: увімкніть «По днях тижня» у «Лімітах часу».",
    "Поговоріть з дитиною про безпеку в мережі: не ділитися паролями, адресою і фото з незнайомцями.",
    "Сайти, які не підходять дитині, додайте у вкладку «Сайти». Вони не відкриються в жодному популярному браузері.",
    "Нікому не кажіть код батьків. Ним можна дозволити будь-що на телефоні дитини."
  ];

  /** Поради саме для цієї дитини: що варто налаштувати або на що звернути увагу */
  function smartTips(k) {
    var t = [];
    if (k.last_seen && !k.protection_ok) t.push(["На телефоні " + k.name + " не ввімкнено захист. Відкрийте «Під Крилом» на телефоні дитини й увімкніть три дозволи.", null, null]);
    if (k.battery != null && k.battery <= 15 && !k.charging) t.push(["Телефон дитини майже розряджений (" + k.battery + "%). Нагадайте поставити його на зарядку.", null, null]);
    if (S.plan && S.plan.premium && S.plan.premium_until && (new Date(S.plan.premium_until) - Date.now()) < 3 * 86400000)
      t.push(["Преміум закінчується " + new Date(S.plan.premium_until).toLocaleDateString("uk-UA") + ". Без нього вимкнуться дозвіл на нові додатки й «ще часу».", "Тарифи", "plans"]);
    if (S.plan && S.plan.tier === "plus" && S.plan.premium && !S.tasks.length) t.push(["Дайте дитині перше завдання з нагородою — це мотивує краще за заборони.", "До завдань", "tab:tasks"]);
    if (!S.hasPin) t.push(["Створіть код батьків: з ним ви дозволяєте нові додатки й додатковий час прямо на телефоні дитини.", "Створити код", "pin-start"]);
    var top = S.apps.filter(function (a) { return !a.unlimited && !a.limit_min && !a.blocked && a.used_today_min >= 60; })[0];
    if (top) t.push([top.label + " — уже " + fmtMin(top.used_today_min) + " сьогодні. Можна дати цьому додатку ліміт.", "До додатків", "tab:apps"]);
    if (!k.daily_limit_min && !k.weekly_limits) t.push(["Денного ліміту ще немає. Почніть з 2–3 годин і подивіться, як піде.", "Налаштувати", "tab:limits"]);
    if (!k.night_enabled) t.push(["Увімкніть нічний режим, щоб телефон не заважав спати.", "Налаштувати", "tab:limits"]);
    if (!k.approve_installs) t.push(["Увімкніть «Питати дозволу на нові додатки», щоб знати, що з'являється на телефоні.", "До додатків", "tab:apps"]);
    if (!k.school_enabled) t.push(["Шкільний час поставить телефон на паузу під час уроків. Перерви можна залишити вільними.", "Налаштувати", "tab:limits"]);
    if (!k.login_email) t.push(["Створіть дитині email і пароль: з ними вона зможе увійти на новому телефоні.", "Створити", "tab:account"]);
    return t;
  }

  function renderTips(k) {
    var smart = smartTips(k).slice(0, 3);
    var g = GENERAL_TIPS[S.tipIndex % GENERAL_TIPS.length];
    var h = '<div class="card stack" style="background:linear-gradient(135deg,rgba(234,240,251,.9),rgba(255,246,229,.9))">' +
      '<div style="display:flex;align-items:center;gap:12px"><img src="bubo.svg" alt="" width="44" height="44" class="float"><h3 style="font-size:17px">Поради від Бубо</h3></div>';
    smart.forEach(function (tp) {
      h += '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:10px;justify-content:space-between;background:rgba(255,255,255,.8);border-radius:12px;padding:12px 14px">' +
        '<span style="flex:1 1 260px">' + esc(tp[0]) + "</span>" +
        (tp[1] ? '<button class="btn small" data-act="tip-go" data-go="' + tp[2] + '">' + tp[1] + "</button>" : "") + "</div>";
    });
    h += '<div style="display:flex;flex-wrap:wrap;align-items:center;gap:10px;justify-content:space-between"><span style="flex:1 1 260px" class="muted" style="display:flex;gap:8px"><svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="#C27C0E" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="flex:none;margin-top:3px"><path d="M9 18h6"/><path d="M10 22h4"/><path d="M12 2a7 7 0 0 0-4 12.7V17h8v-2.3A7 7 0 0 0 12 2z"/></svg><span>' + esc(g) + "</span></span>" +
      '<button class="btn small" data-act="tip-next">Ще порада</button></div></div>';
    return h;
  }

  var INTROS = {"tasks": "Завдання з нагородами: дитина виконує, ви підтверджуєте — і вона отримує додатковий час.", "overview": "Скільки часу дитина провела в телефоні сьогодні, у яких додатках, і запити від неї.", "apps": "«Заблокувати» — додаток не відкриватиметься. «Ліміт» — скільки хвилин на день у ньому можна сидіти. ★ «Завжди дозволено» — для навчальних додатків: не входять у ліміт і працюють у шкільний час.", "limits": "Скільки часу на день можна користуватися телефоном (однаково або по днях тижня), шкільний час і нічний режим.", "sites": "Впишіть адресу сайту, і він не відкриватиметься в браузерах дитини.", "account": "Email і пароль, з якими дитина входить у «Під Крилом» на новому телефоні."};

  function renderSales() {
    if (!S.sales.length) return "";
    return S.sales.map(function (sl) {
      var name = (sl.tier === "plus" ? "Преміум+" : "Преміум") + " на " + (sl.months === 12 ? "рік" : "місяць");
      if (S.saleNo === sl.id) {
        return '<form class="card stack" id="sale-no-form" data-id="' + sl.id + '" style="border:2px solid #B42318"><b>Що сталося з промокодом на ' + name + "?</b>" +
          '<label for="sale-reason" style="margin:0">Опишіть коротко — підтримка одразу побачить</label><textarea class="field" id="sale-reason" rows="3" style="height:auto;padding:10px 14px" placeholder="Наприклад: код не прийшов на пошту"></textarea>' +
          '<div class="row"><button class="btn danger" type="submit">Надіслати в підтримку</button><button class="btn" type="button" data-act="sale-no-cancel">Назад</button></div></form>';
      }
      return '<div class="card stack" style="border:2px solid #1B2A4A;background:rgba(234,240,251,.95)"><b>Ми надіслали вам промокод на ' + name + ". Ви отримали доступ?</b>" +
        '<div class="muted" style="font-size:14px">Якщо код уже введено в «Тарифи й промокод», натисніть «Так».</div>' +
        '<div class="row"><button class="btn ok" data-act="sale-yes" data-id="' + sl.id + '">Так, отримали</button><button class="btn" data-act="sale-no" data-id="' + sl.id + '">Ні, не отримали</button></div></div>';
    }).join("");
  }

  var TASK_STATUS = { open: "Чекає виконання", done: "Дитина каже: виконано", approved: "Підтверджено, час нараховано", rejected: "Не прийнято" };
  function taskRow(t) {
    var reward = "+" + fmtMin(t.reward_minutes) + " " + (t.reward_package ? "для " + esc(t.reward_label || t.reward_package) : "телефону");
    var h = '<div class="list-row"><div style="flex:1 1 220px;min-width:0"><b>' + esc(t.title) + '</b><div class="muted" style="font-size:13px">Нагорода: ' + reward + " · " + TASK_STATUS[t.status] + "</div></div>";
    if (t.status === "done") h += '<button class="btn small ok" data-act="task-yes" data-id="' + t.id + '">Підтвердити</button><button class="btn small" data-act="task-no" data-id="' + t.id + '">Не виконано</button>';
    else if (t.status === "open" || t.status === "rejected") h += '<button class="btn small" data-act="task-del" data-id="' + t.id + '">Прибрати</button>';
    return h + "</div>";
  }

  function renderTasks(k) {
    if (S.plan.tier !== "plus" || !S.plan.premium) {
      return '<div class="card stack" style="align-items:flex-start"><img src="bubo.svg" alt="" width="64" height="64" class="float"><h3 style="font-size:20px">Завдання з нагородами</h3>' +
        '<p class="muted" style="margin:0">Дайте дитині завдання, наприклад «Прибрати в кімнаті — 1 година телефону». Дитина натискає «Виконав(ла)», ви підтверджуєте, і час додається сам.</p>' +
        '<button class="btn primary" data-act="plans-tasks">Доступно в Преміум+</button></div>';
    }
    var appOpts = '<option value="">Весь телефон</option>' + S.apps.filter(function (a) { return !a.pending; }).map(function (a) { return '<option value="' + esc(a.package) + '">' + esc(a.label) + "</option>"; }).join("");
    var h = '<form class="card stack" id="task-form"><h3 style="font-size:17px">Нове завдання</h3>' +
      '<div><label for="t-title">Що зробити</label><input class="field" id="t-title" maxlength="120" required placeholder="Наприклад: прибрати в кімнаті"></div>' +
      '<div class="row"><div style="flex:1 1 160px"><label for="t-min">Нагорода</label><select class="field" id="t-min"><option value="15">15 хв</option><option value="30">30 хв</option><option value="60" selected>1 год</option><option value="120">2 год</option></select></div>' +
      '<div style="flex:2 1 220px"><label for="t-app">Час для</label><select class="field" id="t-app">' + appOpts + "</select></div></div>" +
      '<button class="btn primary" type="submit" style="align-self:flex-start">Дати завдання</button></form>';
    h += '<div class="card" style="padding:8px 20px">' + (S.tasks.length ? S.tasks.map(taskRow).join("") : '<p class="muted">Завдань ще немає.</p>') + "</div>";
    return h;
  }

  function renderTab(k) {
    var h = '<div class="muted" style="display:flex;gap:10px;align-items:flex-start;font-size:15px"><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="#4C7BD9" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" style="flex:none;margin-top:2px"><circle cx="12" cy="12" r="10"/><path d="M12 16v-4"/><path d="M12 8h.01"/></svg><span>' + (INTROS[S.tab] || "") + "</span></div>";
    if (S.tab === "tasks") h += renderTasks(k);
    if (S.tab === "overview") {
      h += renderSales();
      h += renderRequests(k);
      var doneTasks = S.tasks.filter(function (t) { return t.status === "done"; });
      if (doneTasks.length) h += '<div class="card stack" style="border:1px solid #B9E3C8;background:rgba(230,244,236,.9)"><h3 style="font-size:17px">' + esc(k.name) + ' виконав(ла) завдання</h3>' + doneTasks.map(taskRow).join("") + "</div>";
      h += renderTips(k);
      var blocked = S.apps.filter(function (a) { return a.blocked; }).length;
      h += '<div class="row" style="align-items:stretch">' +
        '<div class="card stat lift"><span class="muted" style="font-size:14px">Сьогодні в телефоні</span><b>' + fmtMin(k.usage_today_min) + '</b><span class="muted" style="font-size:14px">ліміт сьогодні: ' + fmtMin(todayLimit(k)) + "</span></div>" +
        '<div class="card stat lift"><span class="muted" style="font-size:14px">Заблоковано додатків</span><b>' + blocked + "</b></div>" +
        '<div class="card stat lift"><span class="muted" style="font-size:14px">Заборонених сайтів</span><b>' + S.sites.length + "</b></div></div>";
      h += '<div class="card"><h3 style="font-size:17px;margin-bottom:8px">Найбільше часу сьогодні</h3>';
      var top = S.apps.filter(function (a) { return a.used_today_min > 0; }).slice(0, 6);
      if (!top.length) h += '<p class="muted" style="margin:0">Даних ще немає. Вони з\'являться, коли на телефоні дитини увімкнуть захист.</p>';
      var max = top.length ? top[0].used_today_min : 1;
      top.forEach(function (a) {
        h += '<div style="padding:10px 0;border-bottom:1px solid #EEF0F4"><div style="display:flex;justify-content:space-between"><b style="font-weight:600">' + esc(a.label) + '</b><span class="muted">' + fmtMin(a.used_today_min) + "</span></div>" +
          '<div style="height:6px;background:#EEF0F4;border-radius:4px;margin-top:6px;overflow:hidden"><div style="height:100%;width:' + Math.round(a.used_today_min / max * 100) + '%;background:linear-gradient(90deg,#4C7BD9,#F2A541);border-radius:4px"></div></div></div>';
      });
      h += "</div>";
      if (S.events.length) {
        h += '<div class="card"><h3 style="font-size:17px;margin-bottom:8px">Події</h3>' + S.events.map(function (e) {
          return '<div class="list-row" style="padding:10px 0;justify-content:space-between"><span>' + esc(e.message) + '</span><span class="muted" style="font-size:14px">' + new Date(e.created_at).toLocaleString("uk-UA") + "</span></div>";
        }).join("") + "</div>";
      }
    }
    if (S.tab === "apps") {
      h += '<div class="card" style="display:flex;justify-content:space-between;align-items:center;gap:16px"><div><b>Питати дозволу на нові додатки</b><div class="muted" style="font-size:14px">Магазин додатків не відкриється, поки ви не дозволите встановлення. Якщо додаток потрапить на телефон іншим шляхом, він буде заблокований до вашого дозволу.</div></div>' +
        (S.plan.premium
          ? '<button class="switch ' + (k.approve_installs ? "on" : "") + '" role="switch" aria-checked="' + !!k.approve_installs + '" aria-label="Питати дозволу на нові додатки" data-act="approve-toggle"></button>'
          : '<button class="btn small" data-act="plans">Преміум</button>') + "</div>";
      h += '<div class="card" style="padding:8px 20px">';
      if (!S.apps.length) h += '<p class="muted">Список додатків з\'явиться за хвилину після того, як на телефоні дитини увімкнуть захист.</p>';
      var opts = [["", "Без ліміту"], ["15", "15 хв"], ["30", "30 хв"], ["60", "1 год"], ["120", "2 год"]];
      S.apps.forEach(function (a) {
        h += '<div class="list-row"><div style="flex:1 1 180px;min-width:0"><b>' + esc(a.label) + "</b>" + (a.pending ? ' <span class="pill" style="background:#FFF6E5;color:#8A5A00">Чекає дозволу</span>' : "") +
          (a.free_until && new Date(a.free_until) > new Date() ? ' <span class="pill green">ще час до ' + hhmm(new Date(a.free_until)) + "</span>" : "") +
          '<div class="muted" style="font-size:13px">сьогодні ' + fmtMin(a.used_today_min) + "</div></div>";
        if (a.pending) {
          var req = S.requests.filter(function (r) { return r.package === a.package && r.child_id === k.id; })[0];
          h += req ? '<div class="row" style="gap:8px"><button class="btn small ok" data-act="req-yes" data-id="' + req.id + '">Дозволити</button><button class="btn small" data-act="req-no" data-id="' + req.id + '">Заборонити</button></div>' : "";
        } else if (a.unlimited) {
          h += '<button class="btn small on" aria-pressed="true" data-act="app-unl" data-pkg="' + esc(a.package) + '" title="Не входить у ліміт і працює в шкільний час">★ Завжди дозволено</button>';
        } else {
          h += '<button class="btn small" aria-pressed="false" data-act="app-unl" data-pkg="' + esc(a.package) + '" title="Не входить у ліміт і працює в шкільний час">☆ Завжди</button>' +
            '<label style="display:flex;align-items:center;gap:8px;margin:0;font-weight:500" class="muted">Ліміт <select class="field" style="height:38px;width:auto" data-change="app-limit" data-pkg="' + esc(a.package) + '">' +
            opts.map(function (o) { return '<option value="' + o[0] + '"' + (String(a.limit_min || "") === o[0] ? " selected" : "") + ">" + o[1] + "</option>"; }).join("") +
            "</select></label>" +
            (a.blocked
              ? '<button class="btn small blocked" style="min-width:140px" aria-pressed="true" data-act="app-block" data-pkg="' + esc(a.package) + '">Заблоковано</button>'
              : '<button class="btn small" style="min-width:140px" aria-pressed="false" data-act="app-block" data-pkg="' + esc(a.package) + '">Заблокувати</button>');
        }
        h += "</div>";
      });
      h += "</div>";
    }
    if (S.tab === "limits") {
      var lopts = [[null, "Без ліміту"], [30, "30 хв"], [60, "1 год"], [90, "1,5 год"], [120, "2 год"], [180, "3 год"], [240, "4 год"], [300, "5 год"]];
      var weekly = !!k.weekly_limits;
      h += '<div class="card stack"><div><h3 style="font-size:17px">Скільки часу на день</h3><p class="muted" style="margin:4px 0 0;font-size:14px">Коли час вийде, телефон стане на паузу до завтра. Дзвінки й «Завжди дозволені» додатки працюватимуть.</p></div>' +
        '<div class="seg" style="max-width:420px"><button type="button" data-act="limit-mode" data-m="same" class="' + (weekly ? "" : "on") + '">Однаково щодня</button><button type="button" data-act="limit-mode" data-m="week" class="' + (weekly ? "on" : "") + '">По днях тижня</button></div>';
      if (!weekly) {
        h += '<div class="row" style="gap:8px">' + lopts.map(function (o) {
          var on = (k.daily_limit_min || null) === o[0];
          return '<button class="btn ' + (on ? "on" : "") + '" aria-pressed="' + on + '" data-act="daily" data-v="' + (o[0] || "") + '">' + o[1] + "</button>";
        }).join("") + "</div>";
      } else {
        h += '<div style="display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:10px">' + DAYS.map(function (d, i) {
          var key = String(i + 1), cur = k.weekly_limits[key];
          return '<label style="margin:0;' + (i + 1 === isoDay() ? "color:#1B2A4A" : "") + '">' + d + (i + 1 === isoDay() ? " (сьогодні)" : "") +
            '<select class="field" style="margin-top:6px" data-change="week-limit" data-day="' + key + '">' + lopts.map(function (o) {
              return '<option value="' + (o[0] || "") + '"' + ((cur == null ? null : cur) === o[0] ? " selected" : "") + ">" + o[1] + "</option>";
            }).join("") + "</select></label>";
        }).join("") + "</div>";
      }
      h += "</div>";

      // Шкільний час
      var days = k.school_days || [1, 2, 3, 4, 5], breaks = k.school_breaks || [];
      h += '<div class="card stack"><div style="display:flex;justify-content:space-between;align-items:center;gap:12px"><div><h3 style="font-size:17px">Шкільний час</h3><p class="muted" style="margin:4px 0 0;font-size:14px">Під час уроків телефон на паузі: працюють дзвінки й «Завжди дозволені» додатки (позначте їх зірочкою на вкладці «Додатки»). На перервах телефон працює як завжди.</p></div>' +
        '<button class="switch ' + (k.school_enabled ? "on" : "") + '" role="switch" aria-checked="' + !!k.school_enabled + '" aria-label="Шкільний час" data-act="school"></button></div>';
      if (k.school_enabled) {
        h += '<div><div style="font-weight:600;font-size:14px;margin-bottom:6px">Дні</div><div class="row" style="gap:6px">' + DAYS.map(function (d, i) {
          var on = days.indexOf(i + 1) >= 0;
          return '<button class="btn small ' + (on ? "on" : "") + '" aria-pressed="' + on + '" data-act="school-day" data-d="' + (i + 1) + '">' + d + "</button>";
        }).join("") + "</div></div>" +
          '<div class="row"><div><label for="s-start">Початок уроків</label><input class="field" type="time" id="s-start" data-change="school-time" value="' + esc((k.school_start || "08:30").slice(0, 5)) + '" style="width:150px"></div>' +
          '<div><label for="s-end">Кінець уроків</label><input class="field" type="time" id="s-end" data-change="school-time" value="' + esc((k.school_end || "14:00").slice(0, 5)) + '" style="width:150px"></div></div>' +
          '<div><div style="font-weight:600;font-size:14px;margin-bottom:6px">Перерви</div>' +
          (breaks.length ? "" : '<p class="muted" style="margin:0 0 8px;font-size:14px">Немає перерв. Додайте, наприклад, велику перерву на обід.</p>') +
          breaks.map(function (b, i) {
            return '<div class="row" style="gap:8px;margin-bottom:8px"><input class="field" type="time" aria-label="Початок перерви" data-change="break-time" data-i="' + i + '" data-f="start" value="' + esc(b.start) + '" style="width:130px">–' +
              '<input class="field" type="time" aria-label="Кінець перерви" data-change="break-time" data-i="' + i + '" data-f="end" value="' + esc(b.end) + '" style="width:130px"><button class="btn small" data-act="break-del" data-i="' + i + '">Прибрати</button></div>';
          }).join("") +
          '<button class="btn small" data-act="break-add">+ Додати перерву</button></div>';
      }
      h += "</div>";

      // Нічний режим
      h += '<div class="card stack"><div style="display:flex;flex-wrap:wrap;justify-content:space-between;align-items:center;gap:12px"><div><h3 style="font-size:17px">Нічний режим</h3><p class="muted" style="margin:4px 0 0;font-size:14px">У цей час телефон спить. Дзвінки працюють.</p></div>' +
        '<button class="switch ' + (k.night_enabled ? "on" : "") + '" role="switch" aria-checked="' + !!k.night_enabled + '" aria-label="Нічний режим" data-act="night"></button></div>' +
        '<div class="row"><div><label for="n-start">З</label><input class="field" type="time" id="n-start" data-change="night-time" value="' + esc((k.night_start || "21:00").slice(0, 5)) + '" style="width:140px"></div>' +
        '<div><label for="n-end">До</label><input class="field" type="time" id="n-end" data-change="night-time" value="' + esc((k.night_end || "07:00").slice(0, 5)) + '" style="width:140px"></div></div>' +
        '<label style="display:flex;gap:10px;align-items:center;font-weight:500;margin:0"><input type="checkbox" data-change="unl-night"' + (k.unlimited_at_night ? " checked" : "") + ' style="width:20px;height:20px"> Дозволити «Завжди дозволені» додатки вночі (наприклад, будильник чи аудіокнигу)</label></div>';
    }
    if (S.tab === "sites") {
      h += '<div class="card stack"><h3 style="font-size:17px">Заборонені сайти</h3>' +
        '<form class="row" id="site-form" style="gap:10px"><label for="site-in" style="position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0)">Адреса сайту</label>' +
        '<input class="field" id="site-in" placeholder="наприклад, tiktok.com" style="flex:1 1 240px;width:auto"><button class="btn primary" type="submit">Заборонити</button></form>' +
        '<p class="muted" style="margin:0;font-size:14px">Працює в Chrome, Samsung Internet, Firefox, Opera, Edge та інших популярних браузерах.</p>';
      S.sites.forEach(function (s) {
        h += '<div class="list-row" style="justify-content:space-between;padding:10px 0"><b style="font-weight:600">' + esc(s.domain) + '</b><button class="btn small" data-act="site-del" data-domain="' + esc(s.domain) + '">Дозволити</button></div>';
      });
      h += "</div>";
    }
    if (S.tab === "account") {
      h += '<form class="card stack" id="cred-form"><h3 style="font-size:17px">Дані для входу дитини</h3>' +
        '<p class="muted" style="margin:0;font-size:14px">З цими даними ' + esc(k.name) + ' може увійти в «Під Крилом» на новому телефоні («У мене вже є акаунт дитини»). Змінити пароль можете лише ви.</p>' +
        '<div><label for="c-email">Email дитини</label><input class="field" id="c-email" type="email" required value="' + esc(k.login_email || (translit(k.name) + "." + (1000 + Math.floor(Math.random() * 9000)) + "@pidkrylom.app")) + '"></div>' +
        '<div><label for="c-pass">' + (k.login_email ? "Новий пароль" : "Пароль") + '</label><div class="row" style="gap:8px;flex-wrap:nowrap"><input class="field mono" id="c-pass" required minlength="6" value="' + esc(genPass()) + '" style="flex:1 1 auto;min-width:0"><button type="button" class="btn" data-act="gen-pass">Придумати</button></div></div>' +
        '<button class="btn primary" type="submit" style="align-self:flex-start">' + (k.login_email ? "Змінити пароль" : "Створити акаунт дитини") + "</button>" +
        (k.login_email ? '<p class="muted" style="margin:0;font-size:14px">Зараз дитина входить як <b>' + esc(k.login_email) + "</b>. Старий пароль показати неможливо: він зберігається зашифрованим.</p>" : "") +
        "</form>";
      var su = S.plan.support_until ? new Date(S.plan.support_until) : null;
      h += '<div class="card stack"><h3 style="font-size:17px">Доступ підтримці</h3><p class="muted" style="margin:0;font-size:14px">Якщо щось не працює, дайте підтримці на 24 години доступ до налаштувань дітей (ліміти, розклади, кількість заблокованих додатків). Назви додатків, час і повідомлення дітей підтримка не бачить. Кожен перегляд записується.</p>' +
        (su ? '<div class="row"><span class="pill green">Доступ дано до ' + su.toLocaleString("uk-UA", { hour: "2-digit", minute: "2-digit", day: "2-digit", month: "2-digit" }) + '</span><button class="btn small" data-act="support-off">Скасувати доступ</button></div>'
            : '<button class="btn" style="align-self:flex-start" data-act="support-on">Дати доступ підтримці на 24 години</button>') + "</div>";
      h += '<div class="card stack"><h3 style="font-size:17px">Від\'єднати телефон</h3><p class="muted" style="margin:0;font-size:14px">Захист на телефоні вимкнеться, а всі правила й дані цієї дитини буде видалено. Після цього «Під Крилом» можна видалити з телефону.</p>' +
        (S.confirmDelete
          ? '<div class="row"><button class="btn danger" data-act="del-kid">Так, видалити ' + esc(k.name) + '</button><button class="btn" data-act="del-cancel">Скасувати</button></div>'
          : '<button class="btn" style="align-self:flex-start" data-act="del-ask">Видалити дитину</button>') + "</div>";
    }
    return h;
  }

  // ---------- Вікна: додати дитину, заблокувати телефон ----------
  var LOCK_OPTS = [
    { id: "15", label: "15 хвилин", min: 15 },
    { id: "30", label: "30 хвилин", min: 30 },
    { id: "60", label: "1 година", min: 60 },
    { id: "120", label: "2 години", min: 120 },
    { id: "morning", label: "До ранку", hint: "до 07:00" },
    { id: "forever", label: "Поки не розблокую", hint: "вручну" },
    { id: "custom", label: "Свій час", hint: "оберіть нижче" }
  ];

  function lockUntil(opt) {
    var now = new Date();
    if (opt === "forever") return null;
    if (opt === "morning") {
      var d = new Date(now); d.setHours(7, 0, 0, 0);
      if (d <= now) d.setDate(d.getDate() + 1);
      return d;
    }
    if (opt === "custom") {
      var mode = S.lock.customMode;
      if (mode === "until") {
        var t = (S.lock.customUntil || "").split(":");
        if (t.length < 2) return undefined;
        var u = new Date(now); u.setHours(+t[0], +t[1], 0, 0);
        if (u <= now) u.setDate(u.getDate() + 1);
        return u;
      }
      var mins = (parseInt(S.lock.customH || "0", 10) || 0) * 60 + (parseInt(S.lock.customM || "0", 10) || 0);
      if (mins <= 0 || mins > 7 * 24 * 60) return undefined;
      return new Date(now.getTime() + mins * 60000);
    }
    var o = LOCK_OPTS.filter(function (x) { return x.id === opt; })[0];
    return new Date(now.getTime() + o.min * 60000);
  }


  // ---------- Довідка «Як це працює?» ----------
  var GUIDE = [
    ["Привіт! Я Бубо", "Покажу за хвилину, як керувати телефоном дитини. Цю довідку завжди можна відкрити кнопкою «Як це працює?» угорі."],
    ["1. Під'єднайте дитину", "Встановіть «Під Крилом» на Android-телефон дитини й оберіть «Я дитина». Бубо покаже 6 цифр. Тут натисніть «+ Додати дитину», введіть ці цифри й придумайте дитині email і пароль."],
    ["2. Огляд і запити", "На вкладці «Огляд» видно, скільки часу дитина провела в телефоні сьогодні та в яких додатках. Тут же з'являються запити дитини: «ще часу», новий додаток або вимкнення контролю. Ви натискаєте «Дозволити» чи «Відмовити», а дитина одразу отримує сповіщення."],
    ["3. Заблокувати телефон", "Червона кнопка вгорі. Оберіть, на скільки: 15 хвилин, годину, до ранку або свій час. На телефоні дитини з'явиться «Час відпочити!», і вийти з нього не можна. Дзвонити можна завжди."],
    ["4. Додатки", "На вкладці «Додатки» можна заблокувати будь-який додаток або дати на нього ліміт, наприклад 30 хвилин на день. Перемикач «Питати дозволу на нові додатки» не дасть відкрити нову гру без вашого «так»."],
    ["5. Ліміти часу й сайти", "«Ліміти часу»: скільки годин на день можна користуватися телефоном і нічний режим, коли телефон спить. «Сайти»: впишіть адресу, і вона не відкриється в браузері дитини."],
    ["6. Шкільний час і «Завжди дозволені»", "На вкладці «Ліміти часу» увімкніть «Шкільний час»: дні, години уроків і перерви. Під час уроків працюють лише дзвінки й додатки із зірочкою ★ «Завжди дозволено» (вкладка «Додатки») — наприклад, Duolingo чи калькулятор. Вони й не входять у денний ліміт. Ліміт можна зробити різним для кожного дня тижня."],
    ["7. Завдання і чат", "У Преміум+ можна давати завдання з нагородою часом: дитина натискає «Виконав(ла)», ви підтверджуєте. Якщо є питання — кнопка чату внизу зліва, підтримка відповість."],
    ["8. Код батьків", "Придумайте свій код з 4–8 цифр (картка зліва). Коли ви поруч з дитиною, можете ввести його на її телефоні, щоб дозволити новий додаток або вимкнути контроль. Або скажіть його дитині, якщо довіряєте."]
  ];

  function renderGuide() {
    var i = S.guide.step, g = GUIDE[i], last = i === GUIDE.length - 1;
    var dots = GUIDE.map(function (_, j) {
      return '<span style="width:' + (j === i ? 22 : 8) + 'px;height:8px;border-radius:4px;background:' + (j === i ? "#1B2A4A" : "#C9CFDA") + ';transition:width .3s"></span>';
    }).join("");
    setModal('<div class="modal-bg"><div class="modal stack" role="dialog" aria-label="Як це працює">' +
      '<img src="bubo.svg" alt="" width="84" height="84" class="float" style="align-self:center">' +
      '<h2 class="fade-in" style="font-size:22px;font-weight:800;text-align:center">' + g[0] + "</h2>" +
      '<p class="fade-in" style="margin:0;font-size:16px;line-height:1.6;text-align:center">' + g[1] + "</p>" +
      '<div style="display:flex;gap:6px;justify-content:center">' + dots + "</div>" +
      '<div class="row" style="justify-content:space-between">' +
      (i > 0 ? '<button class="btn" data-act="guide-prev">Назад</button>' : '<button class="btn" style="border:none" data-act="guide-close">Пропустити</button>') +
      (last ? '<button class="btn primary" data-act="guide-close">Зрозуміло!</button>' : '<button class="btn primary" data-act="guide-next">Далі</button>') +
      "</div></div></div>", "Як це працює");
  }


  function renderPlans() {
    var why = S.plans.reason === "child" ? '<div class="warn">На безкоштовному тарифі можна під\'єднати одну дитину. Щоб додати ще, потрібен Преміум.</div>'
      : S.plans.reason === "plus" ? '<div class="warn">У Преміум можна під\'єднати до 5 дітей. Більше — у Преміум+ (до 10).</div>'
      : S.plans.reason === "tasks" ? '<div class="warn">Завдання з нагородами — це функція тарифу Преміум+.</div>' : "";
    var mail = CFG.SUPPORT_EMAIL || "pidkrylom.app@gmail.com";
    function col(name, price, sub, items, on) {
      return '<div class="card" style="padding:14px' + (on ? ";border:2px solid #1B2A4A" : "") + '"><b>' + name + '</b><div style="font-size:22px;font-weight:800;margin:4px 0">' + price + '</div><div class="muted" style="font-size:12px">' + sub + '</div><div class="muted" style="font-size:13px;line-height:1.6;margin-top:6px">' + items + "</div></div>";
    }
    setModal('<div class="modal-bg"><div class="modal stack" role="dialog" aria-label="Тарифи" style="max-width:720px">' +
      '<h2 style="font-size:24px;font-weight:800">Тарифи «Під Крилом»</h2>' + why +
      '<div style="display:grid;grid-template-columns:repeat(auto-fit,minmax(190px,1fr));gap:10px">' +
      col("Безкоштовно", "0 грн", "назавжди", "1 дитина<br>Блокування й ліміти<br>Шкільний і нічний режим<br>Сайти, блокування телефону", S.plan.tier === "free" || !S.plan.premium) +
      col("Преміум", "99 грн / міс", "або 799 грн / рік", "<b style=\"color:#121A2B\">До 5 дітей</b><br>Дозвіл на нові додатки<br>«Ще часу» від дитини<br>Код батьків на телефоні", S.plan.premium && S.plan.tier === "premium") +
      col("Преміум+", "149 грн / міс", "або 1199 грн / рік", "Усе з Преміум<br><b style=\"color:#121A2B\">До 10 дітей</b><br><b style=\"color:#121A2B\">Завдання з нагородами</b>", S.plan.premium && S.plan.tier === "plus") + "</div>" +
      (S.plan.premium ? '<div class="pill green" style="align-self:flex-start">У вас ' + (S.plan.tier === "plus" ? "Преміум+" : "Преміум") + " до " + new Date(S.plan.premium_until).toLocaleDateString("uk-UA") + "</div>" : "") +
      '<div class="card stack" style="padding:14px;gap:8px"><b>Купити зараз за зірками Telegram ⭐</b>' +
      '<p class="muted" style="margin:0;font-size:14px">Преміум — 125 ⭐ / міс або 999 ⭐ / рік. Преміум+ — 190 ⭐ / міс або 1499 ⭐ / рік. Відкриється наш бот @' + esc(CFG.TG_BOT || "Pid_Krylom_bot") + ', він уже знатиме ваш акаунт. Після оплати тариф увімкнеться сам.</p>' +
      (S.plans.waitTg ? '<div class="pill green" style="align-self:flex-start">Після оплати поверніться сюди — тариф оновиться сам</div>' : "") +
      '<button class="btn primary big" data-act="tg-buy"' + (S.plans.tgBusy ? " disabled" : "") + '>' + (S.plans.tgBusy ? "Відкриваю Telegram…" : "⭐ Купити в Telegram") + "</button></div>" +
      '<div><b>Інший спосіб</b><p class="muted" style="margin:4px 0 0;font-size:14px">Напишіть у чат (кнопка внизу зліва) або на <a href="mailto:' + esc(mail) + '?subject=' + encodeURIComponent("Преміум Під Крилом") + '">' + esc(mail) + "</a> — надішлемо промокод. Промокод вводьте тут:</p></div>" +
      '<form class="row" id="promo-form" style="gap:8px;flex-wrap:nowrap"><label for="promo-in" style="position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0)">Промокод</label>' +
      '<input class="field" id="promo-in" placeholder="Промокод" autocomplete="off" style="flex:1 1 auto;min-width:0;text-transform:uppercase"><button class="btn primary" type="submit">Активувати</button></form>' +
      '<button class="btn" style="border:none" data-act="plans-close">Закрити</button></div></div>', "Тарифи");
  }

  function renderPin() {
    setModal('<div class="modal-bg"><div class="modal stack" role="dialog" aria-label="Код батьків">' +
      '<h2 style="font-size:22px;font-weight:800">' + (S.hasPin ? "Змінити код батьків" : "Створіть код батьків") + "</h2>" +
      '<p class="muted" style="margin:0;font-size:14px">Від 4 до 8 цифр. Ви вводите його на телефоні дитини, щоб дозволити новий додаток або вимкнути батьківський контроль.</p>' +
      '<form class="stack" id="pin-form"><div><label for="pin1">Новий код</label><input class="field code-in" id="pin1" type="password" inputmode="numeric" pattern="[0-9]{4,8}" maxlength="8" required autocomplete="new-password"></div>' +
      '<div><label for="pin2">Повторіть код</label><input class="field code-in" id="pin2" type="password" inputmode="numeric" pattern="[0-9]{4,8}" maxlength="8" required autocomplete="new-password"></div>' +
      '<button class="btn primary big" type="submit">Зберегти код</button></form>' +
      '<button class="btn" style="border:none" data-act="pin-close">Скасувати</button></div></div>', "Код батьків");
    var f = document.getElementById("pin1"); if (f) f.focus();
  }

  function renderModal() {
    if (S.guide) return renderGuide();
    if (S.plans) return renderPlans();
    if (S.pin) return renderPin();
    if (S.lock) return renderLockModal();
    var a = S.add;
    if (!a) { modalEl.innerHTML = ""; return; }
    var h = '<div class="modal-bg"><div class="modal stack" role="dialog" aria-label="Додати дитину">';
    if (a.step === 1) {
      h += '<div class="muted" style="font-size:13px;font-weight:700">КРОК 1 З 2</div><h2 style="font-size:22px;font-weight:800">Введіть код з телефону дитини</h2>' +
        '<form class="stack" id="code-form"><div><label for="k-code">Код</label><input class="field code-in" id="k-code" inputmode="numeric" autocomplete="one-time-code" maxlength="7" required placeholder="482 917"></div>' +
        '<button class="btn primary big" type="submit"' + (S.busy ? " disabled" : "") + ">Під'єднати</button></form>";
    } else if (a.step === 2) {
      h += '<div style="font-size:13px;font-weight:700;color:#1E7B4F">' + esc(a.name) + ' ПІД\'ЄДНАНО · КРОК 2 З 2</div><h2 style="font-size:22px;font-weight:800">Створіть акаунт дитини</h2>' +
        '<p class="muted" style="margin:0;font-size:14px">З цими даними дитина зможе увійти на новому телефоні. Email не обов\'язково має бути справжнім.</p>' +
        '<form class="stack" id="kid-cred-form"><div><label for="n-email">Email дитини</label><input class="field" id="n-email" type="email" required value="' + esc(a.email) + '"></div>' +
        '<div><label for="n-pass">Пароль дитини</label><div class="row" style="gap:8px;flex-wrap:nowrap"><input class="field mono" id="n-pass" required minlength="6" value="' + esc(a.pass) + '" style="flex:1 1 auto;min-width:0"><button type="button" class="btn" data-act="gen-pass-new">Придумати</button></div></div>' +
        '<button class="btn primary big" type="submit"' + (S.busy ? " disabled" : "") + ">Створити акаунт</button></form>";
    } else {
      h += '<img src="bubo.svg" alt="" width="64" height="64" class="float"><h2 style="font-size:22px;font-weight:800">Готово!</h2>' +
        '<p style="margin:0">Запишіть дані для входу ' + esc(a.name) + ':</p><div class="card mono" style="padding:14px">' + esc(a.email) + "<br>" + esc(a.pass) + "</div>" +
        '<p class="muted" style="margin:0;font-size:14px">Тепер на телефоні дитини Бубо попросить увімкнути три дозволи. Допоможіть їй це зробити.</p>' +
        '<button class="btn primary" data-act="add-close">Добре</button>';
    }
    if (a.step !== 3) h += '<button class="btn" style="border:none" data-act="add-close">' + (a.step === 2 ? "Пізніше" : "Скасувати") + "</button>";
    h += "</div></div>";
    setModal(h, "Додати дитину");
    var f = modalEl.querySelector("input");
    if (f && a.step === 1) f.focus();
  }

  function renderLockModal() {
    var L = S.lock, k = curChild();
    var h = '<div class="modal-bg"><div class="modal stack" role="dialog" aria-label="Заблокувати телефон">';
    if (L.step === "choose") {
      h += '<h2 style="font-size:22px;font-weight:800">Ви впевнені, що хочете заблокувати телефон?</h2><div class="pill" style="align-self:flex-start">' + esc(k.name) + " · " + esc(k.device_model || "Android") + "</div>" +
        '<p class="muted" style="margin:0;font-size:14px">Усі додатки закриються, на екрані буде «Час відпочити!». Дзвінки працюватимуть.</p>' +
        '<div style="font-weight:700;font-size:14px">На скільки?</div><div class="opts">' +
        LOCK_OPTS.map(function (o) {
          return '<button type="button" class="btn ' + (L.opt === o.id ? "on" : "") + '" aria-pressed="' + (L.opt === o.id) + '" data-act="lock-opt" data-opt="' + o.id + '">' + o.label + (o.hint ? "<small>" + o.hint + "</small>" : "") + "</button>";
        }).join("") + "</div>";
      if (L.opt === "custom") {
        h += '<div class="seg"><button type="button" data-act="lock-cmode" data-m="for" class="' + (L.customMode !== "until" ? "on" : "") + '">На стільки</button><button type="button" data-act="lock-cmode" data-m="until" class="' + (L.customMode === "until" ? "on" : "") + '">До часу</button></div>';
        if (L.customMode === "until") {
          h += '<div><label for="l-until">До котрої години</label><input class="field" type="time" id="l-until" data-change="lock-custom" value="' + esc(L.customUntil || "") + '"></div>';
        } else {
          h += '<div class="row" style="gap:10px;flex-wrap:nowrap"><div style="flex:1"><label for="l-h">Годин</label><input class="field" type="number" min="0" max="168" id="l-h" data-change="lock-custom" value="' + esc(L.customH || "") + '" placeholder="0"></div>' +
            '<div style="flex:1"><label for="l-m">Хвилин</label><input class="field" type="number" min="0" max="59" id="l-m" data-change="lock-custom" value="' + esc(L.customM || "") + '" placeholder="45"></div></div>';
        }
      }
      var until = lockUntil(L.opt);
      h += '<div class="muted" style="font-size:14px" id="lock-info" aria-live="polite">' + lockInfo(until) + "</div>" +
        '<button class="btn danger big" id="lock-go" data-act="lock-go"' + (until === undefined ? " disabled" : "") + ">Так, заблокувати</button>" +
        '<button class="btn" style="border:none" data-act="lock-cancel">Скасувати</button>';
    } else if (L.step === "run") {
      h += '<svg class="ring run" viewBox="0 0 100 100" aria-hidden="true"><circle class="track" cx="50" cy="50" r="42"/><circle class="bar" cx="50" cy="50" r="42"/></svg>' +
        '<h2 style="font-size:22px;font-weight:800;text-align:center">Блокую телефон…</h2><p class="muted" id="lock-step" style="margin:0;text-align:center">Надсилаю команду на телефон…</p>';
    } else {
      h += '<svg class="check" viewBox="0 0 100 100" aria-hidden="true"><circle cx="50" cy="50" r="44" fill="#E6F4EC"/><path d="M32 52 l12 12 l24 -26" fill="none" stroke="#1E7B4F" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/></svg>' +
        '<h2 style="font-size:22px;font-weight:800;text-align:center">Телефон заблоковано</h2><p class="muted" style="margin:0;text-align:center">' +
        (L.until ? "До " + hhmm(L.until) + ". Потім він розблокується сам." : "Поки ви не розблокуєте.") + " На телефоні дитини це спрацює за кілька секунд.</p>" +
        '<button class="btn primary" data-act="lock-done">Добре</button>';
    }
    setModal(h + "</div></div>", "Заблокувати телефон");
  }

  /** Якщо вікно вже відкрите — оновлюємо лише вміст, щоб анімація не повторювалась */
  function setModal(html, label) {
    var open = modalEl.querySelector('.modal[aria-label="' + label + '"]');
    if (open) {
      var tmp = document.createElement("div");
      tmp.innerHTML = html;
      open.innerHTML = tmp.querySelector(".modal").innerHTML;
    } else {
      modalEl.innerHTML = html;
    }
  }

  function lockInfo(until) {
    if (until === undefined) return "Вкажіть час";
    if (until === null) return "Телефон буде заблоковано, поки ви не натиснете «Розблокувати».";
    return "Розблокується автоматично о " + hhmm(until) + (until.toDateString() !== new Date().toDateString() ? " (завтра)" : "") + ".";
  }

  // Свій час: оновлюємо підказку під час введення, не перемальовуючи вікно
  document.addEventListener("input", function (e) {
    if (!S.lock || !e.target.closest("[data-change=lock-custom]")) return;
    var eh = document.getElementById("l-h"), emn = document.getElementById("l-m"), eu = document.getElementById("l-until");
    if (eh) S.lock.customH = eh.value;
    if (emn) S.lock.customM = emn.value;
    if (eu) S.lock.customUntil = eu.value;
    var until = lockUntil(S.lock.opt);
    document.getElementById("lock-info").textContent = lockInfo(until);
    document.getElementById("lock-go").disabled = until === undefined;
  });

  async function runLock() {
    var L = S.lock;
    var until = lockUntil(L.opt);
    if (until === undefined) return;
    L.step = "run"; L.until = until;
    renderModal();
    var steps = ["Надсилаю команду на телефон…", "Закриваю всі додатки…", "Вмикаю екран «Час відпочити!»…"];
    var i = 0;
    var t = setInterval(function () { i++; var el = document.getElementById("lock-step"); if (el && steps[i]) el.textContent = steps[i]; }, 1000);
    var started = Date.now();
    var r = await sb.from("children").update({ locked: true, locked_until: until ? until.toISOString() : null }).eq("id", S.cur);
    var wait = Math.max(0, 3000 - (Date.now() - started));
    await new Promise(function (res) { setTimeout(res, wait); });
    clearInterval(t);
    if (r.error) { S.lock = null; renderModal(); return fail(r.error); }
    var k = curChild();
    k.locked = true; k.locked_until = until ? until.toISOString() : null;
    L.step = "done";
    render();
  }

  // ---------- Дії ----------
  async function updateChild(fields) {
    var r = await sb.from("children").update(fields).eq("id", S.cur);
    if (r.error) { fail(r.error); return false; }
    var k = curChild();
    Object.keys(fields).forEach(function (key) { k[key] = fields[key]; });
    S.animate = false;
    render();
    return true;
  }

  async function resolveRequest(id, approve) {
    var r = await sb.rpc("parent_resolve_request", { p_id: id, p_approve: approve });
    if (r.error) return fail(r.error);
    var req = S.requests.filter(function (x) { return x.id === id; })[0];
    if (req && req.kind === "remove" && approve) {
      toast("Контроль вимкнено. Дитину видалено.");
      S.cur = null;
      await loadAll();
      return;
    }
    var msgs = {
      install: (req && req.label) + (approve ? " дозволено" : " заборонено"),
      store: approve ? "Дозволено встановлення на 30 хвилин" : "Встановлення не дозволено",
      time: approve ? "Додано " + fmtMin(req && req.minutes) : "Відмовлено",
      remove: "Запит відхилено"
    };
    toast(msgs[req ? req.kind : "remove"] + ". Дитина отримає сповіщення.");
    await loadRequests();
    await loadChild();
    S.animate = false;
    render();
  }

  async function onClick(e) {
    var el = e.target.closest("[data-act]");
    if (!el) return;
    var act = el.getAttribute("data-act");
    var k = curChild();
    try {
      switch (act) {
        case "auth-login": S.authMode = "login"; S.authMsg = ""; renderAuth(); break;
        case "auth-reg": S.authMode = "reg"; S.authMsg = ""; renderAuth(); break;
        case "role-dad": S.regName = document.getElementById("r-name").value; S.regRole = "dad"; renderAuth(); break;
        case "role-mom": S.regName = document.getElementById("r-name").value; S.regRole = "mom"; renderAuth(); break;
        case "forgot": {
          var em = document.getElementById("a-email").value.trim();
          if (!em) { S.authMsg = "Введіть email, і ми надішлемо посилання для нового пароля."; renderAuth(); break; }
          var fr = await sb.auth.resetPasswordForEmail(em, { redirectTo: IN_APP ? undefined : location.origin + location.pathname });
          S.authMsg = fr.error ? fr.error.message : "Лист для зміни пароля надіслано на " + em + ".";
          renderAuth(); break;
        }
        case "child-phone": if (window.PkApp) window.PkApp.resetRole(); break;
        case "logout": await sb.auth.signOut(); break;
        case "pick-kid": S.cur = el.getAttribute("data-id"); S.tab = "overview"; S.confirmDelete = false; await loadChild(); S.animate = true; render(); break;
        case "tab": S.tab = el.getAttribute("data-tab"); S.confirmDelete = false; S.animate = true; render(); break;
        case "lock-start": S.lock = { step: "choose", opt: "30", customMode: "for" }; renderModal(); break;
        case "lock-opt": S.lock.opt = el.getAttribute("data-opt"); renderModal(); break;
        case "lock-cmode": S.lock.customMode = el.getAttribute("data-m"); renderModal(); break;
        case "lock-cancel": case "lock-done": S.lock = null; renderModal(); break;
        case "lock-go": await runLock(); break;
        case "unlock":
          if (await updateChild({ locked: false, locked_until: null })) toast("Телефон розблоковано: " + k.name);
          break;
        case "daily": {
          var v = el.getAttribute("data-v");
          await updateChild({ daily_limit_min: v ? parseInt(v, 10) : null });
          break;
        }
        case "night": await updateChild({ night_enabled: !k.night_enabled }); break;
        case "limit-mode": {
          if (el.getAttribute("data-m") === "week" && !k.weekly_limits) {
            var wl = {}; for (var di = 1; di <= 7; di++) wl[String(di)] = k.daily_limit_min || null;
            await updateChild({ weekly_limits: wl });
          } else if (el.getAttribute("data-m") === "same" && k.weekly_limits) {
            await updateChild({ weekly_limits: null });
          }
          break;
        }
        case "school": await updateChild({ school_enabled: !k.school_enabled }); break;
        case "school-day": {
          var dd = +el.getAttribute("data-d"), sd = (k.school_days || [1, 2, 3, 4, 5]).slice();
          var ix = sd.indexOf(dd);
          if (ix >= 0) sd.splice(ix, 1); else sd.push(dd);
          sd.sort();
          await updateChild({ school_days: sd });
          break;
        }
        case "break-add": {
          var br = (k.school_breaks || []).slice();
          br.push({ start: "12:00", end: "12:30" });
          await updateChild({ school_breaks: br });
          break;
        }
        case "break-del": {
          var br2 = (k.school_breaks || []).slice();
          br2.splice(+el.getAttribute("data-i"), 1);
          await updateChild({ school_breaks: br2 });
          break;
        }
        case "app-unl": {
          var upkg = el.getAttribute("data-pkg");
          var uapp = S.apps.find(function (x) { return x.package === upkg; });
          var nu = !uapp.unlimited;
          var ur = await sb.from("child_apps").update({ unlimited: nu, blocked: nu ? false : uapp.blocked, limit_min: nu ? null : uapp.limit_min }).eq("child_id", S.cur).eq("package", upkg);
          if (ur.error) return fail(ur.error);
          uapp.unlimited = nu; if (nu) { uapp.blocked = false; uapp.limit_min = null; }
          toast(uapp.label + (nu ? ": завжди дозволено, не входить у ліміт" : ": звичайні правила"));
          S.animate = false; render(); break;
        }
        case "approve-toggle":
          if (await updateChild({ approve_installs: !k.approve_installs }))
            toast(k.approve_installs ? "Нові додатки тепер потребують вашого дозволу" : "Дитина може встановлювати додатки без дозволу");
          break;
        case "req-yes": await resolveRequest(+el.getAttribute("data-id"), true); break;
        case "req-no": await resolveRequest(+el.getAttribute("data-id"), false); break;
        case "app-block": {
          var pkg = el.getAttribute("data-pkg");
          var app = S.apps.find(function (x) { return x.package === pkg; });
          var nb = !app.blocked;
          var r = await sb.from("child_apps").update({ blocked: nb }).eq("child_id", S.cur).eq("package", pkg);
          if (r.error) return fail(r.error);
          app.blocked = nb;
          toast(app.label + (nb ? " заблоковано" : " дозволено"));
          S.animate = false; render(); break;
        }
        case "site-del": {
          var d = el.getAttribute("data-domain");
          var sd = await sb.from("blocked_sites").delete().eq("child_id", S.cur).eq("domain", d);
          if (sd.error) return fail(sd.error);
          S.sites = S.sites.filter(function (s) { return s.domain !== d; });
          S.animate = false; render(); break;
        }
        case "gen-pass": document.getElementById("c-pass").value = genPass(); break;
        case "gen-pass-new": S.add.pass = genPass(); document.getElementById("n-pass").value = S.add.pass; break;
        case "del-ask": S.confirmDelete = true; S.animate = false; render(); break;
        case "del-cancel": S.confirmDelete = false; S.animate = false; render(); break;
        case "del-kid": {
          var dk = await sb.from("children").delete().eq("id", S.cur);
          if (dk.error) return fail(dk.error);
          toast(k.name + " видалено");
          S.cur = null; S.confirmDelete = false; S.tab = "overview";
          await loadAll(); break;
        }
        case "add-start": S.add = { step: 1 }; renderModal(); break;
        case "guide": S.guide = { step: 0 }; renderModal(); break;
        case "plans": S.plans = {}; renderModal(); break;
        case "plans-tasks": S.plans = { reason: "tasks" }; renderModal(); break;
        case "sale-yes":
          await sb.rpc("parent_confirm_sale", { p_id: +el.getAttribute("data-id"), p_received: true, p_reason: null });
          toast("Дякуємо! Радо бачимо вас у Преміум."); await loadAll(); break;
        case "sale-no": S.saleNo = +el.getAttribute("data-id"); S.animate = false; render(); break;
        case "sale-no-cancel": S.saleNo = null; S.animate = false; render(); break;
        case "support-on": await sb.rpc("parent_support_access", { p_hours: 24 }); toast("Доступ підтримці дано на 24 години"); await loadAll(); break;
        case "support-off": await sb.rpc("parent_support_access", { p_hours: 0 }); toast("Доступ скасовано"); await loadAll(); break;
        case "task-yes": case "task-no": {
          var tr = await sb.rpc("parent_task_review", { p_id: +el.getAttribute("data-id"), p_approve: act === "task-yes" });
          if (tr.error) return fail(tr.error);
          toast(act === "task-yes" ? "Час нараховано. Дитина отримає сповіщення." : "Завдання повернуто дитині");
          await loadChild(); S.animate = false; render(); break;
        }
        case "task-del": await sb.rpc("parent_delete_task", { p_id: +el.getAttribute("data-id") }); await loadChild(); S.animate = false; render(); break;
        case "chat-toggle": toggleChat(); break;
        case "plans-close": S.plans = null; renderModal(); break;
        case "tg-buy": {
          // Нова вкладка відкривається одразу (інакше браузер її заблокує), адресу ставимо після відповіді
          var inApp = /[?&]app=1/.test(location.search);
          var win = inApp ? null : window.open("", "_blank");
          S.plans.tgBusy = true; renderModal();
          var tl = await sb.rpc("parent_tg_link");
          S.plans.tgBusy = false;
          if (tl.error || !tl.data || !tl.data.token) { if (win) win.close(); toast("Не вдалося відкрити Telegram. Спробуйте ще раз."); renderModal(); break; }
          var tgUrl = "https://t.me/" + (CFG.TG_BOT || "Pid_Krylom_bot") + "?start=" + tl.data.token;
          S.plans.waitTg = true; renderModal();
          if (win) win.location.href = tgUrl; else location.href = tgUrl;
          break;
        }
        case "tip-next": S.tipIndex++; S.animate = false; render(); break;
        case "tip-go": {
          var go = el.getAttribute("data-go");
          if (go === "pin-start") { S.pin = true; renderModal(); }
          else if (go === "plans") { S.plans = {}; renderModal(); }
          else { S.tab = go.slice(4); S.animate = true; render(); window.scrollTo({ top: 0, behavior: "smooth" }); }
          break;
        }
        case "guide-next": S.guide.step++; renderModal(); break;
        case "guide-prev": S.guide.step--; renderModal(); break;
        case "guide-close":
          S.guide = null; renderModal();
          try { localStorage.setItem("pk_guide_seen", "1"); } catch (e2) {}
          break;
        case "pin-start": S.pin = true; renderModal(); break;
        case "pin-close": S.pin = null; renderModal(); break;
        case "add-close": S.add = null; renderModal(); await loadAll(); break;
      }
    } catch (err) { fail(err); }
  }

  async function onChange(e) {
    var el = e.target.closest("[data-change]");
    if (!el) return;
    var kind = el.getAttribute("data-change");
    try {
      if (kind === "app-limit") {
        var pkg = el.getAttribute("data-pkg");
        var v = el.value ? parseInt(el.value, 10) : null;
        var r = await sb.from("child_apps").update({ limit_min: v }).eq("child_id", S.cur).eq("package", pkg);
        if (r.error) return fail(r.error);
        var app = S.apps.find(function (x) { return x.package === pkg; });
        app.limit_min = v;
        toast("Ліміт для " + app.label + ": " + fmtMin(v));
      }
      if (kind === "week-limit") {
        var wl = Object.assign({}, curChild().weekly_limits || {});
        wl[el.getAttribute("data-day")] = el.value ? parseInt(el.value, 10) : null;
        await updateChild({ weekly_limits: wl });
        toast(DAYS[+el.getAttribute("data-day") - 1] + ": " + fmtMin(wl[el.getAttribute("data-day")]));
      }
      if (kind === "school-time") {
        var ss = document.getElementById("s-start").value, se = document.getElementById("s-end").value;
        if (ss && se) { await updateChild({ school_start: ss, school_end: se }); toast("Шкільний час: " + ss + " – " + se); }
      }
      if (kind === "break-time") {
        var brs = (curChild().school_breaks || []).map(function (b) { return { start: b.start, end: b.end }; });
        brs[+el.getAttribute("data-i")][el.getAttribute("data-f")] = el.value;
        await updateChild({ school_breaks: brs });
      }
      if (kind === "unl-night") {
        await updateChild({ unlimited_at_night: el.checked });
      }
      if (kind === "night-time") {
        var s = document.getElementById("n-start").value, en = document.getElementById("n-end").value;
        if (s && en) { await updateChild({ night_start: s, night_end: en }); toast("Нічний режим: " + s + " – " + en); }
      }
    } catch (err) { fail(err); }
  }

  async function onSubmit(e) {
    var f = e.target;
    if (!f.id) return;
    e.preventDefault();
    try {
      if (f.id === "auth-form") return submitAuth();
      if (f.id === "sale-no-form") {
        var sid = +f.getAttribute("data-id"), reason = document.getElementById("sale-reason").value.trim();
        var sr = await sb.rpc("parent_confirm_sale", { p_id: sid, p_received: false, p_reason: reason });
        if (sr.error) return fail(sr.error);
        S.saleNo = null; await loadAll();
        toast("Підтримка вже знає і відповість у чаті");
        openChat(); return;
      }
      if (f.id === "task-form") {
        var sel = document.getElementById("t-app");
        var tc = await sb.rpc("parent_create_task", { p_child: S.cur, p_title: document.getElementById("t-title").value, p_minutes: +document.getElementById("t-min").value,
          p_package: sel.value || null, p_label: sel.value ? sel.options[sel.selectedIndex].text : null });
        if (tc.error) return fail(tc.error);
        if (tc.data && tc.data.error === "need_plus") { S.plans = { reason: "tasks" }; renderModal(); return; }
        toast("Завдання надіслано дитині"); await loadChild(); S.animate = false; render(); return;
      }
      if (f.id === "chat-form") {
        var inp = document.getElementById("chat-in"), body = inp.value.trim(); if (!body) return;
        var cm = await sb.rpc("parent_send_message", { p_body: body });
        if (cm.error) return fail(cm.error);
        if (cm.data && cm.data.error === "too_fast") { toast("Забагато повідомлень. Зачекайте трохи."); return; }
        inp.value = ""; await loadChat(); return;
      }
      if (f.id === "promo-form") {
        var pc = document.getElementById("promo-in").value.trim();
        if (!pc) { toast("Введіть промокод"); return; }
        var pr2 = await sb.rpc("parent_redeem_promo", { p_code: pc });
        if (pr2.error) return fail(pr2.error);
        var perr = pr2.data && pr2.data.error;
        if (perr) {
          toast({ bad_code: "Такого промокоду немає або він закінчився", used_up: "Цей промокод уже використали", already: "Ви вже вводили цей промокод" }[perr] || "Не вдалося");
          return;
        }
        S.plans = null; renderModal();
        toast("Преміум активовано до " + new Date(pr2.data.premium_until).toLocaleDateString("uk-UA") + "!");
        await loadAll();
        return;
      }
      if (f.id === "pin-form") {
        var p1 = document.getElementById("pin1").value, p2 = document.getElementById("pin2").value;
        if (!/^[0-9]{4,8}$/.test(p1)) { toast("Код — від 4 до 8 цифр"); return; }
        if (p1 !== p2) { toast("Коди не збігаються"); return; }
        var pr = await sb.rpc("parent_set_pin", { p_pin: p1 });
        if (pr.error) return fail(pr.error);
        if (pr.data && pr.data.error) { toast("Код — від 4 до 8 цифр"); return; }
        S.pin = null; S.hasPin = true; renderModal(); S.animate = false; render();
        toast("Код батьків збережено");
        return;
      }
      if (f.id === "site-form") {
        var input = document.getElementById("site-in");
        var d = cleanDomain(input.value);
        if (!d) { toast("Введіть адресу сайту, наприклад tiktok.com"); return; }
        var r = await sb.from("blocked_sites").upsert({ child_id: S.cur, domain: d });
        if (r.error) return fail(r.error);
        toast(d + " заборонено");
        await loadChild(); S.animate = false; render(); return;
      }
      if (f.id === "code-form") {
        var code = document.getElementById("k-code").value.replace(/\D/g, "");
        if (code.length !== 6) { toast("Код має 6 цифр"); return; }
        S.busy = true; renderModal();
        var c = await sb.rpc("parent_claim", { p_code: code });
        S.busy = false;
        if (c.error) { renderModal(); return fail(c.error); }
        if (c.data && c.data.error === "need_premium") { S.add = null; S.plans = { reason: "child" }; renderModal(); return; }
        if (c.data && c.data.error === "need_plus") { S.add = null; S.plans = { reason: "plus" }; renderModal(); return; }
        if (c.data && c.data.error === "max_children") { renderModal(); toast("Можна під'єднати до 10 дітей."); return; }
        if (c.data && c.data.error) { renderModal(); toast("Неправильний код. Перевірте цифри на телефоні дитини."); return; }
        S.cur = c.data.child_id;
        S.add = { step: 2, childId: c.data.child_id, name: c.data.name,
          email: translit(c.data.name) + "." + (1000 + Math.floor(Math.random() * 9000)) + "@pidkrylom.app", pass: genPass() };
        renderModal(); return;
      }
      if (f.id === "kid-cred-form" || f.id === "cred-form") {
        var isNew = f.id === "kid-cred-form";
        var email = document.getElementById(isNew ? "n-email" : "c-email").value.trim();
        var pass = document.getElementById(isNew ? "n-pass" : "c-pass").value.trim();
        var childId = isNew ? S.add.childId : S.cur;
        S.busy = true;
        var s = await sb.rpc("parent_set_child_login", { p_child: childId, p_email: email, p_password: pass });
        S.busy = false;
        if (s.error) return fail(s.error);
        if (s.data && s.data.error) {
          toast(s.data.error === "email_taken" ? "Цей email вже використовується. Придумайте інший." : "Пароль має бути не коротший за 6 символів.");
          return;
        }
        if (isNew) { S.add.step = 3; S.add.email = email; S.add.pass = pass; renderModal(); }
        else { toast("Збережено. Новий пароль: " + pass); await loadAll(); }
      }
    } catch (err) { S.busy = false; fail(err); }
  }

  document.addEventListener("click", onClick);
  // Повернулися з Telegram — перевіряємо, чи тариф уже ввімкнувся
  document.addEventListener("visibilitychange", async function () {
    if (document.visibilityState !== "visible" || !S.plans || !S.plans.waitTg) return;
    var before = S.plan && S.plan.premium_until;
    await loadAll();
    if (S.plan && S.plan.premium_until && S.plan.premium_until !== before) {
      S.plans = null; renderModal();
      toast("🎉 Оплату отримано! " + (S.plan.tier === "plus" ? "Преміум+" : "Преміум") + " до " + new Date(S.plan.premium_until).toLocaleDateString("uk-UA"));
    } else if (S.plans) renderModal();
  });
  document.addEventListener("change", onChange);
  document.addEventListener("submit", onSubmit);


  // ---------- Чат з підтримкою (кнопка внизу зліва) ----------
  var chatEl = document.createElement("div");
  chatEl.id = "chat-widget";
  document.body.appendChild(chatEl);

  function renderChat() {
    if (!S.user) { chatEl.innerHTML = ""; return; }
    var c = S.chat;
    var btn = '<button class="chat-fab" data-act="chat-toggle" aria-label="' + (c.open ? "Закрити чат" : "Чат з підтримкою") + '">' +
      (c.open ? '<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18"/></svg>'
              : '<svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12a8 8 0 0 1-11.6 7.1L4 20l1-4.6A8 8 0 1 1 21 12z"/></svg>') +
      (c.unread && !c.open ? '<span class="badge" style="position:absolute;top:-4px;right:-4px;margin:0">' + c.unread + "</span>" : "") + "</button>";
    var panel = "";
    if (c.open) {
      panel = '<div class="chat-panel" role="dialog" aria-label="Чат з підтримкою"><div class="chat-head"><img src="bubo.svg" alt="" width="32" height="32"><div><b>Підтримка «Під Крилом»</b><div class="muted" style="font-size:12px">Відповідаємо зазвичай протягом дня</div></div></div>' +
        '<div class="chat-msgs" id="chat-msgs">' + (c.msgs.length ? c.msgs.map(function (m) {
          return '<div class="cm ' + (m.system ? "sys" : m.from_staff ? "them" : "me") + '">' + esc(m.body) + "<small>" + (m.from_staff ? esc(m.staff_name || "Підтримка") + " · " : "") +
            new Date(m.created_at).toLocaleString("uk-UA", { hour: "2-digit", minute: "2-digit", day: "2-digit", month: "2-digit" }) + "</small></div>";
        }).join("") : '<div class="muted" style="text-align:center;margin-top:30px">Напишіть нам — допоможемо з налаштуванням, тарифом чи будь-яким питанням.</div>') + "</div>" +
        '<form class="chat-form" id="chat-form"><label for="chat-in" style="position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0 0 0 0)">Повідомлення</label><textarea id="chat-in" rows="2" maxlength="2000" placeholder="Ваше повідомлення…"></textarea><button class="btn primary" type="submit" aria-label="Надіслати"><svg width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 12l16-8-6 16-3-7z"/></svg></button></form></div>';
    }
    chatEl.innerHTML = panel + btn;
    var m = document.getElementById("chat-msgs"); if (m) m.scrollTop = m.scrollHeight;
  }

  async function loadChat() {
    var r = await sb.rpc("parent_messages");
    if (!r.error) { S.chat.msgs = r.data || []; S.chat.unread = 0; }
    renderChat();
  }
  function openChat() { S.chat.open = true; loadChat(); setTimeout(function () { var i = document.getElementById("chat-in"); if (i) i.focus(); }, 50); }
  function toggleChat() { if (S.chat.open) { S.chat.open = false; renderChat(); } else openChat(); }
  setInterval(async function () {
    if (!S.user) return;
    if (S.chat.open) { if (!(document.activeElement && document.activeElement.id === "chat-in" && document.activeElement.value)) await loadChat(); return; }
    var u = await sb.rpc("parent_unread");
    if (!u.error && u.data !== S.chat.unread) { S.chat.unread = u.data; renderChat(); }
  }, 10000);

  // ---------- Старт ----------
  sb.auth.onAuthStateChange(function (event, session) {
    var u = session ? session.user : null;
    if (u && (!S.user || S.user.id !== u.id)) { S.user = u; setTimeout(loadAll, 0); }
    else if (!u && S.user) { S.user = null; S.children = []; S.cur = null; S.chat = { open: false, msgs: [], unread: 0 }; renderChat(); renderAuth(); }
    else if (!u && !S.user) { renderAuth(); }
  });
})();
