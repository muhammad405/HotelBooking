# ADR-006: Read Replica and Read-Your-Writes

- **Status:** Accepted
- **Date:** 2026-12-08

## Context

The hotel booking service needs to support read traffic without sending every read to the primary database. A PostgreSQL streaming replica can serve read requests, but asynchronous replication can make recently committed changes temporarily invisible on the replica.

The measured replication lag is documented in `Docs/replica-lag.md`. Measurements included quiet-state lag of 0.003387 seconds and temporary bursts of approximately 32 MB behind the primary. In the recorded burst tests, the replica caught up to zero bytes behind after approximately one second.

## Decision

We use the PostgreSQL primary for all writes and a streaming replica for eligible reads.

### Read routing

- `GET /rooms/availability` reads from Redis when a valid cache entry exists. On a cache miss, it reads from the replica unless the read-your-writes cookie requires the primary.
- `GET /reservations/{id}` reads from the replica unless the read-your-writes cookie requires the primary.
- Redis cache hits bypass the database and do not include the `Hotel-Read-From` response header.
- When a replica read fails with a database operational error, the application falls back to the primary.
- The `Hotel-Read-From` response header identifies whether a database read was served by `primary` or `replica`.

### Read-your-writes

After a successful booking (`201 Created`) or cancellation (`204 No Content`), the API sets an HTTP-only `hotel-wrote-at` cookie.

The cookie is valid for five seconds. During this window, reads from the same browser/device are routed to the primary so the client can see its recent write.

The cookie is device-specific. A user accessing the service from another device does not automatically receive the same read-your-writes guarantee.

The cookie does not bypass the Redis availability cache. Cached availability data can therefore remain stale until its cache entry expires or is invalidated.

### Write consistency

Booking creation, cancellation, and the checks performed inside the booking transaction use the primary database.

The primary's database constraints remain the final protection against overlapping reservations. A stale availability response can still lead to a booking conflict (`409 Conflict`) when the write reaches the primary.

Replication normally runs asynchronously. The primary does not wait for the replica to apply each transaction.

The Step 5 synchronous experiment temporarily enabled `synchronous_commit = 'remote_apply'`. With the replica stopped, the booking transaction waited at `SyncRep` during `COMMIT`; the booking was not visible as committed on the primary. After the replica restarted, the commit completed and reservation `R111` was created. The configuration was then restored to asynchronous replication.

## Consequences

### Benefits

- Read traffic is distributed between the primary, replica, and Redis.
- Normal asynchronous writes do not depend on replica availability.
- The read-your-writes cookie provides short-term consistency for the device that performed a write.
- Replica failures can be handled by falling back to the primary.

### Trade-offs and limitations

- Asynchronous replication can produce stale reads while the replica is behind.
- The Redis availability cache has a 30-second lifetime and may return stale availability during that period.
- A stale availability result can lead to a later `409 Conflict`; the primary database constraint prevents overlapping confirmed bookings.
- The five-second cookie applies only to the same device/browser and does not bypass Redis cache hits.
- If the primary is lost, writes that have not yet replicated may be lost. A read replica is not a substitute for a backup.
- Falling back to the primary during replica failure increases primary read load.
- Enabling synchronous `remote_apply` for all writes would make booking availability depend on the replica and increase write latency.

## Rejected alternatives

### Send every read to the primary

Rejected because it increases primary database load and does not use the read capacity of the replica.

### Use synchronous `remote_apply` for every booking

Rejected as the default because a stopped or unreachable replica would block booking commits. The Step 5 experiment demonstrated this availability trade-off.

### Put a WAL LSN in the client cookie

Rejected for this implementation because it adds complexity to token handling and replica replay-position comparison. A short timestamp cookie and primary routing are sufficient for the required read-your-writes window.
