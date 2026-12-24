// عهدة — Cloudflare Worker
// Landing page (Arabic, RTL) + /health + /api/version.
// No external dependencies, no secrets.
// Optional var: DOWNLOAD_URL — link to the app download
// (e.g. the GitHub Releases page). Set it in wrangler.toml [vars]
// or in the Cloudflare dashboard; leave empty to hide the button.

const APP_NAME = "عهدة";
const VERSION = "1.0.0";

function safeDownloadUrl(env) {
  const raw = (env && typeof env.DOWNLOAD_URL === "string" ? env.DOWNLOAD_URL : "").trim();
  if (!raw) return null;
  try {
    const url = new URL(raw);
    if (url.protocol !== "https:" && url.protocol !== "http:") return null;
    return url.toString();
  } catch {
    return null;
  }
}

function escapeHtml(value) {
  return value
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      "x-content-type-options": "nosniff",
    },
  });
}

function landingPage(downloadUrl) {
  const downloadBlock = downloadUrl
    ? `<a class="download" href="${escapeHtml(downloadUrl)}" rel="noopener">تحميل التطبيق</a>`
    : `<p class="soon">رابط التحميل هيتضاف قريبًا إن شاء الله.</p>`;

  return `<!doctype html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${APP_NAME} — عهدة العربية بين المورد والمندوب</title>
<meta name="description" content="تطبيق عهدة: المورد يحمّل عربية المندوب، والمندوب يؤكد الاستلام ويسجل البيع والمرتجعات ويقفل اليوم.">
<style>
  :root {
    --teal: #0a5c56;
    --teal-dark: #073b42;
    --orange: #f07d2b;
    --cream: #fff6e9;
    --ink: #17323a;
    --muted: #5b726f;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    min-height: 100vh;
    display: grid;
    place-items: center;
    padding: 24px 16px;
    background: var(--cream);
    color: var(--ink);
    font-family: "Segoe UI", Tahoma, Arial, sans-serif;
    line-height: 1.8;
  }
  main {
    width: 100%;
    max-width: 560px;
    background: #fffdf8;
    border: 1px solid #f0dfc4;
    border-radius: 24px;
    padding: 40px 32px;
    text-align: center;
    box-shadow: 0 18px 45px rgba(7, 59, 66, 0.12);
  }
  .logo { width: 128px; height: 128px; margin: 0 auto 8px; display: block; }
  h1 { margin: 0; font-size: 44px; color: var(--teal-dark); }
  .tagline { margin: 4px 0 20px; color: var(--muted); font-size: 18px; }
  ul {
    list-style: none;
    margin: 0 0 28px;
    padding: 0;
    text-align: right;
    display: grid;
    gap: 10px;
    font-size: 17px;
  }
  li::before { content: "✓"; color: var(--orange); font-weight: 700; margin-inline-end: 10px; }
  .download {
    display: inline-block;
    background: var(--orange);
    color: #fff;
    text-decoration: none;
    font-size: 20px;
    font-weight: 700;
    padding: 14px 44px;
    border-radius: 999px;
  }
  .download:hover, .download:focus { background: #d96a1d; }
  .soon { color: var(--muted); font-size: 17px; margin: 0; }
  footer { margin-top: 28px; color: var(--muted); font-size: 14px; }
</style>
</head>
<body>
<main>
  <svg class="logo" viewBox="0 0 1024 1024" role="img" aria-label="شعار عهدة">
    <rect x="92" y="92" width="840" height="840" rx="190" fill="#0a5c56"/>
    <rect x="205" y="300" width="430" height="300" rx="36" fill="#fff6e9"/>
    <polyline points="300,455 400,550 560,370" fill="none" stroke="#f07d2b"
      stroke-width="64" stroke-linecap="round" stroke-linejoin="round"/>
    <path d="M635 600 V420 h95 l95 95 v85 z" fill="#f07d2b"/>
    <polygon points="665,450 715,450 775,510 665,510" fill="#dff3ee"/>
    <rect x="205" y="600" width="620" height="34" rx="17" fill="#073b42"/>
    <circle cx="335" cy="670" r="72" fill="#073b42"/>
    <circle cx="335" cy="670" r="30" fill="#fff6e9"/>
    <circle cx="705" cy="670" r="72" fill="#073b42"/>
    <circle cx="705" cy="670" r="30" fill="#fff6e9"/>
  </svg>
  <h1>${APP_NAME}</h1>
  <p class="tagline">عهدة العربية بين المورد والمندوب، من غير دفاتر.</p>
  <ul>
    <li>المورد يحمّل العربية بالمنتجات والكميات</li>
    <li>المندوب يؤكد الاستلام ويسجل البيع والمرتجعات</li>
    <li>رصيد العربية وإقفال اليوم واضحين للطرفين</li>
  </ul>
  ${downloadBlock}
  <footer>الإصدار ${VERSION}</footer>
</main>
</body>
</html>`;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    const downloadUrl = safeDownloadUrl(env);

    if (request.method !== "GET" && request.method !== "HEAD") {
      return json({ error: "method_not_allowed" }, 405);
    }

    if (url.pathname === "/health") {
      return json({
        status: "ok",
        service: "ohda",
        version: VERSION,
        time: new Date().toISOString(),
      });
    }

    if (url.pathname === "/api/version") {
      return json({
        app: APP_NAME,
        version: VERSION,
        download_url: downloadUrl,
      });
    }

    if (url.pathname === "/" || url.pathname === "/index.html") {
      return new Response(landingPage(downloadUrl), {
        headers: {
          "content-type": "text/html; charset=utf-8",
          "cache-control": "public, max-age=300",
          "x-content-type-options": "nosniff",
          "x-frame-options": "DENY",
          "referrer-policy": "no-referrer",
          "content-security-policy":
            "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
        },
      });
    }

    if (url.pathname.startsWith("/api/")) {
      return json({ error: "not_found" }, 404);
    }

    return new Response(
      `<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8">` +
        `<title>${APP_NAME} — الصفحة مش موجودة</title></head>` +
        `<body style="font-family:Tahoma,Arial,sans-serif;text-align:center;padding:48px">` +
        `<h1>الصفحة دي مش موجودة</h1><p><a href="/">ارجع لصفحة ${APP_NAME}</a></p></body></html>`,
      {
        status: 404,
        headers: {
          "content-type": "text/html; charset=utf-8",
          "x-content-type-options": "nosniff",
          "x-frame-options": "DENY",
          "referrer-policy": "no-referrer",
        },
      },
    );
  },
};
