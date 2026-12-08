-- =====================================================================
-- MASAR | مسار — Migration 011: MASAR Control Center (Admin Panel) RPCs
-- =====================================================================
BEGIN;

-- 1) إحصائيات لوحة التحكم الرئيسية للمنصة
CREATE OR REPLACE FUNCTION public.admin_get_platform_stats()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_total_orgs INTEGER;
    v_active_orgs INTEGER;
    v_suspended_orgs INTEGER;
    v_pending_payments INTEGER;
    v_open_tickets INTEGER;
    v_total_revenue NUMERIC(18,2);
    v_month_revenue NUMERIC(18,2);
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    SELECT COUNT(*) INTO v_total_orgs FROM public.organizations;
    SELECT COUNT(*) INTO v_active_orgs FROM public.organizations WHERE status = 'active';
    SELECT COUNT(*) INTO v_suspended_orgs FROM public.organizations WHERE status <> 'active';
    SELECT COUNT(*) INTO v_pending_payments FROM public.platform_payments WHERE status = 'pending';
    SELECT COUNT(*) INTO v_open_tickets FROM public.platform_support_tickets WHERE status IN ('open','in_progress');
    SELECT COALESCE(SUM(amount), 0) INTO v_total_revenue FROM public.platform_payments WHERE status = 'approved';
    SELECT COALESCE(SUM(amount), 0) INTO v_month_revenue
      FROM public.platform_payments
      WHERE status = 'approved' AND date_trunc('month', reviewed_at) = date_trunc('month', now());

    RETURN jsonb_build_object(
        'total_orgs', v_total_orgs,
        'active_orgs', v_active_orgs,
        'suspended_orgs', v_suspended_orgs,
        'pending_payments', v_pending_payments,
        'open_tickets', v_open_tickets,
        'total_revenue', v_total_revenue,
        'month_revenue', v_month_revenue,
        'subs_by_status', COALESCE((
            SELECT jsonb_object_agg(status, cnt)
            FROM (SELECT status, COUNT(*) AS cnt FROM public.platform_subscriptions GROUP BY status) s
        ), '{}'::JSONB),
        'recent_orgs', COALESCE((
            SELECT jsonb_agg(o) FROM (
                SELECT id, name, base_currency, (status = 'active') AS is_active, created_at
                FROM public.organizations ORDER BY created_at DESC LIMIT 6
            ) o
        ), '[]'::JSONB)
    );
END;
$$;

-- 2) قائمة المؤسسات المشتركة
CREATE OR REPLACE FUNCTION public.admin_list_organizations(
    p_status TEXT DEFAULT NULL,
    p_search TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_q TEXT := '%' || LOWER(TRIM(COALESCE(p_search, ''))) || '%';
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    RETURN COALESCE((
        SELECT jsonb_agg(row_to_json(t))
        FROM (
            SELECT
                o.id, o.name, o.base_currency, o.phone, o.tax_number, (o.status = 'active') AS is_active, o.created_at,
                s.plan_id, s.status AS sub_status, s.billing_cycle, s.ends_at,
                p.name_ar AS plan_name_ar,
                (SELECT COUNT(*) FROM public.organization_members m WHERE m.organization_id = o.id AND m.status = 'active') AS members_count,
                (SELECT COUNT(*) FROM public.branches b WHERE b.organization_id = o.id AND b.active = TRUE) AS branches_count
            FROM public.organizations o
            LEFT JOIN public.platform_subscriptions s ON s.organization_id = o.id
            LEFT JOIN public.platform_plans p ON p.id = s.plan_id
            WHERE (p_status IS NULL OR p_status = '' OR s.status = p_status)
              AND (v_q = '%%' OR LOWER(o.name) LIKE v_q OR LOWER(COALESCE(o.phone, '')) LIKE v_q)
            ORDER BY o.created_at DESC
            LIMIT 200
        ) t
    ), '[]'::JSONB);
END;
$$;

-- 3) تفاصيل مؤسسة محددة
CREATE OR REPLACE FUNCTION public.admin_get_org_detail(p_org_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    RETURN jsonb_build_object(
        'organization', (SELECT to_jsonb(o) FROM public.organizations o WHERE o.id = p_org_id),
        'subscription', (SELECT to_jsonb(s) FROM public.platform_subscriptions s WHERE s.organization_id = p_org_id),
        'branches', COALESCE((SELECT jsonb_agg(b) FROM public.branches b WHERE b.organization_id = p_org_id), '[]'::JSONB),
        'members', COALESCE((SELECT jsonb_agg(m) FROM public.organization_members m WHERE m.organization_id = p_org_id), '[]'::JSONB),
        'invoices', COALESCE((SELECT jsonb_agg(i ORDER BY i.issued_at DESC) FROM public.platform_invoices i WHERE i.organization_id = p_org_id), '[]'::JSONB),
        'events', COALESCE((SELECT jsonb_agg(e ORDER BY e.created_at DESC) FROM (SELECT * FROM public.platform_subscription_events WHERE organization_id = p_org_id ORDER BY created_at DESC LIMIT 20) e), '[]'::JSONB)
    );
END;
$$;

-- 4) إيقاف أو تفعيل مؤسسة
CREATE OR REPLACE FUNCTION public.admin_set_org_status(
    p_org_id UUID,
    p_active BOOLEAN,
    p_reason TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_sub public.platform_subscriptions%ROWTYPE;
BEGIN
    IF NOT public.masar_is_platform_admin(ARRAY['super_admin','finance_admin']) THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    UPDATE public.organizations SET status = CASE WHEN p_active THEN 'active' ELSE 'suspended' END, updated_at = now() WHERE id = p_org_id;
    SELECT * INTO v_sub FROM public.platform_subscriptions WHERE organization_id = p_org_id;

    IF FOUND THEN
        UPDATE public.platform_subscriptions
        SET status = CASE WHEN p_active THEN 'active' ELSE 'suspended' END, updated_at = now()
        WHERE id = v_sub.id;

        INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_status, new_status, actor_user_id, note)
        VALUES (v_sub.id, p_org_id, CASE WHEN p_active THEN 'admin_activated' ELSE 'admin_suspended' END, v_sub.status, CASE WHEN p_active THEN 'active' ELSE 'suspended' END, auth.uid(), COALESCE(p_reason, ''));
    END IF;

    INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
    VALUES (auth.uid(), CASE WHEN p_active THEN 'activate_org' ELSE 'suspend_org' END, 'organization', p_org_id::TEXT, jsonb_build_object('reason', p_reason));

    RETURN jsonb_build_object('ok', TRUE, 'is_active', p_active);
END;
$$;

-- 5) منح اشتراك يدوي أو تمديد مدة لمؤسسة
CREATE OR REPLACE FUNCTION public.admin_grant_manual_subscription(
    p_org_id        UUID,
    p_plan_id       TEXT,
    p_billing_cycle TEXT DEFAULT 'monthly',
    p_days          INTEGER DEFAULT 30,
    p_note          TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_sub public.platform_subscriptions%ROWTYPE;
BEGIN
    IF NOT public.masar_is_platform_admin(ARRAY['super_admin','finance_admin']) THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    INSERT INTO public.platform_subscriptions (organization_id, plan_id, billing_cycle, status, starts_at, ends_at)
    VALUES (p_org_id, p_plan_id, p_billing_cycle, 'active', now(), now() + (GREATEST(1, p_days) || ' days')::INTERVAL)
    ON CONFLICT (organization_id) DO UPDATE SET
        plan_id = EXCLUDED.plan_id,
        billing_cycle = EXCLUDED.billing_cycle,
        status = 'active',
        starts_at = now(),
        ends_at = EXCLUDED.ends_at,
        grace_until = NULL,
        updated_at = now()
    RETURNING * INTO v_sub;

    INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, new_status, new_plan_id, actor_user_id, note)
    VALUES (v_sub.id, p_org_id, 'admin_manual_grant', 'active', p_plan_id, auth.uid(), COALESCE(p_note, 'منح يدوي لمدة ' || p_days || ' يوم'));

    INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
    VALUES (auth.uid(), 'grant_subscription', 'organization', p_org_id::TEXT, jsonb_build_object('plan_id', p_plan_id, 'days', p_days, 'note', p_note));

    RETURN to_jsonb(v_sub);
END;
$$;

-- 6) قائمة المدفوعات وإثباتات التحويل
CREATE OR REPLACE FUNCTION public.admin_list_payments(p_status TEXT DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    RETURN COALESCE((
        SELECT jsonb_agg(row_to_json(t))
        FROM (
            SELECT
                py.id, py.invoice_id, py.organization_id, py.method, py.reference_no,
                py.amount, py.currency, py.payment_date, py.status, py.rejection_reason, py.created_at,
                o.name AS org_name,
                inv.invoice_number, inv.plan_id, inv.billing_cycle,
                (SELECT pr.storage_path FROM public.platform_payment_proofs pr WHERE pr.payment_id = py.id LIMIT 1) AS proof_path
            FROM public.platform_payments py
            JOIN public.organizations o ON o.id = py.organization_id
            JOIN public.platform_invoices inv ON inv.id = py.invoice_id
            WHERE (p_status IS NULL OR p_status = '' OR py.status = p_status)
            ORDER BY py.created_at DESC
            LIMIT 200
        ) t
    ), '[]'::JSONB);
END;
$$;

-- 7) إدارة الباقات من لوحة الإدارة
CREATE OR REPLACE FUNCTION public.admin_manage_plan(
    p_id             TEXT,
    p_name_ar        TEXT,
    p_name_en        TEXT,
    p_monthly_price  NUMERIC,
    p_yearly_price   NUMERIC,
    p_trial_days     INTEGER,
    p_max_users      INTEGER,
    p_max_branches   INTEGER,
    p_max_warehouses INTEGER,
    p_active         BOOLEAN DEFAULT TRUE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_plan public.platform_plans%ROWTYPE;
BEGIN
    IF NOT public.masar_is_platform_admin(ARRAY['super_admin','finance_admin']) THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    INSERT INTO public.platform_plans (id, name_ar, name_en, monthly_price, yearly_price, trial_days, max_users, max_branches, max_warehouses, active)
    VALUES (p_id, p_name_ar, COALESCE(p_name_en, ''), p_monthly_price, p_yearly_price, p_trial_days, p_max_users, p_max_branches, p_max_warehouses, p_active)
    ON CONFLICT (id) DO UPDATE SET
        name_ar = EXCLUDED.name_ar,
        name_en = EXCLUDED.name_en,
        monthly_price = EXCLUDED.monthly_price,
        yearly_price = EXCLUDED.yearly_price,
        trial_days = EXCLUDED.trial_days,
        max_users = EXCLUDED.max_users,
        max_branches = EXCLUDED.max_branches,
        max_warehouses = EXCLUDED.max_warehouses,
        active = EXCLUDED.active
    RETURNING * INTO v_plan;

    INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
    VALUES (auth.uid(), 'manage_plan', 'platform_plan', p_id, to_jsonb(v_plan));

    RETURN to_jsonb(v_plan);
END;
$$;

-- 8) إدارة الكوبونات
CREATE OR REPLACE FUNCTION public.admin_list_coupons()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;
    RETURN COALESCE((SELECT jsonb_agg(c ORDER BY c.created_at DESC) FROM public.platform_coupons c), '[]'::JSONB);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_upsert_coupon(
    p_code           TEXT,
    p_discount_type  TEXT,
    p_discount_value NUMERIC,
    p_max_uses       INTEGER DEFAULT NULL,
    p_expires_at     TIMESTAMPTZ DEFAULT NULL,
    p_active         BOOLEAN DEFAULT TRUE
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_c public.platform_coupons%ROWTYPE;
    v_code TEXT := UPPER(TRIM(p_code));
BEGIN
    IF NOT public.masar_is_platform_admin(ARRAY['super_admin','finance_admin']) THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    INSERT INTO public.platform_coupons (code, discount_type, discount_value, max_uses, expires_at, active)
    VALUES (v_code, p_discount_type, p_discount_value, p_max_uses, p_expires_at, p_active)
    ON CONFLICT (code) DO UPDATE SET
        discount_type = EXCLUDED.discount_type,
        discount_value = EXCLUDED.discount_value,
        max_uses = EXCLUDED.max_uses,
        expires_at = EXCLUDED.expires_at,
        active = EXCLUDED.active
    RETURNING * INTO v_c;

    INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
    VALUES (auth.uid(), 'upsert_coupon', 'platform_coupon', v_code, to_jsonb(v_c));

    RETURN to_jsonb(v_c);
END;
$$;

-- 9) إدارة تذاكر الدعم وإرسال الإشعارات وسجل التدقيق
CREATE OR REPLACE FUNCTION public.admin_list_support_tickets(p_status TEXT DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    RETURN COALESCE((
        SELECT jsonb_agg(row_to_json(t))
        FROM (
            SELECT tk.*, o.name AS org_name
            FROM public.platform_support_tickets tk
            JOIN public.organizations o ON o.id = tk.organization_id
            WHERE (p_status IS NULL OR p_status = '' OR tk.status = p_status)
            ORDER BY tk.created_at DESC
            LIMIT 200
        ) t
    ), '[]'::JSONB);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_update_ticket_status(p_ticket_id UUID, p_status TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_tk public.platform_support_tickets%ROWTYPE;
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    UPDATE public.platform_support_tickets
    SET status = p_status, updated_at = now()
    WHERE id = p_ticket_id
    RETURNING * INTO v_tk;

    INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
    VALUES (auth.uid(), 'update_ticket', 'support_ticket', p_ticket_id::TEXT, jsonb_build_object('status', p_status));

    RETURN to_jsonb(v_tk);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_send_notification(
    p_org_id UUID,
    p_title  TEXT,
    p_body   TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_n public.platform_notifications%ROWTYPE;
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    INSERT INTO public.platform_notifications (organization_id, title, body, created_by)
    VALUES (p_org_id, TRIM(p_title), TRIM(p_body), auth.uid())
    RETURNING * INTO v_n;

    INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
    VALUES (auth.uid(), 'send_notification', 'notification', v_n.id::TEXT, jsonb_build_object('org_id', p_org_id, 'title', p_title));

    RETURN to_jsonb(v_n);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_list_audit_logs(p_limit INTEGER DEFAULT 100)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NOT public.masar_is_platform_admin() THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    RETURN COALESCE((
        SELECT jsonb_agg(l ORDER BY l.created_at DESC)
        FROM (SELECT * FROM public.platform_audit_logs ORDER BY created_at DESC LIMIT GREATEST(1, LEAST(500, p_limit))) l
    ), '[]'::JSONB);
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_get_platform_stats() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_organizations(TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_get_org_detail(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_set_org_status(UUID, BOOLEAN, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_grant_manual_subscription(UUID, TEXT, TEXT, INTEGER, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_payments(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_manage_plan(TEXT, TEXT, TEXT, NUMERIC, NUMERIC, INTEGER, INTEGER, INTEGER, INTEGER, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_coupons() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_upsert_coupon(TEXT, TEXT, NUMERIC, INTEGER, TIMESTAMPTZ, BOOLEAN) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_support_tickets(TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_update_ticket_status(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_send_notification(UUID, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_list_audit_logs(INTEGER) TO authenticated;

COMMIT;
