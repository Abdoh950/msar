-- =====================================================================
-- MASAR | مسار — Migration 001: Multi-Tenancy, Branches, RBAC & Currencies
-- =====================================================================
BEGIN;

-- 1) المؤسسات (Tenants)
CREATE TABLE IF NOT EXISTS public.organizations (
    id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name               TEXT NOT NULL,
    legal_name         TEXT NOT NULL DEFAULT '',
    tax_number         TEXT NOT NULL DEFAULT '',
    logo_url           TEXT,
    email              TEXT NOT NULL DEFAULT '',
    phone              TEXT NOT NULL DEFAULT '',
    address            TEXT NOT NULL DEFAULT '',
    base_currency      TEXT NOT NULL DEFAULT 'YER',
    fiscal_start_month SMALLINT NOT NULL DEFAULT 1 CHECK (fiscal_start_month BETWEEN 1 AND 12),
    invoice_footer     TEXT NOT NULL DEFAULT 'شكرًا لتعاملكم معنا',
    settings           JSONB NOT NULL DEFAULT '{}'::JSONB,
    status             TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended', 'archived')),
    created_by         UUID REFERENCES auth.users(id),
    created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 2) الفروع والمخازن
CREATE TABLE IF NOT EXISTS public.branches (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    code            TEXT NOT NULL,
    name            TEXT NOT NULL,
    phone           TEXT NOT NULL DEFAULT '',
    address         TEXT NOT NULL DEFAULT '',
    is_default      BOOLEAN NOT NULL DEFAULT FALSE,
    active          BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, code)
);

CREATE TABLE IF NOT EXISTS public.warehouses (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id       UUID NOT NULL REFERENCES public.branches(id) ON DELETE CASCADE,
    code            TEXT NOT NULL,
    name            TEXT NOT NULL,
    is_default      BOOLEAN NOT NULL DEFAULT FALSE,
    active          BOOLEAN NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, code)
);

-- 3) الأدوار والصلاحيات (RBAC)
CREATE TABLE IF NOT EXISTS public.permissions (
    code        TEXT PRIMARY KEY,
    module      TEXT NOT NULL,
    name_ar     TEXT NOT NULL
);

INSERT INTO public.permissions (code, module, name_ar) VALUES
    ('org.manage',        'org',        'إدارة إعدادات المؤسسة والفروع'),
    ('users.manage',      'org',        'إدارة المستخدمين والصلاحيات'),
    ('accounts.read',     'accounting', 'عرض دليل الحسابات والقيود'),
    ('accounts.write',    'accounting', 'إنشاء وتعديل المسودات والحسابات'),
    ('accounts.post',     'accounting', 'اعتماد وترحيل وعكس القيود'),
    ('partners.read',     'partners',   'عرض العملاء والموردين'),
    ('partners.write',    'partners',   'إضافة وتعديل العملاء والموردين'),
    ('sales.read',        'sales',      'عرض المبيعات والفواتير'),
    ('sales.write',       'sales',      'إنشاء فواتير وعروض أسعار'),
    ('sales.post',        'sales',      'اعتماد فواتير ومرتجعات المبيعات'),
    ('purchases.read',    'purchases',  'عرض المشتريات'),
    ('purchases.write',   'purchases',  'إنشاء طلبات وفواتير الشراء'),
    ('purchases.post',    'purchases',  'اعتماد فواتير ومرتجعات المشتريات'),
    ('inventory.read',    'inventory',  'عرض الأصناف والمخزون'),
    ('inventory.write',   'inventory',  'تعديل الأصناف وحركات المخزون'),
    ('cash.read',         'cash',       'عرض الصناديق والبنوك والسندات'),
    ('cash.write',        'cash',       'إنشاء سندات القبض والصرف'),
    ('cash.post',         'cash',       'اعتماد السندات والتسوية البنكية'),
    ('reports.read',      'reports',    'عرض وطباعة التقارير المالية'),
    ('billing.manage',    'billing',    'إدارة اشتراك المؤسسة')
ON CONFLICT (code) DO UPDATE SET module = EXCLUDED.module, name_ar = EXCLUDED.name_ar;

CREATE TABLE IF NOT EXISTS public.roles (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    code            TEXT NOT NULL,
    name_ar         TEXT NOT NULL,
    is_system       BOOLEAN NOT NULL DEFAULT FALSE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, code)
);

CREATE TABLE IF NOT EXISTS public.role_permissions (
    role_id         UUID NOT NULL REFERENCES public.roles(id) ON DELETE CASCADE,
    permission_code TEXT NOT NULL REFERENCES public.permissions(code) ON DELETE CASCADE,
    PRIMARY KEY (role_id, permission_code)
);

CREATE TABLE IF NOT EXISTS public.organization_members (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    user_id         UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    display_name    TEXT NOT NULL DEFAULT '',
    is_owner        BOOLEAN NOT NULL DEFAULT FALSE,
    default_branch_id UUID REFERENCES public.branches(id) ON DELETE SET NULL,
    status          TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'invited', 'suspended')),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, user_id)
);

CREATE TABLE IF NOT EXISTS public.member_roles (
    member_id UUID NOT NULL REFERENCES public.organization_members(id) ON DELETE CASCADE,
    role_id   UUID NOT NULL REFERENCES public.roles(id) ON DELETE CASCADE,
    branch_id UUID REFERENCES public.branches(id) ON DELETE CASCADE,
    PRIMARY KEY (member_id, role_id)
);

-- 4) العملات وأسعار الصرف
CREATE TABLE IF NOT EXISTS public.currencies (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    code            TEXT NOT NULL,
    name_ar         TEXT NOT NULL,
    symbol          TEXT NOT NULL DEFAULT '',
    decimal_places  SMALLINT NOT NULL DEFAULT 2 CHECK (decimal_places BETWEEN 0 AND 4),
    is_base         BOOLEAN NOT NULL DEFAULT FALSE,
    active          BOOLEAN NOT NULL DEFAULT TRUE,
    UNIQUE (organization_id, code)
);

CREATE TABLE IF NOT EXISTS public.exchange_rates (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    from_currency   TEXT NOT NULL,
    to_currency     TEXT NOT NULL,
    rate            NUMERIC(18,6) NOT NULL CHECK (rate > 0),
    effective_date  DATE NOT NULL DEFAULT CURRENT_DATE,
    created_by      UUID REFERENCES auth.users(id),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (organization_id, from_currency, to_currency, effective_date)
);

-- 5) تسلسل أرقام المستندات
CREATE TABLE IF NOT EXISTS public.number_sequences (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id UUID NOT NULL REFERENCES public.organizations(id) ON DELETE CASCADE,
    branch_id       UUID REFERENCES public.branches(id) ON DELETE CASCADE,
    doc_type        TEXT NOT NULL,
    prefix          TEXT NOT NULL DEFAULT '',
    next_num        BIGINT NOT NULL DEFAULT 1,
    padding         SMALLINT NOT NULL DEFAULT 5,
    UNIQUE (organization_id, doc_type)
);

-- 6) دوال التحقق من العضوية والصلاحيات (SECURITY DEFINER لمنع التكرار في RLS)
CREATE OR REPLACE FUNCTION public.masar_is_org_member(p_org_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1 FROM public.organization_members m
        WHERE m.organization_id = p_org_id
          AND m.user_id = auth.uid()
          AND m.status = 'active'
    );
$$;

CREATE OR REPLACE FUNCTION public.masar_has_permission(p_org_id UUID, p_perm TEXT)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (
        SELECT 1
        FROM public.organization_members m
        WHERE m.organization_id = p_org_id
          AND m.user_id = auth.uid()
          AND m.status = 'active'
          AND (
              m.is_owner = TRUE
              OR EXISTS (
                  SELECT 1
                  FROM public.member_roles mr
                  JOIN public.role_permissions rp ON rp.role_id = mr.role_id
                  WHERE mr.member_id = m.id
                    AND rp.permission_code = p_perm
              )
          )
    );
$$;

CREATE OR REPLACE FUNCTION public.masar_next_number(p_org_id UUID, p_doc_type TEXT, p_default_prefix TEXT DEFAULT '')
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_num BIGINT;
    v_prefix TEXT;
    v_pad SMALLINT;
BEGIN
    INSERT INTO public.number_sequences (organization_id, doc_type, prefix, next_num, padding)
    VALUES (p_org_id, p_doc_type, p_default_prefix, 1, 5)
    ON CONFLICT (organization_id, doc_type) DO NOTHING;

    UPDATE public.number_sequences
    SET next_num = next_num + 1
    WHERE organization_id = p_org_id AND doc_type = p_doc_type
    RETURNING next_num - 1, prefix, padding INTO v_num, v_prefix, v_pad;

    RETURN v_prefix || lpad(v_num::TEXT, v_pad, '0');
END;
$$;

-- 7) تفعيل RLS وسياسات الأمان
ALTER TABLE public.organizations        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.branches             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.warehouses           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.permissions          ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.roles                ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.role_permissions     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.organization_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.member_roles         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.currencies           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.exchange_rates       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.number_sequences     ENABLE ROW LEVEL SECURITY;

-- permissions: قراءة للجميع المسجلين
DROP POLICY IF EXISTS permissions_select_auth ON public.permissions;
CREATE POLICY permissions_select_auth ON public.permissions FOR SELECT TO authenticated USING (TRUE);

-- organizations
DROP POLICY IF EXISTS org_select_member ON public.organizations;
CREATE POLICY org_select_member ON public.organizations FOR SELECT TO authenticated
    USING (public.masar_is_org_member(id));
DROP POLICY IF EXISTS org_insert_auth ON public.organizations;
CREATE POLICY org_insert_auth ON public.organizations FOR INSERT TO authenticated
    WITH CHECK (created_by = (SELECT auth.uid()));
DROP POLICY IF EXISTS org_update_admin ON public.organizations;
CREATE POLICY org_update_admin ON public.organizations FOR UPDATE TO authenticated
    USING (public.masar_has_permission(id, 'org.manage'))
    WITH CHECK (public.masar_has_permission(id, 'org.manage'));

-- branches
DROP POLICY IF EXISTS branches_select ON public.branches;
CREATE POLICY branches_select ON public.branches FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS branches_insert ON public.branches;
CREATE POLICY branches_insert ON public.branches FOR INSERT TO authenticated WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));
DROP POLICY IF EXISTS branches_update ON public.branches;
CREATE POLICY branches_update ON public.branches FOR UPDATE TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));
DROP POLICY IF EXISTS branches_delete ON public.branches;
CREATE POLICY branches_delete ON public.branches FOR DELETE TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage'));

-- warehouses
DROP POLICY IF EXISTS warehouses_select ON public.warehouses;
CREATE POLICY warehouses_select ON public.warehouses FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS warehouses_insert ON public.warehouses;
CREATE POLICY warehouses_insert ON public.warehouses FOR INSERT TO authenticated WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));
DROP POLICY IF EXISTS warehouses_update ON public.warehouses;
CREATE POLICY warehouses_update ON public.warehouses FOR UPDATE TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));
DROP POLICY IF EXISTS warehouses_delete ON public.warehouses;
CREATE POLICY warehouses_delete ON public.warehouses FOR DELETE TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage'));

-- organization_members
DROP POLICY IF EXISTS org_members_select ON public.organization_members;
CREATE POLICY org_members_select ON public.organization_members FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id) OR user_id = (SELECT auth.uid()));
DROP POLICY IF EXISTS org_members_insert ON public.organization_members;
CREATE POLICY org_members_insert ON public.organization_members FOR INSERT TO authenticated WITH CHECK (public.masar_has_permission(organization_id, 'users.manage'));
DROP POLICY IF EXISTS org_members_update ON public.organization_members;
CREATE POLICY org_members_update ON public.organization_members FOR UPDATE TO authenticated USING (public.masar_has_permission(organization_id, 'users.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'users.manage'));
DROP POLICY IF EXISTS org_members_delete ON public.organization_members;
CREATE POLICY org_members_delete ON public.organization_members FOR DELETE TO authenticated USING (public.masar_has_permission(organization_id, 'users.manage') AND NOT is_owner);

-- roles, currencies, exchange_rates, number_sequences
DROP POLICY IF EXISTS roles_select ON public.roles;
CREATE POLICY roles_select ON public.roles FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS roles_write ON public.roles;
CREATE POLICY roles_write ON public.roles FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'users.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'users.manage'));

DROP POLICY IF EXISTS currencies_select ON public.currencies;
CREATE POLICY currencies_select ON public.currencies FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS currencies_write ON public.currencies;
CREATE POLICY currencies_write ON public.currencies FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));

DROP POLICY IF EXISTS exchange_rates_select ON public.exchange_rates;
CREATE POLICY exchange_rates_select ON public.exchange_rates FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS exchange_rates_write ON public.exchange_rates;
CREATE POLICY exchange_rates_write ON public.exchange_rates FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));

DROP POLICY IF EXISTS num_seq_select ON public.number_sequences;
CREATE POLICY num_seq_select ON public.number_sequences FOR SELECT TO authenticated USING (public.masar_is_org_member(organization_id));
DROP POLICY IF EXISTS num_seq_write ON public.number_sequences;
CREATE POLICY num_seq_write ON public.number_sequences FOR ALL TO authenticated USING (public.masar_has_permission(organization_id, 'org.manage')) WITH CHECK (public.masar_has_permission(organization_id, 'org.manage'));

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
    public.organizations, public.branches, public.warehouses, public.roles,
    public.role_permissions, public.organization_members, public.member_roles,
    public.currencies, public.exchange_rates, public.number_sequences
TO authenticated;
GRANT SELECT ON TABLE public.permissions TO authenticated;

COMMIT;
