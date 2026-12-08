# What two-phase commit costs

Measured with tools/commit_cost.py: the same job - one row in each database - 200 times each way,
after 20 to warm up, both databases in Docker on one MacBook.

| Run | One after the other (median) | Two-phase commit (median) | Two-phase adds |
|-----|------------------------------|---------------------------|----------------|
| 1   | 0.9 ms                       | 1.7 ms                    | 0.8 ms         |
| 2   | 0.9 ms                       | 1.7 ms                    | 0.8 ms         |
| 3   | 1.0 ms                       | 1.7 ms                    | 0.8 ms         |

Why it takes about 1.7 to 1.9 times as long: one after the other commits twice. Two-phase commit has
five durable writes - two PREPAREs, the decision row, two COMMIT PREPAREDs - and more round trips.

What the number does not show: during the whole exchange the room and the guest's money stay locked,
and a coordinator that dies can leave them locked. With the databases in different cities, every
step would also wait for the network.
