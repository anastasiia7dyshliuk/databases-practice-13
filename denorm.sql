-- Практична робота №13, частина 3. Перевірка гіпотези денормалізації на обсязі, близькому до реального.
-- Дишлюк Анастасія, ІПЗ-41
-- Запуск:  psql -h localhost -U anastasiia -d college -f denorm.sql   (схема perf, ~1 млн реєстрацій, 1–2 хв)
\pset footer off
\set ON_ERROR_STOP on
SET client_min_messages = warning;
DROP SCHEMA IF EXISTS perf CASCADE;
CREATE SCHEMA perf;

-- Нормалізована схема (як college з ПР №10, без зайвих стовпців)
CREATE TABLE perf.departments (department_id INT PRIMARY KEY, code TEXT NOT NULL UNIQUE, name TEXT NOT NULL);
CREATE TABLE perf.courses (
    course_id INT PRIMARY KEY, department_id INT NOT NULL REFERENCES perf.departments,
    code TEXT NOT NULL UNIQUE, title TEXT NOT NULL, credits SMALLINT NOT NULL CHECK (credits BETWEEN 1 AND 30));
CREATE TABLE perf.students (student_id INT PRIMARY KEY, last_name TEXT NOT NULL, group_code TEXT NOT NULL);
CREATE TABLE perf.enrollments (
    student_id INT NOT NULL REFERENCES perf.students ON DELETE CASCADE,
    course_id  INT NOT NULL REFERENCES perf.courses,
    grade      SMALLINT CHECK (grade BETWEEN 0 AND 100),
    PRIMARY KEY (student_id, course_id));
CREATE INDEX ix_enrollments_course ON perf.enrollments (course_id);

-- Дані: 20 підрозділів, 400 курсів, 100 000 студентів, по 10 курсів кожному = 1 000 000 реєстрацій
SELECT setseed(0.13) \g /dev/null
INSERT INTO perf.departments SELECT d, 'D' || d, 'Підрозділ ' || d FROM generate_series(1, 20) d;
INSERT INTO perf.courses SELECT c, 1 + c % 20, 'C' || c, 'Курс ' || c, 1 + c % 8 FROM generate_series(1, 400) c;
INSERT INTO perf.students SELECT s, 'Студент ' || s, 'G-' || (s % 500) FROM generate_series(1, 100000) s;
INSERT INTO perf.enrollments
SELECT s, 1 + ((s * 7 + k * 41 + (s % 13) * k) % 400),
       CASE WHEN random() < 0.8 THEN 40 + floor(random() * 61)::int END
FROM generate_series(1, 100000) s, generate_series(1, 10) k
ON CONFLICT DO NOTHING;
ANALYZE perf.departments, perf.courses, perf.students, perf.enrollments;

-- Медіанний час виконання запиту (мс) з n запусків
CREATE FUNCTION perf.bench(q text, n int DEFAULT 7) RETURNS numeric LANGUAGE plpgsql AS $$
DECLARE t0 timestamptz; times numeric[] := '{}'; i int;
BEGIN
  FOR i IN 1..n LOOP
    t0 := clock_timestamp();
    EXECUTE q;
    times := times || (extract(epoch FROM clock_timestamp() - t0) * 1000)::numeric;
  END LOOP;
  RETURN round((SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY x) FROM unnest(times) x)::numeric, 2);
END $$;

\echo '===== Обсяг даних'
SELECT (SELECT count(*) FROM perf.courses) AS "курсів", (SELECT count(*) FROM perf.students) AS "студентів",
       (SELECT count(*) FROM perf.enrollments) AS "реєстрацій";

-- Звіт «Топ-10 курсів» (з ПР №11) на нормалізованій схемі
CREATE VIEW perf.top_normalized AS
SELECT c.code, c.title, d.name AS department, count(*) AS students, round(avg(e.grade), 1) AS avg_grade
FROM perf.enrollments e
JOIN perf.courses c USING (course_id)
JOIN perf.departments d USING (department_id)
GROUP BY c.course_id, c.code, c.title, d.name
ORDER BY students DESC, avg_grade DESC NULLS LAST
LIMIT 10;

\echo '===== Денормалізація: лічильники в courses, що підтримує тригер'
ALTER TABLE perf.courses
    ADD COLUMN students_cnt INT    NOT NULL DEFAULT 0,
    ADD COLUMN graded_cnt   INT    NOT NULL DEFAULT 0,
    ADD COLUMN grade_sum    BIGINT NOT NULL DEFAULT 0;
UPDATE perf.courses c SET students_cnt = a.n, graded_cnt = a.g, grade_sum = a.s
FROM (SELECT course_id, count(*) n, count(grade) g, coalesce(sum(grade), 0) s
      FROM perf.enrollments GROUP BY course_id) a
WHERE a.course_id = c.course_id;

CREATE FUNCTION perf.enrollments_counters() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP IN ('DELETE', 'UPDATE') THEN
    UPDATE perf.courses SET students_cnt = students_cnt - 1,
                            graded_cnt   = graded_cnt - (OLD.grade IS NOT NULL)::int,
                            grade_sum    = grade_sum - coalesce(OLD.grade, 0)
    WHERE course_id = OLD.course_id;
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    UPDATE perf.courses SET students_cnt = students_cnt + 1,
                            graded_cnt   = graded_cnt + (NEW.grade IS NOT NULL)::int,
                            grade_sum    = grade_sum + coalesce(NEW.grade, 0)
    WHERE course_id = NEW.course_id;
  END IF;
  RETURN NULL;
END $$;

CREATE VIEW perf.top_denormalized AS
SELECT c.code, c.title, d.name AS department, c.students_cnt AS students,
       round(c.grade_sum::numeric / nullif(c.graded_cnt, 0), 1) AS avg_grade
FROM perf.courses c JOIN perf.departments d USING (department_id)
ORDER BY students DESC, avg_grade DESC NULLS LAST
LIMIT 10;

\echo '-- звіти однакові?'
SELECT count(*) AS "рядків, що відрізняються" FROM (
  (SELECT * FROM perf.top_normalized EXCEPT SELECT * FROM perf.top_denormalized)
  UNION ALL (SELECT * FROM perf.top_denormalized EXCEPT SELECT * FROM perf.top_normalized)) x;
SELECT * FROM perf.top_denormalized LIMIT 5;

\echo '-- альтернатива: матеріалізоване представлення (оновлюється вручну)'
CREATE MATERIALIZED VIEW perf.top_mv AS
SELECT c.course_id, c.code, c.title, d.name AS department, count(*) AS students, round(avg(e.grade), 1) AS avg_grade
FROM perf.enrollments e JOIN perf.courses c USING (course_id) JOIN perf.departments d USING (department_id)
GROUP BY c.course_id, c.code, c.title, d.name;
CREATE UNIQUE INDEX ON perf.top_mv (course_id);

\echo '===== Вимірювання читання (медіана з 7 запусків, мс)'
SELECT 'Топ-10, нормалізована схема (GROUP BY по 1 млн)' AS "операція", perf.bench('SELECT * FROM perf.top_normalized') AS "мс"
UNION ALL SELECT 'Топ-10 з лічильників courses', perf.bench('SELECT * FROM perf.top_denormalized')
UNION ALL SELECT 'Топ-10 з матеріалізованого представлення', perf.bench('SELECT * FROM perf.top_mv ORDER BY students DESC, avg_grade DESC NULLS LAST LIMIT 10')
UNION ALL SELECT 'REFRESH MATERIALIZED VIEW CONCURRENTLY', perf.bench('REFRESH MATERIALIZED VIEW CONCURRENTLY perf.top_mv', 3);

\echo '===== Вимірювання запису: 20 000 нових реєстрацій (студенти 100001–102000 по 10 курсів)'
INSERT INTO perf.students SELECT s, 'Студент ' || s, 'G-new' FROM generate_series(100001, 102000) s;
CREATE TABLE perf.batch AS
SELECT s AS student_id, 1 + ((s * 11 + k * 37) % 400) AS course_id, (40 + (s + k) % 61)::smallint AS grade
FROM generate_series(100001, 102000) s, generate_series(1, 10) k;
DELETE FROM perf.batch b USING (SELECT ctid, row_number() OVER (PARTITION BY student_id, course_id) rn FROM perf.batch) d
WHERE b.ctid = d.ctid AND d.rn > 1;
SELECT count(*) AS "рядків у пакеті" FROM perf.batch;

CREATE FUNCTION perf.insert_batch() RETURNS void LANGUAGE plpgsql AS $$
DECLARE r record;
BEGIN
  -- по одному рядку, як робить застосунок при реєстрації студентів
  FOR r IN SELECT * FROM perf.batch LOOP
    INSERT INTO perf.enrollments VALUES (r.student_id, r.course_id, r.grade);
  END LOOP;
  DELETE FROM perf.enrollments WHERE student_id > 100000;
END $$;
SELECT 'INSERT 20 000 рядків + DELETE, без тригера' AS "операція", perf.bench('SELECT perf.insert_batch()', 3) AS "мс" \gset nt_
CREATE TRIGGER trg_enrollments_counters AFTER INSERT OR UPDATE OF course_id, grade OR DELETE
    ON perf.enrollments FOR EACH ROW EXECUTE FUNCTION perf.enrollments_counters();
SELECT perf.bench('SELECT perf.insert_batch()', 3) AS "мс" \gset wt_
SELECT 'без тригера' AS "варіант", :nt_мс AS "мс на 40 000 змін", round(:nt_мс / 40000 * 1000, 1) AS "мкс на рядок"
UNION ALL SELECT 'з тригером', :wt_мс, round(:wt_мс / 40000 * 1000, 1);

\echo '===== Узгодженість: лічильники проти перерахунку з enrollments'
CREATE VIEW perf.counters_check AS
SELECT count(*) AS "курсів із розбіжністю"
FROM perf.courses c
LEFT JOIN (SELECT course_id, count(*) n, count(grade) g, coalesce(sum(grade), 0) s
           FROM perf.enrollments GROUP BY course_id) a USING (course_id)
WHERE (c.students_cnt, c.graded_cnt, c.grade_sum) IS DISTINCT FROM (coalesce(a.n, 0), coalesce(a.g, 0), coalesce(a.s, 0));
\echo '-- після INSERT/UPDATE/DELETE через тригер'
UPDATE perf.enrollments SET grade = 100 WHERE student_id <= 1000 AND grade IS NULL;
UPDATE perf.enrollments SET course_id = 400 WHERE student_id = 5 AND course_id = (SELECT min(course_id) FROM perf.enrollments WHERE student_id = 5)
  AND NOT EXISTS (SELECT 1 FROM perf.enrollments WHERE student_id = 5 AND course_id = 400);
DELETE FROM perf.students WHERE student_id BETWEEN 2001 AND 3000;   -- каскадно видаляє реєстрації, тригер спрацьовує
SELECT * FROM perf.counters_check;

\echo '===== Ризики (у транзакції, що відкочується)'
\set ON_ERROR_STOP off
BEGIN;
\echo '-- ризик 1: пряме редагування лічильника в обхід тригера'
UPDATE perf.courses SET students_cnt = students_cnt + 5 WHERE course_id = 1;
SELECT * FROM perf.counters_check;
ROLLBACK;
BEGIN;
\echo '-- ризик 2: TRUNCATE не запускає рядкові тригери'
TRUNCATE perf.enrollments;
SELECT * FROM perf.counters_check;
ROLLBACK;
