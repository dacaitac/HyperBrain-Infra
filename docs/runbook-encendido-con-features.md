# Encendido de HyperBrain con funcionalidades configurables

Primer arranque después del apagado del 2026-11-29. Objetivo: encender solo la sincronización, sin que
cambie ninguna fila, y después activar cada funcionalidad cuando se quiera. Durante la carga inicial,
**Notion es la fuente de verdad**.

Todos los pasos tocan producción: los ejecutas tú. Los marcados con ⚠ no se pueden deshacer.

## Cómo se enciende y se apaga algo

1. Edita `k8s/base/core/features.yml`.
2. `kubectl apply -k k8s/overlays/prod` (el nombre del ConfigMap cambia con el contenido, así que el pod
   se reinicia solo).
3. Comprueba el estado: `curl -s localhost:18080/actuator/info` con
   `kubectl -n hyperbrain port-forward deploy/hyperbrain-core 18080:8080` abierto.

Si falta una clave, sobra una o no se cumple una dependencia, el core no arranca y el log nombra la
causa. Un flag puesto por variable de entorno también impide el arranque.

## 0. Antes de empezar

- El envío desde Notion (automatizaciones y suscripción de webhooks) sigue **apagado**.
- SentinelAPI está **detenido** en el Mac Mini.
- No hagas push a `main` de Infra todavía: su workflow aplica los manifiestos.

## 1. Publicar la imagen

1. Commit y push de `HyperBrain-core` a `main`. El workflow CD publica
   `ghcr.io/dacaitac/hyperbrain-core:<sha>`. Con k3s apagado, su job de despliegue falla: es esperado.
   **Con k3s encendido y el core viejo en 1 réplica, ese job arrancaría el core nuevo** (no llega a
   procesar nada porque rechaza las variables viejas, pero evítalo y publica con k3s apagado).
2. En `k8s/overlays/prod/kustomization.yaml`, reemplaza `SET-CORE-COMMIT-SHA` por ese sha.

## 2. Levantar k3s sin que arranque el core viejo

El clúster guarda el Deployment con 1 réplica y la etiqueta `latest`, que ahora apunta a otra imagen.

1. Deja detenido `k3s-agent` en `daniel-ubuntu` y en la VM del Mac Mini.
2. En OCI, arranca el servidor sin agente local (ningún pod corre ahí):
   `sudo systemctl stop k3s && sudo k3s server --disable-agent` (verifica antes las opciones con las que
   corre el servicio en `/etc/systemd/system/k3s.service` y repítelas).
3. Desde el Mac: `kubectl -n hyperbrain scale deployment/hyperbrain-core --replicas=0`.
4. Detén ese proceso, arranca el servicio normal (`sudo systemctl start k3s`) y después los agentes.
5. Comprueba: `kubectl -n hyperbrain get pods` no muestra ningún `hyperbrain-core`.

## 3. Respaldo y esquema

1. Respaldo completo de la base de producción y **restauración de prueba** en un contenedor local. No
   sigas si la restauración falla.
2. Push de `HyperBrain-Infra` a `main` (o `kubectl delete job db-migrate -n hyperbrain` y
   `kubectl apply -k k8s/overlays/prod`). Aplica la migración `20261213120000` y deja el core en 0.
3. ⚠ Limpieza de tareas, ciclos, vínculos y eventos pendientes (hay borrados viejos sin entregar que el
   core aplicaría sobre tus recordatorios):
   ```bash
   kubectl -n hyperbrain exec -i hyperbrain-db-2 -c postgres -- psql -d hyperbrain -v ON_ERROR_STOP=1 < ~/hyperbrain-db-snapshot/reset_for_notion.sql
   ```
   Confirma antes cuál es la primaria: `kubectl -n hyperbrain get cluster hyperbrain-db`.

Las colas SQS se purgaron el 2026-12-27. Revísalas con `scripts/k8s/purge-sqs.sh` (sin `--execute` solo
cuenta); si volvieron a acumular mensajes, decide antes de seguir.

## 4. Carga fresca desde Notion

0. **Activa ahora el envío desde Notion** (automatizaciones y suscripción). Con el core en 0 los mensajes
   esperan en la cola y no se pierde lo que edites entre la carga y el arranque.
1. Recarga la copia local (solo lee Notion):
   ```bash
   cd HyperBrain-Infra && SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt" sops exec-env secrets.enc.env 'python3 -I "$HOME/hyperbrain-db-snapshot/load_notion.py"'
   ```
2. Pasa a producción solo las cuatro tablas cargadas:
   ```bash
   { echo 'BEGIN; SET LOCAL session_replication_role = replica;'
     docker exec hb-db-prodcopy pg_dump -U postgres -d hyperbrain --data-only --inserts \
       -t core_cycle -t core_executable -t core_execution_profile -t sync_mappings | grep -v '^\\'
     echo 'COMMIT;'; } > ~/hyperbrain-db-snapshot/carga.sql
   kubectl -n hyperbrain exec -i hyperbrain-db-2 -c postgres -- psql -d hyperbrain -v ON_ERROR_STOP=1 < ~/hyperbrain-db-snapshot/carga.sql
   ```
   El archivo contiene datos personales: no lo subas a ningún sitio.
3. Compara los conteos con los que imprimió el cargador.

## 5. Primer arranque: preparar, sin escribir fuera

En `features.yml`:

| Flag | Valor |
|---|---|
| `sync.notion-inbound` | `true` |
| `sync.notion-outbound`, `sync.apple-inbound`, `sync.apple-outbound` | `false` |
| `sync.notion-fingerprint-tool`, `sync.apple-link-tool` | `true` |

En `k8s/base/core/deployment.yaml` pon `replicas: 1` y aplica.

**Foto de referencia** (guarda la salida y repítela en cada paso):

```sql
SELECT 'executable' t, count(*), md5(coalesce(string_agg(to_jsonb(x)::text, '' ORDER BY id), '')) FROM core_executable x
UNION ALL SELECT 'profile', count(*), md5(coalesce(string_agg(to_jsonb(x)::text, '' ORDER BY executable_id), '')) FROM core_execution_profile x
UNION ALL SELECT 'cycle', count(*), md5(coalesce(string_agg(to_jsonb(x)::text, '' ORDER BY id), '')) FROM core_cycle x;
SELECT count(*) AS pendientes FROM outbox_events WHERE NOT processed;
```

**Huellas** (con el port-forward abierto). Primero sin `apply`:

```bash
curl -s -X POST localhost:18080/internal/notion/fingerprints
```

- `matching`: páginas iguales a su fila (debe coincidir con las filas cargadas).
- `differing`: deben ser cero. Si hay alguna, repite la carga; no sigas.
- `unmapped`: páginas de Notion que no se cargaron a propósito (las anteriores al 2026-12-12 sin
  `Conservar`). Si después editas una, el core la importará como fila nueva.

```bash
curl -s -X POST 'localhost:18080/internal/notion/fingerprints?apply=true'
```

La foto no debe cambiar.

## 6. Apple: vincular antes de encender

1. En el Mac Mini, aparta el estado viejo de SentinelAPI:
   ```bash
   mv ~/Library/Application\ Support/SentinelAPI/snapshot.json ~/Library/Application\ Support/SentinelAPI/snapshot.2026-11-29.json
   ```
2. Arranca SentinelAPI con `apple-inbound` todavía en `false`: el core descarta lo que publique. Espera a
   que la cola `sync-events` quede en cero.
3. Vincula (primero sin `apply`):
   ```bash
   curl -s localhost:8080/reminders > /tmp/reminders.json
   curl -s -X POST localhost:18080/internal/apple/links -H 'Content-Type: application/json' --data-binary @/tmp/reminders.json
   ```
   - `linked`: parejas propuestas. Revísalas.
   - `ambiguous`: resuélvelas a mano (renombra o borra el duplicado) y repite.
   - `unmatched`: recordatorios de la lista `Reminders` sin tarea. No se importan hasta que los edites (o
     hagas `POST /resync` en SentinelAPI); borra los que no quieras.
4. Repite con `?apply=true`, borra `/tmp/reminders.json` y comprueba que la foto no cambió.

Los calendarios no entran ni salen: `apple-scope.calendars` está vacío.

## 7. Encender la sincronización, un paso cada vez

Tras cada paso espera unos minutos, mira el log y repite la foto. Las tres huellas md5 no deben cambiar.

1. `notion-fingerprint-tool` y `apple-link-tool` a `false`.
2. `notion-outbound` a `true`.
3. `apple-inbound` a `true`.
4. `apple-outbound` a `true`.

Lo que cambie mientras una salida está apagada no se reenvía al encenderla. Si editaste algo en Notion
desde que arrancó el core, la foto lo mostrará; vuelve a editarlo después del paso 4 para que llegue a
Recordatorios.

Criterio de aborto: cambia una huella sin que hayas editado nada, aparece un borrado inesperado o quedan
eventos sin procesar. Pon `replicas: 0`, aplica y restaura el respaldo del paso 3 (o repite 3.3 y 4).

## 8. Prueba de un cambio en cada punta

Usa elementos llamados `ZZ-PRUEBA`, en la lista `Reminders`.

| Acción | Resultado esperado |
|---|---|
| Crear la tarea en Notion | Aparece la fila y el recordatorio |
| Renombrarla en Recordatorios | Cambia la fila y la página (sin `Priority Score` ni `Urgence`) |
| Completarla en Notion | El recordatorio queda marcado, **no se borra** |
| Crear un recordatorio | Aparece la fila y la página |
| Borrar la página en Notion | Se borra la fila |
| Borrar el recordatorio | Se borra la fila; revisa qué pasó con su página |

## 9. Encender después el resto

Uno por uno. Los que mueven datos la primera vez:

| Flag | Primera vez | Requiere |
|---|---|---|
| `rules.completion-outcome`, `rules.recurrence-clone` | Registran el resultado y crean la siguiente ocurrencia al completar. **Lo completado mientras estaban apagados no se recupera**: conviene que sean los primeros | — |
| `rules.end-time-invariant`, `completion-reactivation`, `progress-recalculation`, `containment` | Actúan solo sobre lo que cambie | — |
| `rules.block-closure-release`, `time-block-expiry` | Cierra bloques vencidos | `containment`; los dos anteriores |
| `rules.overdue-sweep` | Reprograma vencidas y marca hábitos fallidos, a las 03:00 | `completion-outcome`, `recurrence-clone` |
| `prioritizer.on-ingestion`, `hourly-tick` | Calculan puntajes y los escriben en Notion (el tick, en todas las tareas) | — |
| `planner.*`, `cognitive.*` | Generan bloques y avisos | ver dependencias en el log de arranque |
| `telemetry.*` | Ingesta y retención de sueño | — |
| `maintenance.outbox-purge` | ⚠ Borra eventos procesados antiguos | — |

`sync.notion-recreate-missing` y `sync.apple-create-unlinked` crean elementos en Notion y Apple: déjalos
apagados salvo que quieras exactamente eso.

## Después

- Un push a `main` de `HyperBrain-core` cambia la imagen en el clúster; fija el mismo sha en el overlay o
  el siguiente `apply` la devolverá a la anterior.
- Devuelve a Git el estado real: `replicas: 1` y el `features.yml` vigente.
