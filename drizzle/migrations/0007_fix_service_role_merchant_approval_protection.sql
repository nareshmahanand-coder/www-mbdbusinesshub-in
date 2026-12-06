CREATE OR REPLACE FUNCTION public.protect_paid_entitlement_fields()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_trusted boolean := COALESCE(auth.role() = 'service_role', false)
    OR (auth.uid() IS NOT NULL AND public.has_role(auth.uid(), 'admin'::app_role));
BEGIN
  IF v_trusted THEN RETURN NEW; END IF;
  IF TG_TABLE_NAME = 'coordinators' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.status := 'pending'; NEW.subscription_status := 'inactive'; NEW.subscription_plan := NULL;
      NEW.subscription_started_at := NULL; NEW.subscription_expires_at := NULL; NEW.wallet_balance := 0; NEW.admin_notes := '';
    ELSE
      NEW.status := OLD.status; NEW.subscription_status := OLD.subscription_status; NEW.subscription_plan := OLD.subscription_plan;
      NEW.subscription_started_at := OLD.subscription_started_at; NEW.subscription_expires_at := OLD.subscription_expires_at;
      NEW.wallet_balance := OLD.wallet_balance; NEW.admin_notes := OLD.admin_notes; NEW.coordinator_code := OLD.coordinator_code;
    END IF;
  ELSIF TG_TABLE_NAME = 'big_merchants' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.status := 'pending'; NEW.subscription_status := 'inactive'; NEW.subscription_plan := NULL;
      NEW.subscription_started_at := NULL; NEW.subscription_expires_at := NULL; NEW.admin_notes := '';
    ELSE
      NEW.status := OLD.status; NEW.subscription_status := OLD.subscription_status; NEW.subscription_plan := OLD.subscription_plan;
      NEW.subscription_started_at := OLD.subscription_started_at; NEW.subscription_expires_at := OLD.subscription_expires_at;
      NEW.admin_notes := OLD.admin_notes; NEW.big_merchant_id := OLD.big_merchant_id;
      IF OLD.coordinator_id IS NOT NULL THEN NEW.coordinator_id := OLD.coordinator_id; END IF;
    END IF;
  ELSIF TG_TABLE_NAME = 'merchant_profiles' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.is_verified := false; NEW.is_premium := false; NEW.premium_plan := NULL; NEW.premium_start_date := NULL;
      NEW.plan_ends_at := NULL; NEW.is_big_merchant := false; NEW.big_merchant_id := NULL;
    ELSE
      NEW.is_verified := OLD.is_verified; NEW.is_premium := OLD.is_premium; NEW.premium_plan := OLD.premium_plan;
      NEW.premium_start_date := OLD.premium_start_date; NEW.plan_ends_at := OLD.plan_ends_at;
      NEW.is_big_merchant := OLD.is_big_merchant; NEW.big_merchant_id := OLD.big_merchant_id;
    END IF;
  ELSIF TG_TABLE_NAME = 'matrimony_profiles' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.is_published := false; NEW.subscription_plan := NULL; NEW.subscription_start := NULL; NEW.subscription_end := NULL;
    ELSE
      NEW.is_published := OLD.is_published; NEW.subscription_plan := OLD.subscription_plan;
      NEW.subscription_start := OLD.subscription_start; NEW.subscription_end := OLD.subscription_end;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;