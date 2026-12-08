-- ============================================================================
-- MASAR | مسار — قاعدة البيانات الشاملة الكاملة (مشروع Supabase جديد من الصفر)
-- تتضمن:
--   1. نواة المزامنة والعمل دون إنترنت (supabase_full_setup.sql)
--   2. اشتراكات التطبيق الفردية والباقات (supabase_subscriptions.sql)
--   3. المؤسسات والفروع والمستودعات والصلاحيات RBAC (001)
--   4. النظام المحاسبي وشجرة الحسابات والقيود (002, 007)
--   5. الشركاء والمبيعات والمشتريات والسندات والمخزون (003, 008, 009)
--   6. منصة SaaS والخطط والاشتراكات والفواتير ولوحة الإدارة (004, 010, 011)
--   7. الترحيل التلقائي وفضاء عمل المؤسسة (005, 006)
--   8. إصلاحات أسماء الأعمدة (active / status) ومنح الصلاحيات
-- ============================================================================

-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: supabase_full_setup.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
-- =====================================================================
-- مسار | MASAR — قاعدة بيانات كاملة جاهزة للتشغيل في Supabase
-- =====================================================================
-- الملف: supabase_full_setup.sql
-- الإصدار: 2.0 — إنشاء من الصفر (Fresh Install)
-- التاريخ: 2026-11-28
--
-- ⚠ هذا الملف يُنشئ كل الجداول والفهارس والسياسات والدوال والمشغلات
--   اللازمة لتطبيق «مسار» — إدارة الديون والحسابات.
--   انسخه كاملاً والصقه في: Supabase Dashboard > SQL Editor > Run
--
-- الترتيب المطلوب:
--   1) الجداول + القيود + الفهارس
--   2) RLS + سياسات الأمان
--   3) المشغلات (Triggers)
--   4) الدوال (Functions / RPCs)
--   5) التخزين (Storage bucket للصور)
--   6) الصلاحيات النهائية
-- =====================================================================

BEGIN;

-- =====================================================================
-- القسم 1: تسلسل المزامنة العام
-- =====================================================================
-- يُنتج رقمًا تسلسليًا فريدًا لكل تعديل (insert/update) في أي جدول.
-- يستخدمه العميل لمعرفة «ما الذي تغيّر منذ آخر سحب؟»
-- =====================================================================
CREATE SEQUENCE IF NOT EXISTS public.masar_sync_seq;


-- =====================================================================
-- القسم 2: جدول الملفات الشخصية (masar_profiles)
-- =====================================================================
-- علاقة 1:1 مع auth.users — كل مستخدم له ملف واحد فقط.
-- يحتوي على: الاسم، النشاط التجاري، الوضع، مفتاح دولة واتساب،
-- الرصيد الافتتاحي، ورابط صورة الملف الشخصي.
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.masar_profiles (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    name        TEXT NOT NULL DEFAULT 'مستخدم مسار',
    business    TEXT NOT NULL DEFAULT '',
    mode        TEXT NOT NULL DEFAULT 'business'
                    CHECK (mode IN ('business', 'personal')),

    -- إعدادات
    whatsapp_country TEXT NOT NULL DEFAULT '967',
    opening     NUMERIC(18,2) NOT NULL DEFAULT 0,

    -- صورة الملف الشخصي
    avatar_url  TEXT,

    -- طوابع زمنية
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),

    -- فرض ملف واحد لكل مستخدم
    CONSTRAINT masar_profiles_user_unique UNIQUE (user_id)
);

COMMENT ON TABLE public.masar_profiles IS 'الملف الشخصي والإعدادات — ملف واحد لكل مستخدم';
COMMENT ON COLUMN public.masar_profiles.mode IS 'وضع العرض: business أو personal';
COMMENT ON COLUMN public.masar_profiles.opening IS 'الرصيد الافتتاحي للصندوق النقدي';
COMMENT ON COLUMN public.masar_profiles.whatsapp_country IS 'مفتاح الدولة لرسائل واتساب (مثلاً 967)';


-- =====================================================================
-- القسم 3: جدول الأشخاص (masar_people)
-- =====================================================================
-- يمثّل العملاء والموردين. كل شخص مرتبط بـ user_id (المستخدم المالك).
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.masar_people (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

    -- بيانات الشخص
    name        TEXT NOT NULL,
    phone       TEXT NOT NULL DEFAULT '',
    email       TEXT NOT NULL DEFAULT '',
    type        TEXT NOT NULL DEFAULT 'customer'
                    CHECK (type IN ('customer', 'supplier', 'other')),
    note        TEXT NOT NULL DEFAULT '',

    -- حالة السجل
    archived    BOOLEAN NOT NULL DEFAULT FALSE,
    deleted     BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at  TIMESTAMPTZ,

    -- المزامنة
    row_version INTEGER NOT NULL DEFAULT 1,
    sync_seq    BIGINT,
    device_id   TEXT,

    -- طوابع زمنية
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.masar_people IS 'جدول العملاء والموردين — كل مستخدم يرى أشخاصه فقط';
COMMENT ON COLUMN public.masar_people.type IS 'نوع الشخص: customer (عميل) | supplier (مورد) | other (آخر)';
COMMENT ON COLUMN public.masar_people.deleted IS 'حذف ناعم (soft delete) — لا يظهر في الواجهة لكنه يبقى للمزامنة';
COMMENT ON COLUMN public.masar_people.row_version IS 'رقم النسخة — يزيد مع كل تعديل لكشف التعارضات';
COMMENT ON COLUMN public.masar_people.sync_seq IS 'رقم تسلسل المزامنة — يُحدَّث تلقائيًا عبر مشغّل';

-- فهارس الأشخاص
CREATE INDEX IF NOT EXISTS masar_people_user_created_idx
    ON public.masar_people(user_id, created_at);
CREATE INDEX IF NOT EXISTS masar_people_sync_seq_idx
    ON public.masar_people(user_id, sync_seq);
CREATE INDEX IF NOT EXISTS masar_people_deleted_idx
    ON public.masar_people(user_id, deleted);
CREATE INDEX IF NOT EXISTS masar_people_type_idx
    ON public.masar_people(user_id, type)
    WHERE NOT deleted;


-- =====================================================================
-- القسم 4: جدول المعاملات (masar_transactions)
-- =====================================================================
-- يسجّل كل الحركات المالية: ديون، سدادات، مصروفات، إيرادات، إيداع/سحب.
-- person_id اختياري (nullable) للمصروفات والإيرادات العامة.
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.masar_transactions (
    id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id     UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,

    -- نوع المعاملة
    kind        TEXT NOT NULL
                    CHECK (kind IN ('debt', 'payment', 'expense', 'income', 'cash_in', 'cash_out')),

    -- البيانات المالية
    amount      NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    person_id   UUID REFERENCES public.masar_people(id) ON DELETE RESTRICT,
    note        TEXT NOT NULL DEFAULT '',
    category    TEXT NOT NULL DEFAULT '',

    -- التواريخ
    date        DATE NOT NULL DEFAULT CURRENT_DATE,
    due_date    DATE,

    -- حالة السجل
    deleted     BOOLEAN NOT NULL DEFAULT FALSE,
    deleted_at  TIMESTAMPTZ,

    -- المزامنة
    row_version INTEGER NOT NULL DEFAULT 1,
    sync_seq    BIGINT,
    device_id   TEXT,

    -- طوابع زمنية
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

COMMENT ON TABLE public.masar_transactions IS 'كل الحركات المالية — الرصيد يُحسب دائمًا من مجموع الحركات';
COMMENT ON COLUMN public.masar_transactions.kind IS 'debt=دين | payment=سداد | expense=مصروف | income=إيراد | cash_in=إيداع | cash_out=سحب';
COMMENT ON COLUMN public.masar_transactions.person_id IS 'مرجع إلى الشخص — مطلوب للدين والسداد، اختياري للبقية';
COMMENT ON COLUMN public.masar_transactions.due_date IS 'تاريخ استحقاق الدين (اختياري)';

-- فهارس المعاملات
CREATE INDEX IF NOT EXISTS masar_transactions_user_created_idx
    ON public.masar_transactions(user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS masar_transactions_user_person_idx
    ON public.masar_transactions(user_id, person_id);
CREATE INDEX IF NOT EXISTS masar_transactions_sync_seq_idx
    ON public.masar_transactions(user_id, sync_seq);
CREATE INDEX IF NOT EXISTS masar_transactions_deleted_idx
    ON public.masar_transactions(user_id, deleted);
CREATE INDEX IF NOT EXISTS masar_transactions_kind_idx
    ON public.masar_transactions(user_id, kind)
    WHERE NOT deleted;
CREATE INDEX IF NOT EXISTS masar_transactions_due_date_idx
    ON public.masar_transactions(user_id, due_date)
    WHERE kind = 'debt' AND NOT deleted AND due_date IS NOT NULL;


-- =====================================================================
-- القسم 5: جدول سجل المزامنة (masar_sync_log)
-- =====================================================================
-- يسجّل كل عملية وصلت من العميل لمنع التكرار (idempotency).
-- المفتاح الرئيسي مركب: (user_id, op_id) — نفس العملية لا تُنفَّذ مرتين.
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.masar_sync_log (
    op_id       UUID NOT NULL,
    user_id     UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    device_id   TEXT,
    entity      TEXT NOT NULL,
    entity_id   UUID,
    status      TEXT NOT NULL DEFAULT 'ok',
    message     TEXT DEFAULT '',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),

    PRIMARY KEY (user_id, op_id)
);

COMMENT ON TABLE public.masar_sync_log IS 'سجل عمليات المزامنة — يمنع تكرار نفس العملية (idempotency)';

CREATE INDEX IF NOT EXISTS masar_sync_log_created_idx
    ON public.masar_sync_log(user_id, created_at DESC);


-- =====================================================================
-- القسم 6: تفعيل أمان مستوى الصف (Row Level Security)
-- =====================================================================
ALTER TABLE public.masar_profiles      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masar_people        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masar_transactions  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masar_sync_log      ENABLE ROW LEVEL SECURITY;


-- =====================================================================
-- القسم 7: سياسات RLS — الملفات الشخصية
-- =====================================================================
-- كل مستخدم يقرأ ويعدّل ملفه الشخصي فقط.
-- =====================================================================
DROP POLICY IF EXISTS masar_profiles_select_own ON public.masar_profiles;
CREATE POLICY masar_profiles_select_own ON public.masar_profiles
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_profiles_insert_own ON public.masar_profiles;
CREATE POLICY masar_profiles_insert_own ON public.masar_profiles
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_profiles_update_own ON public.masar_profiles;
CREATE POLICY masar_profiles_update_own ON public.masar_profiles
    FOR UPDATE TO authenticated
    USING (user_id = (SELECT auth.uid()))
    WITH CHECK (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_profiles_delete_own ON public.masar_profiles;
CREATE POLICY masar_profiles_delete_own ON public.masar_profiles
    FOR DELETE TO authenticated
    USING (user_id = (SELECT auth.uid()));


-- =====================================================================
-- القسم 8: سياسات RLS — الأشخاص
-- =====================================================================
DROP POLICY IF EXISTS masar_people_select_own ON public.masar_people;
CREATE POLICY masar_people_select_own ON public.masar_people
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_people_insert_own ON public.masar_people;
CREATE POLICY masar_people_insert_own ON public.masar_people
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_people_update_own ON public.masar_people;
CREATE POLICY masar_people_update_own ON public.masar_people
    FOR UPDATE TO authenticated
    USING (user_id = (SELECT auth.uid()))
    WITH CHECK (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_people_delete_own ON public.masar_people;
CREATE POLICY masar_people_delete_own ON public.masar_people
    FOR DELETE TO authenticated
    USING (user_id = (SELECT auth.uid()));


-- =====================================================================
-- القسم 9: سياسات RLS — المعاملات
-- =====================================================================
-- INSERT و UPDATE تتحقق أن person_id (إن وُجد) ينتمي لنفس المستخدم
-- هذا يمنع ربط معاملة بشخص يملكه مستخدم آخر.
-- =====================================================================
DROP POLICY IF EXISTS masar_transactions_select_own ON public.masar_transactions;
CREATE POLICY masar_transactions_select_own ON public.masar_transactions
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_transactions_insert_own ON public.masar_transactions;
CREATE POLICY masar_transactions_insert_own ON public.masar_transactions
    FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (SELECT auth.uid())
        AND (
            person_id IS NULL
            OR EXISTS (
                SELECT 1 FROM public.masar_people p
                WHERE p.id = person_id
                  AND p.user_id = (SELECT auth.uid())
            )
        )
    );

DROP POLICY IF EXISTS masar_transactions_update_own ON public.masar_transactions;
CREATE POLICY masar_transactions_update_own ON public.masar_transactions
    FOR UPDATE TO authenticated
    USING (user_id = (SELECT auth.uid()))
    WITH CHECK (
        user_id = (SELECT auth.uid())
        AND (
            person_id IS NULL
            OR EXISTS (
                SELECT 1 FROM public.masar_people p
                WHERE p.id = person_id
                  AND p.user_id = (SELECT auth.uid())
            )
        )
    );

DROP POLICY IF EXISTS masar_transactions_delete_own ON public.masar_transactions;
CREATE POLICY masar_transactions_delete_own ON public.masar_transactions
    FOR DELETE TO authenticated
    USING (user_id = (SELECT auth.uid()));


-- =====================================================================
-- القسم 10: سياسات RLS — سجل المزامنة
-- =====================================================================
DROP POLICY IF EXISTS masar_sync_log_select_own ON public.masar_sync_log;
CREATE POLICY masar_sync_log_select_own ON public.masar_sync_log
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_sync_log_insert_own ON public.masar_sync_log;
CREATE POLICY masar_sync_log_insert_own ON public.masar_sync_log
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (SELECT auth.uid()));


-- =====================================================================
-- القسم 11: مشغّل الوسم التلقائي (Auto-Touch Trigger)
-- =====================================================================
-- عند كل INSERT أو UPDATE في masar_people أو masar_transactions:
--   • يضبط sync_seq من التسلسل العام (للسحب التدريجي)
--   • يزيد row_version بـ 1 (لكشف التعارضات)
--   • يُحدّث updated_at إلى الآن
-- =====================================================================
CREATE OR REPLACE FUNCTION public.masar_row_touch()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        NEW.sync_seq    := nextval('public.masar_sync_seq');
        NEW.updated_at  := now();
        NEW.row_version := COALESCE(NULLIF(NEW.row_version, 0), 1);
        RETURN NEW;
    END IF;

    -- UPDATE: تحديث التسلسل فقط إن لم يتغيّر يدويًا
    IF NEW.sync_seq IS NOT DISTINCT FROM OLD.sync_seq THEN
        NEW.sync_seq := nextval('public.masar_sync_seq');
    END IF;
    NEW.row_version := COALESCE(OLD.row_version, 1) + 1;
    NEW.updated_at  := now();
    RETURN NEW;
END;
$$;

-- تطبيق المشغّل على الأشخاص
DROP TRIGGER IF EXISTS masar_row_touch_biu ON public.masar_people;
CREATE TRIGGER masar_row_touch_biu
    BEFORE INSERT OR UPDATE ON public.masar_people
    FOR EACH ROW EXECUTE FUNCTION public.masar_row_touch();

-- تطبيق المشغّل على المعاملات
DROP TRIGGER IF EXISTS masar_row_touch_biu ON public.masar_transactions;
CREATE TRIGGER masar_row_touch_biu
    BEFORE INSERT OR UPDATE ON public.masar_transactions
    FOR EACH ROW EXECUTE FUNCTION public.masar_row_touch();


-- =====================================================================
-- القسم 12: مشغّل التحقق من المعاملات
-- =====================================================================
-- يتحقق قبل كل INSERT/UPDATE في masar_transactions من:
--   • المستخدم مسجّل الدخول (auth.uid() ليس null)
--   • user_id يطابق المستخدم الحالي
--   • نوع المعاملة (kind) صحيح
--   • المبلغ موجب
--   • person_id ينتمي لنفس المستخدم (إن وُجد)
--   • الدين والسداد يتطلبان person_id
--   • السداد لا يتجاوز الرصيد المستحق (مع قفل مالي)
--   • الحذف الناعم (soft delete) لا يخلق رصيدًا سالبًا
-- =====================================================================
CREATE OR REPLACE FUNCTION public.masar_validate_transaction()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid     UUID := auth.uid();
    v_balance NUMERIC(18,2);
BEGIN
    -- ——— التحقق الأساسي ———
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'AUTH_REQUIRED';
    END IF;

    IF NEW.user_id IS DISTINCT FROM v_uid THEN
        RAISE EXCEPTION 'USER_ID_MISMATCH';
    END IF;

    IF TG_OP = 'UPDATE' AND (
        NEW.id IS DISTINCT FROM OLD.id
        OR NEW.user_id IS DISTINCT FROM OLD.user_id
    ) THEN
        RAISE EXCEPTION 'TRANSACTION_ID_AND_OWNER_ARE_IMMUTABLE';
    END IF;

    IF NEW.kind NOT IN ('debt','payment','expense','income','cash_in','cash_out') THEN
        RAISE EXCEPTION 'INVALID_TRANSACTION_KIND';
    END IF;

    IF NEW.amount IS NULL OR NEW.amount <= 0 THEN
        RAISE EXCEPTION 'AMOUNT_MUST_BE_POSITIVE';
    END IF;

    -- تقريب المبلغ إلى خانتين
    NEW.amount := round(NEW.amount, 2);

    -- ——— التحقق من ملكية الشخص ———
    IF NEW.person_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.masar_people p
        WHERE p.id = NEW.person_id AND p.user_id = v_uid
    ) THEN
        RAISE EXCEPTION 'PERSON_NOT_OWNED_BY_USER';
    END IF;

    -- ——— الحذف الناعم: لا يخلق رصيدًا سالبًا ———
    IF NEW.deleted THEN
        IF NEW.kind = 'debt' AND NEW.person_id IS NOT NULL THEN
            SELECT COALESCE(SUM(
                CASE WHEN t.kind = 'debt'    THEN t.amount
                     WHEN t.kind = 'payment' THEN -t.amount
                     ELSE 0 END
            ), 0)
            INTO v_balance
            FROM public.masar_transactions t
            WHERE t.user_id = v_uid
              AND t.person_id = NEW.person_id
              AND t.kind IN ('debt','payment')
              AND NOT t.deleted
              AND t.id <> NEW.id;

            IF v_balance < 0 THEN
                RAISE EXCEPTION 'CANNOT_DELETE_DEBT_WITH_EXISTING_PAYMENTS';
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    -- ——— الدين والسداد يتطلبان شخصًا ———
    IF NEW.kind IN ('debt','payment') THEN
        IF NEW.person_id IS NULL THEN
            RAISE EXCEPTION 'PERSON_REQUIRED';
        END IF;

        -- قفل مالي: يمنع سدادين متزامنين يتجاوزان الرصيد
        PERFORM pg_catalog.pg_advisory_xact_lock(
            pg_catalog.hashtextextended(
                'masar-balance:' || v_uid::TEXT || ':' || NEW.person_id::TEXT, 0
            )
        );

        IF NEW.kind = 'payment' THEN
            SELECT COALESCE(SUM(
                CASE WHEN t.kind = 'debt'    THEN t.amount
                     WHEN t.kind = 'payment' THEN -t.amount
                     ELSE 0 END
            ), 0)
            INTO v_balance
            FROM public.masar_transactions t
            WHERE t.user_id = v_uid
              AND t.person_id = NEW.person_id
              AND t.kind IN ('debt','payment')
              AND NOT t.deleted
              AND t.id <> NEW.id;

            IF NEW.amount > GREATEST(v_balance, 0) THEN
                RAISE EXCEPTION 'PAYMENT_EXCEEDS_BALANCE';
            END IF;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS masar_validate_transaction_before_write ON public.masar_transactions;
CREATE TRIGGER masar_validate_transaction_before_write
    BEFORE INSERT OR UPDATE ON public.masar_transactions
    FOR EACH ROW EXECUTE FUNCTION public.masar_validate_transaction();


-- =====================================================================
-- القسم 13: دالة الإرسال المركزية (masar_sync_push)
-- =====================================================================
-- تستقبل دفعة عمليات من العميل بصيغة JSON وتطبّقها ذرّيًا:
--   • upsert أو delete للأشخاص والمعاملات والملف الشخصي
--   • كشف التعارضات (conflict) عبر مقارنة row_version
--   • تسجيل كل عملية في masar_sync_log لمنع التكرار (idempotency)
--   • دعم المسح الكامل (wipe) بأمان
-- =====================================================================
CREATE OR REPLACE FUNCTION public.masar_sync_push(p_ops JSONB, p_device TEXT DEFAULT NULL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid     UUID := auth.uid();
    v_op      JSONB;
    v_res     JSONB := '[]'::JSONB;
    v_entity  TEXT;
    v_eid     UUID;
    v_what    TEXT;
    v_data    JSONB;
    v_base    INT;
    v_client  TIMESTAMPTZ;
    v_ex      RECORD;
    v_row     JSONB;
    v_status  TEXT;
    v_msg     TEXT;
    v_op_id   UUID;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;
    IF p_ops IS NULL OR jsonb_typeof(p_ops) <> 'array' THEN RAISE EXCEPTION 'INVALID_OPS'; END IF;

    FOR v_op IN SELECT value FROM jsonb_array_elements(p_ops) LOOP
        v_op_id  := NULLIF(v_op->>'op_id','')::UUID;
        v_entity := COALESCE(v_op->>'entity','');
        v_eid    := NULLIF(v_op->>'entity_id','')::UUID;
        v_what   := COALESCE(v_op->>'op','upsert');
        v_data   := COALESCE(v_op->'data','{}'::JSONB);
        v_base   := COALESCE((v_op->>'base_version')::INT, 0);
        v_client := COALESCE(NULLIF(v_op->>'client_updated_at','')::TIMESTAMPTZ, now());
        v_row    := NULL;
        v_status := 'ok';
        v_msg    := '';

        -- ——— منع التكرار (idempotency) ———
        IF v_op_id IS NOT NULL AND EXISTS (
            SELECT 1 FROM public.masar_sync_log l
            WHERE l.user_id = v_uid AND l.op_id = v_op_id
        ) THEN
            IF v_entity = 'person' THEN
                SELECT to_jsonb(p) INTO v_row FROM public.masar_people p WHERE p.id = v_eid AND p.user_id = v_uid;
            ELSIF v_entity = 'transaction' THEN
                SELECT to_jsonb(t) INTO v_row FROM public.masar_transactions t WHERE t.id = v_eid AND t.user_id = v_uid;
            END IF;
            v_res := v_res || jsonb_build_object('op_id',v_op_id,'entity',v_entity,'status','ok','replayed',TRUE,'row',v_row);
            CONTINUE;
        END IF;

        -- ================= الأشخاص =================
        IF v_entity = 'person' THEN
            SELECT * INTO v_ex FROM public.masar_people p WHERE p.id = v_eid AND p.user_id = v_uid;

            IF v_what = 'delete' THEN
                IF FOUND THEN
                    IF v_ex.row_version <> v_base AND v_client < v_ex.updated_at THEN
                        v_status := 'conflict';
                        v_msg := 'السجل أحدث على جهاز آخر';
                        SELECT to_jsonb(p) INTO v_row FROM public.masar_people p WHERE p.id = v_eid;
                    ELSE
                        UPDATE public.masar_people
                        SET deleted = TRUE, deleted_at = now(), archived = TRUE, device_id = p_device
                        WHERE id = v_eid AND user_id = v_uid;
                        SELECT to_jsonb(p) INTO v_row FROM public.masar_people p WHERE p.id = v_eid;
                    END IF;
                END IF;

            ELSIF FOUND THEN
                IF v_ex.row_version <> v_base AND v_client < v_ex.updated_at THEN
                    v_status := 'conflict';
                    v_msg := 'السجل أحدث على جهاز آخر';
                    SELECT to_jsonb(p) INTO v_row FROM public.masar_people p WHERE p.id = v_eid;
                ELSE
                    UPDATE public.masar_people SET
                        name     = COALESCE(NULLIF(v_data->>'name',''), v_ex.name),
                        phone    = COALESCE(v_data->>'phone', v_ex.phone),
                        type     = CASE WHEN v_data->>'type' IN ('customer','supplier','other')
                                        THEN v_data->>'type' ELSE v_ex.type END,
                        email    = COALESCE(v_data->>'email', v_ex.email),
                        note     = COALESCE(v_data->>'note', v_ex.note),
                        archived = COALESCE((v_data->>'archived')::BOOLEAN, v_ex.archived),
                        deleted  = FALSE,
                        deleted_at = NULL,
                        device_id  = p_device
                    WHERE id = v_eid AND user_id = v_uid;
                    SELECT to_jsonb(p) INTO v_row FROM public.masar_people p WHERE p.id = v_eid;
                END IF;
            ELSE
                BEGIN
                    INSERT INTO public.masar_people
                        (id, user_id, name, phone, type, email, note, archived, created_at, device_id)
                    VALUES (
                        v_eid, v_uid,
                        COALESCE(NULLIF(v_data->>'name',''), 'بدون اسم'),
                        COALESCE(v_data->>'phone',''),
                        CASE WHEN v_data->>'type' IN ('customer','supplier','other')
                             THEN v_data->>'type' ELSE 'customer' END,
                        COALESCE(v_data->>'email',''),
                        COALESCE(v_data->>'note',''),
                        COALESCE((v_data->>'archived')::BOOLEAN, FALSE),
                        COALESCE(NULLIF(v_data->>'created_at','')::TIMESTAMPTZ, now()),
                        p_device
                    );
                    SELECT to_jsonb(p) INTO v_row FROM public.masar_people p WHERE p.id = v_eid;
                EXCEPTION WHEN unique_violation THEN
                    SELECT to_jsonb(p) INTO v_row FROM public.masar_people p WHERE p.id = v_eid AND p.user_id = v_uid;
                    v_status := 'ok';
                END;
            END IF;

        -- ================= المعاملات =================
        ELSIF v_entity = 'transaction' THEN
            SELECT * INTO v_ex FROM public.masar_transactions t WHERE t.id = v_eid AND t.user_id = v_uid;

            IF v_what = 'delete' THEN
                IF FOUND THEN
                    IF v_ex.row_version <> v_base AND v_client < v_ex.updated_at THEN
                        v_status := 'conflict';
                        v_msg := 'المعاملة أحدث على جهاز آخر';
                        SELECT to_jsonb(t) INTO v_row FROM public.masar_transactions t WHERE t.id = v_eid;
                    ELSE
                        UPDATE public.masar_transactions
                        SET deleted = TRUE, deleted_at = now(), device_id = p_device
                        WHERE id = v_eid AND user_id = v_uid;
                        SELECT to_jsonb(t) INTO v_row FROM public.masar_transactions t WHERE t.id = v_eid;
                    END IF;
                END IF;

            ELSIF FOUND THEN
                IF v_ex.row_version <> v_base AND v_client < v_ex.updated_at THEN
                    v_status := 'conflict';
                    v_msg := 'المعاملة أحدث على جهاز آخر';
                    SELECT to_jsonb(t) INTO v_row FROM public.masar_transactions t WHERE t.id = v_eid;
                ELSE
                    UPDATE public.masar_transactions SET
                        kind      = COALESCE(NULLIF(v_data->>'kind',''), v_ex.kind),
                        amount    = COALESCE(NULLIF(v_data->>'amount','')::NUMERIC, v_ex.amount),
                        person_id = CASE WHEN v_data ? 'person_id'
                                         THEN NULLIF(v_data->>'person_id','')::UUID
                                         ELSE v_ex.person_id END,
                        note      = COALESCE(v_data->>'note', v_ex.note),
                        category  = COALESCE(v_data->>'category', v_ex.category),
                        date      = COALESCE(NULLIF(v_data->>'date','')::DATE, v_ex.date),
                        due_date  = CASE WHEN v_data ? 'due_date'
                                         THEN NULLIF(v_data->>'due_date','')::DATE
                                         ELSE v_ex.due_date END,
                        deleted    = FALSE,
                        deleted_at = NULL,
                        device_id  = p_device
                    WHERE id = v_eid AND user_id = v_uid;
                    SELECT to_jsonb(t) INTO v_row FROM public.masar_transactions t WHERE t.id = v_eid;
                END IF;
            ELSE
                BEGIN
                    INSERT INTO public.masar_transactions
                        (id, user_id, kind, amount, person_id, note, category, date, due_date, created_at, device_id)
                    VALUES (
                        v_eid, v_uid,
                        v_data->>'kind',
                        (v_data->>'amount')::NUMERIC,
                        NULLIF(v_data->>'person_id','')::UUID,
                        COALESCE(v_data->>'note',''),
                        COALESCE(v_data->>'category',''),
                        COALESCE(NULLIF(v_data->>'date','')::DATE, CURRENT_DATE),
                        NULLIF(v_data->>'due_date','')::DATE,
                        COALESCE(NULLIF(v_data->>'created_at','')::TIMESTAMPTZ, now()),
                        p_device
                    );
                    SELECT to_jsonb(t) INTO v_row FROM public.masar_transactions t WHERE t.id = v_eid;
                EXCEPTION WHEN unique_violation THEN
                    SELECT to_jsonb(t) INTO v_row FROM public.masar_transactions t WHERE t.id = v_eid AND t.user_id = v_uid;
                    v_status := 'ok';
                END;
            END IF;

        -- ================= الملف الشخصي =================
        ELSIF v_entity = 'profile' THEN
            INSERT INTO public.masar_profiles
                (user_id, name, business, mode, whatsapp_country, opening, avatar_url, updated_at)
            VALUES (
                v_uid,
                COALESCE(NULLIF(v_data->>'name',''), 'مستخدم مسار'),
                COALESCE(v_data->>'business',''),
                COALESCE(NULLIF(v_data->>'mode',''),'business'),
                COALESCE(NULLIF(v_data->>'whatsapp_country',''),'967'),
                COALESCE(NULLIF(v_data->>'opening','')::NUMERIC, 0),
                NULLIF(v_data->>'avatar_url',''),
                now()
            )
            ON CONFLICT (user_id) DO UPDATE SET
                name             = COALESCE(NULLIF(EXCLUDED.name,''), public.masar_profiles.name),
                business         = EXCLUDED.business,
                mode             = EXCLUDED.mode,
                whatsapp_country = EXCLUDED.whatsapp_country,
                opening          = EXCLUDED.opening,
                avatar_url       = COALESCE(EXCLUDED.avatar_url, public.masar_profiles.avatar_url),
                updated_at       = now();
            SELECT to_jsonb(pr) INTO v_row FROM public.masar_profiles pr WHERE pr.user_id = v_uid;

        -- ================= مسح كامل (wipe) =================
        ELSIF v_entity = 'wipe' THEN
            UPDATE public.masar_transactions
            SET deleted = TRUE, deleted_at = now()
            WHERE user_id = v_uid AND NOT deleted;

            UPDATE public.masar_people
            SET deleted = TRUE, deleted_at = now(), archived = TRUE
            WHERE user_id = v_uid AND NOT deleted;

            v_status := 'ok';

        ELSE
            v_status := 'fatal';
            v_msg := 'كيان غير معروف: ' || v_entity;
        END IF;

        -- ——— تسجيل العملية في سجل المزامنة ———
        IF v_op_id IS NOT NULL THEN
            INSERT INTO public.masar_sync_log
                (op_id, user_id, device_id, entity, entity_id, status, message)
            VALUES
                (v_op_id, v_uid, p_device, v_entity, v_eid, v_status, COALESCE(v_msg,''))
            ON CONFLICT (user_id, op_id) DO NOTHING;
        END IF;

        v_res := v_res || jsonb_build_object(
            'op_id', v_op_id,
            'entity', v_entity,
            'status', v_status,
            'message', v_msg,
            'row', v_row
        );
    END LOOP;

    RETURN v_res;

EXCEPTION WHEN OTHERS THEN
    -- نُمرّر رسالة الخطأ كما هي لترجمتها في التطبيق
    RAISE;
END;
$$;


-- =====================================================================
-- القسم 14: دالة السحب التدريجي (masar_sync_pull)
-- =====================================================================
-- يستدعيها العميل لجلب ما تغيّر منذ آخر مؤشر (cursor).
-- تُرجع: الأشخاص المتغيرين، المعاملات المتغيرة، الملف الشخصي،
-- والمؤشر الجديد لاستخدامه في السحب التالي.
-- =====================================================================
CREATE OR REPLACE FUNCTION public.masar_sync_pull(
    p_since BIGINT DEFAULT 0,
    p_limit INT DEFAULT 800
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid    UUID := auth.uid();
    v_cursor BIGINT;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    -- حساب أعلى مؤشر مزامنة
    SELECT COALESCE(MAX(s), 0) INTO v_cursor FROM (
        SELECT sync_seq AS s FROM public.masar_people
        WHERE user_id = v_uid AND sync_seq > p_since
        UNION ALL
        SELECT sync_seq AS s FROM public.masar_transactions
        WHERE user_id = v_uid AND sync_seq > p_since
    ) q;

    RETURN jsonb_build_object(
        'cursor', GREATEST(COALESCE(v_cursor, 0), COALESCE(p_since, 0)),
        'server_time', now(),

        'people', COALESCE((
            SELECT jsonb_agg(to_jsonb(p) ORDER BY p.sync_seq)
            FROM (
                SELECT * FROM public.masar_people
                WHERE user_id = v_uid AND sync_seq > p_since
                ORDER BY sync_seq
                LIMIT p_limit
            ) p
        ), '[]'::JSONB),

        'transactions', COALESCE((
            SELECT jsonb_agg(to_jsonb(t) ORDER BY t.sync_seq)
            FROM (
                SELECT * FROM public.masar_transactions
                WHERE user_id = v_uid AND sync_seq > p_since
                ORDER BY sync_seq
                LIMIT p_limit
            ) t
        ), '[]'::JSONB),

        'profile', (
            SELECT to_jsonb(pr) FROM public.masar_profiles pr
            WHERE pr.user_id = v_uid
        )
    );
END;
$$;


-- =====================================================================
-- القسم 15: دوال التوافق مع النسخة القديمة (Legacy RPCs)
-- =====================================================================
-- هذه الدوال تُستخدم من واجهة PWA القديمة التي لا تستعمل sync_push.
-- =====================================================================

-- تسجيل معاملة جديدة (أو تحديث موجودة بنفس ID)
CREATE OR REPLACE FUNCTION public.masar_record_transaction(
    p_id       UUID,
    p_kind     TEXT,
    p_amount   NUMERIC,
    p_person_id UUID DEFAULT NULL,
    p_note     TEXT DEFAULT '',
    p_date     DATE DEFAULT NULL,
    p_due_date DATE DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    INSERT INTO public.masar_transactions
        (id, user_id, kind, amount, person_id, note, date, due_date)
    VALUES (
        COALESCE(p_id, gen_random_uuid()), v_uid, p_kind, p_amount,
        p_person_id, COALESCE(p_note,''), COALESCE(p_date, CURRENT_DATE), p_due_date
    )
    ON CONFLICT (id) DO UPDATE SET
        kind      = EXCLUDED.kind,
        amount    = EXCLUDED.amount,
        person_id = EXCLUDED.person_id,
        note      = EXCLUDED.note,
        date      = EXCLUDED.date,
        due_date  = EXCLUDED.due_date
    WHERE public.masar_transactions.user_id = v_uid;

    RETURN COALESCE(p_id, (
        SELECT id FROM public.masar_transactions
        WHERE user_id = v_uid ORDER BY created_at DESC LIMIT 1
    ));
END;
$$;

-- تعديل معاملة موجودة
CREATE OR REPLACE FUNCTION public.masar_update_transaction(
    p_id       UUID,
    p_kind     TEXT,
    p_amount   NUMERIC,
    p_person_id UUID DEFAULT NULL,
    p_note     TEXT DEFAULT '',
    p_date     DATE DEFAULT NULL,
    p_due_date DATE DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    UPDATE public.masar_transactions SET
        kind      = p_kind,
        amount    = p_amount,
        person_id = p_person_id,
        note      = COALESCE(p_note,''),
        date      = COALESCE(p_date, date),
        due_date  = p_due_date
    WHERE id = p_id AND user_id = v_uid;

    RETURN p_id;
END;
$$;

-- حذف معاملة (حذف ناعم)
CREATE OR REPLACE FUNCTION public.masar_delete_transaction(p_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    UPDATE public.masar_transactions
    SET deleted = TRUE, deleted_at = now()
    WHERE id = p_id AND user_id = v_uid;
END;
$$;

-- مسح كل بيانات المستخدم (حذف ناعم)
CREATE OR REPLACE FUNCTION public.masar_wipe_own_data()
RETURNS VOID
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    UPDATE public.masar_transactions
    SET deleted = TRUE, deleted_at = now()
    WHERE user_id = v_uid AND NOT deleted;

    UPDATE public.masar_people
    SET deleted = TRUE, deleted_at = now(), archived = TRUE
    WHERE user_id = v_uid AND NOT deleted;
END;
$$;


-- =====================================================================
-- القسم 16: تخزين الصور الشخصية (Storage Bucket)
-- =====================================================================
-- يُنشئ bucket خاص لصور الملفات الشخصية مع سياسات أمان:
-- كل مستخدم يقرأ/يكتب/يحذف صوره فقط (مجلده = user_id).
-- =====================================================================
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'masar-avatars',
    'masar-avatars',
    FALSE,
    5242880,  -- 5 ميجابايت
    ARRAY['image/jpeg','image/png','image/webp']
)
ON CONFLICT (id) DO UPDATE SET
    public             = FALSE,
    file_size_limit    = 5242880,
    allowed_mime_types = ARRAY['image/jpeg','image/png','image/webp'];

-- سياسات التخزين: القراءة
DROP POLICY IF EXISTS "Masar avatar owner read" ON storage.objects;
CREATE POLICY "Masar avatar owner read" ON storage.objects
    FOR SELECT TO authenticated
    USING (
        bucket_id = 'masar-avatars'
        AND (storage.foldername(name))[1] = (SELECT auth.uid())::TEXT
    );

-- سياسات التخزين: الرفع
DROP POLICY IF EXISTS "Masar avatar owner insert" ON storage.objects;
CREATE POLICY "Masar avatar owner insert" ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'masar-avatars'
        AND (storage.foldername(name))[1] = (SELECT auth.uid())::TEXT
    );

-- سياسات التخزين: التحديث
DROP POLICY IF EXISTS "Masar avatar owner update" ON storage.objects;
CREATE POLICY "Masar avatar owner update" ON storage.objects
    FOR UPDATE TO authenticated
    USING (
        bucket_id = 'masar-avatars'
        AND (storage.foldername(name))[1] = (SELECT auth.uid())::TEXT
    )
    WITH CHECK (
        bucket_id = 'masar-avatars'
        AND (storage.foldername(name))[1] = (SELECT auth.uid())::TEXT
    );

-- سياسات التخزين: الحذف
DROP POLICY IF EXISTS "Masar avatar owner delete" ON storage.objects;
CREATE POLICY "Masar avatar owner delete" ON storage.objects
    FOR DELETE TO authenticated
    USING (
        bucket_id = 'masar-avatars'
        AND (storage.foldername(name))[1] = (SELECT auth.uid())::TEXT
    );


-- =====================================================================
-- القسم 17: الصلاحيات النهائية (Grants)
-- =====================================================================
-- • سحب كل الصلاحيات من anon و public
-- • منح SELECT/INSERT/UPDATE/DELETE للمستخدمين المسجلين فقط
-- • منح تنفيذ الدوال للمستخدمين المسجلين فقط
-- =====================================================================

-- صلاحيات الجداول
REVOKE ALL ON TABLE
    public.masar_people,
    public.masar_transactions,
    public.masar_profiles
FROM anon, public;

GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
    public.masar_people,
    public.masar_transactions,
    public.masar_profiles
TO authenticated;

GRANT SELECT, INSERT ON TABLE public.masar_sync_log TO authenticated;

GRANT USAGE ON SCHEMA public TO authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.masar_sync_seq TO authenticated;

-- صلاحيات الدوال
GRANT EXECUTE ON FUNCTION public.masar_sync_push(JSONB, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_sync_pull(BIGINT, INT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_record_transaction(UUID,TEXT,NUMERIC,UUID,TEXT,DATE,DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_update_transaction(UUID,TEXT,NUMERIC,UUID,TEXT,DATE,DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_delete_transaction(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_wipe_own_data() TO authenticated;

-- سحب الصلاحيات من المستخدمين غير المسجلين
REVOKE ALL ON FUNCTION public.masar_sync_push(JSONB, TEXT) FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_sync_pull(BIGINT, INT) FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_record_transaction(UUID,TEXT,NUMERIC,UUID,TEXT,DATE,DATE) FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_update_transaction(UUID,TEXT,NUMERIC,UUID,TEXT,DATE,DATE) FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_delete_transaction(UUID) FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_wipe_own_data() FROM public, anon;


COMMIT;


-- =====================================================================
-- ✅ استعلامات التحقق بعد التنفيذ (نفّذ كل سطر منفصلاً)
-- =====================================================================
--
-- 1) تحقق من الجداول والأعمدة:
-- SELECT table_name, column_name, data_type, is_nullable
-- FROM information_schema.columns
-- WHERE table_schema = 'public'
--   AND table_name IN ('masar_profiles','masar_people','masar_transactions','masar_sync_log')
-- ORDER BY table_name, ordinal_position;
--
-- 2) تحقق من سياسات RLS:
-- SELECT tablename, policyname, cmd, qual
-- FROM pg_policies
-- WHERE schemaname = 'public'
--   AND tablename IN ('masar_profiles','masar_people','masar_transactions','masar_sync_log')
-- ORDER BY tablename, policyname;
--
-- 3) تحقق من الدوال:
-- SELECT routine_name, routine_type
-- FROM information_schema.routines
-- WHERE routine_schema = 'public'
--   AND routine_name LIKE 'masar_%'
-- ORDER BY routine_name;
--
-- 4) تحقق من المشغلات:
-- SELECT trigger_name, event_object_table, event_manipulation
-- FROM information_schema.triggers
-- WHERE trigger_schema = 'public'
--   AND trigger_name LIKE 'masar_%'
-- ORDER BY event_object_table, trigger_name;
--
-- 5) اختبار السحب التدريجي:
-- SELECT public.masar_sync_pull(0) -> 'cursor';
--
-- 6) تحقق من bucket التخزين:
-- SELECT id, public FROM storage.buckets WHERE id = 'masar-avatars';
-- =====================================================================


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: supabase_subscriptions.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
-- =====================================================================
-- مسار | MASAR — نظام الاشتراكات والباقات (Supabase)
-- =====================================================================
-- نفّذ هذا الملف في Supabase Dashboard > SQL Editor > Run
-- الملف آمن التكرار (idempotent).
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 1) جدول الباقات (masar_plans)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.masar_plans (
    id                TEXT PRIMARY KEY,                  -- free | pro_monthly | pro_yearly
    name_ar           TEXT NOT NULL,
    description_ar    TEXT NOT NULL DEFAULT '',
    price             NUMERIC(18,2) NOT NULL DEFAULT 0,
    currency          TEXT NOT NULL DEFAULT 'SAR',
    duration_days     INTEGER NOT NULL DEFAULT 0,        -- 0 = دائم، 30 = شهري، 365 = سنوي
    max_people        INTEGER,                           -- NULL = غير محدود
    max_tx_per_month  INTEGER,                           -- NULL = غير محدود
    features          JSONB NOT NULL DEFAULT '{}'::JSONB,
    sort_order        INTEGER NOT NULL DEFAULT 0,
    active            BOOLEAN NOT NULL DEFAULT TRUE,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- إدراج الباقات الافتراضية
INSERT INTO public.masar_plans
    (id, name_ar, description_ar, price, currency, duration_days, max_people, max_tx_per_month, features, sort_order)
VALUES
    (
        'free',
        'الباقة المجانية',
        'مناسبة للبداية وإدارة الحسابات الأساسية',
        0, 'SAR', 0, 20, 100,
        '{"sync": true, "whatsapp": true, "export_json": true, "export_csv": false, "reports_advanced": false, "multi_device": false}'::JSONB,
        1
    ),
    (
        'pro_monthly',
        'مسار برو (شهري)',
        'عملاء ومعاملات غير محدودة + تصدير CSV + تقارير ومزامنة كاملة',
        19, 'SAR', 30, NULL, NULL,
        '{"sync": true, "whatsapp": true, "export_json": true, "export_csv": true, "reports_advanced": true, "multi_device": true}'::JSONB,
        2
    ),
    (
        'pro_yearly',
        'مسار برو (سنوي)',
        'كل مزايا برو لمدة سنة كاملة مع توفير شهرين',
        190, 'SAR', 365, NULL, NULL,
        '{"sync": true, "whatsapp": true, "export_json": true, "export_csv": true, "reports_advanced": true, "multi_device": true}'::JSONB,
        3
    )
ON CONFLICT (id) DO UPDATE SET
    name_ar          = EXCLUDED.name_ar,
    description_ar   = EXCLUDED.description_ar,
    price            = EXCLUDED.price,
    currency         = EXCLUDED.currency,
    duration_days    = EXCLUDED.duration_days,
    max_people       = EXCLUDED.max_people,
    max_tx_per_month = EXCLUDED.max_tx_per_month,
    features         = EXCLUDED.features,
    sort_order       = EXCLUDED.sort_order;


-- ---------------------------------------------------------------------
-- 2) جدول اشتراكات المستخدمين (masar_subscriptions)
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.masar_subscriptions (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id          UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    plan_id          TEXT NOT NULL REFERENCES public.masar_plans(id),
    status           TEXT NOT NULL DEFAULT 'active'
                         CHECK (status IN ('trial', 'active', 'past_due', 'canceled', 'expired')),
    starts_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    ends_at          TIMESTAMPTZ,
    trial_used       BOOLEAN NOT NULL DEFAULT FALSE,
    payment_provider TEXT NOT NULL DEFAULT 'manual',     -- manual | stripe | moyasar | apple | google
    provider_sub_id  TEXT,
    auto_renew       BOOLEAN NOT NULL DEFAULT FALSE,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT masar_subscriptions_user_unique UNIQUE (user_id)
);

CREATE INDEX IF NOT EXISTS masar_subscriptions_status_idx
    ON public.masar_subscriptions(status, ends_at);


-- ---------------------------------------------------------------------
-- 3) جدول طلبات الترقية / الدفع اليدوي (masar_subscription_requests)
-- ---------------------------------------------------------------------
-- مفيد للتحويل البنكي أو المحافظ الإلكترونية قبل ربط بوابة دفع آلية
CREATE TABLE IF NOT EXISTS public.masar_subscription_requests (
    id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id       UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    plan_id       TEXT NOT NULL REFERENCES public.masar_plans(id),
    payment_ref   TEXT NOT NULL DEFAULT '',
    note          TEXT NOT NULL DEFAULT '',
    status        TEXT NOT NULL DEFAULT 'pending'
                      CHECK (status IN ('pending', 'approved', 'rejected')),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    reviewed_at   TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS masar_sub_requests_user_idx
    ON public.masar_subscription_requests(user_id, created_at DESC);


-- ---------------------------------------------------------------------
-- 4) سياسات الأمان (RLS)
-- ---------------------------------------------------------------------
ALTER TABLE public.masar_plans                 ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masar_subscriptions         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masar_subscription_requests ENABLE ROW LEVEL SECURITY;

-- الباقات: قراءة فقط للمستخدمين المسجلين
DROP POLICY IF EXISTS masar_plans_select_auth ON public.masar_plans;
CREATE POLICY masar_plans_select_auth ON public.masar_plans
    FOR SELECT TO authenticated
    USING (active = TRUE);

-- الاشتراكات: المستخدم يقرأ اشتراكه فقط (التعديل يتم عبر RPC أو service_role فقط)
DROP POLICY IF EXISTS masar_subscriptions_select_own ON public.masar_subscriptions;
CREATE POLICY masar_subscriptions_select_own ON public.masar_subscriptions
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

-- طلبات الترقية: المستخدم يقرأ ويُنشئ طلباته فقط
DROP POLICY IF EXISTS masar_sub_requests_select_own ON public.masar_subscription_requests;
CREATE POLICY masar_sub_requests_select_own ON public.masar_subscription_requests
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS masar_sub_requests_insert_own ON public.masar_subscription_requests;
CREATE POLICY masar_sub_requests_insert_own ON public.masar_subscription_requests
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (SELECT auth.uid()) AND status = 'pending');


-- ---------------------------------------------------------------------
-- 5) دالة جلب حالة اشتراك المستخدم + الاستهلاك الحالي
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.masar_get_my_subscription()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid          UUID := auth.uid();
    v_sub          public.masar_subscriptions%ROWTYPE;
    v_plan         public.masar_plans%ROWTYPE;
    v_people_cnt   INTEGER := 0;
    v_tx_month_cnt INTEGER := 0;
    v_days_left    INTEGER := NULL;
    v_pending_req  JSONB := NULL;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'AUTH_REQUIRED';
    END IF;

    -- جلب الاشتراك الحالي إن وجد
    SELECT * INTO v_sub
    FROM public.masar_subscriptions s
    WHERE s.user_id = v_uid;

    -- إذا لم يكن لديه سجل، ننشئ له الباقة المجانية افتراضيًا
    IF NOT FOUND THEN
        INSERT INTO public.masar_subscriptions (user_id, plan_id, status, starts_at, ends_at, trial_used)
        VALUES (v_uid, 'free', 'active', now(), NULL, FALSE)
        RETURNING * INTO v_sub;
    END IF;

    -- التحقق من انتهاء الصلاحية تلقائيًا
    IF v_sub.ends_at IS NOT NULL AND v_sub.ends_at < now() AND v_sub.status IN ('active', 'trial') THEN
        UPDATE public.masar_subscriptions
        SET status = 'expired', updated_at = now()
        WHERE id = v_sub.id
        RETURNING * INTO v_sub;
    END IF;

    -- إذا انتهى الاشتراك، يُرجع مزايا الباقة المجانية فعليًا
    IF v_sub.status IN ('expired', 'canceled') THEN
        SELECT * INTO v_plan FROM public.masar_plans WHERE id = 'free';
    ELSE
        SELECT * INTO v_plan FROM public.masar_plans WHERE id = v_sub.plan_id;
    END IF;

    IF v_sub.ends_at IS NOT NULL AND v_sub.ends_at > now() THEN
        v_days_left := GREATEST(0, CEIL(EXTRACT(EPOCH FROM (v_sub.ends_at - now())) / 86400)::INTEGER);
    END IF;

    -- حساب الاستهلاك الحالي
    SELECT COUNT(*) INTO v_people_cnt
    FROM public.masar_people p
    WHERE p.user_id = v_uid AND NOT p.deleted;

    SELECT COUNT(*) INTO v_tx_month_cnt
    FROM public.masar_transactions t
    WHERE t.user_id = v_uid
      AND NOT t.deleted
      AND t.created_at >= date_trunc('month', now());

    SELECT to_jsonb(r) INTO v_pending_req
    FROM public.masar_subscription_requests r
    WHERE r.user_id = v_uid AND r.status = 'pending'
    ORDER BY r.created_at DESC
    LIMIT 1;

    RETURN jsonb_build_object(
        'subscription', jsonb_build_object(
            'id', v_sub.id,
            'plan_id', v_sub.plan_id,
            'status', v_sub.status,
            'starts_at', v_sub.starts_at,
            'ends_at', v_sub.ends_at,
            'days_left', v_days_left,
            'trial_used', v_sub.trial_used,
            'auto_renew', v_sub.auto_renew
        ),
        'plan', to_jsonb(v_plan),
        'usage', jsonb_build_object(
            'people_count', v_people_cnt,
            'tx_this_month', v_tx_month_cnt
        ),
        'pending_request', v_pending_req,
        'plans', COALESCE((
            SELECT jsonb_agg(to_jsonb(pl) ORDER BY pl.sort_order)
            FROM public.masar_plans pl
            WHERE pl.active = TRUE
        ), '[]'::JSONB)
    );
END;
$$;


-- ---------------------------------------------------------------------
-- 6) دالة تفعيل الفترة التجريبية المجانية (14 يومًا — مرة واحدة)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.masar_activate_trial()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_sub public.masar_subscriptions%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    SELECT * INTO v_sub FROM public.masar_subscriptions WHERE user_id = v_uid FOR UPDATE;

    IF FOUND AND v_sub.trial_used THEN
        RAISE EXCEPTION 'TRIAL_ALREADY_USED';
    END IF;

    IF FOUND AND v_sub.status = 'active' AND v_sub.plan_id <> 'free' THEN
        RAISE EXCEPTION 'ALREADY_SUBSCRIBED';
    END IF;

    INSERT INTO public.masar_subscriptions
        (user_id, plan_id, status, starts_at, ends_at, trial_used, payment_provider, updated_at)
    VALUES
        (v_uid, 'pro_monthly', 'trial', now(), now() + interval '14 days', TRUE, 'manual', now())
    ON CONFLICT (user_id) DO UPDATE SET
        plan_id    = 'pro_monthly',
        status     = 'trial',
        starts_at  = now(),
        ends_at    = now() + interval '14 days',
        trial_used = TRUE,
        updated_at = now();

    RETURN public.masar_get_my_subscription();
END;
$$;


-- ---------------------------------------------------------------------
-- 7) دالة إرسال طلب ترقية (تحويل بنكي / مرجع دفع)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.masar_request_subscription(
    p_plan_id     TEXT,
    p_payment_ref TEXT DEFAULT '',
    p_note        TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_req public.masar_subscription_requests%ROWTYPE;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'AUTH_REQUIRED'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.masar_plans p
        WHERE p.id = p_plan_id AND p.active = TRUE AND p.price > 0
    ) THEN
        RAISE EXCEPTION 'INVALID_PLAN';
    END IF;

    INSERT INTO public.masar_subscription_requests (user_id, plan_id, payment_ref, note, status)
    VALUES (v_uid, p_plan_id, COALESCE(p_payment_ref, ''), COALESCE(p_note, ''), 'pending')
    RETURNING * INTO v_req;

    RETURN to_jsonb(v_req);
END;
$$;


-- ---------------------------------------------------------------------
-- 8) دالة إدارية لتفعيل اشتراك مستخدم بعد تأكيد الدفع (للمدير / Webhook)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.masar_admin_grant_subscription(
    p_user_id  UUID,
    p_plan_id  TEXT,
    p_provider TEXT DEFAULT 'manual',
    p_ref      TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_plan public.masar_plans%ROWTYPE;
    v_end  TIMESTAMPTZ;
    v_sub  public.masar_subscriptions%ROWTYPE;
BEGIN
    SELECT * INTO v_plan FROM public.masar_plans WHERE id = p_plan_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVALID_PLAN'; END IF;

    v_end := CASE WHEN v_plan.duration_days > 0
                  THEN now() + (v_plan.duration_days || ' days')::INTERVAL
                  ELSE NULL END;

    INSERT INTO public.masar_subscriptions
        (user_id, plan_id, status, starts_at, ends_at, payment_provider, provider_sub_id, updated_at)
    VALUES
        (p_user_id, p_plan_id, 'active', now(), v_end, COALESCE(p_provider, 'manual'), p_ref, now())
    ON CONFLICT (user_id) DO UPDATE SET
        plan_id          = EXCLUDED.plan_id,
        status           = 'active',
        starts_at        = now(),
        ends_at          = EXCLUDED.ends_at,
        payment_provider = EXCLUDED.payment_provider,
        provider_sub_id  = EXCLUDED.provider_sub_id,
        updated_at       = now()
    RETURNING * INTO v_sub;

    UPDATE public.masar_subscription_requests
    SET status = 'approved', reviewed_at = now()
    WHERE user_id = p_user_id AND plan_id = p_plan_id AND status = 'pending';

    RETURN to_jsonb(v_sub);
END;
$$;


-- ---------------------------------------------------------------------
-- 8.5) التحقق من حدود الباقة عند الإضافة على الخادم (Triggers)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.masar_enforce_people_limit()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid       UUID := NEW.user_id;
    v_max       INTEGER;
    v_cnt       INTEGER;
    v_status    TEXT;
    v_plan_id   TEXT;
    v_ends_at   TIMESTAMPTZ;
BEGIN
    SELECT s.status, s.plan_id, s.ends_at
    INTO v_status, v_plan_id, v_ends_at
    FROM public.masar_subscriptions s
    WHERE s.user_id = v_uid;

    IF NOT FOUND OR v_status IN ('expired', 'canceled') OR (v_ends_at IS NOT NULL AND v_ends_at < now()) THEN
        v_plan_id := 'free';
    END IF;

    SELECT p.max_people INTO v_max FROM public.masar_plans p WHERE p.id = COALESCE(v_plan_id, 'free');
    IF v_max IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT COUNT(*) INTO v_cnt FROM public.masar_people WHERE user_id = v_uid AND NOT deleted;
    IF v_cnt >= v_max THEN
        RAISE EXCEPTION 'PLAN_LIMIT_PEOPLE';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS masar_enforce_people_limit_bi ON public.masar_people;
CREATE TRIGGER masar_enforce_people_limit_bi
    BEFORE INSERT ON public.masar_people
    FOR EACH ROW EXECUTE FUNCTION public.masar_enforce_people_limit();

CREATE OR REPLACE FUNCTION public.masar_enforce_tx_limit()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid       UUID := NEW.user_id;
    v_max       INTEGER;
    v_cnt       INTEGER;
    v_status    TEXT;
    v_plan_id   TEXT;
    v_ends_at   TIMESTAMPTZ;
BEGIN
    SELECT s.status, s.plan_id, s.ends_at
    INTO v_status, v_plan_id, v_ends_at
    FROM public.masar_subscriptions s
    WHERE s.user_id = v_uid;

    IF NOT FOUND OR v_status IN ('expired', 'canceled') OR (v_ends_at IS NOT NULL AND v_ends_at < now()) THEN
        v_plan_id := 'free';
    END IF;

    SELECT p.max_tx_per_month INTO v_max FROM public.masar_plans p WHERE p.id = COALESCE(v_plan_id, 'free');
    IF v_max IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT COUNT(*) INTO v_cnt
    FROM public.masar_transactions
    WHERE user_id = v_uid
      AND NOT deleted
      AND created_at >= date_trunc('month', now());

    IF v_cnt >= v_max THEN
        RAISE EXCEPTION 'PLAN_LIMIT_TX';
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS masar_enforce_tx_limit_bi ON public.masar_transactions;
CREATE TRIGGER masar_enforce_tx_limit_bi
    BEFORE INSERT ON public.masar_transactions
    FOR EACH ROW EXECUTE FUNCTION public.masar_enforce_tx_limit();


-- ---------------------------------------------------------------------
-- 9) الصلاحيات (Grants)
-- ---------------------------------------------------------------------
REVOKE ALL ON TABLE public.masar_plans, public.masar_subscriptions, public.masar_subscription_requests FROM anon, public;
GRANT SELECT ON TABLE public.masar_plans, public.masar_subscriptions, public.masar_subscription_requests TO authenticated;
GRANT INSERT ON TABLE public.masar_subscription_requests TO authenticated;

REVOKE ALL ON FUNCTION public.masar_get_my_subscription() FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_activate_trial() FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_request_subscription(TEXT, TEXT, TEXT) FROM public, anon;
REVOKE ALL ON FUNCTION public.masar_admin_grant_subscription(UUID, TEXT, TEXT, TEXT) FROM public, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.masar_get_my_subscription() TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_activate_trial() TO authenticated;
GRANT EXECUTE ON FUNCTION public.masar_request_subscription(TEXT, TEXT, TEXT) TO authenticated;
-- masar_admin_grant_subscription محصورة على service_role فقط (للوحة الإدارة أو Webhook الدفع)
GRANT EXECUTE ON FUNCTION public.masar_admin_grant_subscription(UUID, TEXT, TEXT, TEXT) TO service_role;

COMMIT;


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 001_organizations_and_rbac.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 002_accounting_core.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 003_partners_sales_purchases_cash_inventory.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 004_saas_platform_and_control_center.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 005_legacy_migration_to_org.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 006_org_workspace_rpc.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 007_accounting_reports_rpc.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 008_sales_purchases_rpc.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 009_cash_vouchers_inventory_and_reports_rpc.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 010_subscription_lifecycle_rpc.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
-- =====================================================================
-- MASAR | مسار — Migration 010: SaaS Subscription Lifecycle RPCs & Storage
-- =====================================================================
BEGIN;

-- 1) إنشاء حاوية إثباتات الدفع (Storage Bucket)
INSERT INTO storage.buckets (id, name, public)
VALUES ('masar-payment-proofs', 'masar-payment-proofs', FALSE)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS mpp_storage_insert ON storage.objects;
CREATE POLICY mpp_storage_insert ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (bucket_id = 'masar-payment-proofs');

DROP POLICY IF EXISTS mpp_storage_select ON storage.objects;
CREATE POLICY mpp_storage_select ON storage.objects
    FOR SELECT TO authenticated
    USING (bucket_id = 'masar-payment-proofs');

-- 2) سياسات RLS إضافية لجداول المنصة (إثباتات الدفع، التذاكر، الإشعارات، الأحداث)
DROP POLICY IF EXISTS ppproof_select ON public.platform_payment_proofs;
CREATE POLICY ppproof_select ON public.platform_payment_proofs
    FOR SELECT TO authenticated
    USING (
        public.masar_is_platform_admin()
        OR EXISTS (
            SELECT 1 FROM public.platform_payments p
            WHERE p.id = payment_id AND public.masar_is_org_member(p.organization_id)
        )
    );

DROP POLICY IF EXISTS ppproof_insert ON public.platform_payment_proofs;
CREATE POLICY ppproof_insert ON public.platform_payment_proofs
    FOR INSERT TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.platform_payments p
            WHERE p.id = payment_id AND public.masar_has_permission(p.organization_id, 'billing.manage')
        )
    );

DROP POLICY IF EXISTS psup_select ON public.platform_support_tickets;
CREATE POLICY psup_select ON public.platform_support_tickets
    FOR SELECT TO authenticated
    USING (public.masar_is_org_member(organization_id) OR public.masar_is_platform_admin());

DROP POLICY IF EXISTS psup_insert ON public.platform_support_tickets;
CREATE POLICY psup_insert ON public.platform_support_tickets
    FOR INSERT TO authenticated
    WITH CHECK (public.masar_is_org_member(organization_id) AND user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS pnotif_select ON public.platform_notifications;
CREATE POLICY pnotif_select ON public.platform_notifications
    FOR SELECT TO authenticated
    USING (
        organization_id IS NULL
        OR public.masar_is_org_member(organization_id)
        OR public.masar_is_platform_admin()
    );

DROP POLICY IF EXISTS psubev_select ON public.platform_subscription_events;
CREATE POLICY psubev_select ON public.platform_subscription_events
    FOR SELECT TO authenticated
    USING (public.masar_is_org_member(organization_id) OR public.masar_is_platform_admin());

GRANT SELECT ON TABLE public.platform_notifications, public.platform_subscription_events TO authenticated;

-- 3) جلب حالة اشتراك المؤسسة كاملة مع التحقق التلقائي من انتهاء الصلاحية / فترة السماح
CREATE OR REPLACE FUNCTION public.subscription_get_my_status(p_org_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_sub public.platform_subscriptions%ROWTYPE;
    v_plan public.platform_plans%ROWTYPE;
    v_users INTEGER;
    v_branches INTEGER;
    v_warehouses INTEGER;
    v_days_left INTEGER;
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'ORG_ACCESS_DENIED';
    END IF;

    SELECT * INTO v_sub FROM public.platform_subscriptions WHERE organization_id = p_org_id FOR UPDATE;
    IF NOT FOUND THEN
        -- إنشاء اشتراك تجريبي افتراضي إذا لم يكن موجودًا
        INSERT INTO public.platform_subscriptions (organization_id, plan_id, billing_cycle, status, starts_at, ends_at)
        VALUES (p_org_id, 'free_trial', 'monthly', 'trialing', now(), now() + interval '14 days')
        RETURNING * INTO v_sub;
    END IF;

    -- التحقق التلقائي من دورة الحياة (trialing/active -> grace_period -> expired)
    IF v_sub.status IN ('trialing', 'active') AND v_sub.ends_at IS NOT NULL AND v_sub.ends_at < now() THEN
        IF v_sub.status = 'active' THEN
            UPDATE public.platform_subscriptions
            SET status = 'grace_period',
                grace_until = v_sub.ends_at + interval '7 days',
                updated_at = now()
            WHERE id = v_sub.id
            RETURNING * INTO v_sub;

            INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_status, new_status, note)
            VALUES (v_sub.id, p_org_id, 'entered_grace_period', 'active', 'grace_period', 'انتهت مدة الاشتراك ودخل في فترة السماح (7 أيام)');
        ELSE
            UPDATE public.platform_subscriptions
            SET status = 'expired',
                updated_at = now()
            WHERE id = v_sub.id
            RETURNING * INTO v_sub;

            INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_status, new_status, note)
            VALUES (v_sub.id, p_org_id, 'trial_expired', 'trialing', 'expired', 'انتهت الفترة التجريبية');
        END IF;
    ELSIF v_sub.status = 'grace_period' AND v_sub.grace_until IS NOT NULL AND v_sub.grace_until < now() THEN
        UPDATE public.platform_subscriptions
        SET status = 'expired',
            updated_at = now()
        WHERE id = v_sub.id
        RETURNING * INTO v_sub;

        INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_status, new_status, note)
        VALUES (v_sub.id, p_org_id, 'grace_expired', 'grace_period', 'expired', 'انتهت فترة السماح');
    END IF;

    SELECT * INTO v_plan FROM public.platform_plans WHERE id = v_sub.plan_id;

    SELECT COUNT(*) INTO v_users FROM public.organization_members WHERE organization_id = p_org_id AND status = 'active';
    SELECT COUNT(*) INTO v_branches FROM public.branches WHERE organization_id = p_org_id AND active = TRUE;
    SELECT COUNT(*) INTO v_warehouses FROM public.warehouses WHERE organization_id = p_org_id AND active = TRUE;

    v_days_left := CASE
        WHEN v_sub.status = 'grace_period' AND v_sub.grace_until IS NOT NULL THEN GREATEST(0, CEIL(EXTRACT(EPOCH FROM (v_sub.grace_until - now())) / 86400)::INTEGER)
        WHEN v_sub.ends_at IS NOT NULL THEN GREATEST(0, CEIL(EXTRACT(EPOCH FROM (v_sub.ends_at - now())) / 86400)::INTEGER)
        ELSE NULL
    END;

    RETURN jsonb_build_object(
        'subscription', to_jsonb(v_sub) || jsonb_build_object('days_left', v_days_left),
        'plan', to_jsonb(v_plan),
        'features', COALESCE((SELECT jsonb_agg(f) FROM public.platform_plan_features f WHERE f.plan_id = v_sub.plan_id), '[]'::JSONB),
        'usage', jsonb_build_object(
            'users_count', v_users,
            'branches_count', v_branches,
            'warehouses_count', v_warehouses
        ),
        'plans', COALESCE((SELECT jsonb_agg(p ORDER BY p.sort_order) FROM public.platform_plans p WHERE p.active = TRUE), '[]'::JSONB),
        'invoices', COALESCE((SELECT jsonb_agg(i ORDER BY i.issued_at DESC) FROM (SELECT * FROM public.platform_invoices WHERE organization_id = p_org_id ORDER BY issued_at DESC LIMIT 20) i), '[]'::JSONB),
        'payments', COALESCE((SELECT jsonb_agg(py ORDER BY py.created_at DESC) FROM (SELECT * FROM public.platform_payments WHERE organization_id = p_org_id ORDER BY created_at DESC LIMIT 20) py), '[]'::JSONB),
        'events', COALESCE((SELECT jsonb_agg(ev ORDER BY ev.created_at DESC) FROM (SELECT * FROM public.platform_subscription_events WHERE organization_id = p_org_id ORDER BY created_at DESC LIMIT 20) ev), '[]'::JSONB),
        'notifications', COALESCE((SELECT jsonb_agg(n ORDER BY n.created_at DESC) FROM (SELECT * FROM public.platform_notifications WHERE organization_id = p_org_id OR organization_id IS NULL ORDER BY created_at DESC LIMIT 15) n), '[]'::JSONB)
    );
END;
$$;

-- 4) طلب ترقية أو تجديد باقة (إنشاء فاتورة اشتراك محسوبة على الخادم)
CREATE OR REPLACE FUNCTION public.subscription_request_upgrade(
    p_org_id        UUID,
    p_plan_id       TEXT,
    p_billing_cycle TEXT DEFAULT 'monthly',
    p_coupon_code   TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_plan public.platform_plans%ROWTYPE;
    v_sub public.platform_subscriptions%ROWTYPE;
    v_coupon public.platform_coupons%ROWTYPE;
    v_subtotal NUMERIC(18,2);
    v_discount NUMERIC(18,2) := 0;
    v_total NUMERIC(18,2);
    v_inv_no TEXT;
    v_inv public.platform_invoices%ROWTYPE;
    v_code TEXT := UPPER(TRIM(COALESCE(p_coupon_code, '')));
BEGIN
    IF NOT public.masar_has_permission(p_org_id, 'billing.manage') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF p_billing_cycle NOT IN ('monthly','yearly') THEN
        RAISE EXCEPTION 'INVALID_BILLING_CYCLE';
    END IF;

    SELECT * INTO v_plan FROM public.platform_plans WHERE id = p_plan_id AND active = TRUE;
    IF NOT FOUND THEN RAISE EXCEPTION 'PLAN_NOT_FOUND'; END IF;

    v_subtotal := CASE WHEN p_billing_cycle = 'yearly' THEN v_plan.yearly_price ELSE v_plan.monthly_price END;
    IF v_subtotal <= 0 THEN
        RAISE EXCEPTION 'PLAN_NOT_PURCHASABLE';
    END IF;

    IF v_code <> '' THEN
        SELECT * INTO v_coupon FROM public.platform_coupons WHERE code = v_code FOR UPDATE;
        IF NOT FOUND OR NOT v_coupon.active THEN
            RAISE EXCEPTION 'COUPON_INVALID';
        END IF;
        IF v_coupon.expires_at IS NOT NULL AND v_coupon.expires_at < now() THEN
            RAISE EXCEPTION 'COUPON_EXPIRED';
        END IF;
        IF v_coupon.max_uses IS NOT NULL AND v_coupon.used_count >= v_coupon.max_uses THEN
            RAISE EXCEPTION 'COUPON_LIMIT_REACHED';
        END IF;

        IF v_coupon.discount_type = 'percent' THEN
            v_discount := ROUND(v_subtotal * (v_coupon.discount_value / 100.0), 2);
        ELSE
            v_discount := LEAST(v_subtotal, v_coupon.discount_value);
        END IF;

        UPDATE public.platform_coupons SET used_count = used_count + 1 WHERE code = v_code;
    END IF;

    v_total := GREATEST(0, v_subtotal - v_discount);
    SELECT * INTO v_sub FROM public.platform_subscriptions WHERE organization_id = p_org_id;

    v_inv_no := 'SUB-' || to_char(now(), 'YYYYMMDD') || '-' || UPPER(substr(replace(gen_random_uuid()::TEXT, '-', ''), 1, 6));

    INSERT INTO public.platform_invoices (
        invoice_number, organization_id, subscription_id, plan_id, billing_cycle,
        subtotal, discount_amount, coupon_code, total_amount, currency, status
    ) VALUES (
        v_inv_no, p_org_id, v_sub.id, p_plan_id, p_billing_cycle,
        v_subtotal, v_discount, NULLIF(v_code, ''), v_total, v_plan.currency, 'unpaid'
    )
    RETURNING * INTO v_inv;

    IF v_sub.id IS NOT NULL THEN
        INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, old_plan_id, new_plan_id, actor_user_id, note)
        VALUES (v_sub.id, p_org_id, 'upgrade_requested', v_sub.plan_id, p_plan_id, auth.uid(), 'فاتورة رقم ' || v_inv_no);
    END IF;

    RETURN to_jsonb(v_inv);
END;
$$;

-- 5) تقديم إثبات دفع يدوي لفاتورة اشتراك
CREATE OR REPLACE FUNCTION public.subscription_submit_payment(
    p_invoice_id   UUID,
    p_method       TEXT,
    p_reference_no TEXT,
    p_amount       NUMERIC,
    p_storage_path TEXT DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_inv public.platform_invoices%ROWTYPE;
    v_pay public.platform_payments%ROWTYPE;
BEGIN
    SELECT * INTO v_inv FROM public.platform_invoices WHERE id = p_invoice_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'INVOICE_NOT_FOUND'; END IF;

    IF NOT public.masar_has_permission(v_inv.organization_id, 'billing.manage') THEN
        RAISE EXCEPTION 'PERMISSION_DENIED';
    END IF;
    IF v_inv.status IN ('paid','void') THEN
        RAISE EXCEPTION 'INVOICE_ALREADY_SETTLED';
    END IF;
    IF p_method NOT IN ('bank_transfer','remittance','deposit','card') THEN
        RAISE EXCEPTION 'INVALID_PAYMENT_METHOD';
    END IF;

    INSERT INTO public.platform_payments (
        invoice_id, organization_id, provider, method, reference_no, amount, currency, status
    ) VALUES (
        v_inv.id, v_inv.organization_id, 'manual', p_method, TRIM(COALESCE(p_reference_no, '')),
        GREATEST(0.01, COALESCE(p_amount, v_inv.total_amount)), v_inv.currency, 'pending'
    )
    RETURNING * INTO v_pay;

    IF TRIM(COALESCE(p_storage_path, '')) <> '' THEN
        INSERT INTO public.platform_payment_proofs (payment_id, storage_path, uploaded_by)
        VALUES (v_pay.id, TRIM(p_storage_path), auth.uid());
    END IF;

    UPDATE public.platform_invoices SET status = 'pending_review' WHERE id = v_inv.id;

    IF v_inv.subscription_id IS NOT NULL THEN
        INSERT INTO public.platform_subscription_events (subscription_id, organization_id, event_type, actor_user_id, note)
        VALUES (v_inv.subscription_id, v_inv.organization_id, 'payment_submitted', auth.uid(), 'مرجع الدفع: ' || COALESCE(p_reference_no, '—'));
    END IF;

    RETURN jsonb_build_object('ok', TRUE, 'payment', to_jsonb(v_pay));
END;
$$;

-- 6) التحقق من الحدود والميزات حسب الباقة
CREATE OR REPLACE FUNCTION public.subscription_check_limit(
    p_org_id    UUID,
    p_limit_key TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_sub public.platform_subscriptions%ROWTYPE;
    v_plan public.platform_plans%ROWTYPE;
    v_cur INTEGER := 0;
    v_max INTEGER := NULL;
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'ORG_ACCESS_DENIED';
    END IF;

    SELECT * INTO v_sub FROM public.platform_subscriptions WHERE organization_id = p_org_id;
    SELECT * INTO v_plan FROM public.platform_plans WHERE id = COALESCE(v_sub.plan_id, 'free_trial');

    IF p_limit_key = 'users' THEN
        SELECT COUNT(*) INTO v_cur FROM public.organization_members WHERE organization_id = p_org_id AND status = 'active';
        v_max := v_plan.max_users;
    ELSIF p_limit_key = 'branches' THEN
        SELECT COUNT(*) INTO v_cur FROM public.branches WHERE organization_id = p_org_id AND active = TRUE;
        v_max := v_plan.max_branches;
    ELSIF p_limit_key = 'warehouses' THEN
        SELECT COUNT(*) INTO v_cur FROM public.warehouses WHERE organization_id = p_org_id AND active = TRUE;
        v_max := v_plan.max_warehouses;
    END IF;

    RETURN jsonb_build_object(
        'allowed', (v_max IS NULL OR v_cur < v_max),
        'current', v_cur,
        'max', v_max,
        'status', COALESCE(v_sub.status, 'trialing')
    );
END;
$$;

-- 7) إرسال تذكرة دعم فني من المؤسسة
CREATE OR REPLACE FUNCTION public.subscription_submit_ticket(
    p_org_id   UUID,
    p_subject  TEXT,
    p_message  TEXT,
    p_priority TEXT DEFAULT 'normal'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_ticket public.platform_support_tickets%ROWTYPE;
BEGIN
    IF NOT public.masar_is_org_member(p_org_id) THEN
        RAISE EXCEPTION 'ORG_ACCESS_DENIED';
    END IF;
    IF TRIM(COALESCE(p_subject, '')) = '' OR TRIM(COALESCE(p_message, '')) = '' THEN
        RAISE EXCEPTION 'SUBJECT_AND_MESSAGE_REQUIRED';
    END IF;

    INSERT INTO public.platform_support_tickets (organization_id, user_id, subject, message, priority)
    VALUES (p_org_id, auth.uid(), TRIM(p_subject), TRIM(p_message), CASE WHEN p_priority IN ('low','normal','high','urgent') THEN p_priority ELSE 'normal' END)
    RETURNING * INTO v_ticket;

    RETURN to_jsonb(v_ticket);
END;
$$;

GRANT EXECUTE ON FUNCTION public.subscription_get_my_status(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_request_upgrade(UUID, TEXT, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_submit_payment(UUID, TEXT, TEXT, NUMERIC, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_check_limit(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.subscription_submit_ticket(UUID, TEXT, TEXT, TEXT) TO authenticated;

COMMIT;


-- >>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>>
-- FILE: 011_admin_panel_rpc.sql
-- <<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<<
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


