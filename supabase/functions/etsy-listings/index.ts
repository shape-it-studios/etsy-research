// Supabase Edge Function: fetch live titles and photos for up to 25 Etsy listings.
// Nothing is stored, which keeps us within Etsy's limits on caching listing content.
// Secrets needed (Edge Functions > Secrets): ETSY_KEYSTRING, ETSY_SHARED_SECRET
// Callers must be signed in (Supabase checks the JWT before this code runs).

const KEY = Deno.env.get("ETSY_KEYSTRING") ?? "";
const SECRET = Deno.env.get("ETSY_SHARED_SECRET");
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const { ids } = await req.json();
    const list = (Array.isArray(ids) ? ids : []).map(Number).filter(Number.isFinite).slice(0, 25);
    if (!list.length) return json({ listings: [] });
    const r = await fetch(
      `https://openapi.etsy.com/v3/application/listings/batch?listing_ids=${list.join(",")}&includes=Images`,
      { headers: { "x-api-key": SECRET ? `${KEY}:${SECRET}` : KEY } },
    );
    if (!r.ok) return json({ error: `Etsy returned ${r.status}` }, 502);
    const data = await r.json();
    const listings = (data.results ?? []).map((l: any) => ({
      listing_id: l.listing_id,
      title: l.title,
      state: l.state,
      image: l.images?.[0]?.url_570xN ?? l.images?.[0]?.url_170x135 ?? null,
    }));
    return json({ listings });
  } catch (e) {
    return json({ error: String(e) }, 400);
  }
});
