-- =====================================================================
-- MASAR | مسار — Migration 010: SaaS Subscription Lifecycle RPCs & Storage
-- =====================================================================
BEGIN;

-- 1) إنشاء حاوية إثباتات الدفع (Storage Bucket)
INSERT INTO storage.buckets (id, name, public)
VALUES ('masar-payment-proofs', 'masar-payment-proofs', FALSE)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS mpp_storage_insert ON storage.objects;
CREATE POLICY mpp_storage_insert ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (bucket_id = 'masar-payment-proofs');

DROP POLICY IF EXISTS mpp_storage_select ON storage.objects;
CREATE POLICY mpp_storage_select ON storage.objects
    FOR SELECT TO authenticated
    USING (bucket_id = 'masar-payment-proofs');

-- 2) سياسات RLS إضافية لجداول المنصة (إثباتات الدفع، التذاكر، الإشعارات، الأحداث)
DROP POLICY IF EXISTS ppproof_select ON public.platform_payment_proofs;
CREATE POLICY ppproof_select ON public.platform_payment_proofs
    FOR SELECT TO authenticated
    USING (
        public.masar_is_platform_admin()
        OR EXISTS (
            SELECT 1 FROM public.platform_payments p
            WHERE p.id = payment_id AND public.masar_is_org_member(p.organization_id)
        )
    );

DROP POLICY IF EXISTS ppproof_insert ON public.platform_payment_proofs;
CREATE POLICY ppproof_insert ON public.platform_payment_proofs
    FOR INSERT TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.platform_payments p
            WHERE p.id = payment_id AND public.masar_has_permission(p.organization_id, 'billing.manage')
        )
    );

DROP POLICY IF EXISTS psup_select ON public.platform_support_tickets;
CREATE POLICY psup_select ON public.platform_support_tickets
    FOR SELECT TO authenticated
    USING (public.masar_is_org_member(organization_id) OR public.masar_is_platform_admin());

DROP POLICY IF EXISTS psup_insert ON public.platform_support_tickets;
CREATE POLICY psup_insert ON public.platform_support_tickets
    FOR INSERT TO authenticated
    WITH CHECK (public.masar_is_org_member(organization_id) AND user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS pnotif_select ON public.platform_notifications;
CREATE POLICY pnotif_select ON public.platform_notifications
    FOR SELECT TO authenticated
    USING (
        organization_id IS NULL
        OR public.masar_is_org_member(organization_id)
        OR public.masar_is_platform_admin()
    );

DROP POLICY IF EXISTS psubev_select ON public.platform_subscription_events;
CREATE POLICY psubev_select ON public.platform_subscription_events
    FOR SELECT TO authenticated
    USING (public.masar_is_org_member(organization_id) OR public.masar_is_platform_admin());

GRANT SELECT ON TABLE public.platform_notifications, public.platform_subscription_events TO authenticated;

-- 3) جلب حالة اشتراك المؤسسة كاملة مع التحقق التلقائي من انتهاء الصلاحية / فترة السماح
CREATE OR REPLACE FUNCTION public.subscription_get_my_status(p_org_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_sub public.platform_subscriptions%ROWTYPE;
    v_plan public.platform_plans%ROWTYPE;
    v_users INTEGER;
    v_branches INTEGER;
    v_warehouses INTEGER;
    v_days_left INTEGER;
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'ORG_ACCESS_DENIED';
    END IF;

    SELECT * INTO v_sub FROM public.platform_subscriptions WHERE organization_id = p_org_id FOR UPDATE;
    IF NOT FOUND THEN
        -- إنشاء اشتراك تجريبي افتراضي إذا لم يكن موجودًا
        INSERT INTO public.platform_subscriptions (organization_id, plan_id, billing_cycle, status, starts_at, ends_at)
        VALUES (p_org_id, 'free_trial', 'monthly', 'trialing', now(), now() + interval '14 days')
        RETURNING * INTO v_sub;
    END IF;

    -- التحقق التلقائي من دورة الحياة (trialing/active -> grace_period -> expired)
    IF v_sub.status IN ('trialing', 'active') AND v_sub.ends_at IS NOT NULL AND v_sub.ends_at < now() THEN
        IF v_sub.status = 'active' THEN
            UPDATE public.platform_subscriptions
            SET status = 'grace_period',
                grace_until = v_sub.ends_at + interval '7 days',
                updated_at = now()
            WHERE id = v_sub.id
            RETURNING * INTO v_sub;

            INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_status, new_status, note)
            VALUES (v_sub.id, p_org_id, 'entered_grace_period', 'active', 'grace_period', 'انتهت مدة الاشتراك ودخل في فترة السماح (7 أيام)');
        ELSE
            UPDATE public.platform_subscriptions
            SET status = 'expired',
                updated_at = now()
            WHERE id = v_sub.id
            RETURNING * INTO v_sub;

            INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_status, new_status, note)
            VALUES (v_sub.id, p_org_id, 'trial_expired', 'trialing', 'expired', 'انتهت الفترة التجريبية');
        END IF;
    ELSIF v_sub.status = 'grace_period' AND v_sub.grace_until IS NOT NULL AND v_sub.grace_until < now() THEN
        UPDATE public.platform_subscriptions
        SET status = 'expired',
            updated_at = now()
        WHERE id = v_sub.id
        RETURNING * INTO v_sub;

        INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_status, new_status, note)
        VALUES (v_sub.id, p_org_id, 'grace_expired', 'grace_period', 'expired', 'انتهت فترة السماح');
    END IF;

    SELECT * INTO v_plan FROM public.platform_plans WHERE id = v_sub.plan_id;

    SELECT COUNT(*) INTO v_users FROM public.organization_members WHERE organization_id = p_org_id AND status = 'active';
    SELECT COUNT(*) INTO v_branches FROM public.branches WHERE organization_id = p_org_id AND active = TRUE;
    SELECT COUNT(*) INTO v_warehouses FROM public.warehouses WHERE organization_id = p_org_id AND active = TRUE;

    v_days_left := CASE
        WHEN v_sub.status = 'grace_period' AND v_sub.grace_until IS NOT NULL THEN GREATEST(0, CEIL(EXTRACT(EPOCH FROM (v_sub.grace_until - now())) / 86400)::INTEGER)
        WHEN v_sub.ends_at IS NOT NULL THEN GREATEST(0, CEIL(EXTRACT(EPOCH FROM (v_sub.ends_at - now())) / 86400)::INTEGER)
        ELSE NULL
    END;

    RETURN jsonb_build_object(
        'subscription', to_jsonb(v_sub) || jsonb_build_object('days_left', v_days_left),
        'plan', to_jsonb(v_plan),
        'features', COALESCE((SELECT jsonb_agg(f) FROM public.platform_plan_features f WHERE f.plan_id = v_sub.plan_id), '[]'::JSONB),
        'usage', jsonb_build_object(
            'users_count', v_users,
            'branches_count', v_branches,
            'warehouses_count', v_warehouses
        ),
        'plans', COALESCE((SELECT jsonb_agg(p ORDER BY p.sort_order) FROM public.platform_plans p WHERE p.active = TRUE), '[]'::JSONB),
        'invoices', COALESCE((SELECT jsonb_agg(i ORDER BY i.issued_at DESC) FROM (SELECT * FROM public.platform_invoices WHERE organization_id = p_org_id ORDER BY issued_at DESC LIMIT 20) i), '[]'::JSONB),
        'payments', COALESCE((SELECT jsonb_agg(py ORDER BY py.created_at DESC) FROM (SELECT * FROM public.platform_payments WHERE organization_id = p_org_id ORDER BY created_at DESC LIMIT 20) py), '[]'::JSONB),
        'events', COALESCE((SELECT jsonb_agg(ev ORDER BY ev.created_at DESC) FROM (SELECT * FROM public.platform_subscription_events WHERE organization_id = p_org_id ORDER BY created_at DESC LIMIT 20) ev), '[]'::JSONB),
        'notifications', COALESCE((SELECT jsonb_agg(n ORDER BY n.created_at DESC) FROM (SELECT * FROM public.platform_notifications WHERE organization_id = p_org_id OR organization_id IS NULL ORDER BY created_at DESC LIMIT 15) n), '[]'::JSONB)
    );
END;
$$;

-- 4) طلب ترقية أو تجديد باقة (إنشاء فاتورة اشتراك محسوبة على الخادم)
CREATE OR REPLACE FUNCTION public.subscription_request_upgrade(
    p_org_id        UUID,
    p_plan_id       TEXT,
    p_billing_cycle TEXT DEFAULT 'monthly',
    p_coupon_code   TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_plan public.platform_plans%ROWTYPE;
    v_sub public.platform_subscriptions%ROWTYPE;
    v_coupon public.platform_coupons%ROWTYPE;
    v_subtotal NUMERIC(18,2);
    v_discount NUMERIC(18,2) := 0;
    v_total NUMERIC(18,2);
    v_inv_no TEXT;
    v_inv public.platform_invoices%ROWTYPE;
    v_code TEXT := UPPER(TRIM(COALESCE(p_coupon_code, '')));
BEGIN
    IF NOT public.masar_has_permission(p_org_id, 'billing.manage') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF p_billing_cycle NOT IN ('monthly','yearly') THEN
        RAISE EXCEPTION 'INVALID_BILLING_CYCLE';
    END IF;

    SELECT * INTO v_plan FROM public.platform_plans WHERE id = p_plan_id AND active = TRUE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PLAN_NOT_FOUND'; END IF;

    v_subtotal := CASE WHEN p_billing_cycle = 'yearly' THEN v_plan.yearly_price ELSE v_plan.monthly_price END;
    IF v_subtotal <= 0 THEN
        RAISE EXCEPTION 'PLAN_NOT_PURCHASABLE';
    END IF;

    IF v_code <> '' THEN
        SELECT * INTO v_coupon FROM public.platform_coupons WHERE code = v_code FOR UPDATE;
        IF NOT FOUND OR NOT v_coupon.active THEN
            RAISE EXCEPTION 'COUPON_INVALID';
        END IF;
        IF v_coupon.expires_at IS NOT NULL AND v_coupon.expires_at < now() THEN
            RAISE EXCEPTION 'COUPON_EXPIRED';
        END IF;
        IF v_coupon.max_uses IS NOT NULL AND v_coupon.used_count >= v_coupon.max_uses THEN
            RAISE EXCEPTION 'COUPON_LIMIT_REACHED';
        END IF;

        IF v_coupon.discount_type = 'percent' THEN
            v_discount := ROUND(v_subtotal * (v_coupon.discount_value / 100.0), 2);
        ELSE
            v_discount := LEAST(v_subtotal, v_coupon.discount_value);
        END IF;

        UPDATE public.platform_coupons SET used_count = used_count + 1 WHERE code = v_code;
    END IF;

    v_total := GREATEST(0, v_subtotal - v_discount);
    SELECT * INTO v_sub FROM public.platform_subscriptions WHERE organization_id = p_org_id;

    v_inv_no := 'SUB-' || to_char(now(), 'YYYYMMDD') || '-' || UPPER(substr(replace(gen_random_uuid()::TEXT, '-', ''), 1, 6));

    INSERT INTO public.platform_invoices (
        invoice_number, organization_id, subscription_id, plan_id, billing_cycle,
        subtotal, discount_amount, coupon_code, total_amount, currency, status
    ) VALUES (
        v_inv_no, p_org_id, v_sub.id, p_plan_id, p_billing_cycle,
        v_subtotal, v_discount, NULLIF(v_code, ''), v_total, v_plan.currency, 'unpaid'
    )
    RETURNING * INTO v_inv;

    IF v_sub.id IS NOT NULL THEN
        INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_plan_id, new_plan_id, actor_user_id, note)
        VALUES (v_sub.id, p_org_id, 'upgrade_requested', v_sub.plan_id, p_plan_id, auth.uid(), 'فاتورة رقم ' || v_inv_no);
    END IF;

    RETURN to_jsonb(v_inv);
END;
$$;

-- 5) تقديم إثبات دفع يدوي لفاتورة اشتراك
CREATE OR REPLACE FUNCTION public.subscription_submit_payment(
    p_invoice_id   UUID,
    p_method       TEXT,
    p_reference_no TEXT,
    p_amount       NUMERIC,
    p_storage_path TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_inv public.platform_invoices%ROWTYPE;
    v_pay public.platform_payments%ROWTYPE;
BEGIN
    SELECT * INTO v_inv FROM public.platform_invoices WHERE id = p_invoice_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVOICE_NOT_FOUND'; END IF;

    IF NOT public.masar_has_permission(v_inv.organization_id, 'billing.manage') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF v_inv.status IN ('paid','void') THEN
        RAISE EXCEPTION 'INVOICE_ALREADY_SETTLED';
    END IF;
    IF p_method NOT IN ('bank_transfer','remittance','deposit','card') THEN
        RAISE EXCEPTION 'INVALID_PAYMENT_METHOD';
    END IF;

    INSERT INTO public.platform_payments (
        invoice_id, organization_id, provider, method, reference_no, amount, currency, status
    ) VALUES (
        v_inv.id, v_inv.organization_id, 'manual', p_method, TRIM(COALESCE(p_reference_no, '')),
        GREATEST(0.01, COALESCE(p_amount, v_inv.total_amount)), v_inv.currency, 'pending'
    )
    RETURNING * INTO v_pay;

    IF TRIM(COALESCE(p_storage_path, '')) <> '' THEN
        INSERT INTO public.platform_payment_proofs (payment_id, storage_path, uploaded_by)
        VALUES (v_pay.id, TRIM(p_storage_path), auth.uid());
    END IF;

    UPDATE public.platform_invoices SET status = 'pending_review' WHERE id = v_inv.id;

    IF v_inv.subscription_id IS NOT NULL THEN
        INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, actor_user_id, note)
        VALUES (v_inv.subscription_id, v_inv.organization_id, 'payment_submitted', auth.uid(), 'مرجع الدفع: ' || COALESCE(p_reference_no, '—'));
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'payment', to_jsonb(v_pay));
END;
$$;

-- 6) التحقق من الحدود والميزات حسب الباقة
CREATE OR REPLACE FUNCTION public.subscription_check_limit(
    p_org_id    UUID,
    p_limit_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_sub public.platform_subscriptions%ROWTYPE;
    v_plan public.platform_plans%ROWTYPE;
    v_cur INTEGER := 0;
    v_max INTEGER := NULL;
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'ORG_ACCESS_DENIED';
    END IF;

    SELECT * INTO v_sub FROM public.platform_subscriptions WHERE organization_id = p_org_id;
    SELECT * INTO v_plan FROM public.platform_plans WHERE id = COALESCE(v_sub.plan_id, 'free_trial');

    IF p_limit_key = 'users' THEN
        SELECT COUNT(*) INTO v_cur FROM public.organization_members WHERE organization_id = p_org_id AND status = 'active';
        v_max := v_plan.max_users;
    ELSIF p_limit_key = 'branches' THEN
        SELECT COUNT(*) INTO v_cur FROM public.branches WHERE organization_id = p_org_id AND active = TRUE;
        v_max := v_plan.max_branches;
    ELSIF p_limit_key = 'warehouses' THEN
        SELECT COUNT(*) INTO v_cur FROM public.warehouses WHERE organization_id = p_org_id AND active = TRUE;
        v_max := v_plan.max_warehouses;
    END IF;

    RETURN jsonb_build_object(
        'allowed', (v_max IS NULL OR v_cur < v_max),
        'current', v_cur,
        'max', v_max,
        'status', COALESCE(v_sub.status, 'trialing')
    );
END;
$$;

-- 7) إرسال تذكرة دعم فني من المؤسسة
CREATE OR REPLACE FUNCTION public.subscription_submit_ticket(
    p_org_id   UUID,
    p_subject  TEXT,
    p_message  TEXT,
    p_priority TEXT DEFAULT 'normal'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_ticket public.platform_support_tickets%ROWTYPE;
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'ORG_ACCESS_DENIED';
    END IF;
    IF TRIM(COALESCE(p_subject, '')) = '' OR TRIM(COALESCE(p_message, '')) = '' THEN
        RAISE EXCEPTION 'SUBJECT_AND_MESSAGE_REQUIRED';
    END IF;

    INSERT INTO public.platform_support_tickets (organization_id, user_id, subject, message, priority)
    VALUES (p_org_id, auth.uid(), TRIM(p_subject), TRIM(p_message), CASE WHEN p_priority IN ('low','normal','high','urgent') THEN p_priority ELSE 'normal' END)
    RETURNING * INTO v_ticket;

    RETURN to_jsonb(v_ticket);
END;
$$;

GRANT EXECUTE ON FUNCTION public.subscription_get_my_status(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_request_upgrade(UUID, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_submit_payment(UUID, TEXT, TEXT, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_check_limit(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_submit_ticket(UUID, TEXT, TEXT, TEXT) TO authenticated;

COMMIT;
