-- =====================================================================
-- MASAR | مسار — Migration 003: Partners, Inventory (MWA), Cash, Sales & Purchases
-- =====================================================================
BEGIN;

-- 1) الأطراف الموحدة (عملاء / موردون / كلاهما)
CREATE TABLE IF NOT EXISTS public.partners (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    code            TEXT NOT NULL DEFAULT '',
    name            TEXT NOT NULL,
    partner_type    TEXT NOT NULL DEFAULT 'customer' CHECK (partner_type IN ('customer','supplier','both')),
    phone           TEXT NOT NULL DEFAULT '',
    email           TEXT NOT NULL DEFAULT '',
    address         TEXT NOT NULL DEFAULT '',
    tax_number      TEXT NOT NULL DEFAULT '',
    credit_limit    NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (credit_limit >= 0),
    note            TEXT NOT NULL DEFAULT '',
    active          BOOLEAN NOT NULL DEFAULT TRUE,
    legacy_person_id UUID,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS partners_org_type_idx ON public.partners(organization_id, partner_type) WHERE active;
CREATE UNIQUE INDEX IF NOT EXISTS partners_legacy_uidx ON public.partners(organization_id, legacy_person_id) WHERE legacy_person_id IS NOT NULL;

-- 2) المخزون والأصناف (Moving Weighted Average)
CREATE TABLE IF NOT EXISTS public.item_categories (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    name_ar         TEXT NOT NULL,
    parent_id       UUID REFERENCES public.item_categories(id) ON DELETE SET NULL
);

CREATE TABLE IF NOT EXISTS public.units (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    code            TEXT NOT NULL,
    name_ar         TEXT NOT NULL,
    UNIQUE (organization_id, code)
);

CREATE TABLE IF NOT EXISTS public.items (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    category_id      UUID REFERENCES public.item_categories(id) ON DELETE SET NULL,
    unit_id          UUID REFERENCES public.units(id) ON DELETE SET NULL,
    sku              TEXT NOT NULL,
    barcode          TEXT NOT NULL DEFAULT '',
    name_ar          TEXT NOT NULL,
    item_type        TEXT NOT NULL DEFAULT 'product' CHECK (item_type IN ('product','service')),
    track_serial     BOOLEAN NOT NULL DEFAULT FALSE,
    sale_price       NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (sale_price >= 0),
    purchase_price   NUMERIC(18,2) NOT NULL DEFAULT 0 CHECK (purchase_price >= 0),
    avg_cost         NUMERIC(18,4) NOT NULL DEFAULT 0 CHECK (avg_cost >= 0),
    reorder_level    NUMERIC(18,3) NOT NULL DEFAULT 0 CHECK (reorder_level >= 0),
    active           BOOLEAN NOT NULL DEFAULT TRUE,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, sku)
);

CREATE TABLE IF NOT EXISTS public.stock_movements (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    warehouse_id    UUID NOT NULL REFERENCES public.warehouses(id) ON DELETE RESTRICT,
    item_id         UUID NOT NULL REFERENCES public.items(id) ON DELETE RESTRICT,
    movement_type   TEXT NOT NULL CHECK (movement_type IN ('purchase_in','sale_out','sale_return_in','purchase_return_out','transfer_in','transfer_out','adjustment_in','adjustment_out','opening')),
    qty_delta       NUMERIC(18,3) NOT NULL CHECK (qty_delta <> 0),
    unit_cost       NUMERIC(18,4) NOT NULL DEFAULT 0 CHECK (unit_cost >= 0),
    total_cost      NUMERIC(18,2) NOT NULL DEFAULT 0,
    serial_number   TEXT,
    source_type     TEXT NOT NULL,
    source_id       UUID NOT NULL,
    movement_date   TIMESTAMPTZ NOT NULL DEFAULT now(),
    created_by      UUID REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS stock_mv_item_wh_idx ON public.stock_movements(organization_id, item_id, warehouse_id);

-- 3) الصناديق والبنوك وسندات القبض والصرف
CREATE TABLE IF NOT EXISTS public.cash_accounts (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id       UUID REFERENCES public.branches(id) ON DELETE SET NULL,
    account_id      UUID NOT NULL REFERENCES public.accounts(id) ON DELETE RESTRICT,
    name_ar         TEXT NOT NULL,
    kind            TEXT NOT NULL DEFAULT 'cash' CHECK (kind IN ('cash','bank')),
    currency_code   TEXT NOT NULL DEFAULT 'YER',
    bank_name       TEXT NOT NULL DEFAULT '',
    account_number  TEXT NOT NULL DEFAULT '',
    active          BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.payment_vouchers (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id        UUID REFERENCES public.branches(id) ON DELETE RESTRICT,
    voucher_number   TEXT NOT NULL,
    voucher_type     TEXT NOT NULL CHECK (voucher_type IN ('receipt','payment','transfer')),
    voucher_date     DATE NOT NULL DEFAULT CURRENT_DATE,
    cash_account_id  UUID NOT NULL REFERENCES public.cash_accounts(id) ON DELETE RESTRICT,
    to_cash_acct_id  UUID REFERENCES public.cash_accounts(id) ON DELETE RESTRICT,
    partner_id       UUID REFERENCES public.partners(id) ON DELETE RESTRICT,
    counter_acct_id  UUID REFERENCES public.accounts(id) ON DELETE RESTRICT,
    currency_code    TEXT NOT NULL DEFAULT 'YER',
    exchange_rate    NUMERIC(18,6) NOT NULL DEFAULT 1 CHECK (exchange_rate > 0),
    amount           NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    amount_base      NUMERIC(18,2) NOT NULL CHECK (amount_base > 0),
    note             TEXT NOT NULL DEFAULT '',
    status           TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted','cancelled')),
    journal_entry_id UUID REFERENCES public.journal_entries(id),
    idempotency_key  TEXT,
    created_by       UUID REFERENCES auth.users(id),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, voucher_number)
);
CREATE UNIQUE INDEX IF NOT EXISTS pv_org_idemp_uidx ON public.payment_vouchers(organization_id, idempotency_key) WHERE idempotency_key IS NOT NULL;

-- 4) فواتير المبيعات والمشتريات
CREATE TABLE IF NOT EXISTS public.sales_invoices (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id        UUID NOT NULL REFERENCES public.branches(id) ON DELETE RESTRICT,
    warehouse_id     UUID NOT NULL REFERENCES public.warehouses(id) ON DELETE RESTRICT,
    partner_id       UUID REFERENCES public.partners(id) ON DELETE RESTRICT,
    invoice_number   TEXT NOT NULL,
    doc_type         TEXT NOT NULL DEFAULT 'invoice' CHECK (doc_type IN ('quote','invoice','return')),
    payment_mode     TEXT NOT NULL DEFAULT 'cash' CHECK (payment_mode IN ('cash','credit','partial')),
    invoice_date     DATE NOT NULL DEFAULT CURRENT_DATE,
    due_date         DATE,
    currency_code    TEXT NOT NULL DEFAULT 'YER',
    exchange_rate    NUMERIC(18,6) NOT NULL DEFAULT 1 CHECK (exchange_rate > 0),
    subtotal         NUMERIC(18,2) NOT NULL DEFAULT 0,
    discount_amount  NUMERIC(18,2) NOT NULL DEFAULT 0,
    tax_amount       NUMERIC(18,2) NOT NULL DEFAULT 0,
    total_amount     NUMERIC(18,2) NOT NULL DEFAULT 0,
    paid_amount      NUMERIC(18,2) NOT NULL DEFAULT 0,
    status           TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted','cancelled')),
    journal_entry_id UUID REFERENCES public.journal_entries(id),
    idempotency_key  TEXT,
    note             TEXT NOT NULL DEFAULT '',
    created_by       UUID REFERENCES auth.users(id),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, invoice_number)
);
CREATE UNIQUE INDEX IF NOT EXISTS si_org_idemp_uidx ON public.sales_invoices(organization_id, idempotency_key) WHERE idempotency_key IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.sales_invoice_lines (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    invoice_id      UUID NOT NULL REFERENCES public.sales_invoices(id) ON DELETE CASCADE,
    item_id         UUID REFERENCES public.items(id) ON DELETE RESTRICT,
    description     TEXT NOT NULL DEFAULT '',
    qty             NUMERIC(18,3) NOT NULL CHECK (qty > 0),
    unit_price      NUMERIC(18,2) NOT NULL CHECK (unit_price >= 0),
    discount        NUMERIC(18,2) NOT NULL DEFAULT 0,
    tax_rate        NUMERIC(6,2) NOT NULL DEFAULT 0,
    line_total      NUMERIC(18,2) NOT NULL CHECK (line_total >= 0),
    cost_total      NUMERIC(18,2) NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS public.purchase_invoices (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id  UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id        UUID NOT NULL REFERENCES public.branches(id) ON DELETE RESTRICT,
    warehouse_id     UUID NOT NULL REFERENCES public.warehouses(id) ON DELETE RESTRICT,
    partner_id       UUID NOT NULL REFERENCES public.partners(id) ON DELETE RESTRICT,
    invoice_number   TEXT NOT NULL,
    doc_type         TEXT NOT NULL DEFAULT 'invoice' CHECK (doc_type IN ('order','invoice','return')),
    payment_mode     TEXT NOT NULL DEFAULT 'credit' CHECK (payment_mode IN ('cash','credit','partial')),
    invoice_date     DATE NOT NULL DEFAULT CURRENT_DATE,
    due_date         DATE,
    currency_code    TEXT NOT NULL DEFAULT 'YER',
    exchange_rate    NUMERIC(18,6) NOT NULL DEFAULT 1 CHECK (exchange_rate > 0),
    subtotal         NUMERIC(18,2) NOT NULL DEFAULT 0,
    discount_amount  NUMERIC(18,2) NOT NULL DEFAULT 0,
    tax_amount       NUMERIC(18,2) NOT NULL DEFAULT 0,
    total_amount     NUMERIC(18,2) NOT NULL DEFAULT 0,
    paid_amount      NUMERIC(18,2) NOT NULL DEFAULT 0,
    status           TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted','cancelled')),
    journal_entry_id UUID REFERENCES public.journal_entries(id),
    idempotency_key  TEXT,
    note             TEXT NOT NULL DEFAULT '',
    created_by       UUID REFERENCES auth.users(id),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, invoice_number)
);

CREATE TABLE IF NOT EXISTS public.purchase_invoice_lines (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    invoice_id      UUID NOT NULL REFERENCES public.purchase_invoices(id) ON DELETE CASCADE,
    item_id         UUID REFERENCES public.items(id) ON DELETE RESTRICT,
    description     TEXT NOT NULL DEFAULT '',
    qty             NUMERIC(18,3) NOT NULL CHECK (qty > 0),
    unit_cost       NUMERIC(18,2) NOT NULL CHECK (unit_cost >= 0),
    discount        NUMERIC(18,2) NOT NULL DEFAULT 0,
    tax_rate        NUMERIC(6,2) NOT NULL DEFAULT 0,
    line_total      NUMERIC(18,2) NOT NULL CHECK (line_total >= 0)
);

-- 5) دالة ترحيل فاتورة مبيعات ذريًا (مخزون + تكلفة + قيد محاسبي)
CREATE OR REPLACE FUNCTION public.sales_post_invoice(p_invoice_id UUID, p_cash_account_id UUID DEFAULT NULL)
RETURNS public.sales_invoices
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_inv       public.sales_invoices%ROWTYPE;
    v_line      RECORD;
    v_avail     NUMERIC(18,3);
    v_total_cogs NUMERIC(18,2) := 0;
    v_line_cogs NUMERIC(18,2);
    v_ar_acct   UUID;
    v_cash_acct UUID;
    v_sales_acct UUID;
    v_inv_acct  UUID;
    v_cogs_acct UUID;
    v_vat_acct  UUID;
    v_lines     JSONB := '[]'::JSONB;
    v_je_id     UUID;
    v_total_base NUMERIC(18,2);
    v_paid_base  NUMERIC(18,2);
    v_rem_base   NUMERIC(18,2);
BEGIN
    SELECT * INTO v_inv FROM public.sales_invoices WHERE id = p_invoice_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVOICE_NOT_FOUND'; END IF;
    IF NOT public.masar_has_permission(v_inv.organization_id, 'sales.post') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF v_inv.status = 'posted' THEN RETURN v_inv; END IF;
    IF v_inv.status <> 'draft' OR v_inv.doc_type = 'quote' THEN RAISE EXCEPTION 'INVOICE_CANNOT_BE_POSTED'; END IF;

    -- جلب الحسابات النظامية
    SELECT id INTO v_ar_acct    FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'ar_control' LIMIT 1;
    SELECT id INTO v_sales_acct FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'sales' LIMIT 1;
    SELECT id INTO v_inv_acct   FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'inventory' LIMIT 1;
    SELECT id INTO v_cogs_acct  FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'cogs' LIMIT 1;
    SELECT id INTO v_vat_acct   FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'vat_payable' LIMIT 1;

    IF p_cash_account_id IS NOT NULL THEN
        SELECT account_id INTO v_cash_acct FROM public.cash_accounts WHERE id = p_cash_account_id AND organization_id = v_inv.organization_id;
    END IF;
    IF v_cash_acct IS NULL THEN
        SELECT id INTO v_cash_acct FROM public.accounts WHERE organization_id = v_inv.organization_id AND system_code = 'cash_default' LIMIT 1;
    END IF;

    -- خصم المخزون وحساب COGS
    FOR v_line IN
        SELECT l.*, i.item_type, i.avg_cost
        FROM public.sales_invoice_lines l
        LEFT JOIN public.items i ON i.id = l.item_id
        WHERE l.invoice_id = p_invoice_id
    LOOP
        IF v_line.item_id IS NOT NULL AND v_line.item_type = 'product' THEN
            SELECT COALESCE(SUM(qty_delta), 0) INTO v_avail
            FROM public.stock_movements
            WHERE organization_id = v_inv.organization_id AND warehouse_id = v_inv.warehouse_id AND item_id = v_line.item_id;

            IF v_avail < v_line.qty THEN
                RAISE EXCEPTION 'INSUFFICIENT_STOCK';
            END IF;

            v_line_cogs := round(v_line.qty * COALESCE(v_line.avg_cost, 0), 2);
            v_total_cogs := v_total_cogs + v_line_cogs;

            INSERT INTO public.stock_movements (
                organization_id, warehouse_id, item_id, movement_type, qty_delta,
                unit_cost, total_cost, source_type, source_id, created_by
            ) VALUES (
                v_inv.organization_id, v_inv.warehouse_id, v_line.item_id, 'sale_out', -v_line.qty,
                COALESCE(v_line.avg_cost, 0), v_line_cogs, 'sales_invoice', v_inv.id, auth.uid()
            );

            UPDATE public.sales_invoice_lines SET cost_total = v_line_cogs WHERE id = v_line.id;
        END IF;
    END LOOP;

    v_total_base := round(v_inv.total_amount * v_inv.exchange_rate, 2);
    v_paid_base  := round(v_inv.paid_amount * v_inv.exchange_rate, 2);
    v_rem_base   := GREATEST(0, v_total_base - v_paid_base);

    IF v_paid_base > 0 THEN
        v_lines := v_lines || jsonb_build_object('account_id', v_cash_acct, 'debit_base', v_paid_base, 'credit_base', 0, 'description', 'تحصيل فاتورة ' || v_inv.invoice_number);
    END IF;
    IF v_rem_base > 0 THEN
        IF v_inv.partner_id IS NULL THEN RAISE EXCEPTION 'CREDIT_SALE_REQUIRES_PARTNER'; END IF;
        v_lines := v_lines || jsonb_build_object('account_id', v_ar_acct, 'partner_id', v_inv.partner_id, 'debit_base', v_rem_base, 'credit_base', 0, 'description', 'ذمة فاتورة ' || v_inv.invoice_number);
    END IF;
    v_lines := v_lines || jsonb_build_object('account_id', v_sales_acct, 'debit_base', 0, 'credit_base', round((v_inv.total_amount - v_inv.tax_amount) * v_inv.exchange_rate, 2), 'description', 'مبيعات ' || v_inv.invoice_number);
    IF v_inv.tax_amount > 0 THEN
        v_lines := v_lines || jsonb_build_object('account_id', v_vat_acct, 'debit_base', 0, 'credit_base', round(v_inv.tax_amount * v_inv.exchange_rate, 2), 'description', 'ضريبة ' || v_inv.invoice_number);
    END IF;
    IF v_total_cogs > 0 THEN
        v_lines := v_lines || jsonb_build_object('account_id', v_cogs_acct, 'debit_base', v_total_cogs, 'credit_base', 0, 'description', 'تكلفة مبيعات ' || v_inv.invoice_number);
        v_lines := v_lines || jsonb_build_object('account_id', v_inv_acct, 'debit_base', 0, 'credit_base', v_total_cogs, 'description', 'إخراج مخزون ' || v_inv.invoice_number);
    END IF;

    v_je_id := public.acc_create_journal_draft(
        v_inv.organization_id, v_inv.invoice_date, 'قيد فاتورة مبيعات ' || v_inv.invoice_number,
        v_lines, 'auto', 'sales_invoice', v_inv.id, v_inv.branch_id, 'si:' || v_inv.id::TEXT
    );
    PERFORM public.acc_post_journal(v_je_id);

    UPDATE public.sales_invoices
    SET status = 'posted', journal_entry_id = v_je_id
    WHERE id = p_invoice_id
    RETURNING * INTO v_inv;

    RETURN v_inv;
END;
$$;

-- 6) تفعيل RLS على جميع جداول المرحلة
ALTER TABLE public.partners               ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.item_categories        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.units                  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.items                  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stock_movements        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.cash_accounts          ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.payment_vouchers       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales_invoices         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sales_invoice_lines    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_invoices      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_invoice_lines ENABLE ROW LEVEL SECURITY;

DO $$
DECLARE t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY[
        'partners','item_categories','units','items','stock_movements',
        'cash_accounts','payment_vouchers','sales_invoices','sales_invoice_lines',
        'purchase_invoices','purchase_invoice_lines'
    ] LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_org_select', t);
        EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id))', t || '_org_select', t);
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_org_write', t);
        EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (public.masar_is_org_member(organization_id)) WITH CHECK (public.masar_is_org_member(organization_id))', t || '_org_write', t);
    END LOOP;
END $$;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
    public.partners, public.item_categories, public.units, public.items, public.stock_movements,
    public.cash_accounts, public.payment_vouchers, public.sales_invoices, public.sales_invoice_lines,
    public.purchase_invoices, public.purchase_invoice_lines
TO authenticated;

GRANT EXECUTE ON FUNCTION public.sales_post_invoice(UUID, UUID) TO authenticated;

COMMIT;
