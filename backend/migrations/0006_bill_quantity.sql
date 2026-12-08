-- 旧快照仍保留字段缺省；新客户端按契约补入数量 1。
ALTER TABLE bills ADD COLUMN quantity bigint;
ALTER TABLE bills ADD COLUMN pricing_mode text;
ALTER TABLE bills ADD COLUMN original_unit_price_cents bigint;
ALTER TABLE bills ADD COLUMN unit_price_cents bigint;

-- 只提升可无损转换的未知字段；其他扩展值继续留在 extras，避免升级丢失数据。
DO $$
DECLARE tenant TEXT;
DECLARE field TEXT;
BEGIN
    FOR tenant IN SELECT account.id FROM account LOOP
        PERFORM set_config('recoow.tenant_id', tenant, true);
        UPDATE bills SET pricing_mode = extras->>'pricing_mode',
            present_fields = present_fields || ARRAY['pricing_mode'], extras = extras - 'pricing_mode'
        WHERE extras ? 'pricing_mode' AND jsonb_typeof(extras->'pricing_mode') IN ('string', 'null');
        FOREACH field IN ARRAY ARRAY['quantity', 'original_unit_price_cents', 'unit_price_cents'] LOOP
            EXECUTE format($query$
                UPDATE bills SET %1$I = (extras->>%1$L)::bigint,
                    present_fields = present_fields || ARRAY[%1$L], extras = extras - %1$L
                WHERE extras ? %1$L AND CASE
                    WHEN extras->%1$L = 'null'::jsonb THEN true
                    WHEN jsonb_typeof(extras->%1$L) = 'number'
                        AND extras->>%1$L ~ '^-?(0|[1-9][0-9]*)$'
                    THEN (extras->>%1$L)::numeric BETWEEN -9223372036854775808 AND 9223372036854775807
                    ELSE false END
            $query$, field);
        END LOOP;
    END LOOP;
    PERFORM set_config('recoow.tenant_id', '', true);
END $$;
