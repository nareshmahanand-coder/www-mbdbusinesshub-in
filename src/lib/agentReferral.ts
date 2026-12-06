import { supabase } from "@/integrations/supabase/client";

export const AGENT_REF_KEY = "mbd-agent-ref";

/** Capture ?ref=AGENT_CODE from the URL and remember it for later merchant signup. */
export const captureAgentReferralFromUrl = () => {
  if (typeof window === "undefined") return;
  const params = new URLSearchParams(window.location.search);
  const code = params.get("ref") || params.get("agent");
  if (code && code.trim()) {
    localStorage.setItem(AGENT_REF_KEY, code.trim().toUpperCase());
  }
};

export const getStoredAgentReferral = () =>
  (typeof window === "undefined" ? null : localStorage.getItem(AGENT_REF_KEY));

export const clearStoredAgentReferral = () => localStorage.removeItem(AGENT_REF_KEY);

/** Look up an approved agent by their public Agent ID code. */
export const lookupAgentByCode = async (code: string) => {
  const clean = (code || "").trim().toUpperCase();
  if (!clean) return null;
  const { data } = await supabase.rpc("lookup_agent_by_code", { p_code: clean });
  const match = Array.isArray(data) ? data[0] : data;
  return match?.id ? match : null;
};

type AgentReferralResult =
  | { ok: true; agent?: { id: string; agent_code: string; name: string; status: string }; skipped?: true }
  | { ok: false; reason: "invalid" | "already_bound" | "lookup" | "insert" };

const recordAgentReferral = async (params: {
  userId: string;
  code: string;
  source: string;
  merchantProfileId?: string | null;
  shopName?: string | null;
}): Promise<AgentReferralResult> => {
  const match = await lookupAgentByCode(params.code);
  if (!match) return { ok: false, reason: "invalid" };

  const { data: existing, error: existingError } = await supabase
    .from("agent_referrals")
    .select("id,agent_id")
    .eq("merchant_user_id", params.userId)
    .maybeSingle();
  if (existingError) return { ok: false, reason: "lookup" };
  if (existing) {
    if (existing.agent_id !== match.id) return { ok: false, reason: "already_bound" };
    clearStoredAgentReferral();
    return { ok: true, agent: match };
  }

  const { error } = await supabase.from("agent_referrals").insert({
    agent_id: match.id,
    merchant_user_id: params.userId,
    merchant_profile_id: params.merchantProfileId ?? null,
    shop_name: params.shopName ?? null,
    source: params.source,
  });
  if (error) return { ok: false, reason: "insert" };
  clearStoredAgentReferral();
  return { ok: true, agent: match };
};

/**
 * Link a freshly logged-in / registered user to the agent whose Agent ID they
 * entered on the login screen. No-ops when the code is invalid or a link exists.
 */
export const linkUserToAgentCode = async (userId: string, code: string) => {
  return recordAgentReferral({ userId, code, source: "login_agent_id" });
};

/**
 * Attach the stored referral code to a freshly registered merchant.
 * Safe to call always — it silently no-ops when there is no referral.
 */
export const attachAgentReferral = async (params: {
  merchantUserId: string;
  merchantProfileId?: string | null;
  shopName?: string | null;
}) => {
  const code = getStoredAgentReferral();
  if (!code) return { ok: true as const, skipped: true as const };
  return recordAgentReferral({
    userId: params.merchantUserId,
    code,
    source: "merchant_signup_referral",
    merchantProfileId: params.merchantProfileId,
    shopName: params.shopName,
  });
};