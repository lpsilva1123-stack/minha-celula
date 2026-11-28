// Minha Célula — recebe os avisos da Kiwify e libera ou bloqueia a igreja pelo e-mail de quem pagou.
// A Kiwify envia POST com ?signature=<HMAC-SHA1 do corpo, usando o token do webhook>.
// O token fica no segredo KIWIFY_TOKEN (Edge Functions > Secrets) ou no Vault do banco
// (segredo "kiwify_token", lido pela função kiwify_token), nunca no código.

const enc = new TextEncoder();

async function hmacSha1Hex(chave: string, msg: Uint8Array): Promise<string> {
  const k = await crypto.subtle.importKey("raw", enc.encode(chave), { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("HMAC", k, msg));
  return Array.from(sig).map((b) => b.toString(16).padStart(2, "0")).join("");
}

function iguais(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let r = 0;
  for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}

function resposta(obj: unknown, status = 200): Response {
  return new Response(JSON.stringify(obj), { status, headers: { "Content-Type": "application/json" } });
}

function chaveServidor(): Record<string, string> {
  try {
    const sk = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") || "{}").default;
    if (sk) return { apikey: sk };
  } catch (_) { /* usa a chave antiga */ }
  const srk = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
  return { apikey: srk, Authorization: `Bearer ${srk}` };
}

async function lerToken(): Promise<string | null> {
  const env = Deno.env.get("KIWIFY_TOKEN");
  if (env) return env;
  const r = await fetch(`${Deno.env.get("SUPABASE_URL")}/rest/v1/rpc/kiwify_token`, {
    method: "POST",
    headers: { ...chaveServidor(), "Content-Type": "application/json" },
    body: "{}",
  });
  if (!r.ok) return null;
  const t = await r.json();
  return typeof t === "string" && t ? t : null;
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return resposta({ ok: true, servico: "minha-celula-kiwify" });

  const token = await lerToken();
  if (!token) return resposta({ erro: "token da Kiwify não configurado" }, 500);

  const bruto = new Uint8Array(await req.arrayBuffer());
  const recebida = (new URL(req.url).searchParams.get("signature") || "").toLowerCase();
  const esperada = await hmacSha1Hex(token, bruto);
  if (!iguais(recebida, esperada)) return resposta({ erro: "assinatura inválida" }, 401);

  let corpo: Record<string, any>;
  try { corpo = JSON.parse(new TextDecoder().decode(bruto)); }
  catch (_) { return resposta({ erro: "JSON inválido" }, 400); }

  const cliente = corpo.Customer || corpo.customer || {};
  const assinatura = corpo.Subscription || corpo.subscription || {};
  const acesso = assinatura.customer_access || {};

  const args = {
    p_evento: corpo.webhook_event_type || "",
    p_email: cliente.email || corpo.email || "",
    p_subscription_id: corpo.subscription_id || assinatura.id || null,
    p_status: assinatura.status || corpo.order_status || null,
    p_acesso_ate: acesso.access_until || assinatura.next_payment || null,
    p_payload: corpo,
  };

  const r = await fetch(`${Deno.env.get("SUPABASE_URL")}/rest/v1/rpc/kiwify_aplicar`, {
    method: "POST",
    headers: { ...chaveServidor(), "Content-Type": "application/json" },
    body: JSON.stringify(args),
  });
  const texto = await r.text();
  return new Response(texto, { status: r.ok ? 200 : 500, headers: { "Content-Type": "application/json" } });
});
