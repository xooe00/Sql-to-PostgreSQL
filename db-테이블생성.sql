CREATE TABLE public.api_collection (
    id SERIAL PRIMARY KEY,
    api VARCHAR(50),
    gen_name VARCHAR(100),
    collected_at TIMESTAMP,
    data JSONB, -- 핵심: 복잡한 API 결과값을 유연하게 저장
    event_processed_at TIMESTAMP,
    event_enqueued_at TIMESTAMP,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE public.khnp_weather_info (
    id BIGSERIAL PRIMARY KEY,           -- PK: 자동 부여 번호
    plant_code CHAR(2) NOT NULL,        -- FK: 발전소 코드 (YK, UJ, SU 등 영어 2글자)
    collected_at TIMESTAMP NOT NULL,    -- 입력 시간 (10분 주기)
    temp NUMERIC(3, 1),                 -- 온도 (예: 5.9)
    rain_fall NUMERIC(6, 2),            -- 강우량 (예: 0.00)
    humidity NUMERIC(4, 1),             -- 습도 (예: 73.2)
    wind_speed NUMERIC(4, 1),           -- 풍속 (예: 2.1)
    wind_dir VARCHAR(5),                -- 풍향 (예: 49.5)
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP -- DB 저장 시간
);

-- 최신 데이터 조회를 위한 복합 인덱스 생성
CREATE INDEX idx_khnp_weather_lookup ON public.khnp_weather_info (plant_code, collected_at DESC);

INSERT INTO public.khnp_weather_info (plant_code, collected_at, temp, humidity, rain_fall, wind_speed, wind_dir)
SELECT 
    gen_name,
    collected_at,
    -- 필터링된 값들을 컬럼으로 매핑
    MAX(CASE WHEN v->>'expl' = '온도' THEN (v->>'value')::NUMERIC END) AS temp,
    MAX(CASE WHEN v->>'expl' = '습도' THEN (v->>'value')::NUMERIC END) AS humidity,
    MAX(CASE WHEN v->>'expl' = '강우량' THEN (v->>'value')::NUMERIC END) AS rain_fall,
    MAX(CASE WHEN v->>'expl' = '풍속' THEN (v->>'value')::NUMERIC END) AS wind_speed,
    MAX(CASE WHEN v->>'expl' = '풍향' THEN v->>'value' END) AS wind_dir
FROM 
    public.api_collection,
    -- JSON 배열을 한 번만 풀어서 가상 테이블 v로 만듭니다.
    LATERAL jsonb_array_elements((data->'response'->'body'->'items'->'item')::jsonb) AS v
WHERE 
    api = 'weather'
GROUP BY 
    gen_name, collected_at
ON CONFLICT DO NOTHING;

CREATE TABLE public.khnp_radiorate_info (
    id BIGSERIAL PRIMARY KEY,           -- PK: 자동 부여 번호
    sensor_locate VARCHAR(50) NOT NULL, -- FK: 측정 기기 위치 코드 (예: 2100-MS001_STD.C)
    collected_at TIMESTAMP NOT NULL,    -- 입력 시간 (API 호출 시각)
    radiorate NUMERIC(8, 4),            -- 방사선량 (μSv/h, 소수점 4자리)
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL -- DB 저장 시간
);

-- 측정소별 최신 수치 조회를 위한 복합 인덱스
CREATE INDEX idx_khnp_rad_lookup ON public.khnp_radiorate_info (sensor_locate, collected_at DESC);

-- 코드와 위치, 시간을 결합한 최적화 인덱스
CREATE INDEX idx_khnp_rad_lookup ON public.khnp_radiorate_info (sensor_code, collected_at DESC);

INSERT INTO public.khnp_radiorate_info (sensor_code, collected_at, radiorate) -- 컬럼명 수정
SELECT 
    v->>'name' AS sensor_code,
    collected_at,
    (v->>'value')::NUMERIC AS radiorate -- 별칭도 radiorate로 통일
FROM 
    public.api_collection,
    -- JSON 데이터를 jsonb로 형변환하여 추출
    jsonb_array_elements((data->'response'->'body'->'items'->'item')::jsonb) AS v
WHERE 
    api = 'radiorate'
ON CONFLICT DO NOTHING;

CREATE TABLE public.khnp_sensor_info (
    -- PK: 기기 고유 코드 (예: 2100-MS001_STD.C)
    sensor_code VARCHAR(30) PRIMARY KEY, 
    
    -- FK 역할을 할 발전소 코드 (예: YK, UJ)
    plant_code CHAR(2) NOT NULL,        
    
    -- 기기 위치 명칭 (예: ERMS-1발소내(MS-1))
    sensor_locate VARCHAR(50) NOT NULL,
    
    -- 정보 등록/수정 시간
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL
);

-- 발전소별로 어떤 기기들이 있는지 빠르게 조회하기 위한 인덱스
CREATE INDEX idx_master_plant ON public.khnp_sensor_info (plant_code);

INSERT INTO public.khnp_sensor_info (sensor_code, plant_code, sensor_locate)
SELECT DISTINCT 
    v->>'name' AS sensor_code,
    gen_name AS plant_code,
    v->>'expl' AS sensor_locate
FROM 
    public.api_collection,
    -- json 타입 데이터를 jsonb_array_elements에서 쓰기 위해 형변환 추가
    jsonb_array_elements((data->'response'->'body'->'items'->'item')::jsonb) AS v
WHERE 
    api = 'radiorate'
ON CONFLICT (sensor_code) DO UPDATE 
SET 
    sensor_locate = EXCLUDED.sensor_locate, 
    updated_at = CURRENT_TIMESTAMP;

-- 1. PostGIS 버전 확인
SELECT PostGIS_Full_Version();

CREATE EXTENSION postgis;

CREATE TABLE emergency_shelter_info (
    id BIGSERIAL PRIMARY KEY,
    도시 VARCHAR(10) NOT NULL,              -- api 이름 '울산'/'부산'
    대피소명 VARCHAR(100) NOT NULL,          -- 이름/구호소
    주소 VARCHAR(255),                       -- 주소/도로명주소
    위도 NUMERIC,                           -- 공간정보/위도 (울산 TM좌표 고려하여 가변 처리)
    경도 NUMERIC,                           -- 공간정보/경도 (울산 TM좌표 고려하여 가변 처리)
    수용가능인원 NUMERIC,                    -- 수용인원/수용가능인원
    전화번호 VARCHAR(50),                    -- 관리기관 전화번호/전화번호
    collected_at TIMESTAMP NOT NULL,         -- 입력 시간(API 호출 시간)
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP -- 데이터 생성 시간
);

/* 동일한 API, 발전소명, 수집시간을 가진 데이터는 하나만 들어가도록 설정 */
CREATE UNIQUE INDEX idx_unique_api_collection 
ON api_collection (api, gen_name, collected_at);

UPDATE api_collection
SET 
    collected_at = collected_at + INTERVAL '9 hours',
    event_processed_at = event_processed_at + INTERVAL '9 hours',
    event_enqueued_at = event_enqueued_at + INTERVAL '9 hours';

/* data 컬럼을 jsonb에서 일반 json(텍스트 기반)으로 변경 */
ALTER TABLE api_collection 
ALTER COLUMN data TYPE json;

CREATE TABLE emergency_shelter_info (
    -- PK: 자동 부여 번호
    "id" BIGSERIAL PRIMARY KEY,
    
    -- 설계도 기준 컬럼 (한글명)
    "시도명" VARCHAR(10) NOT NULL,
    "대피소명" VARCHAR(100) NOT NULL,
    "시설구분" VARCHAR(100),
    "도로명주소" VARCHAR(255),
    "위도" NUMERIC(10, 7),
    "경도" NUMERIC(11, 7),
    "수용가능인원" NUMERIC(255),
    "관할기관명" VARCHAR(50),
    "데이터기준일자" VARCHAR(20)
);

-- 테이블 설명 추가
COMMENT ON TABLE emergency_shelter_info IS '비상 대피소 정보 (한글 컬럼 버전)';

CREATE TABLE public.gov_disaster_msg (
    -- PK: 공공데이터 일련번호 (SN)
    sn BIGINT PRIMARY KEY,
    
    -- 메세지의 상세 내용 (MSG_CN)
    메세지 TEXT NOT NULL,
    
    -- 수신 지역명 (RCPTN_RGN_NM)
    수신지역 VARCHAR(4000),
    
    -- 재해 구분 (DST_SE_NM)
    재해구분 VARCHAR(100),
    
    -- 긴급 단계 (EMRG_STEP_NM)
    긴급단계 VARCHAR(100),
    
    -- 원본 데이터의 등록일자 (REG_YMD)
    created_at DATE,
    
    -- 데이터가 이 테이블에 들어온 시간
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL
);

-- 검색 성능을 위한 인덱스
CREATE INDEX idx_disaster_region ON public.gov_disaster_msg (수신지역);

INSERT INTO public.gov_disaster_msg (sn, 메세지, 수신지역, 재해구분, 긴급단계, created_at)
SELECT DISTINCT ON (sn) -- 동일한 sn 중 하나만 선택
    ((data::jsonb)->>'SN')::BIGINT AS sn,
    (data::jsonb)->>'MSG_CN' AS 메세지,
    (data::jsonb)->>'RCPTN_RGN_NM' AS 수신지역,
    (data::jsonb)->>'DST_SE_NM' AS 재해구분,
    (data::jsonb)->>'EMRG_STEP_NM' AS 긴급단계,
    ((data::jsonb)->>'REG_YMD')::DATE AS created_at
FROM 
    public.api_collection
WHERE 
    api = 'disaster_msg'
    AND (data::jsonb)->>'SN' IS NOT NULL
ORDER BY sn, collected_at DESC -- 동일 sn 발생 시 가장 최근(collected_at) 데이터 사용
ON CONFLICT (sn) DO UPDATE 
SET 
    메세지 = EXCLUDED.메세지,
    수신지역 = EXCLUDED.수신지역,
    재해구분 = EXCLUDED.재해구분,
    긴급단계 = EXCLUDED.긴급단계,
    updated_at = CURRENT_TIMESTAMP;

    CREATE TABLE public.gov_ulsan_asos (
    -- PK: 지점번호와 일시의 조합
    지점번호 INT NOT NULL,           -- stnId
    일시 TIMESTAMP NOT NULL,        -- tm
    
    지점명 VARCHAR(50) NOT NULL,    -- stnNm
    풍향 NUMERIC,                  -- wd
    풍속 NUMERIC,                  -- ws
    강수량 NUMERIC,                -- rn
    기압 NUMERIC,                  -- pa
    
    수정일시 TIMESTAMP DEFAULT CURRENT_TIMESTAMP NOT NULL,
    
    PRIMARY KEY (지점번호, 일시)
);

-- 시간별 조회를 위한 인덱스
CREATE INDEX idx_ulsan_asos_tm ON public.gov_ulsan_asos (일시);

INSERT INTO public.gov_ulsan_asos (지점번호, 일시, 지점명, 풍향, 풍속, 강수량, 기압)
SELECT DISTINCT ON (지점번호, 일시)
    ((data::jsonb)->>'stnId')::INT AS 지점번호,
    ((data::jsonb)->>'tm')::TIMESTAMP AS 일시,
    (data::jsonb)->>'stnNm' AS 지점명,
    NULLIF((data::jsonb)->>'wd', '')::NUMERIC AS 풍향,
    NULLIF((data::jsonb)->>'ws', '')::NUMERIC AS 풍속,
    NULLIF((data::jsonb)->>'rn', '')::NUMERIC AS 강수량,
    NULLIF((data::jsonb)->>'pa', '')::NUMERIC AS 기압
FROM 
    public.api_collection
WHERE 
    api = 'ulsan_asos'
    AND (data::jsonb)->>'stnId' IS NOT NULL
ORDER BY 지점번호, 일시, collected_at DESC  -- 중복 시 가장 최근 수집된 데이터 선택
ON CONFLICT (지점번호, 일시) DO UPDATE 
SET 
    지점명 = EXCLUDED.지점명,
    풍향 = EXCLUDED.풍향,
    풍속 = EXCLUDED.풍속,
    강수량 = EXCLUDED.강수량,
    기압 = EXCLUDED.기압,
    수정일시 = CURRENT_TIMESTAMP;