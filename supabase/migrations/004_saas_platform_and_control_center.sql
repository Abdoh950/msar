-- =====================================================================
-- MASAR | مسار — Migration 004: SaaS Platform & Control Center
-- =====================================================================
BEGIN;

-- 1) أدوار مسؤولي منصة مسار (معزولة تمامًا عن المؤسسات)
CREATE TABLE IF NOT EXISTS public.platform_admin_roles (
    user_id    UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    role       TEXT NOT NULL CHECK (role IN ('super_admin','finance_admin','support_admin')),
    active     BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION public.masar_is_platform_admin(p_roles TEXT[] DEFAULT NULL)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.platform_admin_roles r
        WHERE r.user_id = auth.uid()
          AND r.active = TRUE
          AND (p_roles IS NULL OR r.role = ANY(p_roles))
    );
$$;

-- 2) الباقات والميزات الديناميكية (قابلة للتعديل من لوحة الإدارة دون تعديل الكود)
CREATE TABLE IF NOT EXISTS public.platform_plans (
    id             TEXT PRIMARY KEY,
    name_ar        TEXT NOT NULL,
    name_en        TEXT NOT NULL DEFAULT '',
    monthly_price  NUMERIC(18,2) NOT NULL DEFAULT 0,
    yearly_price   NUMERIC(18,2) NOT NULL DEFAULT 0,
    currency       TEXT NOT NULL DEFAULT 'SAR',
    trial_days     INTEGER NOT NULL DEFAULT 14,
    max_users      INTEGER,
    max_branches   INTEGER,
    max_warehouses INTEGER,
    storage_mb     INTEGER DEFAULT 500,
    active         BOOLEAN NOT NULL DEFAULT TRUE,
    sort_order     INTEGER NOT NULL DEFAULT 0,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.platform_plan_features (
    plan_id     TEXT NOT NULL REFERENCES public.platform_plans(id) ON DELETE CASCADE,
    feature_key TEXT NOT NULL,
    enabled     BOOLEAN NOT NULL DEFAULT TRUE,
    limit_value INTEGER,
    PRIMARY KEY (plan_id, feature_key)
);

INSERT INTO public.platform_plans (id, name_ar, name_en, monthly_price, yearly_price, trial_days, max_users, max_branches, max_warehouses, storage_mb, sort_order) VALUES
    ('free_trial',   'تجربة مجانية', 'Free Trial',   0,    0,    14, 2,  1,  1,  250,  1),
    ('basic',        'الأساسية',     'Basic',        49,   490,  14, 3,  1,  2,  1024, 2),
    ('professional', 'الاحترافية',   'Professional', 99,   990,  14, 10, 5,  5,  5120, 3),
    ('business',     'الأعمال',      'Business',     199,  1990, 14, NULL, NULL, NULL, 20480, 4),
    ('custom',       'باقة مخصصة',   'Custom Plan',  0,    0,    14, NULL, NULL, NULL, NULL, 5)
ON CONFLICT (id) DO NOTHING;

-- 3) اشتراكات المؤسسات ودورة حياتها
CREATE TABLE IF NOT EXISTS public.platform_subscriptions (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    plan_id          TEXT NOT NULL REFERENCES public.platform_plans(id),
    billing_cycle    TEXT NOT NULL DEFAULT 'monthly' CHECK (billing_cycle IN ('monthly','yearly','custom')),
    status           TEXT NOT NULL DEFAULT 'trialing'
                         CHECK (status IN ('trialing','active','past_due','grace_period','suspended','expired','cancelled')),
    starts_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    ends_at          TIMESTAMPTZ,
    grace_until      TIMESTAMPTZ,
    auto_renew       BOOLEAN NOT NULL DEFAULT FALSE,
    payment_provider TEXT NOT NULL DEFAULT 'manual',
    provider_sub_id  TEXT,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id)
);

CREATE TABLE IF NOT EXISTS public.platform_subscription_events (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    subscription_id UUID NOT NULL REFERENCES public.platform_subscriptions(id) ON DELETE CASCADE,
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    event_type      TEXT NOT NULL,
    old_status      TEXT,
    new_status      TEXT,
    old_plan_id     TEXT,
    new_plan_id     TEXT,
    actor_user_id   UUID REFERENCES auth.users(id),
    note            TEXT NOT NULL DEFAULT '',
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 4) الكوبونات والفواتير والمدفوعات اليدوية وإثباتات التحويل
CREATE TABLE IF NOT EXISTS public.platform_coupons (
    code           TEXT PRIMARY KEY,
    discount_type  TEXT NOT NULL CHECK (discount_type IN ('percent','fixed')),
    discount_value NUMERIC(18,2) NOT NULL CHECK (discount_value > 0),
    max_uses       INTEGER,
    used_count     INTEGER NOT NULL DEFAULT 0,
    expires_at     TIMESTAMPTZ,
    active         BOOLEAN NOT NULL DEFAULT TRUE,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.platform_invoices (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    invoice_number  TEXT NOT NULL UNIQUE,
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    subscription_id UUID REFERENCES public.platform_subscriptions(id) ON DELETE SET NULL,
    plan_id         TEXT NOT NULL REFERENCES public.platform_plans(id),
    billing_cycle   TEXT NOT NULL DEFAULT 'monthly',
    subtotal        NUMERIC(18,2) NOT NULL,
    discount_amount NUMERIC(18,2) NOT NULL DEFAULT 0,
    coupon_code     TEXT REFERENCES public.platform_coupons(code),
    total_amount    NUMERIC(18,2) NOT NULL,
    currency        TEXT NOT NULL DEFAULT 'SAR',
    status          TEXT NOT NULL DEFAULT 'unpaid' CHECK (status IN ('unpaid','pending_review','paid','void','rejected')),
    issued_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    due_at          TIMESTAMPTZ NOT NULL DEFAULT (now() + interval '7 days'),
    paid_at         TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS public.platform_payments (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    invoice_id      UUID NOT NULL REFERENCES public.platform_invoices(id) ON DELETE CASCADE,
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    provider        TEXT NOT NULL DEFAULT 'manual',
    method          TEXT NOT NULL DEFAULT 'bank_transfer' CHECK (method IN ('bank_transfer','remittance','deposit','card')),
    reference_no    TEXT NOT NULL DEFAULT '',
    amount          NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    currency        TEXT NOT NULL DEFAULT 'SAR',
    payment_date    DATE NOT NULL DEFAULT CURRENT_DATE,
    status          TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
    rejection_reason TEXT NOT NULL DEFAULT '',
    reviewed_by     UUID REFERENCES auth.users(id),
    reviewed_at     TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.platform_payment_proofs (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    payment_id  UUID NOT NULL REFERENCES public.platform_payments(id) ON DELETE CASCADE,
    storage_path TEXT NOT NULL,
    uploaded_by UUID REFERENCES auth.users(id),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 5) الدعم الفني والإشعارات وسجل تدقيق المنصة
CREATE TABLE IF NOT EXISTS public.platform_support_tickets (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    user_id         UUID NOT NULL REFERENCES auth.users(id),
    subject         TEXT NOT NULL,
    message         TEXT NOT NULL,
    status          TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','in_progress','resolved','closed')),
    priority        TEXT NOT NULL DEFAULT 'normal' CHECK (priority IN ('low','normal','high','urgent')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.platform_notifications (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID REFERENCES public.organizations(id) ON DELETE CASCADE,
    title           TEXT NOT NULL,
    body            TEXT NOT NULL,
    is_read         BOOLEAN NOT NULL DEFAULT FALSE,
    created_by      UUID REFERENCES auth.users(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.platform_audit_logs (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    admin_user_id UUID NOT NULL REFERENCES auth.users(id),
    action        TEXT NOT NULL,
    target_type   TEXT NOT NULL,
    target_id     TEXT NOT NULL,
    details       JSONB NOT NULL DEFAULT '{}'::JSONB,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 6) اعتماد أو رفض الدفع اليدوي (لمسؤولي المالية والإدارة فقط)
CREATE OR REPLACE FUNCTION public.platform_review_payment(
    p_payment_id UUID,
    p_approve    BOOLEAN,
    p_reason     TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_pay public.platform_payments%ROWTYPE;
    v_inv public.platform_invoices%ROWTYPE;
    v_days INTEGER;
BEGIN
    IF NOT public.masar_is_platform_admin(ARRAY['super_admin','finance_admin']) THEN
        RAISE EXCEPTION 'PLATFORM_ADMIN_REQUIRED';
    END IF;

    SELECT * INTO v_pay FROM public.platform_payments WHERE id = p_payment_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PAYMENT_NOT_FOUND'; END IF;
    IF v_pay.status <> 'pending' THEN RAISE EXCEPTION 'PAYMENT_ALREADY_REVIEWED'; END IF;

    SELECT * INTO v_inv FROM public.platform_invoices WHERE id = v_pay.invoice_id FOR UPDATE;

    IF p_approve THEN
        UPDATE public.platform_payments
        SET status = 'approved', reviewed_by = auth.uid(), reviewed_at = now()
        WHERE id = p_payment_id;

        UPDATE public.platform_invoices
        SET status = 'paid', paid_at = now()
        WHERE id = v_inv.id;

        v_days := CASE WHEN v_inv.billing_cycle = 'yearly' THEN 365 ELSE 30 END;

        INSERT INTO public.platform_subscriptions (organization_id, plan_id, billing_cycle, status, starts_at, ends_at)
        VALUES (v_inv.organization_id, v_inv.plan_id, v_inv.billing_cycle, 'active', now(), now() + (v_days || ' days')::INTERVAL)
        ON CONFLICT (organization_id) DO UPDATE SET
            plan_id = EXCLUDED.plan_id,
            billing_cycle = EXCLUDED.billing_cycle,
            status = 'active',
            starts_at = now(),
            ends_at = EXCLUDED.ends_at,
            grace_until = NULL,
            updated_at = now();

        INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
        VALUES (auth.uid(), 'approve_payment', 'platform_payment', p_payment_id::TEXT, jsonb_build_object('invoice_id', v_inv.id, 'org_id', v_inv.organization_id));
    ELSE
        UPDATE public.platform_payments
        SET status = 'rejected', rejection_reason = COALESCE(p_reason, ''), reviewed_by = auth.uid(), reviewed_at = now()
        WHERE id = p_payment_id;

        UPDATE public.platform_invoices SET status = 'rejected' WHERE id = v_inv.id;

        INSERT INTO public.platform_audit_logs (admin_user_id, action, target_type, target_id, details)
        VALUES (auth.uid(), 'reject_payment', 'platform_payment', p_payment_id::TEXT, jsonb_build_object('reason', p_reason));
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'approved', p_approve);
END;
$$;

-- 7) RLS صارمة لعزل لوحة الإدارة عن المؤسسات
ALTER TABLE public.platform_admin_roles        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_plans              ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_plan_features      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_subscriptions      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_subscription_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_coupons            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_invoices           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_payments           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_payment_proofs     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_support_tickets    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_notifications      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.platform_audit_logs         ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS pplans_select ON public.platform_plans;
CREATE POLICY pplans_select ON public.platform_plans FOR SELECT TO authenticated USING (active = TRUE OR public.masar_is_platform_admin());
DROP POLICY IF EXISTS pplans_admin ON public.platform_plans;
CREATE POLICY pplans_admin ON public.platform_plans FOR ALL TO authenticated USING (public.masar_is_platform_admin(ARRAY['super_admin','finance_admin'])) WITH CHECK (public.masar_is_platform_admin(ARRAY['super_admin','finance_admin']));

DROP POLICY IF EXISTS psubs_select ON public.platform_subscriptions;
CREATE POLICY psubs_select ON public.platform_subscriptions FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id) OR public.masar_is_platform_admin());

DROP POLICY IF EXISTS pinv_select ON public.platform_invoices;
CREATE POLICY pinv_select ON public.platform_invoices FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id) OR public.masar_is_platform_admin());

DROP POLICY IF EXISTS ppay_select ON public.platform_payments;
CREATE POLICY ppay_select ON public.platform_payments FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id) OR public.masar_is_platform_admin());
DROP POLICY IF EXISTS ppay_insert ON public.platform_payments;
CREATE POLICY ppay_insert ON public.platform_payments FOR INSERT TO authenticated WITH CHECK (public.masar_has_permission(organization_id, 'billing.manage') AND status = 'pending');

DROP POLICY IF EXISTS par_select ON public.platform_admin_roles;
CREATE POLICY par_select ON public.platform_admin_roles FOR SELECT TO authenticated USING (user_id = (SELECT auth.uid()) OR public.masar_is_platform_admin(ARRAY['super_admin']));

DROP POLICY IF EXISTS paudit_select ON public.platform_audit_logs;
CREATE POLICY paudit_select ON public.platform_audit_logs FOR SELECT TO authenticated USING (public.masar_is_platform_admin());

GRANT SELECT ON TABLE public.platform_plans, public.platform_plan_features, public.platform_subscriptions, public.platform_invoices, public.platform_admin_roles, public.platform_audit_logs TO authenticated;
GRANT SELECT, INSERT ON TABLE public.platform_payments, public.platform_payment_proofs, public.platform_support_tickets TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_is_platform_admin(TEXT[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.platform_review_payment(UUID, BOOLEAN, TEXT) TO authenticated;

COMMIT;
