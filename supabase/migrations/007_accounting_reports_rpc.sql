-- =====================================================================
-- MASAR | مسار — Migration 007: General Ledger, Period Close & Accounting Workspace
-- =====================================================================
BEGIN;

CREATE OR REPLACE FUNCTION public.acc_get_account_ledger(
    p_org_id     UUID,
    p_account_id UUID,
    p_from       DATE DEFAULT NULL,
    p_to         DATE DEFAULT NULL
)
RETURNS TABLE (
    journal_id   UUID,
    entry_number TEXT,
    entry_date   DATE,
    entry_type   TEXT,
    memo         TEXT,
    description  TEXT,
    debit_base   NUMERIC(18,2),
    credit_base  NUMERIC(18,2),
    running_bal  NUMERIC(18,2)
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT
        j.id AS journal_id,
        j.entry_number,
        j.entry_date,
        j.entry_type,
        j.memo,
        l.description,
        l.debit_base,
        l.credit_base,
        SUM(l.debit_base - l.credit_base) OVER (ORDER BY j.entry_date, j.created_at, l.line_no)::NUMERIC(18,2) AS running_bal
    FROM public.journal_entry_lines l
    JOIN public.journal_entries j ON j.id = l.journal_entry_id
    WHERE j.organization_id = p_org_id
      AND l.account_id = p_account_id
      AND j.status = 'posted'
      AND public.masar_is_org_member(p_org_id)
      AND (p_from IS NULL OR j.entry_date >= p_from)
      AND (p_to IS NULL OR j.entry_date <= p_to)
    ORDER BY j.entry_date, j.created_at, l.line_no;
$$;

CREATE OR REPLACE FUNCTION public.acc_close_period(p_period_id UUID)
RETURNS public.accounting_periods
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_p public.accounting_periods%ROWTYPE;
BEGIN
    SELECT * INTO v_p FROM public.accounting_periods WHERE id = p_period_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PERIOD_NOT_FOUND'; END IF;
    IF NOT public.masar_has_permission(v_p.organization_id, 'accounts.post') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    UPDATE public.accounting_periods SET status = 'closed' WHERE id = p_period_id RETURNING * INTO v_p;
    RETURN v_p;
END;
$$;

CREATE OR REPLACE FUNCTION public.acc_get_workspace_data(p_org_id UUID)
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
        'accounts', COALESCE((
            SELECT jsonb_agg(to_jsonb(a) ORDER BY a.code)
            FROM public.accounts a WHERE a.organization_id = p_org_id
        ), '[]'::JSONB),
        'journals', COALESCE((
            SELECT jsonb_agg(jsonb_build_object(
                'id', j.id, 'entry_number', j.entry_number, 'entry_date', j.entry_date,
                'entry_type', j.entry_type, 'memo', j.memo, 'status', j.status,
                'total_debit', COALESCE((SELECT SUM(l.debit_base) FROM public.journal_entry_lines l WHERE l.journal_entry_id = j.id), 0),
                'total_credit', COALESCE((SELECT SUM(l.credit_base) FROM public.journal_entry_lines l WHERE l.journal_entry_id = j.id), 0)
            ) ORDER BY j.entry_date DESC, j.created_at DESC)
            FROM (SELECT * FROM public.journal_entries WHERE organization_id = p_org_id ORDER BY entry_date DESC, created_at DESC LIMIT 60) j
        ), '[]'::JSONB),
        'periods', COALESCE((
            SELECT jsonb_agg(to_jsonb(ap) ORDER BY ap.start_date)
            FROM public.accounting_periods ap WHERE ap.organization_id = p_org_id
        ), '[]'::JSONB)
    );
END;
$$;

GRANT EXECUTE ON FUNCTION public.acc_get_account_ledger(UUID,UUID,DATE,DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_close_period(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_get_workspace_data(UUID) TO authenticated;

COMMIT;
