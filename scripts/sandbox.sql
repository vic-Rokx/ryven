-- A small shop to look at with ryven: run by scripts/sandbox.sh.
SET client_min_messages = warning;
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;

DROP TABLE IF EXISTS order_items, orders, products, customers;

CREATE TABLE customers (
  id bigserial PRIMARY KEY,
  email text NOT NULL UNIQUE,
  name text NOT NULL,
  country text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE products (
  id bigserial PRIMARY KEY,
  sku text NOT NULL UNIQUE,
  name text NOT NULL,
  price_cents integer NOT NULL CHECK (price_cents >= 0),
  stock integer NOT NULL DEFAULT 0
);

CREATE TABLE orders (
  id bigserial PRIMARY KEY,
  customer_id bigint NOT NULL REFERENCES customers (id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'pending',
  placed_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX orders_customer_id ON orders (customer_id);

CREATE TABLE order_items (
  order_id bigint NOT NULL REFERENCES orders (id) ON DELETE CASCADE,
  product_id bigint NOT NULL REFERENCES products (id),
  quantity integer NOT NULL CHECK (quantity > 0),
  PRIMARY KEY (order_id, product_id)
);

INSERT INTO customers (email, name, country, created_at)
SELECT 'customer' || i || '@example.com',
       'Customer ' || i,
       (ARRAY['DK', 'US', 'DE', 'FR', 'JP'])[1 + i % 5],
       now() - (i || ' hours')::interval
FROM generate_series(1, 2000) AS i;

INSERT INTO products (sku, name, price_cents, stock)
SELECT 'SKU-' || lpad(i::text, 4, '0'), 'Product ' || i, 199 + (i * 37) % 9800, (i * 13) % 250
FROM generate_series(1, 300) AS i;

INSERT INTO orders (customer_id, status, placed_at)
SELECT 1 + (i * 7919) % 2000,
       (ARRAY['pending', 'paid', 'shipped', 'refunded'])[1 + i % 4],
       now() - (i || ' minutes')::interval
FROM generate_series(1, 20000) AS i;

INSERT INTO order_items (order_id, product_id, quantity)
SELECT o.id, 1 + (o.id * k) % 300, 1 + (o.id + k) % 4
FROM orders o, generate_series(1, 3) AS k
ON CONFLICT DO NOTHING;

-- Some churn, so the tables have dead rows and the upkeep columns move.
UPDATE orders SET status = 'shipped' WHERE status = 'paid' AND id % 3 = 0;
DELETE FROM customers WHERE id % 97 = 0;
ANALYZE customers, products;
