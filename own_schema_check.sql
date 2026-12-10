-- Практична робота №13, частина 2. Чи потрібні 4НФ/5НФ для власних схем (college, norm, library).
-- Відношення в BCNF може порушувати 4НФ/5НФ, лише якщо воно має складений ключ із ≥ 3 атрибутів,
-- який охоплює всі (або майже всі) стовпці: лише тоді незалежні багатозначні факти можуть
-- «перемножуватися». Запит знаходить такі таблиці за системним каталогом.
\pset footer off
SELECT tc.table_schema || '.' || tc.table_name                    AS "таблиця",
       (SELECT count(*) FROM information_schema.columns c
         WHERE c.table_schema = tc.table_schema AND c.table_name = tc.table_name) AS "стовпців",
       count(kcu.column_name)                                      AS "у первинному ключі",
       string_agg(kcu.column_name, ', ' ORDER BY kcu.ordinal_position) AS "ключ",
       CASE WHEN count(kcu.column_name) >= 3 THEN 'перевірити MVD/JD'
            ELSE 'ключ < 3 атрибутів: MVD/JD не порушують 4НФ/5НФ' END AS "висновок"
FROM information_schema.table_constraints tc
JOIN information_schema.key_column_usage kcu
  ON kcu.constraint_name = tc.constraint_name AND kcu.table_schema = tc.table_schema
WHERE tc.constraint_type = 'PRIMARY KEY' AND tc.table_schema IN ('college', 'norm', 'library')
GROUP BY tc.table_schema, tc.table_name
ORDER BY "у первинному ключі" DESC, 1;
