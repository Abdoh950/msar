-- =====================================================================
-- MASAR | مسار — Migration 005: Safe Legacy Migration (masar_* -> SaaS)
-- =====================================================================
-- هذا السكربت غير مدمر (Non-Destructive) وآمن التكرار (Idempotent):
--   • يحتفظ بجداول masar_profiles, masar_people, masar_transactions كما هي.
--   • ينشئ مؤسسة افتراضية للمستخدم، وفرعًا ومخزنًا ودليل حسابات افتراضي.
--   • ينقل الأشخاص إلى جدول partners مع الاحتفاظ بالمعرف legacy_person_id.
--   • ينشئ قيدًا افتتاحيًا متوازنًا يعكس أرصدة العملاء والموردين والصندوق.
-- =====================================================================
BEGIN;

CREATE OR REPLACE FUNCTION public.masar_migrate_legacy_user(p_user_id UUID DEFAULT auth.uid())
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_prof         RECORD;
    v_org_id       UUID;
    v_branch_id    UUID;
    v_wh_id        UUID;
    v_cash_acct_id UUID;
    v_ar_acct_id   UUID;
    v_ap_acct_id   UUID;
    v_cap_acct_id  UUID;
    v_ppl_migrated INTEGER := 0;
    v_lines        JSONB := '[]'::JSONB;
    v_p            RECORD;
    v_bal          NUMERIC(18,2);
    v_net_diff     NUMERIC(18,2) := 0;
    v_cash_net     NUMERIC(18,2) := 0;
    v_je_id        UUID;
BEGIN
    IF p_user_id IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    SELECT * INTO v_prof FROM public.masar_profiles WHERE user_id = p_user_id;

    -- 1) إنشاء أو جلب المؤسسة المهاجرة للمستخدم
    SELECT organization_id INTO v_org_id
    FROM public.organization_members
    WHERE user_id = p_user_id AND is_owner = TRUE
    LIMIT 1;

    IF v_org_id IS NULL THEN
        INSERT INTO public.organizations (name, base_currency, created_by, settings)
        VALUES (
            COALESCE(NULLIF(v_prof.business, ''), NULLIF(v_prof.name, ''), 'مؤسسة مسار'),
            'YER',
            p_user_id,
            jsonb_build_object('migrated_from_legacy', TRUE, 'whatsapp_country', COALESCE(v_prof.whatsapp_country, '967'))
        ) RETURNING id INTO v_org_id;

        INSERT INTO public.branches (organization_id, code, name, is_default)
        VALUES (v_org_id, 'MAIN', 'الفرع الرئيسي', TRUE)
        RETURNING id INTO v_branch_id;

        INSERT INTO public.warehouses (organization_id, branch_id, code, name, is_default)
        VALUES (v_org_id, v_branch_id, 'WH-01', 'المخزن الرئيسي', TRUE)
        RETURNING id INTO v_wh_id;

        INSERT INTO public.organization_members (organization_id, user_id, display_name, is_owner, default_branch_id)
        VALUES (v_org_id, p_user_id, COALESCE(v_prof.name, 'المالك'), TRUE, v_branch_id);

        INSERT INTO public.currencies (organization_id, code, name_ar, symbol, is_base) VALUES
            (v_org_id, 'YER', 'ريال يمني',  'ر.ي', TRUE),
            (v_org_id, 'SAR', 'ريال سعودي', 'ر.س', FALSE),
            (v_org_id, 'USD', 'دولار أمريكي','$',  FALSE);

        PERFORM public.acc_seed_default_coa(v_org_id);

        SELECT id INTO v_cash_acct_id FROM public.accounts WHERE organization_id = v_org_id AND system_code = 'cash_default' LIMIT 1;
        INSERT INTO public.cash_accounts (organization_id, branch_id, account_id, name_ar, kind, currency_code)
        VALUES (v_org_id, v_branch_id, v_cash_acct_id, 'الصندوق الرئيسي', 'cash', 'YER');

        INSERT INTO public.platform_subscriptions (organization_id, plan_id, status, starts_at, ends_at)
        VALUES (v_org_id, 'free_trial', 'trialing', now(), now() + interval '14 days')
        ON CONFLICT (organization_id) DO NOTHING;
    ELSE
        SELECT id INTO v_branch_id FROM public.branches WHERE organization_id = v_org_id AND is_default LIMIT 1;
        SELECT id INTO v_cash_acct_id FROM public.accounts WHERE organization_id = v_org_id AND system_code = 'cash_default' LIMIT 1;
    END IF;

    -- 2) نقل الأشخاص إلى partners مع حفظ legacy_person_id
    INSERT INTO public.partners (organization_id, name, partner_type, phone, email, note, active, legacy_person_id)
    SELECT
        v_org_id,
        p.name,
        CASE WHEN p.type IN ('customer','supplier') THEN p.type ELSE 'customer' END,
        COALESCE(p.phone, ''),
        COALESCE(p.email, ''),
        COALESCE(p.note, ''),
        NOT COALESCE(p.archived, FALSE),
        p.id
    FROM public.masar_people p
    WHERE p.user_id = p_user_id AND NOT COALESCE(p.deleted, FALSE)
    ON CONFLICT (organization_id, legacy_person_id) WHERE legacy_person_id IS NOT NULL DO NOTHING;

    GET DIAGNOSTICS v_ppl_migrated = ROW_COUNT;

    -- 3) إنشاء قيد افتتاحي متوازن للأرصدة التاريخية (إن لم يُنشأ سابقًا)
    IF NOT EXISTS (
        SELECT 1 FROM public.journal_entries
        WHERE organization_id = v_org_id AND idempotency_key = 'legacy-opening:' || p_user_id::TEXT
    ) THEN
        SELECT id INTO v_ar_acct_id  FROM public.accounts WHERE organization_id = v_org_id AND system_code = 'ar_control' LIMIT 1;
        SELECT id INTO v_ap_acct_id  FROM public.accounts WHERE organization_id = v_org_id AND system_code = 'ap_control' LIMIT 1;
        SELECT id INTO v_cap_acct_id FROM public.accounts WHERE organization_id = v_org_id AND system_code = 'capital' LIMIT 1;

        FOR v_p IN
            SELECT pt.id AS partner_id, pt.name, pt.partner_type, lp.id AS legacy_id
            FROM public.partners pt
            JOIN public.masar_people lp ON lp.id = pt.legacy_person_id
            WHERE pt.organization_id = v_org_id
        LOOP
            SELECT COALESCE(SUM(
                CASE WHEN t.kind = 'debt' THEN t.amount
                     WHEN t.kind = 'payment' THEN -t.amount
                     ELSE 0 END
            ), 0) INTO v_bal
            FROM public.masar_transactions t
            WHERE t.user_id = p_user_id AND t.person_id = v_p.legacy_id AND NOT COALESCE(t.deleted, FALSE);

            IF v_p.partner_type = 'supplier' THEN v_bal := -v_bal; END IF;

            IF v_bal > 0 THEN
                v_lines := v_lines || jsonb_build_object('account_id', v_ar_acct_id, 'partner_id', v_p.partner_id, 'debit_base', v_bal, 'credit_base', 0, 'description', 'رصيد افتتاحي: ' || v_p.name);
                v_net_diff := v_net_diff + v_bal;
            ELSIF v_bal < 0 THEN
                v_lines := v_lines || jsonb_build_object('account_id', v_ap_acct_id, 'partner_id', v_p.partner_id, 'debit_base', 0, 'credit_base', abs(v_bal), 'description', 'رصيد افتتاحي: ' || v_p.name);
                v_net_diff := v_net_diff - abs(v_bal);
            END IF;
        END LOOP;

        -- رصيد الصندوق من النسخة القديمة
        SELECT COALESCE(v_prof.opening, 0) + COALESCE(SUM(
            CASE
                WHEN t.kind IN ('income','cash_in') THEN t.amount
                WHEN t.kind IN ('expense','cash_out') THEN -t.amount
                WHEN t.kind = 'payment' THEN
                    CASE WHEN EXISTS (SELECT 1 FROM public.masar_people lp WHERE lp.id = t.person_id AND lp.type = 'supplier')
                         THEN -t.amount ELSE t.amount END
                ELSE 0
            END
        ), 0) INTO v_cash_net
        FROM public.masar_transactions t
        WHERE t.user_id = p_user_id AND NOT COALESCE(t.deleted, FALSE);

        IF v_cash_net > 0 THEN
            v_lines := v_lines || jsonb_build_object('account_id', v_cash_acct_id, 'debit_base', v_cash_net, 'credit_base', 0, 'description', 'رصيد الصندوق الافتتاحي');
            v_net_diff := v_net_diff + v_cash_net;
        ELSIF v_cash_net < 0 THEN
            v_lines := v_lines || jsonb_build_object('account_id', v_cash_acct_id, 'debit_base', 0, 'credit_base', abs(v_cash_net), 'description', 'عجز صندوق افتتاحي');
            v_net_diff := v_net_diff - abs(v_cash_net);
        END IF;

        IF jsonb_array_length(v_lines) > 0 AND v_net_diff <> 0 THEN
            IF v_net_diff > 0 THEN
                v_lines := v_lines || jsonb_build_object('account_id', v_cap_acct_id, 'debit_base', 0, 'credit_base', v_net_diff, 'description', 'مقابل الأرصدة الافتتاحية');
            ELSE
                v_lines := v_lines || jsonb_build_object('account_id', v_cap_acct_id, 'debit_base', abs(v_net_diff), 'credit_base', 0, 'description', 'مقابل الأرصدة الافتتاحية');
            END IF;

            v_je_id := public.acc_create_journal_draft(
                v_org_id, CURRENT_DATE, 'قيد افتتاحي تلقائي من النسخة السابقة',
                v_lines, 'opening', 'legacy_migration', NULL, v_branch_id,
                'legacy-opening:' || p_user_id::TEXT
            );
            PERFORM public.acc_post_journal(v_je_id);
        END IF;
    END IF;

    RETURN jsonb_build_object(
        'organization_id', v_org_id,
        'partners_migrated', v_ppl_migrated,
        'opening_cash', v_cash_net,
        'opening_journal_id', v_je_id
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.masar_migrate_legacy_user(UUID) TO authenticated;

COMMIT;
