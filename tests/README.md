# Family shop tests

Run from the repository root with Node.js and npm.

```sh
npm ci --prefix tests --cache /tmp/tec25-npm-cache
node --test tests/*.test.cjs
node tests/run-sql.cjs
```

The pinned PGlite dependency runs the No School Day and extra-hour migrations,
fixtures and rollbacks in separate in-memory databases. The Node suite runs the
app's inline code in a VM with mocked data.

For a real two-session race, use Python 3, `psql` and PostgreSQL server binaries
(default `/usr/lib/postgresql/17/bin`, override with `TEC25_PG_BIN`).

```sh
python3 tests/extra-phone-hour-race.py
```

The test creates a temporary PostgreSQL cluster with a private Unix socket and
checks that the second update waits for the first before returning zero rows.

To capture the 390 × 844 previews, use Python Playwright and installed Chromium.

```sh
python3 tests/preview-extra-hour.py
```

Use `--chromium` to override the default `/usr/bin/google-chrome`, and
`--shots` to change the output directory (default `../shots`). The browser
runs the actual app markup and handlers with fictional users and in-memory data.
All browser requests are blocked, and the replay fails if any are attempted.
