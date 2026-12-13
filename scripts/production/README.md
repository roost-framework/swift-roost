# Production checks

Exercise a local Roost checkout on Linux with two copies of a small release
executable. The runner needs Python 3.11+, a Swift 6.3+ toolchain, an existing
scratch PostgreSQL database and a dedicated Valkey server on a private test
network. Use a plaintext `valkey://` test URL because the runner interrupts
the second process through a loopback TCP relay. The probe binds to localhost,
uses a fresh channel for each run and issues only `SELECT` queries. It has
test-only routes. Keep it off public networks.

## Run

Export `POSTGRES_URL` and `VALKEY_URL` for the test services, then run from
the framework checkout. Set `ROOST_ECOSYSTEM_PATH` only when checking sibling
packages. The default framework build resolves its published dependencies.

```sh
cd scripts/production
ulimit -n 16384
nice -n 10 swift build --disable-sandbox -j 6 -Xswiftc -num-threads -Xswiftc 4 -c release
python3 -u check.py --sessions 2048
```

Use `--binary` for an executable built with a custom scratch path. Allow up
to 90 seconds for the disconnect and expiry check. Each replica uses a
two-connection pool, a cookie store with a shared ephemeral key, and a live counter
with 4,000 slots. The test stops its own processes, including on failure.

## What must hold

- Two PostgreSQL transactions hold the pool for one second. Sixteen extra
  queries and the database health check return 503 before either holder
  completes. A later query and health check succeed.
- A publish updates both processes. A disconnected stream can reopen on the
  same process with its session cookie and get its full, current snapshot.
  The second process can publish back to the first.
- Interrupting only the second process's Valkey link makes it unready.
  It resubscribes and receives the next broadcast. A message sent while
  disconnected is lost. No command alters the Valkey server.
- SIGTERM closes admission while a worker takes 500 ms to finish. An existing
  database transaction completes successfully, all open streams finish and
  the process exits with status zero within ten seconds. The other server
  accepts the session cookie, returns 204 for the expired stream and serves
  a fresh page. The new page and the surviving one both receive updates.
- The runner opens pages in batches of 32 and checks every counter after a
  broadcast. It drops all the TCP connections, waits for the page state
  count to return to zero and samples expired stream URLs for 204. It then
  repeats the load and drains the process under that load.

## Interpret the memory numbers

The runner samples the server's `VmRSS` from `/proc`, excluding Python,
PostgreSQL and Valkey. The delta per stream includes an HTTP session and the
runtime's retained allocations. Freed slots can be reused even when an
allocator keeps the pages resident. Compare waves on the same host, build
and page. Size production capacity with representative page state, event
history, concurrent writes, TLS and proxy settings. A small counter gives
no upper bound for those costs.

## Reference run on 2026-12-13

Linux arm64, four virtual CPUs, Swift 6.3.3, PostgreSQL 18.6 and Valkey 8.1.13.
The release used local Roost `cb6d54d`, ESW `adc7050`, Spectro `4313606` and
Nexus `99a43eb`. Each wave opened 2,048 SSE streams on one replica.

| Server observation | Resident memory |
| --- | ---: |
| Warm process before load | 41.9 MiB |
| First wave open after 0.66 s | 138.9 MiB |
| First broadcast received by every page | 151.5 MiB |
| Zero live states, 60.3 s after dropping the sockets | 151.7 MiB |
| Second wave open after 0.52 s | 151.8 MiB |

The first wave added about 48.5 KiB per stream. RSS stayed high after
the page states were released. The next wave needed only 0.1 MiB more
at the same point before broadcast, consistent with allocation reuse.
Two waves cannot rule out growth over a longer run.

With a 150 ms acquisition timeout the sixteen extra queries and the health
check all returned 503 within 185 ms. The two transactions finished normally.
The Valkey interruption, reconnection and replica replacement checks passed.
SIGTERM with 2,048 streams and a one-second transaction in flight completed
in 1.05 s including the worker shutdown.

A separate debug comparison used a memory session store and an integer
counter. Across three runs per version, opening 2,048 streams took a median
2.32 s before the owner and topic indexing changes and 1.04 s afterward.
Median RSS at that point went from 158.7 MiB to 150.3 MiB. Compare those
figures only within the debug experiment. These timings include the local
load generator and do not measure throughput over a network.
