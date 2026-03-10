WITH CombinedData AS (
    /* 1. KHNP 계열 데이터 */
    SELECT 
        api, 
        genName AS gen_name, 
        DATEADD(hour, 9, CAST(collected_at AS datetime)) AS collected_at, 
        JSON_STRINGIFY(data) AS data, 
        DATEADD(hour, 9, CAST(EventProcessedUtcTime AS datetime)) AS event_processed_at, 
        DATEADD(hour, 9, CAST(EventEnqueuedUtcTime AS datetime)) AS event_enqueued_at
    FROM [eventhub-khnp-collector]
    WHERE api IN ('weather', 'air', 'pwr', 'radiorate')

    UNION ALL

    /* 2. GOV 계열 데이터 */
    SELECT 
        api, 
        CAST(NULL AS nvarchar(max)) AS gen_name, 
        DATEADD(hour, 9, CAST(collected_at AS datetime)) AS collected_at, 
        JSON_STRINGIFY(data) AS data, 
        DATEADD(hour, 9, CAST(EventProcessedUtcTime AS datetime)) AS event_processed_at, 
        DATEADD(hour, 9, CAST(EventEnqueuedUtcTime AS datetime)) AS event_enqueued_at
    FROM [eventhub-gov-collector]
    WHERE api IN (
        'busan_rad', 
        'disaster_msg', 
        'kma_forecast', 
        'road_district', 
        'road_rad', 
        'ulsan_zone', 
        'ulsan_asos'
    )
)

/* 최종 결과를 Postgres로 삽입 */
SELECT 
    api,
    gen_name,
    collected_at,
    data,
    event_processed_at,
    event_enqueued_at
INTO [postgres] 
FROM CombinedData