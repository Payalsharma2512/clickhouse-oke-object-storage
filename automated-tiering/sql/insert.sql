INSERT INTO demo.telemetry
SELECT
    {run:UInt64}, {cohort:UInt8}, now(),
    {shard:UInt64} * 1000000 + {cohort:UInt64} * 100000 + number AS id,
    ['api-gateway','payment-service','checkout-service','inventory-service','frontend'][1 + number % 5],
    concat('host-', toString({shard:UInt64}), '-', toString(number % 16)),
    ['request_latency_ms','cpu_utilization_pct','memory_utilization_pct','request_count'][1 + number % 4],
    multiIf(number % 4 = 0, (number % 220) + 0.5, number % 4 = 3, (number % 300) + 1., (number % 100) + 0.),
    if(number % 23 = 0, 'warn', 'info'),
    concat('synthetic-event-', toString(id), '-', repeat('telemetry', 8))
FROM numbers(10000)
