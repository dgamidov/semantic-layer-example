-- Deliberate error: each daily product margin receives the same weight.
SELECT date_format(period, 'yyyy-MM') AS period,
       CAST(AVG(gross_margin_bps) AS BIGINT) AS gross_margin_bps
FROM daily_pnl
GROUP BY date_format(period, 'yyyy-MM');
