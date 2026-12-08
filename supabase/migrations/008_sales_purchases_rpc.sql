-- =====================================================================
-- MASAR | مسار — Migration 008: Purchase Posting (MWA) & Trade Workspace
-- =====================================================================
BEGIN;

CREATE OR REPLACE FUNCTION public.purchase_post_invoice(p_invoice_id UUID, p_cash_account_id UUID DEFAULT NULL)
RETURNS public.purchase_invoices
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_inv         public.purchase_invoices%ROWTYPE;
    v_line        RECORD;
    v_cur_qty     NUMERIC(18,3);
    v_cur_avg     NUMERIC(18,4);
    v_new_qty     NUMERIC(18,3);
    v_new_avg     NUMERIC(18,4);
    v_line_cost   NUMERIC(18,2);
    v_total_inv   NUMERIC(18,2) := 0;
    v_ap_acct     UUID;
    v_cash_acct   UUID;
    v_inv_acct    UUID;
    v_exp_acct    UUID;
    v_vat_acct    UUID;
    v_lines       JSONB := '[]'::JSONB;
    v_je_id       UUID;
    v_total_base  NUMERIC(18,2);
    v_paid_base   NUMERIC(18,2);
    v_rem_base    NUMERIC(18,2);
BEGIN
    SELECT * INTO v_inv FROM public.purchase_invoices WHERE id = p_invoice_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVOICE_NOT_FOUND'; END IF;
    IF NOT public.masar_has_permission(v_inv.organization_id, 'purchases.post') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF v_inv.status = 'posted' THEN RETURN v_inv; END IF;
    IF v_inv.status <> 'draft' OR v_inv.doc_type = 'order' THEN RAISE EXCEPTION 'INVOICE_CANNOT_BE_POSTED'; END IF;

    SELECT id INTO v_ap_acct  FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'ap_control' LIMIT 1;
    SELECT id INTO v_inv_acct FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'inventory' LIMIT 1;
    SELECT id INTO v_exp_acct FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'operating_expense' LIMIT 1;
    SELECT id INTO v_vat_acct FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'vat_payable' LIMIT 1;

    IF p_cash_account_id IS NOT NULL THEN
        SELECT account_id INTO v_cash_acct FROM public.cash_accounts WHERE id = p_cash_account_id AND organization_id = v_inv.organization_id;
    END IF;
    IF v_cash_acct IS NULL THEN
        SELECT id INTO v_cash_acct FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'cash_default' LIMIT 1;
    END IF;

    FOR v_line IN
        SELECT l.*, i.item_type, i.avg_cost
        FROM public.purchase_invoice_lines l
        LEFT JOIN public.items i ON i.id = l.item_id
        WHERE l.invoice_id = p_invoice_id
    LOOP
        v_line_cost := round(v_line.line_total * v_inv.exchange_rate, 2);
        IF v_line.item_id IS NOT NULL AND v_line.item_type = 'product' THEN
            SELECT COALESCE(SUM(qty_delta), 0) INTO v_cur_qty
            FROM public.stock_movements
            WHERE organization_id = v_inv.organization_id AND item_id = v_line.item_id;

            v_cur_avg := COALESCE(v_line.avg_cost, 0);
            v_new_qty := GREATEST(0, v_cur_qty) + v_line.qty;
            v_new_avg := CASE WHEN v_new_qty > 0
                              THEN round(((GREATEST(0, v_cur_qty) * v_cur_avg) + v_line_cost) / v_new_qty, 4)
                              ELSE round(v_line_cost / v_line.qty, 4) END;

            UPDATE public.items SET avg_cost = v_new_avg, purchase_price = v_line.unit_cost WHERE id = v_line.item_id;

            INSERT INTO public.stock_movements (
                organization_id, warehouse_id, item_id, movement_type, qty_delta,
                unit_cost, total_cost, source_type, source_id, created_by
            ) VALUES (
                v_inv.organization_id, v_inv.warehouse_id, v_line.item_id, 'purchase_in', v_line.qty,
                round(v_line_cost / v_line.qty, 4), v_line_cost, 'purchase_invoice', v_inv.id, auth.uid()
            );
            v_total_inv := v_total_inv + v_line_cost;
        END IF;
    END LOOP;

    v_total_base := round(v_inv.total_amount * v_inv.exchange_rate, 2);
    v_paid_base  := round(v_inv.paid_amount * v_inv.exchange_rate, 2);
    v_rem_base   := GREATEST(0, v_total_base - v_paid_base);

    IF v_total_inv > 0 THEN
        v_lines := v_lines || jsonb_build_object('account_id', v_inv_acct, 'debit_base', v_total_inv, 'credit_base', 0, 'description', 'توريد مخزون ' || v_inv.invoice_number);
    END IF;
    IF (v_total_base - v_total_inv) > 0 THEN
        v_lines := v_lines || jsonb_build_object('account_id', v_exp_acct, 'debit_base', round(v_total_base - v_total_inv, 2), 'credit_base', 0, 'description', 'مشتريات/ضريبة ' || v_inv.invoice_number);
    END IF;

    IF v_paid_base > 0 THEN
        v_lines := v_lines || jsonb_build_object('account_id', v_cash_acct, 'debit_base', 0, 'credit_base', v_paid_base, 'description', 'سداد مشتريات ' || v_inv.invoice_number);
    END IF;
    IF v_rem_base > 0 THEN
        v_lines := v_lines || jsonb_build_object('account_id', v_ap_acct, 'partner_id', v_inv.partner_id, 'debit_base', 0, 'credit_base', v_rem_base, 'description', 'ذمة مورد ' || v_inv.invoice_number);
    END IF;

    v_je_id := public.acc_create_journal_draft(
        v_inv.organization_id, v_inv.invoice_date, 'قيد فاتورة مشتريات ' || v_inv.invoice_number,
        v_lines, 'auto', 'purchase_invoice', v_inv.id, v_inv.branch_id, 'pi:' || v_inv.id::TEXT
    );
    PERFORM public.acc_post_journal(v_je_id);

    UPDATE public.purchase_invoices
    SET status = 'posted', journal_entry_id = v_je_id
    WHERE id = p_invoice_id
    RETURNING * INTO v_inv;

    RETURN v_inv;
END;
$$;

CREATE OR REPLACE FUNCTION public.trade_get_workspace_data(p_org_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'NOT_ORG_MEMBER';
    END IF;

    RETURN jsonb_build_object(
        'partners', COALESCE((
            SELECT jsonb_agg(to_jsonb(p) ORDER BY p.created_at DESC)
            FROM public.partners p WHERE p.organization_id = p_org_id AND p.active
        ), '[]'::JSONB),
        'items', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', i.id, 'sku', i.sku, 'name_ar', i.name_ar, 'item_type', i.item_type,
                'sale_price', i.sale_price, 'purchase_price', i.purchase_price, 'avg_cost', i.avg_cost,
                'track_serial', i.track_serial, 'reorder_level', i.reorder_level,
                'qty_on_hand', COALESCE((SELECT SUM(m.qty_delta) FROM public.stock_movements m WHERE m.item_id = i.id), 0)
            ) ORDER BY i.created_at DESC)
            FROM public.items i WHERE i.organization_id = p_org_id AND i.active
        ), '[]'::JSONB),
        'sales_invoices', COALESCE((
            SELECT jsonb_agg(to_jsonb(s) ORDER BY s.invoice_date DESC, s.created_at DESC)
            FROM (SELECT * FROM public.sales_invoices WHERE organization_id = p_org_id ORDER BY invoice_date DESC, created_at DESC LIMIT 40) s
        ), '[]'::JSONB),
        'purchase_invoices', COALESCE((
            SELECT jsonb_agg(to_jsonb(p) ORDER BY p.invoice_date DESC, p.created_at DESC)
            FROM (SELECT * FROM public.purchase_invoices WHERE organization_id = p_org_id ORDER BY invoice_date DESC, created_at DESC LIMIT 40) p
        ), '[]'::JSONB)
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.purchase_post_invoice(UUID, UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.trade_get_workspace_data(UUID) TO authenticated;

COMMIT;
