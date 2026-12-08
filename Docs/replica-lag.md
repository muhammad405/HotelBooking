# How far behind the replica runs

Measured locally on macOS using PostgreSQL 18 in Docker,
with one asynchronous physical replica.

## Measurements

| Moment | replay_lag | bytes_behind |
|---|---:|---:|
| Quiet state, before writes | 0.003387 s | 0 |
| First 200,000-row burst, immediate | NULL | 0 |
| Second 200,000-row burst, immediate | 0.178060 s | 32,049,912 |
| Second burst, after 1 second | 0.114262 s | 0 |
| Third 200,000-row burst, immediate | 0.002166 s | 32,098,752 |
| Third burst, after 1 second | 0.158414 s | 0 |

## Observations

The replica caught up quickly after the measured bursts.
Immediately after the second and third bursts, approximately
32 MB of WAL was waiting to be replayed. After one second,
bytes_behind was 0 in both measurements.

The first burst returned NULL for replay_lag and 0 for
bytes_behind. This was recorded as observed rather than
assuming a delay.

replay_lag can be NULL or reflect the last reported replay
delay. bytes_behind is useful for checking the current WAL
position difference.

## Cleanup

The temporary lag_test table was dropped after the measurements.

## Step 5 — When a machine stops

- **Experiment 1 (asynchronous mode):** stopped the replica. `GET /reservations/R101` returned `200 OK` with `Hotel-Read-From: primary`. Creating Nora's R7 reservation returned `201 Created` while the replica was stopped. This demonstrates that asynchronous-mode bookings do not depend on replica availability.
- **Experiment 2 (synchronous mode):** set `synchronous_standby_names = '*'` and `synchronous_commit = 'remote_apply'`. After stopping the replica, Ali's booking transaction appeared in `pg_stat_activity` with `wait_event = 'SyncRep'`, `state = 'active'`, and query `COMMIT`. The primary query showed zero matching Ali bookings while the commit was waiting. After restarting the replica, the request returned `201 Created` and reservation `R111` was confirmed. The synchronous settings were then reset; replication returned to `streaming | async`.
