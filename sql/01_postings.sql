WITH rules(product, kind, entry_no, account, debit_rate, credit_rate) AS (
  VALUES
    ('api', 'usage', 1, '1200', 125L, 0L),
    ('api', 'usage', 2, '4000', 0L, 125L),
    ('api', 'usage', 3, '5000', 45L, 0L),
    ('api', 'usage', 4, '2100', 0L, 45L),
    ('api', 'refund', 1, '4000', 125L, 0L),
    ('api', 'refund', 2, '1200', 0L, 125L),
    ('api', 'payment', 1, '1000', 1L, 0L),
    ('api', 'payment', 2, '1200', 0L, 1L),
    ('api', 'overhead', 1, '6000', 1L, 0L),
    ('api', 'overhead', 2, '1000', 0L, 1L),
    ('storage', 'usage', 1, '1200', 170L, 0L),
    ('storage', 'usage', 2, '4000', 0L, 170L),
    ('storage', 'usage', 3, '5000', 65L, 0L),
    ('storage', 'usage', 4, '2100', 0L, 65L),
    ('storage', 'refund', 1, '4000', 170L, 0L),
    ('storage', 'refund', 2, '1200', 0L, 170L),
    ('storage', 'payment', 1, '1000', 1L, 0L),
    ('storage', 'payment', 2, '1200', 0L, 1L),
    ('storage', 'overhead', 1, '6000', 1L, 0L),
    ('storage', 'overhead', 2, '1000', 0L, 1L)
)
SELECT e.event_id, r.entry_no, e.day, e.product, r.account,
       e.quantity * r.debit_rate AS debit_minor,
       e.quantity * r.credit_rate AS credit_minor
FROM events AS e
JOIN rules AS r ON e.product = r.product AND e.kind = r.kind
