// عهدة — تصريف notification_events outbox عبر FCM HTTP v1.
//
// الأسرار المطلوبة في Supabase Edge Function secrets فقط (مش في الكود/الريبو):
//   FCM_SERVICE_ACCOUNT_JSON  JSON حساب خدمة Firebase (project ohda-6957d)
//   PUSH_DISPATCH_SECRET      سر عشوائي طويل ينادي به المجدول هذه الدالة
// SUPABASE_URL وSUPABASE_SERVICE_ROLE_KEY توفرهما Supabase تلقائيًا للدالة.
//
// الاستدعاء: POST مع header `x-ohda-push-secret: <PUSH_DISPATCH_SECRET>`
// (المجدول: pg_cron+pg_net أو أي cron خارجي، كل دقيقة مثلًا).
// من غير الأسرار ترجع الدالة 503 ولا تدّعي أن Push شغال.

type Json = Record<string, unknown>;

interface NotificationEvent {
  id: string;
  business_id: string | null;
  recipient_user_id: string;
  type: string;
  title: string;
  body: string;
  data: Json;
  attempts: number;
}

interface DeviceToken {
  id: string;
  token: string;
  platform: string;
}

const CHANNELS: Record<string, { channel: string; sound: string }> = {
  delivery_new: { channel: "ohda_delivery", sound: "ohda_delivery" },
  delivery_cancelled: { channel: "ohda_delivery", sound: "ohda_delivery" },
  custody_issued: { channel: "ohda_custody", sound: "ohda_custody" },
  closing_approved: { channel: "ohda_closing", sound: "ohda_closing" },
  closing_returned: { channel: "ohda_closing", sound: "ohda_closing" },
  order_edited: { channel: "ohda_closing", sound: "ohda_closing" },
  stock_alert: { channel: "ohda_stock", sound: "ohda_stock" },
  sync_rejected: { channel: "ohda_sync", sound: "ohda_sync" },
};

function jsonResponse(body: Json, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function timingSafeEqual(a: string, b: string): boolean {
  const ea = new TextEncoder().encode(a);
  const eb = new TextEncoder().encode(b);
  if (ea.length !== eb.length) return false;
  let diff = 0;
  for (let i = 0; i < ea.length; i++) diff |= ea[i] ^ eb[i];
  return diff === 0;
}

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll("+", "-").replaceAll("/", "_")
    .replaceAll("=", "");
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const base64 = pem
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s/g, "");
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes.buffer;
}

async function googleAccessToken(serviceAccount: Json): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = base64Url(new TextEncoder().encode(
    JSON.stringify({ alg: "RS256", typ: "JWT" }),
  ));
  const claim = base64Url(new TextEncoder().encode(JSON.stringify({
    iss: serviceAccount.client_email,
    scope: "https://www.googleapis.com/auth/firebase.messaging",
    aud: "https://oauth2.googleapis.com/token",
    iat: now,
    exp: now + 3600,
  })));
  const unsigned = `${header}.${claim}`;
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToArrayBuffer(String(serviceAccount.private_key ?? "")),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "RSASSA-PKCS1-v1_5",
    key,
    new TextEncoder().encode(unsigned),
  );
  const jwt = `${unsigned}.${base64Url(new Uint8Array(signature))}`;
  const response = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion: jwt,
    }),
  });
  const payload = await response.json().catch(() => ({})) as Json;
  if (!response.ok || typeof payload.access_token !== "string") {
    throw new Error(`google_oauth_failed_${response.status}`);
  }
  return payload.access_token;
}

class SupabaseRest {
  constructor(private url: string, private serviceRoleKey: string) {}

  private headers(extra: Record<string, string> = {}): HeadersInit {
    return {
      apikey: this.serviceRoleKey,
      authorization: `Bearer ${this.serviceRoleKey}`,
      "content-type": "application/json",
      ...extra,
    };
  }

  async claim(limit: number): Promise<NotificationEvent[]> {
    const response = await fetch(
      `${this.url}/rest/v1/rpc/claim_notification_events`,
      {
        method: "POST",
        headers: this.headers(),
        body: JSON.stringify({ p_limit: limit, p_lease_seconds: 300 }),
      },
    );
    if (!response.ok) {
      throw new Error(`claim_failed_${response.status}`);
    }
    return await response.json() as NotificationEvent[];
  }

  async activeTokens(userId: string): Promise<DeviceToken[]> {
    const query = new URLSearchParams({
      select: "id,token,platform",
      user_id: `eq.${userId}`,
      active: "eq.true",
    });
    const response = await fetch(
      `${this.url}/rest/v1/device_tokens?${query}`,
      { headers: this.headers() },
    );
    if (!response.ok) throw new Error(`tokens_failed_${response.status}`);
    return await response.json() as DeviceToken[];
  }

  async updateEvent(id: string, patch: Json): Promise<void> {
    const response = await fetch(
      `${this.url}/rest/v1/notification_events?id=eq.${id}`,
      {
        method: "PATCH",
        headers: this.headers({ prefer: "return=minimal" }),
        body: JSON.stringify({ ...patch, updated_at: new Date().toISOString() }),
      },
    );
    if (!response.ok) throw new Error(`event_update_failed_${response.status}`);
  }

  async deactivateToken(id: string): Promise<void> {
    await fetch(`${this.url}/rest/v1/device_tokens?id=eq.${id}`, {
      method: "PATCH",
      headers: this.headers({ prefer: "return=minimal" }),
      body: JSON.stringify({
        active: false,
        updated_at: new Date().toISOString(),
      }),
    });
  }
}

function stringData(event: NotificationEvent): Record<string, string> {
  const raw = event.data ?? {};
  const entity = raw.entity_id ?? raw.delivery_id ?? raw.order_id ??
    raw.closing_id ?? raw.id ?? "";
  return {
    type: event.type,
    entity_id: String(entity),
    event_id: event.id,
    title: event.title,
    body: event.body,
    click_action: "FLUTTER_NOTIFICATION_CLICK",
  };
}

async function sendToToken(
  projectId: string,
  accessToken: string,
  event: NotificationEvent,
  device: DeviceToken,
): Promise<{ ok: boolean; invalidToken: boolean; error?: string }> {
  const spec = CHANNELS[event.type] ??
    { channel: "ohda_sync", sound: "ohda_sync" };
  const response = await fetch(
    `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`,
    {
      method: "POST",
      headers: {
        authorization: `Bearer ${accessToken}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        message: {
          token: device.token,
          notification: { title: event.title, body: event.body },
          data: stringData(event),
          android: {
            priority: "HIGH",
            notification: {
              channel_id: spec.channel,
              sound: spec.sound,
              icon: "ic_launcher",
              click_action: "FLUTTER_NOTIFICATION_CLICK",
              visibility: "PUBLIC",
            },
          },
          apns: {
            headers: { "apns-priority": "10" },
            payload: { aps: { sound: "default", badge: 1 } },
          },
        },
      }),
    },
  );
  if (response.ok) return { ok: true, invalidToken: false };
  const payload = await response.json().catch(() => ({})) as Json;
  const text = JSON.stringify(payload);
  const invalidToken = text.includes("UNREGISTERED") ||
    text.includes("registration-token-not-registered") ||
    text.includes("invalid-registration-token");
  return {
    ok: false,
    invalidToken,
    error: `fcm_${response.status}:${text.slice(0, 500)}`,
  };
}

Deno.serve(async (request: Request) => {
  if (request.method !== "POST") {
    return jsonResponse({ ok: false, error: "method_not_allowed" }, 405);
  }

  const dispatchSecret = Deno.env.get("PUSH_DISPATCH_SECRET") ?? "";
  const supplied = request.headers.get("x-ohda-push-secret") ?? "";
  if (!dispatchSecret) {
    return jsonResponse(
      { ok: false, error: "push_dispatch_secret_not_configured" },
      503,
    );
  }
  if (!timingSafeEqual(supplied, dispatchSecret)) {
    return jsonResponse({ ok: false, error: "unauthorized" }, 401);
  }

  const supabaseUrl = (Deno.env.get("SUPABASE_URL") ?? "").replace(/\/$/, "");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const serviceAccountRaw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON") ?? "";
  if (!supabaseUrl || !serviceRoleKey || !serviceAccountRaw) {
    return jsonResponse(
      { ok: false, error: "fcm_server_not_configured" },
      503,
    );
  }

  let serviceAccount: Json;
  try {
    serviceAccount = JSON.parse(serviceAccountRaw) as Json;
  } catch {
    return jsonResponse(
      { ok: false, error: "fcm_service_account_invalid_json" },
      503,
    );
  }
  const projectId = String(serviceAccount.project_id ?? "");
  if (!projectId || !serviceAccount.client_email ||
      !serviceAccount.private_key) {
    return jsonResponse(
      { ok: false, error: "fcm_service_account_incomplete" },
      503,
    );
  }

  let limit = 50;
  try {
    const body = await request.json() as Json;
    if (typeof body.limit === "number") limit = body.limit;
  } catch {
    // جسم فارغ مقبول.
  }
  limit = Math.min(Math.max(Math.trunc(limit) || 50, 1), 200);

  const db = new SupabaseRest(supabaseUrl, serviceRoleKey);
  let events: NotificationEvent[];
  let accessToken: string;
  try {
    events = await db.claim(limit);
    if (events.length === 0) {
      return jsonResponse({ ok: true, claimed: 0, sent: 0, failed: 0 });
    }
    accessToken = await googleAccessToken(serviceAccount);
  } catch (error) {
    return jsonResponse(
      { ok: false, error: error instanceof Error ? error.message : "failed" },
      502,
    );
  }

  let sent = 0;
  let failed = 0;
  for (const event of events) {
    try {
      const devices = await db.activeTokens(event.recipient_user_id);
      if (devices.length === 0) {
        // لا جهاز مسجل: لا نعيد المحاولة للأبد؛ الحدث يفضل في السجل failed.
        await db.updateEvent(event.id, {
          status: "failed",
          claimed_at: null,
          next_attempt_at: null,
          error: "no_active_device_token",
        });
        failed++;
        continue;
      }
      let delivered = 0;
      const errors: string[] = [];
      for (const device of devices) {
        const result = await sendToToken(
          projectId,
          accessToken,
          event,
          device,
        );
        if (result.ok) {
          delivered++;
        } else {
          if (result.invalidToken) await db.deactivateToken(device.id);
          if (result.error) errors.push(result.error);
        }
      }
      if (delivered > 0) {
        await db.updateEvent(event.id, {
          status: "sent",
          claimed_at: null,
          next_attempt_at: null,
          sent_at: new Date().toISOString(),
          error: errors.length ? errors.join(" | ").slice(0, 2000) : null,
        });
        sent++;
      } else {
        const backoffSeconds = Math.min(3600, 60 * 2 ** Math.max(0, event.attempts - 1));
        await db.updateEvent(event.id, {
          status: "failed",
          claimed_at: null,
          next_attempt_at: new Date(Date.now() + backoffSeconds * 1000)
            .toISOString(),
          error: errors.join(" | ").slice(0, 2000) || "fcm_send_failed",
        });
        failed++;
      }
    } catch (error) {
      failed++;
      try {
        await db.updateEvent(event.id, {
          status: "failed",
          claimed_at: null,
          next_attempt_at: new Date(Date.now() + 300_000).toISOString(),
          error: error instanceof Error ? error.message : "send_failed",
        });
      } catch {
        // lease الـprocessing هيخلي الحدث قابلًا للclaim تاني بعد 5 دقائق.
      }
    }
  }

  return jsonResponse({ ok: true, claimed: events.length, sent, failed });
});
