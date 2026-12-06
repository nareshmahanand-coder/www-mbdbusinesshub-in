import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.99.2";
import { getPaymentProduct } from "../_shared/paymentCatalog.ts";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
};

serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });

  try {
    const authHeader = req.headers.get("Authorization") ?? "";
    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const anonKey = Deno.env.get("SUPABASE_ANON_KEY")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const keyId = Deno.env.get("RAZORPAY_KEY_ID");
    const keySecret = Deno.env.get("RAZORPAY_KEY_SECRET");

    if (!keyId || !keySecret) throw new Error("Razorpay credentials are not configured");

    const userClient = createClient(supabaseUrl, anonKey, { global: { headers: { Authorization: authHeader } } });
    const { data: userData, error: userError } = await userClient.auth.getUser();
    if (userError || !userData.user) {
      return new Response(JSON.stringify({ error: "Login required" }), { status: 401, headers: { ...corsHeaders, "Content-Type": "application/json" } });
    }

    const body = await req.json().catch(() => ({}));
    const module = String(body.module || "");
    const plan = String(body.plan || "");
    const product = getPaymentProduct(module, plan);

    if (!product) {
      return new Response(JSON.stringify({ error: "Invalid payment module or plan" }), { status: 400, headers: { ...corsHeaders, "Content-Type": "application/json" } });
    }

    const admin = createClient(supabaseUrl, serviceKey, { auth: { persistSession: false } });
    const profileTable: Record<string, string> = {
      merchant_premium: "merchant_profiles",
      marriage_bureau: "matrimony_profiles",
      coordinator: "coordinators",
      big_merchant: "big_merchants",
    };
    const requiredTable = profileTable[module];
    if (requiredTable) {
      const { data: ownedProfile, error: profileError } = await admin.from(requiredTable).select("id").eq("user_id", userData.user.id).maybeSingle();
      if (profileError) throw profileError;
      if (!ownedProfile) {
        return new Response(JSON.stringify({ error: "Complete this account's registration before purchasing its subscription." }), { status: 409, headers: { ...corsHeaders, "Content-Type": "application/json" } });
      }
    }

    const receipt = `mbd_${module}_${plan}_${Date.now()}`.slice(0, 40);
    const orderResp = await fetch("https://api.razorpay.com/v1/orders", {
      method: "POST",
      headers: {
        Authorization: `Basic ${btoa(`${keyId}:${keySecret}`)}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        amount: product.amount * 100,
        currency: "INR",
        receipt,
        notes: {
          user_id: userData.user.id,
          module,
          plan,
          label: product.label,
        },
      }),
    });

    const order = await orderResp.json();
    if (!orderResp.ok) {
      console.error("Razorpay order error", order);
      return new Response(JSON.stringify({ error: "Could not start payment. Please retry." }), { status: 502, headers: { ...corsHeaders, "Content-Type": "application/json" } });
    }

    const { data: orderData, error: insertError } = await admin.from("payment_orders").insert({
      user_id: userData.user.id,
      module,
      plan,
      amount: product.amount,
      currency: "INR",
      status: "created",
      razorpay_order_id: order.id,
      receipt,
      metadata: { days: product.days, label: product.label, plan_name: `${module}_${plan}` },
    }).select("id").single();

    if (insertError) throw insertError;

    return new Response(JSON.stringify({
      keyId,
      paymentOrderId: orderData.id,
      orderId: order.id,
      amount: order.amount,
      currency: order.currency,
      name: "Mera Bharat Dukaan",
      description: product.label,
      prefill: {
        name: userData.user.user_metadata?.full_name || userData.user.user_metadata?.name || "",
        email: userData.user.email || "",
      },
    }), { headers: { ...corsHeaders, "Content-Type": "application/json" } });
  } catch (e) {
    console.error("create-razorpay-order error", e);
    return new Response(JSON.stringify({ error: e instanceof Error ? e.message : "Unknown error" }), { status: 500, headers: { ...corsHeaders, "Content-Type": "application/json" } });
  }
});
