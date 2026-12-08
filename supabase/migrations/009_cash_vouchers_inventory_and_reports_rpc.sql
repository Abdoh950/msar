-- =====================================================================
-- MASAR | مسار — Migration 009: Cash Vouchers, Stock Adjustments & Financial Statements
-- =====================================================================
BEGIN;

-- 1) ترحيل سند قبض / صرف / تحويل ذريًا
CREATE OR REPLACE FUNCTION public.cash_post_voucher(p_voucher_id UUID)
RETURNS public.payment_vouchers
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_pv        public.payment_vouchers%ROWTYPE;
    v_cash_acct UUID;
    v_to_acct   UUID;
    v_counter   UUID;
    v_lines     JSONB := '[]'::JSONB;
    v_je_id     UUID;
BEGIN
    SELECT * INTO v_pv FROM public.payment_vouchers WHERE id = p_voucher_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'VOUCHER_NOT_FOUND'; END IF;
    IF NOT public.masar_has_permission(v_pv.organization_id, 'cash.post') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF v_pv.status = 'posted' THEN RETURN v_pv; END IF;
    IF v_pv.status <> 'draft' THEN RAISE EXCEPTION 'VOUCHER_NOT_DRAFT'; END IF;

    SELECT account_id INTO v_cash_acct FROM public.cash_accounts WHERE id = v_pv.cash_account_id;
    IF v_cash_acct IS NULL THEN RAISE EXCEPTION 'CASH_ACCOUNT_NOT_FOUND'; END IF;

    IF v_pv.voucher_type = 'transfer' THEN
        SELECT account_id INTO v_to_acct FROM public.cash_accounts WHERE id = v_pv.to_cash_acct_id;
        IF v_to_acct IS NULL THEN RAISE EXCEPTION 'TARGET_CASH_ACCOUNT_REQUIRED'; END IF;
        v_lines := jsonb_build_array(
            jsonb_build_object('account_id', v_to_acct,   'debit_base', v_pv.amount_base, 'credit_base', 0, 'description', 'تحويل وارد ' || v_pv.voucher_number),
            jsonb_build_object('account_id', v_cash_acct, 'debit_base', 0, 'credit_base', v_pv.amount_base, 'description', 'تحويل صادر ' || v_pv.voucher_number)
        );
    ELSIF v_pv.voucher_type = 'receipt' THEN
        v_counter := v_pv.counter_acct_id;
        IF v_counter IS NULL AND v_pv.partner_id IS NOT NULL THEN
            SELECT id INTO v_counter FROM public.accounts WHERE organization_id = v_pv.organization_id AND system_code = 'ar_control' LIMIT 1;
        END IF;
        IF v_counter IS NULL THEN
            SELECT id INTO v_counter FROM public.accounts WHERE organization_id = v_pv.organization_id AND system_code = 'other_income' LIMIT 1;
        END IF;
        v_lines := jsonb_build_array(
            jsonb_build_object('account_id', v_cash_acct, 'debit_base', v_pv.amount_base, 'credit_base', 0, 'description', 'سند قبض ' || v_pv.voucher_number),
            jsonb_build_object('account_id', v_counter, 'partner_id', v_pv.partner_id, 'debit_base', 0, 'credit_base', v_pv.amount_base, 'description', COALESCE(NULLIF(v_pv.note,''), 'سند قبض ' || v_pv.voucher_number))
        );
    ELSE -- payment
        v_counter := v_pv.counter_acct_id;
        IF v_counter IS NULL AND v_pv.partner_id IS NOT NULL THEN
            SELECT id INTO v_counter FROM public.accounts WHERE organization_id = v_pv.organization_id AND system_code = 'ap_control' LIMIT 1;
        END IF;
        IF v_counter IS NULL THEN
            SELECT id INTO v_counter FROM public.accounts WHERE organization_id = v_pv.organization_id AND system_code = 'operating_expense' LIMIT 1;
        END IF;
        v_lines := jsonb_build_array(
            jsonb_build_object('account_id', v_counter, 'partner_id', v_pv.partner_id, 'debit_base', v_pv.amount_base, 'credit_base', 0, 'description', COALESCE(NULLIF(v_pv.note,''), 'سند صرف ' || v_pv.voucher_number)),
            jsonb_build_object('account_id', v_cash_acct, 'debit_base', 0, 'credit_base', v_pv.amount_base, 'description', 'سند صرف ' || v_pv.voucher_number)
        );
    END IF;

    v_je_id := public.acc_create_journal_draft(
        v_pv.organization_id, v_pv.voucher_date, 'ترحيل سند ' || v_pv.voucher_number,
        v_lines, 'auto', 'payment_voucher', v_pv.id, v_pv.branch_id, 'pv:' || v_pv.id::TEXT
    );
    PERFORM public.acc_post_journal(v_je_id);

    UPDATE public.payment_vouchers
    SET status = 'posted', journal_entry_id = v_je_id
    WHERE id = p_voucher_id
    RETURNING * INTO v_pv;

    RETURN v_pv;
END;
$$;

-- 2) تسوية مخزنية / جرد مع قيد محاسبي تلقائي
CREATE OR REPLACE FUNCTION public.inventory_post_adjustment(
    p_org_id       UUID,
    p_warehouse_id UUID,
    p_item_id      UUID,
    p_qty_delta    NUMERIC,
    p_reason       TEXT DEFAULT 'تسوية جردية'
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_item     public.items%ROWTYPE;
    v_mv_id    UUID;
    v_cost     NUMERIC(18,2);
    v_inv_acct UUID;
    v_exp_acct UUID;
    v_inc_acct UUID;
    v_lines    JSONB;
    v_je_id    UUID;
BEGIN
    IF NOT public.masar_has_permission(p_org_id, 'inventory.write') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF p_qty_delta IS NULL OR p_qty_delta = 0 THEN
        RAISE EXCEPTION 'INVALID_ADJUSTMENT_QTY';
    END IF;

    SELECT * INTO v_item FROM public.items WHERE id = p_item_id AND organization_id = p_org_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'ITEM_NOT_FOUND'; END IF;

    v_cost := round(abs(p_qty_delta) * COALESCE(NULLIF(v_item.avg_cost, 0), v_item.purchase_price, 0), 2);

    INSERT INTO public.stock_movements (
        organization_id, warehouse_id, item_id, movement_type, qty_delta,
        unit_cost, total_cost, source_type, source_id, created_by
    ) VALUES (
        p_org_id, p_warehouse_id, p_item_id,
        CASE WHEN p_qty_delta > 0 THEN 'adjustment_in' ELSE 'adjustment_out' END,
        p_qty_delta, COALESCE(v_item.avg_cost, 0), v_cost, 'stock_adjustment', gen_random_uuid(), auth.uid()
    ) RETURNING id INTO v_mv_id;

    IF v_cost > 0 THEN
        SELECT id INTO v_inv_acct FROM public.accounts WHERE organization_id = p_org_id AND system_code = 'inventory' LIMIT 1;
        SELECT id INTO v_exp_acct FROM public.accounts WHERE organization_id = p_org_id AND system_code = 'operating_expense' LIMIT 1;
        SELECT id INTO v_inc_acct FROM public.accounts WHERE organization_id = p_org_id AND system_code = 'other_income' LIMIT 1;

        IF p_qty_delta > 0 THEN
            v_lines := jsonb_build_array(
                jsonb_build_object('account_id', v_inv_acct, 'debit_base', v_cost, 'credit_base', 0, 'description', p_reason || ': ' || v_item.name_ar),
                jsonb_build_object('account_id', v_inc_acct, 'debit_base', 0, 'credit_base', v_cost, 'description', p_reason || ': ' || v_item.name_ar)
            );
        ELSE
            v_lines := jsonb_build_array(
                jsonb_build_object('account_id', v_exp_acct, 'debit_base', v_cost, 'credit_base', 0, 'description', p_reason || ': ' || v_item.name_ar),
                jsonb_build_object('account_id', v_inv_acct, 'debit_base', 0, 'credit_base', v_cost, 'description', p_reason || ': ' || v_item.name_ar)
            );
        END IF;

        v_je_id := public.acc_create_journal_draft(
            p_org_id, CURRENT_DATE, p_reason || ' — ' || v_item.name_ar,
            v_lines, 'adjustment', 'stock_adjustment', v_mv_id, NULL, 'adj:' || v_mv_id::TEXT
        );
        PERFORM public.acc_post_journal(v_je_id);
    END IF;

    RETURN v_mv_id;
END;
$$;

-- 3) القوائم المالية الحقيقية (قائمة الدخل + الميزانية العمومية + أرصدة الصناديق)
CREATE OR REPLACE FUNCTION public.acc_get_financial_statements(
    p_org_id UUID,
    p_from   DATE DEFAULT NULL,
    p_to     DATE DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_revenue    NUMERIC(18,2) := 0;
    v_cogs       NUMERIC(18,2) := 0;
    v_expense    NUMERIC(18,2) := 0;
    v_assets     NUMERIC(18,2) := 0;
    v_liab       NUMERIC(18,2) := 0;
    v_equity     NUMERIC(18,2) := 0;
    v_gross      NUMERIC(18,2) := 0;
    v_net_profit NUMERIC(18,2) := 0;
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'NOT_ORG_MEMBER';
    END IF;

    SELECT
        COALESCE(SUM(CASE WHEN a.account_type = 'revenue' THEN l.credit_base - l.debit_base ELSE 0 END), 0),
        COALESCE(SUM(CASE WHEN a.account_type = 'cogs'    THEN l.debit_base - l.credit_base ELSE 0 END), 0),
        COALESCE(SUM(CASE WHEN a.account_type = 'expense' THEN l.debit_base - l.credit_base ELSE 0 END), 0)
    INTO v_revenue, v_cogs, v_expense
    FROM public.journal_entry_lines l
    JOIN public.journal_entries j ON j.id = l.journal_entry_id
    JOIN public.accounts a ON a.id = l.account_id
    WHERE j.organization_id = p_org_id
      AND j.status = 'posted'
      AND (p_from IS NULL OR j.entry_date >= p_from)
      AND (p_to IS NULL OR j.entry_date <= p_to);

    v_gross := v_revenue - v_cogs;
    v_net_profit := v_gross - v_expense;

    SELECT
        COALESCE(SUM(CASE WHEN a.account_type = 'asset'     THEN l.debit_base - l.credit_base ELSE 0 END), 0),
        COALESCE(SUM(CASE WHEN a.account_type = 'liability' THEN l.credit_base - l.debit_base ELSE 0 END), 0),
        COALESCE(SUM(CASE WHEN a.account_type = 'equity'    THEN l.credit_base - l.debit_base ELSE 0 END), 0)
    INTO v_assets, v_liab, v_equity
    FROM public.journal_entry_lines l
    JOIN public.journal_entries j ON j.id = l.journal_entry_id
    JOIN public.accounts a ON a.id = l.account_id
    WHERE j.organization_id = p_org_id
      AND j.status = 'posted'
      AND (p_to IS NULL OR j.entry_date <= p_to);

    RETURN jsonb_build_object(
        'income_statement', jsonb_build_object(
            'revenue', v_revenue,
            'cogs', v_cogs,
            'gross_profit', v_gross,
            'expense', v_expense,
            'net_profit', v_net_profit
        ),
        'balance_sheet', jsonb_build_object(
            'assets', v_assets,
            'liabilities', v_liab,
            'equity', v_equity,
            'current_net_profit', v_net_profit,
            'liabilities_and_equity', v_liab + v_equity + v_net_profit
        ),
        'cash_accounts', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', ca.id, 'name_ar', ca.name_ar, 'kind', ca.kind, 'currency_code', ca.currency_code,
                'balance', COALESCE((
                    SELECT SUM(l.debit_base - l.credit_base)
                    FROM public.journal_entry_lines l
                    JOIN public.journal_entries j ON j.id = l.journal_entry_id
                    WHERE l.account_id = ca.account_id AND j.status = 'posted'
                ), 0)
            ))
            FROM public.cash_accounts ca WHERE ca.organization_id = p_org_id AND ca.active
        ), '[]'::JSONB),
        'vouchers', COALESCE((
            SELECT jsonb_agg(to_jsonb(pv) ORDER BY pv.voucher_date DESC, pv.created_at DESC)
            FROM (SELECT * FROM public.payment_vouchers WHERE organization_id = p_org_id ORDER BY voucher_date DESC, created_at DESC LIMIT 30) pv
        ), '[]'::JSONB)
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.cash_post_voucher(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.inventory_post_adjustment(UUID,UUID,UUID,NUMERIC,TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_get_financial_statements(UUID,DATE,DATE) TO authenticated;

COMMIT;
