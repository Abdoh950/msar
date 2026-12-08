-- =====================================================================
-- MASAR | مسار — Migration 002: Double-Entry Accounting Engine
-- =====================================================================
BEGIN;

-- 1) دليل الحسابات (Chart of Accounts)
CREATE TABLE IF NOT EXISTS public.accounts (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    parent_id       UUID REFERENCES public.accounts(id) ON DELETE RESTRICT,
    code            TEXT NOT NULL,
    name_ar         TEXT NOT NULL,
    name_en         TEXT NOT NULL DEFAULT '',
    account_type    TEXT NOT NULL CHECK (account_type IN ('asset','liability','equity','revenue','cogs','expense')),
    normal_balance  TEXT NOT NULL CHECK (normal_balance IN ('debit','credit')),
    is_group        BOOLEAN NOT NULL DEFAULT FALSE,
    is_system       BOOLEAN NOT NULL DEFAULT FALSE,
    system_code     TEXT, -- cash_default | bank_default | ar_control | ap_control | inventory | sales | cogs | vat_payable | retained_earnings
    currency_code   TEXT,
    active          BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, code)
);

CREATE INDEX IF NOT EXISTS accounts_org_type_idx ON public.accounts(organization_id, account_type);
CREATE INDEX IF NOT EXISTS accounts_org_syscode_idx ON public.accounts(organization_id, system_code) WHERE system_code IS NOT NULL;

-- 2) السنوات والفترات المالية
CREATE TABLE IF NOT EXISTS public.fiscal_years (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    name            TEXT NOT NULL,
    start_date      DATE NOT NULL,
    end_date        DATE NOT NULL,
    status          TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK (end_date >= start_date)
);

CREATE TABLE IF NOT EXISTS public.accounting_periods (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    fiscal_year_id  UUID NOT NULL REFERENCES public.fiscal_years(id) ON DELETE CASCADE,
    period_number   SMALLINT NOT NULL CHECK (period_number BETWEEN 1 AND 12),
    name            TEXT NOT NULL,
    start_date      DATE NOT NULL,
    end_date        DATE NOT NULL,
    status          TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','closed')),
    UNIQUE (fiscal_year_id, period_number)
);

-- 3) مراكز التكلفة
CREATE TABLE IF NOT EXISTS public.cost_centers (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    code            TEXT NOT NULL,
    name_ar         TEXT NOT NULL,
    active          BOOLEAN NOT NULL DEFAULT TRUE,
    UNIQUE (organization_id, code)
);

-- 4) القيود اليومية (رأس القيد + السطور)
CREATE TABLE IF NOT EXISTS public.journal_entries (
    id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id   UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id         UUID REFERENCES public.branches(id) ON DELETE RESTRICT,
    entry_number      TEXT NOT NULL,
    entry_date        DATE NOT NULL DEFAULT CURRENT_DATE,
    entry_type        TEXT NOT NULL DEFAULT 'manual'
                          CHECK (entry_type IN ('manual','opening','adjustment','closing','reversal','auto')),
    source_type       TEXT NOT NULL DEFAULT 'manual',
    source_id         UUID,
    memo              TEXT NOT NULL DEFAULT '',
    status            TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted','reversed')),
    reversed_entry_id UUID REFERENCES public.journal_entries(id),
    idempotency_key   TEXT,
    created_by        UUID REFERENCES auth.users(id),
    posted_by         UUID REFERENCES auth.users(id),
    posted_at         TIMESTAMPTZ,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, entry_number)
);

CREATE UNIQUE INDEX IF NOT EXISTS je_org_idempotency_uidx
    ON public.journal_entries(organization_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;
CREATE INDEX IF NOT EXISTS je_org_date_idx ON public.journal_entries(organization_id, entry_date DESC, status);

CREATE TABLE IF NOT EXISTS public.journal_entry_lines (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    journal_entry_id UUID NOT NULL REFERENCES public.journal_entries(id) ON DELETE CASCADE,
    line_no          INTEGER NOT NULL DEFAULT 1,
    account_id       UUID NOT NULL REFERENCES public.accounts(id) ON DELETE RESTRICT,
    partner_id       UUID,
    cost_center_id   UUID REFERENCES public.cost_centers(id) ON DELETE SET NULL,
    description      TEXT NOT NULL DEFAULT '',
    currency_code    TEXT NOT NULL DEFAULT 'YER',
    exchange_rate    NUMERIC(18,6) NOT NULL DEFAULT 1 CHECK (exchange_rate > 0),
    debit_orig       NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (debit_orig >= 0),
    credit_orig      NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (credit_orig >= 0),
    debit_base       NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (debit_base >= 0),
    credit_base      NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (credit_base >= 0),
    CHECK (NOT (debit_base > 0 AND credit_base > 0)),
    CHECK (debit_base > 0 OR credit_base > 0)
);

CREATE INDEX IF NOT EXISTS jel_entry_idx ON public.journal_entry_lines(journal_entry_id);
CREATE INDEX IF NOT EXISTS jel_org_account_idx ON public.journal_entry_lines(organization_id, account_id);

-- 5) منع تعديل أو حذف القيد المرحّل أو سطوره
CREATE OR REPLACE FUNCTION public.acc_guard_posted_journal()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF OLD.status <> 'draft' THEN
            RAISE EXCEPTION 'CANNOT_DELETE_POSTED_JOURNAL';
        END IF;
        RETURN OLD;
    END IF;
    IF OLD.status = 'posted' AND NEW.status <> 'reversed' THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_POSTED_JOURNAL';
    END IF;
    IF OLD.status = 'reversed' THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_REVERSED_JOURNAL';
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS acc_guard_posted_je_trg ON public.journal_entries;
CREATE TRIGGER acc_guard_posted_je_trg
    BEFORE UPDATE OR DELETE ON public.journal_entries
    FOR EACH ROW EXECUTE FUNCTION public.acc_guard_posted_journal();

CREATE OR REPLACE FUNCTION public.acc_guard_posted_lines()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE v_status TEXT;
BEGIN
    SELECT status INTO v_status FROM public.journal_entries
    WHERE id = COALESCE(NEW.journal_entry_id, OLD.journal_entry_id);
    IF v_status <> 'draft' THEN
        RAISE EXCEPTION 'CANNOT_MODIFY_LINES_OF_POSTED_JOURNAL';
    END IF;
    RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS acc_guard_posted_jel_trg ON public.journal_entry_lines;
CREATE TRIGGER acc_guard_posted_jel_trg
    BEFORE INSERT OR UPDATE OR DELETE ON public.journal_entry_lines
    FOR EACH ROW EXECUTE FUNCTION public.acc_guard_posted_lines();

-- 6) تهيئة دليل الحسابات الافتراضي للمؤسسة
CREATE OR REPLACE FUNCTION public.acc_seed_default_coa(p_org_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_assets UUID; v_liab UUID; v_eq UUID; v_rev UUID; v_cogs UUID; v_exp UUID;
BEGIN
    IF EXISTS (SELECT 1 FROM public.accounts WHERE organization_id = p_org_id) THEN
        RETURN;
    END IF;

    INSERT INTO public.accounts (organization_id, code, name_ar, name_en, account_type, normal_balance, is_group, is_system)
    VALUES (p_org_id, '1', 'الأصول', 'Assets', 'asset', 'debit', TRUE, TRUE) RETURNING id INTO v_assets;
    INSERT INTO public.accounts (organization_id, code, name_ar, name_en, account_type, normal_balance, is_group, is_system)
    VALUES (p_org_id, '2', 'الالتزامات', 'Liabilities', 'liability', 'credit', TRUE, TRUE) RETURNING id INTO v_liab;
    INSERT INTO public.accounts (organization_id, code, name_ar, name_en, account_type, normal_balance, is_group, is_system)
    VALUES (p_org_id, '3', 'حقوق الملكية', 'Equity', 'equity', 'credit', TRUE, TRUE) RETURNING id INTO v_eq;
    INSERT INTO public.accounts (organization_id, code, name_ar, name_en, account_type, normal_balance, is_group, is_system)
    VALUES (p_org_id, '4', 'الإيرادات', 'Revenue', 'revenue', 'credit', TRUE, TRUE) RETURNING id INTO v_rev;
    INSERT INTO public.accounts (organization_id, code, name_ar, name_en, account_type, normal_balance, is_group, is_system)
    VALUES (p_org_id, '5', 'تكلفة المبيعات', 'Cost of Goods Sold', 'cogs', 'debit', TRUE, TRUE) RETURNING id INTO v_cogs;
    INSERT INTO public.accounts (organization_id, code, name_ar, name_en, account_type, normal_balance, is_group, is_system)
    VALUES (p_org_id, '6', 'المصروفات', 'Expenses', 'expense', 'debit', TRUE, TRUE) RETURNING id INTO v_exp;

    INSERT INTO public.accounts (organization_id, parent_id, code, name_ar, name_en, account_type, normal_balance, is_group, is_system, system_code) VALUES
        (p_org_id, v_assets, '1101', 'الصندوق الرئيسي',     'Main Cash',           'asset',     'debit',  FALSE, TRUE, 'cash_default'),
        (p_org_id, v_assets, '1102', 'البنك',               'Bank Account',        'asset',     'debit',  FALSE, TRUE, 'bank_default'),
        (p_org_id, v_assets, '1201', 'ذمم العملاء',         'Accounts Receivable', 'asset',     'debit',  FALSE, TRUE, 'ar_control'),
        (p_org_id, v_assets, '1301', 'المخزون',             'Inventory',           'asset',     'debit',  FALSE, TRUE, 'inventory'),
        (p_org_id, v_liab,   '2101', 'ذمم الموردين',        'Accounts Payable',    'liability', 'credit', FALSE, TRUE, 'ap_control'),
        (p_org_id, v_liab,   '2201', 'ضريبة القيمة المضافة','VAT Payable',         'liability', 'credit', FALSE, TRUE, 'vat_payable'),
        (p_org_id, v_eq,     '3101', 'رأس المال',           'Capital',             'equity',    'credit', FALSE, TRUE, 'capital'),
        (p_org_id, v_eq,     '3201', 'الأرباح المبقاة',     'Retained Earnings',   'equity',    'credit', FALSE, TRUE, 'retained_earnings'),
        (p_org_id, v_rev,    '4101', 'إيرادات المبيعات',    'Sales Revenue',       'revenue',   'credit', FALSE, TRUE, 'sales'),
        (p_org_id, v_rev,    '4201', 'إيرادات أخرى',        'Other Income',        'revenue',   'credit', FALSE, TRUE, 'other_income'),
        (p_org_id, v_cogs,   '5101', 'تكلفة البضاعة المباعة','COGS',               'cogs',      'debit',  FALSE, TRUE, 'cogs'),
        (p_org_id, v_exp,    '6101', 'مصروفات تشغيلية',     'Operating Expenses',  'expense',   'debit',  FALSE, TRUE, 'operating_expense'),
        (p_org_id, v_exp,    '6201', 'فروقات العملة',       'FX Gain/Loss',        'expense',   'debit',  FALSE, TRUE, 'fx_diff');
END;
$$;

-- 7) محرك الترحيل المحاسبي (acc_*)
CREATE OR REPLACE FUNCTION public.acc_validate_journal(p_journal_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_je        public.journal_entries%ROWTYPE;
    v_debit     NUMERIC(18,2);
    v_credit    NUMERIC(18,2);
    v_cnt       INTEGER;
    v_has_group BOOLEAN;
    v_closed    BOOLEAN;
BEGIN
    SELECT * INTO v_je FROM public.journal_entries WHERE id = p_journal_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'JOURNAL_NOT_FOUND'; END IF;

    SELECT COUNT(*), COALESCE(SUM(debit_base), 0), COALESCE(SUM(credit_base), 0)
    INTO v_cnt, v_debit, v_credit
    FROM public.journal_entry_lines
    WHERE journal_entry_id = p_journal_id;

    IF v_cnt < 2 THEN RAISE EXCEPTION 'JOURNAL_REQUIRES_AT_LEAST_TWO_LINES'; END IF;
    IF v_debit <= 0 OR v_debit <> v_credit THEN RAISE EXCEPTION 'JOURNAL_UNBALANCED'; END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.journal_entry_lines l
        JOIN public.accounts a ON a.id = l.account_id
        WHERE l.journal_entry_id = p_journal_id AND (a.is_group = TRUE OR a.active = FALSE OR a.organization_id <> v_je.organization_id)
    ) INTO v_has_group;
    IF v_has_group THEN RAISE EXCEPTION 'INVALID_OR_GROUP_ACCOUNT_IN_JOURNAL'; END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.accounting_periods ap
        WHERE ap.organization_id = v_je.organization_id
          AND v_je.entry_date BETWEEN ap.start_date AND ap.end_date
          AND ap.status = 'closed'
    ) INTO v_closed;
    IF v_closed THEN RAISE EXCEPTION 'ACCOUNTING_PERIOD_CLOSED'; END IF;

    RETURN jsonb_build_object('valid', TRUE, 'debit', v_debit, 'credit', v_credit, 'lines', v_cnt);
END;
$$;

CREATE OR REPLACE FUNCTION public.acc_create_journal_draft(
    p_org_id          UUID,
    p_entry_date      DATE,
    p_memo            TEXT,
    p_lines           JSONB,
    p_entry_type      TEXT DEFAULT 'manual',
    p_source_type     TEXT DEFAULT 'manual',
    p_source_id       UUID DEFAULT NULL,
    p_branch_id       UUID DEFAULT NULL,
    p_idempotency_key TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_je_id UUID;
    v_num   TEXT;
    v_line  JSONB;
    v_idx   INTEGER := 0;
BEGIN
    IF NOT public.masar_has_permission(p_org_id, 'accounts.write') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;

    IF p_idempotency_key IS NOT NULL THEN
        SELECT id INTO v_je_id FROM public.journal_entries
        WHERE organization_id = p_org_id AND idempotency_key = p_idempotency_key;
        IF FOUND THEN RETURN v_je_id; END IF;
    END IF;

    v_num := public.masar_next_number(p_org_id, 'journal_entry', 'JV-');

    INSERT INTO public.journal_entries (
        organization_id, branch_id, entry_number, entry_date, entry_type,
        source_type, source_id, memo, status, idempotency_key, created_by
    ) VALUES (
        p_org_id, p_branch_id, v_num, COALESCE(p_entry_date, CURRENT_DATE), p_entry_type,
        p_source_type, p_source_id, COALESCE(p_memo, ''), 'draft', p_idempotency_key, auth.uid()
    ) RETURNING id INTO v_je_id;

    FOR v_line IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
        v_idx := v_idx + 1;
        INSERT INTO public.journal_entry_lines (
            organization_id, journal_entry_id, line_no, account_id, partner_id, cost_center_id,
            description, currency_code, exchange_rate, debit_orig, credit_orig, debit_base, credit_base
        ) VALUES (
            p_org_id, v_je_id, v_idx,
            (v_line->>'account_id')::UUID,
            NULLIF(v_line->>'partner_id','')::UUID,
            NULLIF(v_line->>'cost_center_id','')::UUID,
            COALESCE(v_line->>'description',''),
            COALESCE(v_line->>'currency_code','YER'),
            COALESCE((v_line->>'exchange_rate')::NUMERIC, 1),
            COALESCE((v_line->>'debit_orig')::NUMERIC, COALESCE((v_line->>'debit_base')::NUMERIC, 0)),
            COALESCE((v_line->>'credit_orig')::NUMERIC, COALESCE((v_line->>'credit_base')::NUMERIC, 0)),
            round(COALESCE((v_line->>'debit_base')::NUMERIC, 0), 2),
            round(COALESCE((v_line->>'credit_base')::NUMERIC, 0), 2)
        );
    END LOOP;

    RETURN v_je_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.acc_post_journal(p_journal_id UUID)
RETURNS public.journal_entries
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_je public.journal_entries%ROWTYPE;
BEGIN
    SELECT * INTO v_je FROM public.journal_entries WHERE id = p_journal_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'JOURNAL_NOT_FOUND'; END IF;
    IF NOT public.masar_has_permission(v_je.organization_id, 'accounts.post') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF v_je.status = 'posted' THEN RETURN v_je; END IF;
    IF v_je.status <> 'draft' THEN RAISE EXCEPTION 'JOURNAL_NOT_DRAFT'; END IF;

    PERFORM public.acc_validate_journal(p_journal_id);

    UPDATE public.journal_entries
    SET status = 'posted', posted_by = auth.uid(), posted_at = now()
    WHERE id = p_journal_id
    RETURNING * INTO v_je;

    RETURN v_je;
END;
$$;

CREATE OR REPLACE FUNCTION public.acc_reverse_journal(p_journal_id UUID, p_reverse_date DATE DEFAULT CURRENT_DATE, p_memo TEXT DEFAULT NULL)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_orig   public.journal_entries%ROWTYPE;
    v_rev_id UUID;
    v_num    TEXT;
BEGIN
    SELECT * INTO v_orig FROM public.journal_entries WHERE id = p_journal_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'JOURNAL_NOT_FOUND'; END IF;
    IF NOT public.masar_has_permission(v_orig.organization_id, 'accounts.post') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF v_orig.status <> 'posted' THEN RAISE EXCEPTION 'ONLY_POSTED_JOURNAL_CAN_BE_REVERSED'; END IF;

    v_num := public.masar_next_number(v_orig.organization_id, 'journal_entry', 'JV-');

    INSERT INTO public.journal_entries (
        organization_id, branch_id, entry_number, entry_date, entry_type,
        source_type, source_id, memo, status, created_by, posted_by, posted_at
    ) VALUES (
        v_orig.organization_id, v_orig.branch_id, v_num, COALESCE(p_reverse_date, CURRENT_DATE), 'reversal',
        'reversal', v_orig.id, COALESCE(p_memo, 'قيد عكسي لـ ' || v_orig.entry_number),
        'posted', auth.uid(), auth.uid(), now()
    ) RETURNING id INTO v_rev_id;

    INSERT INTO public.journal_entry_lines (
        organization_id, journal_entry_id, line_no, account_id, partner_id, cost_center_id,
        description, currency_code, exchange_rate, debit_orig, credit_orig, debit_base, credit_base
    )
    SELECT
        organization_id, v_rev_id, line_no, account_id, partner_id, cost_center_id,
        'عكس: ' || description, currency_code, exchange_rate, credit_orig, debit_orig, credit_base, debit_base
    FROM public.journal_entry_lines
    WHERE journal_entry_id = p_journal_id;

    UPDATE public.journal_entries
    SET status = 'reversed', reversed_entry_id = v_rev_id
    WHERE id = p_journal_id;

    RETURN v_rev_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.acc_get_trial_balance(p_org_id UUID, p_from DATE DEFAULT NULL, p_to DATE DEFAULT NULL)
RETURNS TABLE (
    account_id UUID, code TEXT, name_ar TEXT, account_type TEXT,
    total_debit NUMERIC(18,2), total_credit NUMERIC(18,2), balance NUMERIC(18,2)
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT
        a.id, a.code, a.name_ar, a.account_type,
        COALESCE(SUM(l.debit_base), 0)::NUMERIC(18,2) AS total_debit,
        COALESCE(SUM(l.credit_base), 0)::NUMERIC(18,2) AS total_credit,
        COALESCE(SUM(l.debit_base - l.credit_base), 0)::NUMERIC(18,2) AS balance
    FROM public.accounts a
    LEFT JOIN public.journal_entry_lines l ON l.account_id = a.id
    LEFT JOIN public.journal_entries j ON j.id = l.journal_entry_id
        AND j.status = 'posted'
        AND (p_from IS NULL OR j.entry_date >= p_from)
        AND (p_to IS NULL OR j.entry_date <= p_to)
    WHERE a.organization_id = p_org_id
      AND NOT a.is_group
      AND public.masar_is_org_member(p_org_id)
    GROUP BY a.id, a.code, a.name_ar, a.account_type
    ORDER BY a.code;
$$;

-- 8) RLS
ALTER TABLE public.accounts            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fiscal_years        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_periods  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cost_centers        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_entries     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_entry_lines ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS accounts_select ON public.accounts;
CREATE POLICY accounts_select ON public.accounts FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS accounts_write ON public.accounts;
CREATE POLICY accounts_write ON public.accounts FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'accounts.write')) WITH CHECK (public.masar_has_permission(organization_id, 'accounts.write'));

DROP POLICY IF EXISTS fy_select ON public.fiscal_years;
CREATE POLICY fy_select ON public.fiscal_years FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS fy_write ON public.fiscal_years;
CREATE POLICY fy_write ON public.fiscal_years FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));

DROP POLICY IF EXISTS ap_select ON public.accounting_periods;
CREATE POLICY ap_select ON public.accounting_periods FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS ap_write ON public.accounting_periods;
CREATE POLICY ap_write ON public.accounting_periods FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'accounts.post')) WITH CHECK (public.masar_has_permission(organization_id, 'accounts.post'));

DROP POLICY IF EXISTS cc_select ON public.cost_centers;
CREATE POLICY cc_select ON public.cost_centers FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS cc_write ON public.cost_centers;
CREATE POLICY cc_write ON public.cost_centers FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'accounts.write')) WITH CHECK (public.masar_has_permission(organization_id, 'accounts.write'));

DROP POLICY IF EXISTS je_select ON public.journal_entries;
CREATE POLICY je_select ON public.journal_entries FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS je_insert ON public.journal_entries;
CREATE POLICY je_insert ON public.journal_entries FOR INSERT TO authenticated WITH CHECK (public.masar_has_permission(organization_id, 'accounts.write'));
DROP POLICY IF EXISTS je_update ON public.journal_entries;
CREATE POLICY je_update ON public.journal_entries FOR UPDATE TO authenticated USING (public.masar_has_permission(organization_id, 'accounts.write')) WITH CHECK (public.masar_has_permission(organization_id, 'accounts.write'));
DROP POLICY IF EXISTS je_delete ON public.journal_entries;
CREATE POLICY je_delete ON public.journal_entries FOR DELETE TO authenticated USING (public.masar_has_permission(organization_id, 'accounts.write') AND status = 'draft');

DROP POLICY IF EXISTS jel_select ON public.journal_entry_lines;
CREATE POLICY jel_select ON public.journal_entry_lines FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS jel_write ON public.journal_entry_lines;
CREATE POLICY jel_write ON public.journal_entry_lines FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'accounts.write')) WITH CHECK (public.masar_has_permission(organization_id, 'accounts.write'));

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
    public.accounts, public.fiscal_years, public.accounting_periods,
    public.cost_centers, public.journal_entries, public.journal_entry_lines
TO authenticated;

GRANT EXECUTE ON FUNCTION public.acc_seed_default_coa(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_validate_journal(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_create_journal_draft(UUID,DATE,TEXT,JSONB,TEXT,TEXT,UUID,UUID,TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_post_journal(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_reverse_journal(UUID,DATE,TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.acc_get_trial_balance(UUID,DATE,DATE) TO authenticated;

COMMIT;
