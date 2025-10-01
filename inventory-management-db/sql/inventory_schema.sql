-- inventory_schema.sql
-- PostgreSQL schema + sample data + queries for Company X inventory assignment

-- 0. Requirements: run as a user with CREATE EXTENSION privileges
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- 1. Drop existing tables if present (safe for testing)
DROP TABLE IF EXISTS order_items CASCADE;
DROP TABLE IF EXISTS orders CASCADE;
DROP TABLE IF EXISTS items CASCADE;
DROP TABLE IF EXISTS categories CASCADE;
DROP TABLE IF EXISTS users CASCADE;
DROP TYPE IF EXISTS item_size;

-- 2. Users table (admins and regular users)
CREATE TABLE users (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name VARCHAR(150) NOT NULL,
  email VARCHAR(255) UNIQUE NOT NULL,
  role VARCHAR(20) NOT NULL CHECK (role IN ('user','admin')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. Categories
CREATE TABLE categories (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name VARCHAR(100) UNIQUE NOT NULL,
  description TEXT
);

-- 4. Items
CREATE TYPE item_size AS ENUM ('small','medium','large');

CREATE TABLE items (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  name VARCHAR(200) NOT NULL,
  description TEXT,
  price NUMERIC(12,2) NOT NULL CHECK (price >= 0),
  size item_size NOT NULL,
  stock_qty INTEGER NOT NULL DEFAULT 0 CHECK (stock_qty >= 0),
  category_id UUID NOT NULL REFERENCES categories(id) ON DELETE RESTRICT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 5. Orders
CREATE TABLE orders (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  user_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  status VARCHAR(20) NOT NULL DEFAULT 'pending', -- pending, approved, disapproved, cancelled
  total_amount NUMERIC(14,2) NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  approved_by_admin_id UUID REFERENCES users(id),
  approved_at TIMESTAMPTZ
);

-- 6. Order items (many-to-many resolver)
CREATE TABLE order_items (
  id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  order_id UUID NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES items(id) ON DELETE RESTRICT,
  quantity INTEGER NOT NULL CHECK (quantity > 0),
  unit_price NUMERIC(12,2) NOT NULL CHECK (unit_price >= 0)
);

-- =========================
-- Sample data inserts
-- =========================

-- Insert users
INSERT INTO users (name, email, role) VALUES
('Alice Admin', 'alice.admin@example.com', 'admin'),
('Bob Buyer',  'bob.buyer@example.com',  'user'),
('Carol Customer', 'carol@example.com', 'user');

-- Insert categories
INSERT INTO categories (name, description) VALUES
('Electronics', 'Electronic gadgets and accessories'),
('Books', 'All kinds of books'),
('Stationery', 'Office and school supplies');

-- Insert items using category lookups
INSERT INTO items (name, description, price, size, stock_qty, category_id)
VALUES
('USB-C Charger', 'Fast charger 20W', 19.99, 'small', 120, (SELECT id FROM categories WHERE name='Electronics')),
('Hardcover Notebook', 'A5 lined notebook', 5.50, 'medium', 300, (SELECT id FROM categories WHERE name='Stationery')),
('Intro to SQL', 'Beginner SQL book', 25.00, 'medium', 50, (SELECT id FROM categories WHERE name='Books'));

-- Create a sample order for Bob
-- 1) Insert order row and compute total
INSERT INTO orders (user_id, status, total_amount)
SELECT u.id, 'pending',
       ( (SELECT price FROM items WHERE name='USB-C Charger') * 2
         + (SELECT price FROM items WHERE name='Hardcover Notebook') * 1 )
FROM users u
WHERE u.email = 'bob.buyer@example.com'
RETURNING id INTO STRICT; -- harmless if psql prints warning; the following method below will use subselects

-- Instead of variable use subselects to attach items to the most recent pending order of Bob:
-- Insert order record and capture its id via subselect
WITH bob AS (
  SELECT id AS user_id FROM users WHERE email='bob.buyer@example.com' LIMIT 1
), new_order AS (
  INSERT INTO orders (user_id, status, total_amount)
  SELECT bob.user_id, 'pending',
    ( (SELECT price FROM items WHERE name='USB-C Charger') * 2
      + (SELECT price FROM items WHERE name='Hardcover Notebook') * 1 )
  FROM bob
  RETURNING id
)
-- Insert order_items referencing the inserted order
INSERT INTO order_items (order_id, item_id, quantity, unit_price)
SELECT new_order.id, it.id, it.qty, it.unit_price
FROM new_order
CROSS JOIN LATERAL (
  VALUES
    ( (SELECT id FROM items WHERE name='USB-C Charger'), 2, (SELECT price FROM items WHERE name='USB-C Charger') ),
    ( (SELECT id FROM items WHERE name='Hardcover Notebook'), 1, (SELECT price FROM items WHERE name='Hardcover Notebook') )
) AS it(id, qty, unit_price);

-- =========================
-- SELECT examples (queries across entities)
-- =========================

-- a) Orders with user and their order items
SELECT o.id AS order_id, u.name AS customer, u.email, o.status, o.total_amount,
       oi.item_id, oi.quantity, oi.unit_price
FROM orders o
JOIN users u ON o.user_id = u.id
JOIN order_items oi ON oi.order_id = o.id
WHERE u.email = 'bob.buyer@example.com';

-- b) Items with their category names
SELECT i.id, i.name, i.price, i.size, i.stock_qty, c.name AS category
FROM items i
JOIN categories c ON i.category_id = c.id
ORDER BY c.name, i.name;

-- =========================
-- UPDATE examples
-- =========================

-- a) Admin approves Bob's most recent pending order:
UPDATE orders
SET status = 'approved',
    approved_by_admin_id = (SELECT id FROM users WHERE email = 'alice.admin@example.com'),
    approved_at = now()
WHERE id = (
  SELECT id FROM orders
  WHERE user_id = (SELECT id FROM users WHERE email = 'bob.buyer@example.com')
    AND status = 'pending'
  ORDER BY created_at DESC
  LIMIT 1
);

-- b) Reduce stock quantities for items in that order
WITH target_order AS (
  SELECT id FROM orders
  WHERE user_id = (SELECT id FROM users WHERE email = 'bob.buyer@example.com')
    AND status = 'approved'
  ORDER BY created_at DESC
  LIMIT 1
), quantities AS (
  SELECT oi.item_id, SUM(oi.quantity) AS qty
  FROM order_items oi
  WHERE oi.order_id = (SELECT id FROM target_order)
  GROUP BY oi.item_id
)
UPDATE items
SET stock_qty = items.stock_qty - quantities.qty
FROM quantities
WHERE items.id = quantities.item_id
AND quantities.qty IS NOT NULL;

-- =========================
-- DELETE examples
-- =========================

-- a) Delete order_items then delete a given order (example: delete all orders by Carol)
DELETE FROM order_items
WHERE order_id IN (SELECT id FROM orders WHERE user_id = (SELECT id FROM users WHERE email = 'carol@example.com'));

DELETE FROM orders WHERE user_id = (SELECT id FROM users WHERE email = 'carol@example.com');

-- b) Delete an item only if it isn't used in any order_items (safe delete)
DELETE FROM items
WHERE name = 'Intro to SQL'
AND NOT EXISTS (SELECT 1 FROM order_items WHERE order_items.item_id = items.id);

-- c) Delete a category only if it has no items
DELETE FROM categories
WHERE name = 'Books'
AND NOT EXISTS (SELECT 1 FROM items WHERE items.category_id = categories.id);

-- =========================
-- JOIN: orders with items aggregated + approver
-- =========================
SELECT o.id AS order_id,
       u.name AS customer,
       o.status,
       o.total_amount,
       a.name AS approved_by,
       JSON_AGG(JSON_BUILD_OBJECT('item_id', oi.item_id, 'quantity', oi.quantity, 'unit_price', oi.unit_price)) AS items
FROM orders o
JOIN users u ON o.user_id = u.id
LEFT JOIN users a ON o.approved_by_admin_id = a.id
JOIN order_items oi ON oi.order_id = o.id
GROUP BY o.id, u.name, o.status, o.total_amount, a.name
ORDER BY o.created_at DESC;

-- End of SQL script
