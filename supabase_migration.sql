-- =====================================================
-- VOTADIGITAL PYC — INSTALACIÓN COMPLETA DESDE CERO
-- Ejecutar en Supabase SQL Editor
-- =====================================================
-- Este script crea TODAS las tablas, vistas, funciones
-- y datos iniciales necesarios para el sistema.
-- Es seguro ejecutarlo en una base de datos vacía.
-- =====================================================


-- =====================================================
-- 1. TABLA: config
--    Configuración general del sistema electoral
-- =====================================================
CREATE TABLE IF NOT EXISTS config (
  id                INTEGER PRIMARY KEY DEFAULT 1,
  school_name       TEXT    NOT NULL DEFAULT 'Institución Educativa',
  school_logo_url   TEXT    NOT NULL DEFAULT '',
  voting_password   TEXT    NOT NULL DEFAULT '',
  election_status   TEXT    NOT NULL DEFAULT 'closed'
                    CHECK (election_status IN ('open', 'closed')),
  election_mode     TEXT    NOT NULL DEFAULT 'personero'
                    CHECK (election_mode IN ('personero', 'contralor', 'ambos'))
);

CREATE UNIQUE INDEX IF NOT EXISTS config_single_row ON config (id);

INSERT INTO config (id, school_name, school_logo_url, voting_password, election_status, election_mode)
VALUES (1, 'Institución Educativa', '', '', 'closed', 'personero')
ON CONFLICT (id) DO NOTHING;


-- =====================================================
-- 2. TABLA: candidates
-- =====================================================
CREATE TABLE IF NOT EXISTS candidates (
  id          UUID    PRIMARY KEY DEFAULT gen_random_uuid(),
  name        TEXT    NOT NULL,
  party       TEXT    NOT NULL DEFAULT '',
  photo_url   TEXT    NOT NULL DEFAULT '',
  votes       INTEGER NOT NULL DEFAULT 0,
  sort_order  INTEGER,
  role        TEXT    NOT NULL DEFAULT 'personero'
              CHECK (role IN ('personero', 'contralor'))
);

CREATE INDEX IF NOT EXISTS idx_candidates_role       ON candidates (role);
CREATE INDEX IF NOT EXISTS idx_candidates_sort_order ON candidates (sort_order);


-- =====================================================
-- 3. TABLA: students
-- =====================================================
CREATE TABLE IF NOT EXISTS students (
  id               UUID    PRIMARY KEY DEFAULT gen_random_uuid(),
  full_name        TEXT    NOT NULL,
  grade            TEXT    NOT NULL,
  course           TEXT    NOT NULL,
  list_number      INTEGER,
  access_code      TEXT    UNIQUE,
  has_voted        BOOLEAN NOT NULL DEFAULT FALSE,
  voted_personero  BOOLEAN NOT NULL DEFAULT FALSE,
  voted_contralor  BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE INDEX IF NOT EXISTS idx_students_access_code ON students (access_code);
CREATE INDEX IF NOT EXISTS idx_students_grade       ON students (grade);
CREATE INDEX IF NOT EXISTS idx_students_course      ON students (course);


-- =====================================================
-- 4. TABLA: votes  (auditoría)
-- =====================================================
CREATE TABLE IF NOT EXISTS votes (
  id           UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  student_id   UUID        NOT NULL REFERENCES students(id)   ON DELETE CASCADE,
  candidate_id UUID        NOT NULL REFERENCES candidates(id) ON DELETE CASCADE,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_votes_student_id   ON votes (student_id);
CREATE INDEX IF NOT EXISTS idx_votes_candidate_id ON votes (candidate_id);


-- =====================================================
-- 5. FUNCIÓN: cast_vote
-- =====================================================
CREATE OR REPLACE FUNCTION cast_vote(
  p_access_code  TEXT,
  p_candidate_id UUID,
  p_role         TEXT DEFAULT 'personero'
)
RETURNS JSON AS $$
DECLARE
  v_student   students%ROWTYPE;
  v_candidate candidates%ROWTYPE;
  v_config    config%ROWTYPE;
BEGIN
  SELECT * INTO v_config FROM config WHERE id = 1;

  IF v_config.election_status != 'open' THEN
    RETURN json_build_object('success', false, 'error', 'La votación está cerrada');
  END IF;

  SELECT * INTO v_student FROM students WHERE access_code = p_access_code;
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Código no encontrado');
  END IF;

  SELECT * INTO v_candidate FROM candidates WHERE id = p_candidate_id;
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Candidato no encontrado');
  END IF;

  IF v_candidate.role != p_role THEN
    RETURN json_build_object('success', false, 'error', 'El candidato no corresponde al cargo indicado');
  END IF;

  IF p_role = 'personero' AND v_student.voted_personero THEN
    RETURN json_build_object('success', false, 'error', 'Ya votaste para Personero');
  END IF;
  IF p_role = 'contralor' AND v_student.voted_contralor THEN
    RETURN json_build_object('success', false, 'error', 'Ya votaste para Contralor');
  END IF;

  INSERT INTO votes (student_id, candidate_id) VALUES (v_student.id, p_candidate_id);

  UPDATE candidates SET votes = COALESCE(votes, 0) + 1 WHERE id = p_candidate_id;

  IF p_role = 'personero' THEN
    UPDATE students SET voted_personero = TRUE WHERE id = v_student.id;
  ELSE
    UPDATE students SET voted_contralor = TRUE WHERE id = v_student.id;
  END IF;

  RETURN json_build_object(
    'success', true,
    'student', json_build_object(
      'name',   v_student.full_name,
      'grade',  v_student.grade,
      'course', v_student.course
    )
  );
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;


-- =====================================================
-- 6. VISTA: election_results
-- =====================================================
DROP VIEW IF EXISTS election_results;

CREATE VIEW election_results AS
SELECT
  c.id,
  c.name,
  c.party,
  c.role,
  COALESCE(c.votes, 0) AS votes,
  CASE
    WHEN SUM(COALESCE(c2.votes, 0)) OVER (PARTITION BY c.role) > 0
    THEN ROUND(
      (COALESCE(c.votes, 0)::DECIMAL
        / SUM(COALESCE(c2.votes, 0)) OVER (PARTITION BY c.role)
      ) * 100, 1
    )
    ELSE 0
  END AS percentage
FROM candidates c
LEFT JOIN candidates c2 ON c2.role = c.role
GROUP BY c.id, c.name, c.party, c.role, c.votes
ORDER BY c.role, c.votes DESC;


-- =====================================================
-- 7. VISTA: participation_by_grade
-- =====================================================
DROP VIEW IF EXISTS participation_by_grade;

CREATE VIEW participation_by_grade AS
SELECT
  grade,
  course,
  COUNT(*)                                         AS total,
  COUNT(*) FILTER (WHERE has_voted = TRUE)         AS voted,
  COUNT(*) FILTER (WHERE has_voted = FALSE)        AS pending,
  CASE
    WHEN COUNT(*) > 0
    THEN ROUND(
      COUNT(*) FILTER (WHERE has_voted = TRUE)::DECIMAL
        / COUNT(*) * 100, 1
    )
    ELSE 0
  END AS participation_pct
FROM students
GROUP BY grade, course
ORDER BY grade, course;


-- =====================================================
-- 8. ROW LEVEL SECURITY
-- =====================================================

ALTER TABLE config     ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "config_select_anon"     ON config;
CREATE POLICY "config_select_anon"
  ON config FOR SELECT USING (true);

ALTER TABLE candidates ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "candidates_select_anon" ON candidates;
CREATE POLICY "candidates_select_anon"
  ON candidates FOR SELECT USING (true);

ALTER TABLE students   ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "students_select_anon"   ON students;
CREATE POLICY "students_select_anon"
  ON students FOR SELECT USING (true);

ALTER TABLE votes      ENABLE ROW LEVEL SECURITY;
-- Sin política SELECT para votes: inaccesible para clientes anon


-- =====================================================
-- 9. VERIFICACIÓN FINAL
-- =====================================================
SELECT
  table_name,
  column_name,
  data_type,
  column_default,
  is_nullable
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name IN ('config', 'candidates', 'students', 'votes')
ORDER BY table_name, ordinal_position;
