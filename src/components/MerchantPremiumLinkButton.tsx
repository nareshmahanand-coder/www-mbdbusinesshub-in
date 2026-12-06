import { useEffect, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { startMerchantPortalPaymentLink } from "@/lib/razorpayPayments";
import { verifyUserSubscription } from "@/lib/subscriptionGuard";

interface Props {
  plan: "monthly" | "yearly";
  buttonText: string;
  buttonClassName?: string;
}

export const MerchantPremiumLinkButton = ({ plan, buttonText, buttonClassName }: Props) => {
  const [checking, setChecking] = useState(true);
  const [isActive, setIsActive] = useState(false);
  const [paying, setPaying] = useState(false);

  useEffect(() => {
    (async () => {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) {
        setChecking(false);
        return;
      }
      const { data, error } = await supabase
        .from("merchant_profiles")
        .select("id")
        .eq("user_id", auth.user.id)
        .maybeSingle();
      if (error) toast.error(error.message || "Could not check your shop profile");
      if (data) {
        const status = await verifyUserSubscription(auth.user.id, auth.user.email, "merchant_premium");
        setIsActive(status.paid);
      }
      setChecking(false);
    })();
  }, []);

  const handlePurchase = async () => {
    setPaying(true);
    try {
      const { data: auth } = await supabase.auth.getUser();
      if (!auth.user) throw new Error("Please log in before upgrading.");
      const { data: shop, error } = await supabase.from("merchant_profiles").select("id").eq("user_id", auth.user.id).maybeSingle();
      if (error) throw new Error(error.message);
      if (!shop) throw new Error("Register your shop before purchasing Premium Merchant.");
      await startMerchantPortalPaymentLink({
        plan,
        onSuccess: () => {
          setIsActive(true);
          setPaying(false);
          toast.success("Payment confirmed. Premium Merchant is active.");
        },
        onFailure: () => {
          setPaying(false);
          toast.error("Payment was not confirmed; your plan remains unchanged.");
        },
      });
    } catch (error) {
      toast.error(error instanceof Error ? error.message : "Could not start payment");
      setPaying(false);
    }
  };

  if (checking) return null;

  if (isActive) {
    return (
      <div className="rounded-md border border-primary/30 bg-primary/5 px-4 py-6 text-center">
        <p className="text-base font-bold text-primary">Premium Merchant is active</p>
      </div>
    );
  }

  return (
    <Button onClick={() => void handlePurchase()} disabled={paying} className={buttonClassName}>
      {paying ? "Processing payment…" : buttonText}
    </Button>
  );
};

export default MerchantPremiumLinkButton;
