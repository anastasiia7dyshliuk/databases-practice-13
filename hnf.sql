-- Практична робота №13, частина 1. Багатозначні залежності (4НФ) і залежності з'єднання (5НФ).
-- Дишлюк Анастасія, ІПЗ-41
-- Запуск:  psql -h localhost -U anastasiia -d college -f hnf.sql   (створює схему hnf)
\pset null '—'
\pset footer off
\set ON_ERROR_STOP off
SET client_min_messages = warning;
DROP SCHEMA IF EXISTS hnf CASCADE;
CREATE SCHEMA hnf;

-- =====================================================================
\echo '===== 1. Дві незалежні багатозначні властивості в одному відношенні'
-- specialist ↠ skill | technology: навички й технології фахівця не залежать одна від одної,
-- тому щоб не стверджувати хибних зв'язків, треба зберігати ВСІ комбінації (декартів добуток).
CREATE TABLE hnf.specialist_profile (
    specialist VARCHAR(30) NOT NULL,
    skill      VARCHAR(30) NOT NULL,
    technology VARCHAR(30) NOT NULL,
    CONSTRAINT pk_specialist_profile PRIMARY KEY (specialist, skill, technology)
);
INSERT INTO hnf.specialist_profile
SELECT 'Коваль', s, t
FROM unnest(ARRAY['Проєктування БД', 'Тестування']) s,
     unnest(ARRAY['PostgreSQL', 'Python', 'Docker']) t;
INSERT INTO hnf.specialist_profile VALUES
    ('Мельник', 'Веброзробка', 'JavaScript'), ('Мельник', 'Веброзробка', 'PostgreSQL');
SELECT * FROM hnf.specialist_profile ORDER BY 1, 2, 3;

\echo '-- надмірність: кожна навичка Коваль повторена 3 рази, кожна технологія — 2 рази'
SELECT specialist, count(*) AS "рядків", count(DISTINCT skill) AS "навичок",
       count(DISTINCT technology) AS "технологій",
       count(DISTINCT skill) + count(DISTINCT technology) AS "фактів насправді"
FROM hnf.specialist_profile GROUP BY specialist ORDER BY 1;

\echo '-- аномалія вставки: Коваль опанувала Git — потрібно додати рядок для КОЖНОЇ навички'
BEGIN;
INSERT INTO hnf.specialist_profile VALUES ('Коваль', 'Проєктування БД', 'Git');   -- забули другу навичку
\echo '-- тепер дані суперечать MVD: для «Тестування» Git немає, хоча технології від навички не залежать'
SELECT skill, string_agg(technology, ', ' ORDER BY technology) AS "технології"
FROM hnf.specialist_profile WHERE specialist = 'Коваль' GROUP BY skill ORDER BY skill;
ROLLBACK;

\echo '-- перевірка MVD specialist ↠ skill: R = π(specialist,skill) ⋈ π(specialist,technology)'
SELECT (SELECT count(*) FROM hnf.specialist_profile) AS "рядків R",
       (SELECT count(*) FROM (SELECT DISTINCT specialist, skill FROM hnf.specialist_profile) a
                        JOIN (SELECT DISTINCT specialist, technology FROM hnf.specialist_profile) b USING (specialist)) AS "рядків з'єднання";

\echo '===== 2. Декомпозиція до 4НФ'
CREATE TABLE hnf.specialist_skills (
    specialist VARCHAR(30) NOT NULL,
    skill      VARCHAR(30) NOT NULL,
    CONSTRAINT pk_specialist_skills PRIMARY KEY (specialist, skill)
);
CREATE TABLE hnf.specialist_technologies (
    specialist VARCHAR(30) NOT NULL,
    technology VARCHAR(30) NOT NULL,
    CONSTRAINT pk_specialist_technologies PRIMARY KEY (specialist, technology)
);
INSERT INTO hnf.specialist_skills       SELECT DISTINCT specialist, skill      FROM hnf.specialist_profile;
INSERT INTO hnf.specialist_technologies SELECT DISTINCT specialist, technology FROM hnf.specialist_profile;
SELECT 'specialist_profile (до)' AS "таблиця", count(*) AS "рядків" FROM hnf.specialist_profile
UNION ALL SELECT 'specialist_skills', count(*) FROM hnf.specialist_skills
UNION ALL SELECT 'specialist_technologies', count(*) FROM hnf.specialist_technologies;

\echo '-- безвтратність: з''єднання двох таблиць дорівнює вихідному відношенню'
SELECT count(*) AS "R − (A ⋈ B)" FROM (
    SELECT * FROM hnf.specialist_profile
    EXCEPT SELECT specialist, skill, technology FROM hnf.specialist_skills JOIN hnf.specialist_technologies USING (specialist)) x;
SELECT count(*) AS "(A ⋈ B) − R" FROM (
    SELECT specialist, skill, technology FROM hnf.specialist_skills JOIN hnf.specialist_technologies USING (specialist)
    EXCEPT SELECT * FROM hnf.specialist_profile) x;
\echo '-- після 4НФ нова технологія — це один рядок, і суперечність неможлива'
BEGIN;
INSERT INTO hnf.specialist_technologies VALUES ('Коваль', 'Git');
SELECT skill, string_agg(technology, ', ' ORDER BY technology) AS "технології"
FROM hnf.specialist_skills JOIN hnf.specialist_technologies USING (specialist)
WHERE specialist = 'Коваль' GROUP BY skill ORDER BY skill;
ROLLBACK;

-- =====================================================================
\echo '===== 3а. Трійки «фахівець — технологія — тип проєкту» БЕЗ залежності з''єднання'
-- Допустимі лише конкретні трійки, які вирішує керівник: знання технології й досвід у типі
-- проєктів ще не означають, що фахівця ставлять на цю технологію в цьому типі проєктів.
CREATE TABLE hnf.assignment_free (
    specialist   VARCHAR(30) NOT NULL,
    technology   VARCHAR(30) NOT NULL,
    project_type VARCHAR(30) NOT NULL,
    CONSTRAINT pk_assignment_free PRIMARY KEY (specialist, technology, project_type)
);
INSERT INTO hnf.assignment_free VALUES
    ('Коваль',  'PostgreSQL', 'вебзастосунок'),
    ('Коваль',  'Python',     'аналітика'),
    ('Мельник', 'PostgreSQL', 'аналітика');
CREATE TEMP VIEW free_join AS
SELECT st.specialist, st.technology, sp.project_type
FROM (SELECT DISTINCT specialist, technology   FROM hnf.assignment_free) st
JOIN (SELECT DISTINCT specialist, project_type FROM hnf.assignment_free) sp USING (specialist)
JOIN (SELECT DISTINCT technology, project_type FROM hnf.assignment_free) tp USING (technology, project_type);
\echo '-- з''єднання трьох бінарних проєкцій дає зайву («фантомну») трійку'
SELECT f.*, CASE WHEN a.specialist IS NULL THEN 'ФАНТОМ' ELSE 'є в R' END AS "статус"
FROM free_join f LEFT JOIN hnf.assignment_free a USING (specialist, technology, project_type)
ORDER BY 1, 2, 3;

\echo '===== 3б. Те саме відношення З правилом-циклом (залежність з''єднання *(ST, SP, TP))'
-- Правило: якщо фахівець знає технологію, працює з цим типом проєктів і технологія застосовується
-- в цьому типі проєктів — фахівця можна ставити на цю технологію в цьому типі проєктів.
CREATE TABLE hnf.assignment_rule (LIKE hnf.assignment_free INCLUDING ALL);
INSERT INTO hnf.assignment_rule SELECT * FROM hnf.assignment_free;
INSERT INTO hnf.assignment_rule VALUES ('Коваль', 'PostgreSQL', 'аналітика');  -- вимагає правило
CREATE TEMP VIEW rule_join AS
SELECT st.specialist, st.technology, sp.project_type
FROM (SELECT DISTINCT specialist, technology   FROM hnf.assignment_rule) st
JOIN (SELECT DISTINCT specialist, project_type FROM hnf.assignment_rule) sp USING (specialist)
JOIN (SELECT DISTINCT technology, project_type FROM hnf.assignment_rule) tp USING (technology, project_type);
SELECT 'без JD (3а)' AS "відношення",
       (SELECT count(*) FROM hnf.assignment_free) AS "рядків R",
       (SELECT count(*) FROM free_join) AS "рядків ST⋈SP⋈TP"
UNION ALL
SELECT 'з JD (3б)', (SELECT count(*) FROM hnf.assignment_rule), (SELECT count(*) FROM rule_join);
\echo '-- жодна пара проєкцій не відновлює R навіть з правилом (тобто MVD немає, 4НФ виконується)'
SELECT count(*) AS "ST ⋈ SP (рядків)" FROM
 (SELECT DISTINCT specialist, technology FROM hnf.assignment_rule) st
 JOIN (SELECT DISTINCT specialist, project_type FROM hnf.assignment_rule) sp USING (specialist);

\echo '-- 5НФ для 3б: три бінарні таблиці, трійки — це їх з''єднання'
CREATE TABLE hnf.specialist_tech   (specialist VARCHAR(30), technology   VARCHAR(30), PRIMARY KEY (specialist, technology));
CREATE TABLE hnf.specialist_ptype  (specialist VARCHAR(30), project_type VARCHAR(30), PRIMARY KEY (specialist, project_type));
CREATE TABLE hnf.tech_ptype        (technology VARCHAR(30), project_type VARCHAR(30), PRIMARY KEY (technology, project_type));
INSERT INTO hnf.specialist_tech  SELECT DISTINCT specialist, technology   FROM hnf.assignment_rule;
INSERT INTO hnf.specialist_ptype SELECT DISTINCT specialist, project_type FROM hnf.assignment_rule;
INSERT INTO hnf.tech_ptype       SELECT DISTINCT technology, project_type FROM hnf.assignment_rule;
CREATE VIEW hnf.assignment_5nf AS
SELECT st.specialist, st.technology, sp.project_type
FROM hnf.specialist_tech st
JOIN hnf.specialist_ptype sp USING (specialist)
JOIN hnf.tech_ptype tp USING (technology, project_type);
SELECT count(*) AS "різниця assignment_rule і 5НФ-з'єднання" FROM (
    (SELECT * FROM hnf.assignment_rule EXCEPT SELECT * FROM hnf.assignment_5nf)
    UNION ALL (SELECT * FROM hnf.assignment_5nf EXCEPT SELECT * FROM hnf.assignment_rule)) d;
\echo '-- аномалія 3б у 4НФ-таблиці: Мельник починає працювати з вебзастосунками —'
\echo '-- правило вимагає додати трійку (Мельник, PostgreSQL, вебзастосунок); у 5НФ це один рядок і трійка виводиться сама'
BEGIN;
INSERT INTO hnf.specialist_ptype VALUES ('Мельник', 'вебзастосунок');
SELECT * FROM hnf.assignment_5nf WHERE specialist = 'Мельник' ORDER BY 2, 3;
ROLLBACK;
