// Під Крилом — Telegram-бот @Pid_Krylom_bot (оплата Преміуму зірками).
// Працює як Supabase Edge Function з назвою "telegram-bot".
// Секрети (Supabase → Edge Functions → Secrets): TG_BOT_TOKEN, TG_SECRET.
// Перевірку JWT для цієї функції треба вимкнути: Telegram не надсилає токен Supabase.

const TOKEN = Deno.env.get("TG_BOT_TOKEN") ?? "";
const SECRET = Deno.env.get("TG_SECRET") ?? "";
const SB_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SITE = "https://pidkrylom.github.io";
const SUPPORT_EMAIL = "pidkrylom.app@gmail.com";
// Telegram ID власника (через кому) — їм доступна тестова оплата /test за 1 ⭐
const ADMINS = (Deno.env.get("TG_ADMINS") ?? "").split(",").map((s) => s.trim()).filter(Boolean);
const isAdmin = (id: number) => ADMINS.includes(String(id));

function serverKey(): string {
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (legacy) return legacy;
  try {
    const keys = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    const first = Object.values(keys)[0];
    if (typeof first === "string") return first;
  } catch (_) { /* немає */ }
  return "";
}
const SB_KEY = serverKey();

const PLANS: Record<string, { tier: string; months: number; stars: number; title: string; text: string }> = {
  "premium:1":  { tier: "premium", months: 1,  stars: 125,  title: "Преміум на 1 місяць",  text: "До 5 дітей, дозвіл на нові додатки, «ще часу», код батьків." },
  "premium:12": { tier: "premium", months: 12, stars: 999,  title: "Преміум на 1 рік",     text: "До 5 дітей, дозвіл на нові додатки, «ще часу», код батьків. Вигідніше на третину." },
  "plus:1":     { tier: "plus",    months: 1,  stars: 190,  title: "Преміум+ на 1 місяць", text: "Усе з Преміум, до 10 дітей і завдання з нагородами." },
  "plus:12":    { tier: "plus",    months: 12, stars: 1499, title: "Преміум+ на 1 рік",    text: "Усе з Преміум, до 10 дітей і завдання з нагородами. Вигідніше на третину." },
  "premium:0":  { tier: "premium", months: 0,  stars: 1,    title: "Тест оплати",          text: "1 день Преміуму. Зірку бот одразу поверне." },
};

async function tg(method: string, body: Record<string, unknown>) {
  const r = await fetch(`https://api.telegram.org/bot${TOKEN}/${method}`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });
  return await r.json();
}

async function rpc(name: string, args: Record<string, unknown>) {
  const headers: Record<string, string> = { "content-type": "application/json", apikey: SB_KEY };
  if (SB_KEY.startsWith("eyJ")) headers.authorization = `Bearer ${SB_KEY}`;
  const r = await fetch(`${SB_URL}/rest/v1/rpc/${name}`, { method: "POST", headers, body: JSON.stringify(args) });
  if (!r.ok) throw new Error(`${name}: ${r.status} ${await r.text()}`);
  return await r.json();
}

function say(chat: number, text: string, extra: Record<string, unknown> = {}) {
  return tg("sendMessage", { chat_id: chat, text, parse_mode: "HTML", disable_web_page_preview: true, ...extra });
}

const esc = (s: string) => String(s ?? "").replace(/[<>&]/g, (c) => ({ "<": "&lt;", ">": "&gt;", "&": "&amp;" }[c]!));
const date = (d: string) => new Date(d).toLocaleDateString("uk-UA", { day: "numeric", month: "long", year: "numeric", timeZone: "Europe/Kyiv" });
const tierName = (t: string) => (t === "plus" ? "Преміум+" : t === "premium" ? "Преміум" : "Безкоштовний");

// deno-lint-ignore no-explicit-any
function statusText(me: any) {
  const plan = me.tier === "free"
    ? "Зараз у вас <b>безкоштовний</b> тариф."
    : `Зараз у вас <b>${tierName(me.tier)}</b> до ${date(me.premium_until)}`;
  return `Акаунт: <b>${esc(me.name || "батьки")}</b> (${esc(me.email)})\n${plan}`;
}

const plansKeyboard = {
  inline_keyboard: [
    [{ text: "Преміум · 1 міс · 125 ⭐", callback_data: "buy:premium:1" }, { text: "Преміум · 1 рік · 999 ⭐", callback_data: "buy:premium:12" }],
    [{ text: "Преміум+ · 1 міс · 190 ⭐", callback_data: "buy:plus:1" }, { text: "Преміум+ · 1 рік · 1499 ⭐", callback_data: "buy:plus:12" }],
  ],
};

const notLinked =
  "Спершу з'єднайте бота зі своїм акаунтом:\n\n1. Увійдіть у кабінет на сайті або в додатку «Під Крилом».\n2. Натисніть «Тарифи» → <b>«Купити за ⭐ у Telegram»</b>.\n\nБот відкриється сам і вже знатиме ваш акаунт.";
const openSite = { inline_keyboard: [[{ text: "Відкрити кабінет", url: `${SITE}/app.html` }]] };

async function showPlans(chat: number, me: unknown) {
  await say(chat,
    `${statusText(me)}\n\n<b>Преміум</b> — до 5 дітей, дозвіл на нові додатки, «ще часу», код батьків.\n<b>Преміум+</b> — усе з Преміум, до 10 дітей і завдання з нагородами.\n\nОберіть, що купити. Якщо тариф уже діє, час додасться до нього.`,
    { reply_markup: plansKeyboard });
}

// deno-lint-ignore no-explicit-any
async function onMessage(m: any) {
  const chat = m.chat.id as number;
  const from = m.from?.id as number;
  if (m.chat.type !== "private") return;

  if (m.successful_payment) {
    const p = m.successful_payment;
    const [tier, months] = String(p.invoice_payload).split(":");
    // deno-lint-ignore no-explicit-any
    let res: any;
    try {
      res = await rpc("tg_paid", {
        p_tg: from, p_charge: p.telegram_payment_charge_id, p_tier: tier, p_months: Number(months), p_stars: p.total_amount,
      });
    } catch (e) {
      console.error("PAYMENT NOT SAVED", p.telegram_payment_charge_id, from, e);
      res = { error: "server" };
    }
    if (tier === "premium" && months === "0" && isAdmin(from)) {
      const back = await tg("refundStarPayment", { user_id: from, telegram_payment_charge_id: p.telegram_payment_charge_id });
      await say(chat, res.ok
        ? `✅ Тест пройшов! Оплата дійшла до бази, Преміум додано на 1 день (до ${date(res.premium_until)}).\n${back.ok ? "Зірку повернено ⭐" : "Зірку повернути не вдалося: " + esc(back.description)}`
        : `❌ Оплата пройшла, але база відповіла помилкою: ${esc(res.error)}. ${back.ok ? "Зірку повернено." : ""}`);
      return;
    }
    if (res.ok && !res.duplicate) {
      await say(chat, `🎉 Дякуємо! Оплату отримано.\n\nУ вас <b>${tierName(res.tier)}</b> до ${date(res.premium_until)}
Оновіть сторінку кабінету — усе вже працює.`);
    } else if (res.error) {
      await say(chat, `Оплату отримано, але не вдалося знайти ваш акаунт. Напишіть нам: ${SUPPORT_EMAIL} або в чат на сайті — ми все виправимо або повернемо зірки.`);
    }
    return;
  }

  const text = String(m.text ?? "").trim();
  const [cmd, arg] = text.split(/\s+/, 2);

  if (cmd === "/start" && arg) {
    const me = await rpc("tg_link", { p_token: arg, p_tg: from, p_username: m.from?.username ?? null });
    if (me.error) {
      await say(chat, "Це посилання вже не дійсне (воно діє один раз і один день).\n\n" + notLinked, { reply_markup: openSite });
      return;
    }
    await say(chat, `Привіт! Я Бубо 🦉 З'єднав бота з вашим акаунтом.`);
    await showPlans(chat, me);
    return;
  }

  if (cmd === "/start" || cmd === "/plans" || cmd === "/status") {
    const me = await rpc("tg_whoami", { p_tg: from });
    if (!me.linked) {
      await say(chat, "Привіт! Я Бубо 🦉 Тут можна купити Преміум для «Під Крилом» зірками Telegram.\n\n" + notLinked, { reply_markup: openSite });
      return;
    }
    if (cmd === "/status") await say(chat, statusText(me));
    else await showPlans(chat, me);
    return;
  }

  if (cmd === "/myid") {
    await say(chat, `Ваш Telegram ID: <code>${from}</code>`);
    return;
  }

  if (cmd === "/test") {
    if (!isAdmin(from)) { await say(chat, "Ця команда лише для власника. Додайте свій ID (/myid) у секрет TG_ADMINS."); return; }
    const me = await rpc("tg_whoami", { p_tg: from });
    if (!me.linked) { await say(chat, notLinked, { reply_markup: openSite }); return; }
    await onCallback({ id: "", from: { id: from }, data: "buy:premium:0" });
    return;
  }

  if (cmd === "/paysupport") {
    await say(chat,
      `Питання щодо оплати? Напишіть у чат підтримки в кабінеті (кнопка внизу зліва) або на ${SUPPORT_EMAIL}. Вкажіть пошту акаунта й дату оплати.\n\nЯкщо Преміум не ввімкнувся або щось не працює, ми продовжимо доступ або повернемо зірки.`);
    return;
  }

  if (cmd === "/terms") {
    await say(chat,
      `<b>Умови оплати</b>\n\n• Оплата зірками Telegram дає тариф на 30 днів (місяць) або 365 днів (рік) для акаунта, з'єднаного з цим Telegram.\n• Підписка не продовжується сама — нічого не списується без вашої дії.\n• Якщо доступ не ввімкнувся, ми допоможемо або повернемо зірки: /paysupport\n• Політика конфіденційності: ${SITE}/privacy.html`);
    return;
  }

  await say(chat,
    "Команди:\n/plans — купити Преміум\n/status — мій тариф\n/paysupport — допомога з оплатою\n/terms — умови оплати\n\nЗ іншими питаннями пишіть у чат підтримки в кабінеті.",
    { reply_markup: openSite });
}

// deno-lint-ignore no-explicit-any
async function onCallback(c: any) {
  if (c.id) await tg("answerCallbackQuery", { callback_query_id: c.id });
  const key = String(c.data ?? "").replace(/^buy:/, "");
  const plan = PLANS[key];
  if (!plan || (plan.months === 0 && !isAdmin(c.from.id))) return;
  const me = await rpc("tg_whoami", { p_tg: c.from.id });
  if (!me.linked) { await say(c.from.id, notLinked, { reply_markup: openSite }); return; }
  await tg("sendInvoice", {
    chat_id: c.from.id,
    title: plan.title,
    description: `${plan.text} Для акаунта ${me.email}.`,
    payload: key,
    currency: "XTR",
    prices: [{ label: plan.title, amount: plan.stars }],
  });
}

// deno-lint-ignore no-explicit-any
async function onPreCheckout(p: any) {
  const plan = PLANS[String(p.invoice_payload)];
  let ok = false, error = "Щось пішло не так. Спробуйте ще раз або напишіть /paysupport";
  if (plan && plan.months === 0 && !isAdmin(p.from.id)) {
    // тест лише для власника
  } else if (plan && p.currency === "XTR") {
    const r = await rpc("tg_check", { p_tg: p.from.id, p_tier: plan.tier, p_months: plan.months, p_stars: p.total_amount });
    ok = !!r.ok;
    if (r.error === "not_linked") error = "Спершу з'єднайте бота з акаунтом: кабінет → Тарифи → «Купити за ⭐ у Telegram».";
    if (r.error === "bad_price") error = "Ціна змінилася. Натисніть /plans і оберіть тариф ще раз.";
  }
  await tg("answerPreCheckoutQuery", ok ? { pre_checkout_query_id: p.id, ok: true } : { pre_checkout_query_id: p.id, ok: false, error_message: error });
}

async function setup() {
  const url = `${SB_URL}/functions/v1/telegram-bot`;
  const hook = await tg("setWebhook", { url, secret_token: SECRET, allowed_updates: ["message", "callback_query", "pre_checkout_query"], drop_pending_updates: true });
  await tg("setMyCommands", { commands: [
    { command: "plans", description: "Купити Преміум" },
    { command: "status", description: "Мій тариф" },
    { command: "paysupport", description: "Допомога з оплатою" },
    { command: "terms", description: "Умови оплати" },
  ] });
  await tg("setMyDescription", { description: "Я Бубо 🦉 Тут можна купити Преміум для батьківського контролю «Під Крилом» зірками Telegram." });
  await tg("setMyShortDescription", { short_description: "Оплата Преміуму «Під Крилом» зірками ⭐" });
  const me = await tg("getMe", {});
  return { webhook: hook, bot: me.result?.username, base: SB_URL ? "ok" : "немає SUPABASE_URL", key: SB_KEY ? "ok" : "немає ключа сервера" };
}

Deno.serve(async (req) => {
  const u = new URL(req.url);
  if (req.method === "GET") {
    if (!TOKEN || !SECRET) return new Response("Додайте секрети TG_BOT_TOKEN і TG_SECRET.", { status: 500 });
    if (u.searchParams.get("setup") !== SECRET) return new Response("Під Крилом bot", { status: 200 });
    const res = await setup();
    const good = res.webhook?.ok && res.key === "ok";
    return new Response((good ? "Готово! Бот @" + res.bot + " працює.\n\n" : "Щось не так:\n\n") + JSON.stringify(res, null, 2),
      { headers: { "content-type": "text/plain; charset=utf-8" } });
  }
  if (req.method !== "POST" || req.headers.get("x-telegram-bot-api-secret-token") !== SECRET || !SECRET) {
    return new Response("forbidden", { status: 403 });
  }
  try {
    const upd = await req.json();
    if (upd.pre_checkout_query) await onPreCheckout(upd.pre_checkout_query);
    else if (upd.callback_query) await onCallback(upd.callback_query);
    else if (upd.message) await onMessage(upd.message);
  } catch (e) {
    console.error(e);
  }
  return new Response("ok");
});
