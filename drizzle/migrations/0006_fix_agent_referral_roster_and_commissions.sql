CREATE OR REPLACE FUNCTION public.agent_referral_roster()
RETURNS TABLE(
  referral_id uuid,
  user_display_name text,
  shop_name text,
  source text,
  referred_at timestamptz,
  account_created_at timestamptz,
  payment_status text,
  payment_module text,
  payment_plan text,
  payment_amount numeric
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_agent_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RETURN;
  END IF;

  SELECT a.id INTO v_agent_id
  FROM public.agents a
  WHERE a.user_id = auth.uid() AND a.status = 'approved'
  LIMIT 1;

  IF v_agent_id IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY
  SELECT
    r.id,
    COALESCE(NULLIF(p.display_name, ''), NULLIF(m.owner_name, ''), 'Referred user')::text,
    COALESCE(NULLIF(r.shop_name, ''), NULLIF(m.shop_name, ''), '')::text,
    r.source,
    r.created_at,
    p.created_at,
    CASE WHEN paid.payment_order_id IS NULL THEN 'Registered' ELSE 'Paid' END::text,
    paid.module,
    paid.plan,
    paid.amount
  FROM public.agent_referrals r
  LEFT JOIN public.profiles p ON p.id = r.merchant_user_id
  LEFT JOIN public.merchant_profiles m ON m.user_id = r.merchant_user_id
  LEFT JOIN LATERAL (
    SELECT o.id AS payment_order_id, o.module, o.plan, o.amount
    FROM public.payment_orders o
    WHERE o.user_id = r.merchant_user_id
      AND o.status = 'paid'
      AND o.module IN ('bharat_gaurav', 'merchant_premium', 'marriage_bureau', 'coordinator', 'big_merchant')
    ORDER BY o.unlocked_at DESC NULLS LAST, o.created_at DESC
    LIMIT 1
  ) paid ON true
  WHERE r.agent_id = v_agent_id
  ORDER BY r.created_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.agent_referral_roster() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.agent_referral_roster() TO authenticated;

CREATE OR REPLACE FUNCTION public.fulfill_razorpay_payment(
  p_payment_order_id uuid,
  p_payment_id text,
  p_provider_event_id text,
  p_amount_paise bigint,
  p_currency text,
  p_signature text DEFAULT NULL,
  p_source text DEFAULT 'razorpay'
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_order public.payment_orders%ROWTYPE;
  v_expected bigint;
  v_days integer;
  v_start timestamptz := now();
  v_end timestamptz;
  v_base_end timestamptz;
  v_inserted integer;
  v_agent public.agents%ROWTYPE;
  v_coordinator public.coordinators%ROWTYPE;
  v_big public.big_merchants%ROWTYPE;
  v_sub_id text;
  v_event_status text := 'captured';
BEGIN
  IF p_payment_order_id IS NULL OR coalesce(p_payment_id, '') !~ '^pay_[A-Za-z0-9]+' THEN
    RAISE EXCEPTION 'Invalid payment reference';
  END IF;
  SELECT * INTO v_order FROM public.payment_orders WHERE id = p_payment_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payment order not found'; END IF;
  IF coalesce(upper(p_currency), '') <> 'INR' THEN RAISE EXCEPTION 'Payment currency mismatch'; END IF;
  v_expected := CASE v_order.module
    WHEN 'bharat_gaurav' THEN CASE v_order.plan WHEN 'monthly' THEN 1000 WHEN 'yearly' THEN 10000 ELSE NULL END
    WHEN 'merchant_premium' THEN CASE v_order.plan WHEN 'monthly' THEN 9900 WHEN 'yearly' THEN 99900 ELSE NULL END
    WHEN 'marriage_bureau' THEN CASE v_order.plan WHEN 'monthly' THEN 9900 WHEN 'yearly' THEN 99900 ELSE NULL END
    WHEN 'coordinator' THEN CASE v_order.plan WHEN 'monthly' THEN 10000 WHEN 'yearly' THEN 100000 ELSE NULL END
    WHEN 'big_merchant' THEN CASE v_order.plan WHEN 'monthly' THEN 160000 WHEN 'yearly' THEN 1600000 ELSE NULL END
    ELSE NULL END;
  IF v_expected IS NULL OR p_amount_paise <> v_expected OR round(v_order.amount * 100)::bigint <> v_expected THEN
    RAISE EXCEPTION 'Payment amount does not match this plan';
  END IF;
  IF EXISTS (SELECT 1 FROM public.payment_orders WHERE razorpay_payment_id = p_payment_id AND id <> v_order.id)
     OR EXISTS (SELECT 1 FROM public.payment_attempt_events WHERE provider_payment_id = p_payment_id) THEN
    RETURN jsonb_build_object('ok', true, 'duplicate', true, 'user_id', v_order.user_id);
  END IF;
  IF v_order.module = 'merchant_premium' AND NOT EXISTS (SELECT 1 FROM public.merchant_profiles WHERE user_id = v_order.user_id) THEN RAISE EXCEPTION 'Merchant account not found'; END IF;
  IF v_order.module = 'marriage_bureau' AND NOT EXISTS (SELECT 1 FROM public.matrimony_profiles WHERE user_id = v_order.user_id) THEN RAISE EXCEPTION 'Marriage profile not found'; END IF;
  IF v_order.module = 'coordinator' AND NOT EXISTS (SELECT 1 FROM public.coordinators WHERE user_id = v_order.user_id) THEN RAISE EXCEPTION 'Coordinator account not found'; END IF;
  IF v_order.module = 'big_merchant' AND NOT EXISTS (SELECT 1 FROM public.big_merchants WHERE user_id = v_order.user_id) THEN RAISE EXCEPTION 'Golden Merchant account not found'; END IF;
  INSERT INTO public.payment_attempt_events(user_id,payment_order_id,provider_event_id,provider_payment_id,event_type,status,safe_message)
  VALUES(v_order.user_id,v_order.id,p_provider_event_id,p_payment_id,'payment.captured',v_event_status,NULL)
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_inserted = ROW_COUNT;
  IF v_inserted = 0 THEN RETURN jsonb_build_object('ok', true, 'duplicate', true, 'user_id', v_order.user_id); END IF;
  v_days := CASE v_order.plan WHEN 'yearly' THEN 365 ELSE 30 END;
  UPDATE public.payment_orders SET status='paid',razorpay_payment_id=p_payment_id,razorpay_signature=p_signature,
    unlocked_at=now(),error_message=NULL,metadata=coalesce(metadata,'{}'::jsonb) || jsonb_build_object('verified_source',left(coalesce(p_source,'razorpay'),40))
    WHERE id=v_order.id;
  IF v_order.module = 'bharat_gaurav' THEN
    SELECT max(expires_at) INTO v_base_end FROM public.bharat_gaurav_memberships WHERE user_id=v_order.user_id AND status='active';
    v_start := greatest(now(),coalesce(v_base_end,now())); v_end := v_start + make_interval(days=>v_days);
    INSERT INTO public.bharat_gaurav_memberships(user_id,plan,amount,currency,status,payment_order_id,razorpay_payment_id,razorpay_order_id,started_at,expires_at)
      VALUES(v_order.user_id,v_order.plan,v_order.amount,'INR','active',v_order.id,p_payment_id,v_order.razorpay_order_id,v_start,v_end);
    INSERT INTO public.user_profiles(user_id,membership_status,membership_type,plan_type,current_period_end,razorpay_payment_id,razorpay_subscription_id)
      VALUES(v_order.user_id,'active','bharat_gaurav',v_order.plan,v_end,p_payment_id,NULL)
      ON CONFLICT(user_id) DO UPDATE SET membership_status='active',membership_type='bharat_gaurav',plan_type=EXCLUDED.plan_type,
        current_period_end=EXCLUDED.current_period_end,razorpay_payment_id=EXCLUDED.razorpay_payment_id,updated_at=now();
  ELSIF v_order.module = 'merchant_premium' THEN
    SELECT greatest(now(),coalesce(plan_ends_at::timestamptz,now())) INTO v_start FROM public.merchant_profiles WHERE user_id=v_order.user_id FOR UPDATE;
    v_end := v_start + make_interval(days=>v_days);
    UPDATE public.merchant_profiles SET is_premium=true,premium_plan=v_order.plan,premium_start_date=now(),plan_ends_at=v_end::date,access_status='active'
      WHERE user_id=v_order.user_id;
  ELSIF v_order.module = 'marriage_bureau' THEN
    SELECT greatest(now(),coalesce(subscription_end::timestamp with time zone,now())) INTO v_start FROM public.matrimony_profiles WHERE user_id=v_order.user_id FOR UPDATE;
    v_end := v_start + make_interval(days=>v_days);
    UPDATE public.matrimony_profiles SET is_published=true,subscription_plan=v_order.plan,subscription_start=v_start::date,subscription_end=v_end::date
      WHERE user_id=v_order.user_id;
  ELSIF v_order.module = 'coordinator' THEN
    SELECT greatest(now(),coalesce(subscription_expires_at,now())) INTO v_start FROM public.coordinators WHERE user_id=v_order.user_id FOR UPDATE;
    v_end := v_start + make_interval(days=>v_days);
    UPDATE public.coordinators SET subscription_status='active',subscription_plan=v_order.plan,subscription_started_at=v_start,subscription_expires_at=v_end,updated_at=now()
      WHERE user_id=v_order.user_id;
  ELSIF v_order.module = 'big_merchant' THEN
    SELECT * INTO v_big FROM public.big_merchants WHERE user_id=v_order.user_id FOR UPDATE;
    v_start := greatest(now(),coalesce(v_big.subscription_expires_at,now())); v_end := v_start + make_interval(days=>v_days);
    UPDATE public.big_merchants SET subscription_status='active',subscription_plan=v_order.plan,subscription_started_at=v_start,subscription_expires_at=v_end,updated_at=now()
      WHERE id=v_big.id;
    UPDATE public.merchant_profiles SET is_big_merchant=true,big_merchant_id=v_big.big_merchant_id,is_premium=true,premium_plan=v_order.plan,premium_start_date=v_start,plan_ends_at=v_end::date,access_status='active'
      WHERE user_id=v_order.user_id;
  END IF;
  SELECT a.* INTO v_agent
  FROM public.agents a
  JOIN public.agent_referrals r ON r.agent_id=a.id
  WHERE r.merchant_user_id=v_order.user_id AND a.status='approved'
  ORDER BY r.created_at ASC LIMIT 1;
  IF FOUND THEN
    INSERT INTO public.agent_commissions(agent_id,merchant_user_id,payment_order_id,razorpay_payment_id,plan,amount,note)
      VALUES(v_agent.id,v_order.user_id,v_order.id,p_payment_id,v_order.plan,round(v_order.amount*0.10,2),'10% subscription commission') ON CONFLICT DO NOTHING;
    IF v_order.module <> 'big_merchant' AND v_agent.coordinator_id IS NOT NULL THEN
      SELECT * INTO v_coordinator FROM public.coordinators WHERE id=v_agent.coordinator_id FOR UPDATE;
      IF FOUND AND v_coordinator.status='approved' AND v_coordinator.subscription_status='active' AND (v_coordinator.subscription_expires_at IS NULL OR v_coordinator.subscription_expires_at>now()) THEN
        INSERT INTO public.coordinator_commissions(coordinator_id,agent_id,merchant_user_id,payment_order_id,razorpay_payment_id,plan,amount,note)
          VALUES(v_coordinator.id,v_agent.id,v_order.user_id,v_order.id,p_payment_id,v_order.plan,round(v_order.amount*0.02,2),'2% subscription commission') ON CONFLICT DO NOTHING;
      END IF;
    END IF;
  END IF;
  IF v_order.module='big_merchant' THEN
    SELECT coordinator_id INTO v_sub_id FROM public.big_merchants WHERE user_id=v_order.user_id;
    IF v_sub_id IS NOT NULL THEN
      INSERT INTO public.coordinator_commissions(coordinator_id,merchant_user_id,payment_order_id,razorpay_payment_id,plan,amount,note)
        VALUES(v_sub_id::uuid,v_order.user_id,v_order.id,p_payment_id,v_order.plan,600,'Golden Merchant coordinator commission') ON CONFLICT DO NOTHING;
    END IF;
  END IF;
  SELECT razorpay_subscription_id INTO v_sub_id FROM public.razorpay_subscription_mappings WHERE payment_order_id=v_order.id ORDER BY created_at DESC LIMIT 1;
  IF v_sub_id IS NOT NULL THEN
    UPDATE public.razorpay_subscription_mappings SET status='active',last_payment_id=p_payment_id,updated_at=now() WHERE razorpay_subscription_id=v_sub_id;
    IF v_order.module='bharat_gaurav' THEN
      UPDATE public.user_profiles SET razorpay_subscription_id=v_sub_id WHERE user_id=v_order.user_id;
    END IF;
  END IF;
  RETURN jsonb_build_object('ok',true,'duplicate',false,'user_id',v_order.user_id,'module',v_order.module,'plan',v_order.plan,'expires_at',v_end);
END;
$$;
REVOKE ALL ON FUNCTION public.fulfill_razorpay_payment(uuid,text,text,bigint,text,text,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.fulfill_razorpay_payment(uuid,text,text,bigint,text,text,text) TO service_role;