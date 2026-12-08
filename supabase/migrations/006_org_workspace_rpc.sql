-- =====================================================================
-- MASAR | مسار — Migration 006: Workspace Onboarding & Context RPCs
-- =====================================================================
BEGIN;

CREATE OR REPLACE FUNCTION public.org_create_workspace(
    p_name          TEXT,
    p_base_currency TEXT DEFAULT 'YER',
    p_tax_number    TEXT DEFAULT '',
    p_phone         TEXT DEFAULT '',
    p_address       TEXT DEFAULT '',
    p_branch_name   TEXT DEFAULT 'الفرع الرئيسي',
    p_wh_name       TEXT DEFAULT 'المخزن الرئيسي'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid       UUID := auth.uid();
    v_org_id    UUID;
    v_branch_id UUID;
    v_wh_id     UUID;
    v_cash_acct UUID;
    v_role_id   UUID;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;
    IF trim(COALESCE(p_name, '')) = '' THEN RAISE EXCEPTION 'ORG_NAME_REQUIRED'; END IF;

    INSERT INTO public.organizations (name, base_currency, tax_number, phone, address, created_by)
    VALUES (trim(p_name), COALESCE(NULLIF(p_base_currency,''), 'YER'), COALESCE(p_tax_number,''), COALESCE(p_phone,''), COALESCE(p_address,''), v_uid)
    RETURNING id INTO v_org_id;

    INSERT INTO public.branches (organization_id, code, name, is_default)
    VALUES (v_org_id, 'MAIN', COALESCE(NULLIF(trim(p_branch_name),''), 'الفرع الرئيسي'), TRUE)
    RETURNING id INTO v_branch_id;

    INSERT INTO public.warehouses (organization_id, branch_id, code, name, is_default)
    VALUES (v_org_id, v_branch_id, 'WH-01', COALESCE(NULLIF(trim(p_wh_name),''), 'المخزن الرئيسي'), TRUE)
    RETURNING id INTO v_wh_id;

    INSERT INTO public.organization_members (organization_id, user_id, display_name, is_owner, default_branch_id)
    VALUES (v_org_id, v_uid, 'المالك', TRUE, v_branch_id);

    -- أدوار افتراضية
    INSERT INTO public.roles (organization_id, code, name_ar, is_system)
    VALUES (v_org_id, 'admin', 'مدير النظام', TRUE) RETURNING id INTO v_role_id;
    INSERT INTO public.role_permissions (role_id, permission_code)
    SELECT v_role_id, code FROM public.permissions;

    INSERT INTO public.roles (organization_id, code, name_ar, is_system)
    VALUES (v_org_id, 'accountant', 'محاسب', TRUE);
    INSERT INTO public.roles (organization_id, code, name_ar, is_system)
    VALUES (v_org_id, 'cashier', 'أمين صندوق / مبيعات', TRUE);

    -- العملات الأساسية
    INSERT INTO public.currencies (organization_id, code, name_ar, symbol, is_base) VALUES
        (v_org_id, 'YER', 'ريال يمني',   'ر.ي', COALESCE(p_base_currency,'YER') = 'YER'),
        (v_org_id, 'SAR', 'ريال سعودي',  'ر.س', COALESCE(p_base_currency,'YER') = 'SAR'),
        (v_org_id, 'USD', 'دولار أمريكي', '$',  COALESCE(p_base_currency,'YER') = 'USD')
    ON CONFLICT (organization_id, code) DO NOTHING;

    -- السنة المالية الحالية
    INSERT INTO public.fiscal_years (organization_id, name, start_date, end_date, status)
    VALUES (
        v_org_id,
        to_char(CURRENT_DATE, 'YYYY'),
        date_trunc('year', CURRENT_DATE)::DATE,
        (date_trunc('year', CURRENT_DATE) + interval '1 year - 1 day')::DATE,
        'open'
    );

    -- دليل الحسابات الافتراضي + الصندوق الرئيسي
    PERFORM public.acc_seed_default_coa(v_org_id);
    SELECT id INTO v_cash_acct FROM public.accounts WHERE organization_id = v_org_id AND system_code = 'cash_default' LIMIT 1;
    IF v_cash_acct IS NOT NULL THEN
        INSERT INTO public.cash_accounts (organization_id, branch_id, account_id, name_ar, kind, currency_code)
        VALUES (v_org_id, v_branch_id, v_cash_acct, 'الصندوق الرئيسي', 'cash', COALESCE(NULLIF(p_base_currency,''), 'YER'));
    END IF;

    -- اشتراك تجريبي للمؤسسة
    INSERT INTO public.platform_subscriptions (organization_id, plan_id, status, starts_at, ends_at)
    VALUES (v_org_id, 'free_trial', 'trialing', now(), now() + interval '14 days')
    ON CONFLICT (organization_id) DO NOTHING;

    RETURN public.org_get_context(v_org_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.org_get_context(p_org_id UUID DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid    UUID := auth.uid();
    v_org_id UUID := p_org_id;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    IF v_org_id IS NULL THEN
        SELECT m.organization_id INTO v_org_id
        FROM public.organization_members m
        WHERE m.user_id = v_uid AND m.status = 'active'
        ORDER BY m.is_owner DESC, m.created_at ASC
        LIMIT 1;
    ELSIF NOT public.masar_is_org_member(v_org_id) THEN
        RAISE EXCEPTION 'NOT_ORG_MEMBER';
    END IF;

    RETURN jsonb_build_object(
        'organizations', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', o.id, 'name', o.name, 'base_currency', o.base_currency,
                'tax_number', o.tax_number, 'phone', o.phone, 'address', o.address,
                'is_owner', m.is_owner
            ) ORDER BY o.created_at)
            FROM public.organization_members m
            JOIN public.organizations o ON o.id = m.organization_id
            WHERE m.user_id = v_uid AND m.status = 'active'
        ), '[]'::JSONB),
        'active_org', (
            SELECT to_jsonb(o) FROM public.organizations o WHERE o.id = v_org_id
        ),
        'branches', COALESCE((
            SELECT jsonb_agg(to_jsonb(b) ORDER BY b.is_default DESC, b.created_at)
            FROM public.branches b WHERE b.organization_id = v_org_id
        ), '[]'::JSONB),
        'warehouses', COALESCE((
            SELECT jsonb_agg(to_jsonb(w) ORDER BY w.is_default DESC, w.created_at)
            FROM public.warehouses w WHERE w.organization_id = v_org_id
        ), '[]'::JSONB),
        'currencies', COALESCE((
            SELECT jsonb_agg(to_jsonb(c) ORDER BY c.is_base DESC, c.code)
            FROM public.currencies c WHERE c.organization_id = v_org_id
        ), '[]'::JSONB),
        'exchange_rates', COALESCE((
            SELECT jsonb_agg(to_jsonb(er) ORDER BY er.effective_date DESC)
            FROM public.exchange_rates er WHERE er.organization_id = v_org_id
        ), '[]'::JSONB),
        'roles', COALESCE((
            SELECT jsonb_agg(to_jsonb(r) ORDER BY r.created_at)
            FROM public.roles r WHERE r.organization_id = v_org_id
        ), '[]'::JSONB),
        'members', COALESCE((
            SELECT jsonb_agg(to_jsonb(m) ORDER BY m.is_owner DESC, m.created_at)
            FROM public.organization_members m WHERE m.organization_id = v_org_id
        ), '[]'::JSONB)
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.org_create_workspace(TEXT,TEXT,TEXT,TEXT,TEXT,TEXT,TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.org_get_context(UUID) TO authenticated;

COMMIT;
