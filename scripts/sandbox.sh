#!/usr/bin/env bash
# A Postgres to try ryven against: Postgres 17 in Docker, on this machine's
# loopback only, with pg_stat_statements on and a small shop in it
# (scripts/sandbox.sql), and some traffic so the overview has numbers. It
# takes TLS too, with the image's self-signed certificate.
#
#   scripts/sandbox.sh          # start it (again: reloads the data)
#   scripts/sandbox.sh down     # remove it
#
# Then: zig build ryven && ./zig-out/bin/ryven postgres://postgres:ryven@127.0.0.1:54330/postgres
set -euo pipefail
cd "$(dirname "$0")/.."

name=ryven-sandbox
port=54330
url="postgres://postgres:ryven@127.0.0.1:$port/postgres"

if [[ "${1:-}" == "down" ]]; then
  docker rm -f "$name" >/dev/null && echo "removed $name"
  exit 0
fi

if [[ -z "$(docker ps -q --filter "name=^$name$")" ]]; then
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --name "$name" -p "127.0.0.1:$port:5432" \
    -e POSTGRES_PASSWORD=ryven postgres:17 \
    -c shared_preload_libraries=pg_stat_statements \
    -c ssl=on -c ssl_cert_file=/etc/ssl/certs/ssl-cert-snakeoil.pem \
    -c ssl_key_file=/etc/ssl/private/ssl-cert-snakeoil.key >/dev/null
fi

until docker exec "$name" pg_isready -U postgres -q; do sleep 0.5; done
# pg_isready answers before the init scripts' restart; wait for queries.
until docker exec "$name" psql -U postgres -qAtc 'SELECT 1' >/dev/null 2>&1; do sleep 0.5; done

docker exec -i "$name" psql -U postgres -q -v ON_ERROR_STOP=1 < scripts/sandbox.sql

# Traffic for the slowest-statements table: a few query shapes, many times.
docker exec "$name" psql -U postgres -q -c "
DO \$\$
BEGIN
  FOR i IN 1..200 LOOP
    PERFORM count(*) FROM orders o JOIN order_items oi ON oi.order_id = o.id WHERE o.status = 'shipped';
    PERFORM * FROM customers WHERE email = 'customer' || i || '@example.com';
    PERFORM sum(p.price_cents * oi.quantity) FROM order_items oi JOIN products p ON p.id = oi.product_id WHERE oi.order_id = i;
  END LOOP;
END
\$\$;" >/dev/null

# The errors page's sample crash reports, when the seeder is built.
if [[ -x backend/zig-out/bin/ryven-seed-errors ]]; then
  DATABASE_URL="$url" backend/zig-out/bin/ryven-seed-errors
fi

echo "the sandbox is up: $url"
echo "and over TLS (a self-signed certificate): $url?sslmode=require"
