// عهدة — Cloudflare Worker
// Landing page (Arabic, RTL) + /health + /api/version.
// /api/version is the in-app update fallback: it first reads the latest
// PUBLISHED row from Supabase app_releases using the public anon key
// (RLS allows published rows only), then falls back to wrangler vars.
// No service-role key or other secret lives here.

const APP_NAME = "عهدة";
const FALLBACK_VERSION = "0.3.0";
const FALLBACK_BUILD = 3;

function safeHttpsUrl(raw) {
  const value = typeof raw === "string" ? raw.trim() : "";
  if (!value) return null;
  try {
    const url = new URL(value);
    if (url.protocol !== "https:") return null;
    if (url.hostname === "github.com" && url.pathname.startsWith("/badawy-cloud/ohda/releases/")) {
      return null;
    }
    return url.toString();
  } catch {
    return null;
  }
}

function safeDownloadUrl(env) {
  return safeHttpsUrl(env && env.DOWNLOAD_URL);
}

function asInt(value, fallback = 0) {
  const parsed = Number.parseInt(String(value ?? ""), 10);
  return Number.isFinite(parsed) ? parsed : fallback;
}

function fallbackRelease(env) {
  return {
    app: APP_NAME,
    version: (env && env.APP_VERSION) || FALLBACK_VERSION,
    build_number: asInt(env && env.BUILD_NUMBER, FALLBACK_BUILD),
    min_version: (env && env.MIN_VERSION) || "0.2.0",
    min_build_number: asInt(env && env.MIN_BUILD_NUMBER, 2),
    force_update: String((env && env.FORCE_UPDATE) || "false").toLowerCase() === "true",
    download_url: safeDownloadUrl(env),
    sha256: String((env && env.SHA256) || "").trim().toLowerCase(),
    size_bytes: asInt(env && env.SIZE_BYTES, 0) || null,
    release_notes: [],
    published: true,
    source: "cloudflare-fallback",
  };
}

async function latestRelease(env) {
  const fallback = fallbackRelease(env);
  const supabaseUrl = String((env && env.SUPABASE_URL) || "").replace(/\/$/, "");
  const anonKey = String((env && env.SUPABASE_ANON_KEY) || "");
  if (!supabaseUrl || !anonKey) return fallback;
  try {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 5000);
    const response = await fetch(
      `${supabaseUrl}/rest/v1/app_releases?select=*&published=eq.true&order=build_number.desc,published_at.desc&limit=1`,
      {
        headers: {
          apikey: anonKey,
          Authorization: `Bearer ${anonKey}`,
          Accept: "application/json",
        },
        signal: controller.signal,
      },
    );
    clearTimeout(timeout);
    if (!response.ok) return fallback;
    const rows = await response.json();
    const row = Array.isArray(rows) ? rows[0] : rows;
    if (!row || !row.version) return fallback;
    return {
      app: APP_NAME,
      id: row.id || null,
      version: row.version,
      build_number: asInt(row.build_number, 0),
      min_version: row.min_version || fallback.min_version,
      min_build_number: asInt(row.min_build_number, fallback.min_build_number),
      force_update: row.force_update === true,
      download_url: safeHttpsUrl(row.download_url) || fallback.download_url,
      sha256: String(row.sha256 || "").trim().toLowerCase(),
      size_bytes: row.size_bytes || null,
      release_notes: Array.isArray(row.release_notes) ? row.release_notes : [],
      published: true,
      published_at: row.published_at || null,
      source: "supabase-via-cloudflare",
    };
  } catch {
    return fallback;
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

function landingPage(downloadUrl, version = FALLBACK_VERSION) {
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
  <footer>الإصدار ${escapeHtml(version)}</footer>
</main>
</body>
</html>`;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method !== "GET" && request.method !== "HEAD") {
      return json({ error: "method_not_allowed" }, 405);
    }

    if (url.pathname === "/health") {
      return json({
        status: "ok",
        service: "ohda",
        version: (env && env.APP_VERSION) || FALLBACK_VERSION,
        build_number: asInt(env && env.BUILD_NUMBER, FALLBACK_BUILD),
        time: new Date().toISOString(),
      });
    }

    if (url.pathname === "/api/version") {
      return json(await latestRelease(env));
    }

    if (url.pathname === "/" || url.pathname === "/index.html") {
      const release = await latestRelease(env);
      return new Response(landingPage(release.download_url, release.version), {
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
