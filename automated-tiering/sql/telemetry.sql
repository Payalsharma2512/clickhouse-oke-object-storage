CREATE TABLE IF NOT EXISTS demo.telemetry
(
    run_id UInt64,
    cohort UInt8,
    event_time DateTime('UTC'),
    event_id UInt64,
    service_name LowCardinality(String),
    host_id String,
    metric_name LowCardinality(String),
    metric_value Float64,
    severity LowCardinality(String),
    payload String
)
ENGINE = MergeTree
PARTITION BY run_id * 2 + cohort
ORDER BY (service_name, event_time, event_id)
TTL event_time + INTERVAL 5 MINUTE TO VOLUME 'cold'
SETTINGS storage_policy = 'hot_cold_policy'
