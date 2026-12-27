-- Alineación del esquema con Notion tras la limpieza del 12-dic-2026 (Plan 2027).
-- Notion es la fuente de verdad mientras se prepara el reinicio de la aplicación.
--
-- core_cycle:      + tipos AREA y VISION, + estados PAUSED y ABANDONED, + metric (columna «Métrica»).
-- core_executable: + tipo TICKET, + is_blocked («Bloqueado»), + finished_on («Terminado»),
--                  + ticket_ref («Ticket ID»), + keep («Conservar»).
--
-- Todo es aditivo y re-ejecutable. type/status son TEXT + CHECK (no PG enum): se re-crea el mismo
-- CHECK ampliado, sin hazard de ALTER TYPE (precedente: 20260730120000_buying_executable_type.sql).
-- Las propiedades fórmula de Notion (Horizonte, Nivel, Presupuestado, Ejecutado, Costo) y los
-- rollups no se espejan: son de solo lectura. «Inactive» se deriva de status != 'ACTIVE'.

ALTER TABLE core_cycle DROP CONSTRAINT IF EXISTS core_cycle_type_check;
ALTER TABLE core_cycle ADD CONSTRAINT core_cycle_type_check
    CHECK (type IN ('MCI', 'GOAL', 'OBJECTIVE', 'PROJECT', 'PHASE', 'ROUTINE', 'AREA', 'VISION'));

ALTER TABLE core_cycle DROP CONSTRAINT IF EXISTS core_cycle_status_check;
ALTER TABLE core_cycle ADD CONSTRAINT core_cycle_status_check
    CHECK (status IN ('ACTIVE', 'COMPLETED', 'PAUSED', 'ABANDONED'));

ALTER TABLE core_cycle ADD COLUMN IF NOT EXISTS metric TEXT;
COMMENT ON COLUMN core_cycle.metric IS 'Cómo se mide: el número o la conducta que dice si va bien (Notion «Métrica»).';

ALTER TABLE core_executable DROP CONSTRAINT IF EXISTS core_executable_type_check;
ALTER TABLE core_executable ADD CONSTRAINT core_executable_type_check
    CHECK (type IN ('TASK', 'HABIT', 'LEAD_MEASURE', 'ACTIVITY', 'AGENDA', 'LEARNING_SESSION',
                    'BUYING', 'TIME_BLOCK', 'TICKET'));

ALTER TABLE core_executable ADD COLUMN IF NOT EXISTS is_blocked  BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE core_executable ADD COLUMN IF NOT EXISTS finished_on DATE;
ALTER TABLE core_executable ADD COLUMN IF NOT EXISTS ticket_ref  TEXT;
ALTER TABLE core_executable ADD COLUMN IF NOT EXISTS keep        BOOLEAN NOT NULL DEFAULT FALSE;

COMMENT ON COLUMN core_executable.is_blocked  IS 'El ticket está frenado por algo externo (Notion «Bloqueado»).';
COMMENT ON COLUMN core_executable.finished_on IS 'Día en que el ticket quedó hecho (Notion «Terminado»).';
COMMENT ON COLUMN core_executable.ticket_ref  IS 'Código del ticket en la herramienta del trabajo (Notion «Ticket ID»).';
COMMENT ON COLUMN core_executable.keep        IS 'Fila vieja conservada tras la limpieza del 12-dic-2026 (Notion «Conservar»).';
