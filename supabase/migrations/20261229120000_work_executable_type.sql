-- WORK joins core_executable.type: a calendar event written to the "Trabajo" calendar.
--
-- Applied by the db-migrate Job (--single-transaction, ledger row committed with it), so no
-- BEGIN/COMMIT here. Additive and re-runnable: it only widens the CHECK constraint.
-- Mirrored in HyperBrain-core/src/main/resources/db/migration/V1__init.sql.
ALTER TABLE public.core_executable DROP CONSTRAINT IF EXISTS core_executable_type_check;
ALTER TABLE public.core_executable
    ADD CONSTRAINT core_executable_type_check
    CHECK (type IN ('TASK', 'HABIT', 'LEAD_MEASURE', 'ACTIVITY', 'AGENDA',
                    'LEARNING_SESSION', 'BUYING', 'TIME_BLOCK', 'TICKET', 'WORK'));
