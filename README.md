# Sql-to-PostgreSQL

마이크로소프트 데이터스쿨 3기 1차 프로젝트 5팀의 SQL 스크립트를 정리한 저장소입니다.
이 저장소는 **Azure Stream Analytics에서 수집한 이벤트 데이터를 PostgreSQL로 적재**하고, 이후 **정규화 테이블로 분기·가공**하기 위한 SQL들을 담고 있습니다.

## 프로젝트 개요

이 저장소의 SQL은 크게 다음 흐름으로 구성됩니다.

1. Event Hub에서 수집된 원천 데이터를 Azure Stream Analytics로 읽어옵니다.
2. 수집 시각과 이벤트 처리 시각을 한국 시간 기준으로 보정한 뒤 PostgreSQL의 `api_collection` 테이블로 적재합니다.
3. `api_collection`에 저장된 JSON/JSONB 데이터를 API 종류별로 해석하여 도메인 테이블로 분리합니다.
4. 일부 데이터는 트리거 함수로 실시간 분기 처리하고, 일부 데이터는 배치형 `INSERT ... SELECT` 방식으로 정규화합니다.

즉, 이 저장소는 **원천 이벤트 저장소(staging)** 와 **분석/조회용 정규화 테이블(serving layer)** 사이를 연결하는 SQL 모음이라고 볼 수 있습니다.

## 파일 구성

### `stream-analytics-query.sql`
Azure Stream Analytics에서 사용하는 쿼리입니다.

- `eventhub-khnp-collector`와 `eventhub-gov-collector` 두 입력 스트림을 결합합니다.
- `DATEADD(hour, 9, ...)`를 사용해 UTC 시간을 KST로 변환합니다.
- `JSON_STRINGIFY(data)`로 JSON payload를 문자열 형태로 보존합니다.
- 최종적으로 PostgreSQL 출력 대상인 `[postgres]`로 적재합니다.

대상 API는 다음처럼 보입니다.

- KHNP 계열: `weather`, `air`, `pwr`, `radiorate`
- GOV 계열: `busan_rad`, `disaster_msg`, `kma_forecast`, `road_district`, `road_rad`, `ulsan_zone`, `ulsan_asos`

### `db-테이블생성.sql`
PostgreSQL 스키마 생성 및 초기 적재 SQL입니다.

주요 테이블은 다음과 같습니다.

#### 1. `public.api_collection`
원천 API 데이터를 저장하는 스테이징 테이블입니다.

- `api`: API 종류
- `gen_name`: 발전소 코드 또는 발전소 식별값
- `collected_at`: 수집 시각
- `data`: 원본 JSON/JSONB 데이터
- `event_processed_at`, `event_enqueued_at`: 스트림 처리 관련 시각
- `created_at`: 적재 시각

이 테이블은 이후 정규화 테이블 생성의 출발점 역할을 합니다.

#### 2. `public.khnp_weather_info`
한수원 기상 데이터 정규화 테이블입니다.

- 발전소 코드(`plant_code`)와 수집 시각(`collected_at`)을 기준으로 데이터를 조회할 수 있게 설계되어 있습니다.
- JSON 배열에서 `온도`, `습도`, `강우량`, `풍속`, `풍향` 값을 추출해 컬럼형 데이터로 변환합니다.
- 최신 조회 성능을 위해 `(plant_code, collected_at DESC)` 인덱스를 둡니다.

#### 3. `public.khnp_radiorate_info`
한수원 방사선량 데이터 저장 테이블입니다.

- 센서 코드/위치와 수집 시각 기준으로 방사선량 값을 저장하려는 목적의 테이블입니다.
- `radiorate` 값을 숫자형으로 변환해 저장합니다.
- 방사선량 시계열 조회를 위한 인덱스가 포함되어 있습니다.

#### 4. `public.khnp_sensor_info`
방사선 측정 센서의 마스터 테이블입니다.

- `sensor_code`를 기본키로 사용합니다.
- 센서가 속한 발전소(`plant_code`)와 위치명(`sensor_locate`)을 관리합니다.
- 동일 센서가 재수집될 경우 `ON CONFLICT`로 위치 정보를 최신화합니다.

#### 5. `public.emergency_shelter_info`
비상대피소 정보 테이블입니다.

스크립트 안에는 **두 가지 버전**의 정의가 보입니다.

- 영문/설명형 컬럼 버전
- 한글 컬럼명 기준 버전 (`시도명`, `대피소명`, `시설구분`, `도로명주소` 등)

또한 PostGIS 확장 생성 구문이 포함되어 있어, 대피소 좌표 기반 공간 활용을 염두에 둔 구조로 보입니다.

#### 6. `public.gov_disaster_msg`
재난문자 저장 테이블입니다.

- `SN` 값을 기본키로 사용합니다.
- 메시지 본문, 수신지역, 재해구분, 긴급단계를 저장합니다.
- 동일한 `SN`이 들어오면 최신값으로 갱신합니다.
- 수신지역 검색을 위한 인덱스를 포함합니다.

#### 7. `public.gov_ulsan_asos`
울산 ASOS 기상 관측 데이터 테이블입니다.

- `(지점번호, 일시)` 복합 기본키를 사용합니다.
- 풍향, 풍속, 강수량, 기압 데이터를 저장합니다.
- 동일 시점 데이터가 다시 들어오면 `ON CONFLICT`로 최신값으로 갱신합니다.

### `db-트리거함수.sql`
`api_collection`에 입력된 데이터를 API 종류에 따라 분기 처리하는 PL/pgSQL 함수입니다.

함수명은 `public.fn_api_collection_dispatch()` 입니다.

현재 스크립트상 확인되는 처리 로직은 다음과 같습니다.

- `disaster_msg`: `gov_disaster_msg`로 upsert
- `ulsan_asos`: `gov_ulsan_asos`로 upsert
- `radiorate`, `weather`: 기존 로직 유지로 주석 처리되어 있으며 상세 구현은 생략되어 있음

즉, 이 함수는 **스테이징 테이블 → 목적 테이블 자동 분기**를 담당하는 핵심 트리거 함수입니다.

### `db-mock-data.sql`
현재 저장소에서 내용이 비어 있는 파일입니다.

향후 테스트용 더미 데이터, 초기 적재 예시, 시연용 샘플 INSERT 문 등을 담기 위한 용도로 보입니다.

## 데이터 처리 구조

전체 구조를 간단히 정리하면 아래와 같습니다.

```text
Event Hub / External API
        ↓
Azure Stream Analytics
        ↓
public.api_collection (원천 이벤트 적재)
        ↓
트리거 함수 또는 배치 INSERT ... SELECT
        ↓
정규화 테이블
- khnp_weather_info
- khnp_radiorate_info
- khnp_sensor_info
- emergency_shelter_info
- gov_disaster_msg
- gov_ulsan_asos
```

## 사용 기술

- PostgreSQL
- PL/pgSQL
- JSON / JSONB
- PostGIS
- Azure Stream Analytics
- Event Hub 기반 스트리밍 적재 구조

## 실행 순서 예시

프로젝트를 처음 세팅할 때는 아래 순서로 적용하는 것이 자연스럽습니다.

```sql
-- 1) Azure Stream Analytics 출력 쿼리 준비
--    : stream-analytics-query.sql

-- 2) PostgreSQL 테이블 생성
--    : db-테이블생성.sql

-- 3) 트리거 함수 생성
--    : db-트리거함수.sql

-- 4) 필요 시 트리거 생성 구문 추가
--    예시:
--    CREATE TRIGGER trg_api_collection_dispatch
--    AFTER INSERT ON public.api_collection
--    FOR EACH ROW
--    EXECUTE FUNCTION public.fn_api_collection_dispatch();
```

## 기대 활용

이 SQL 구조를 활용하면 다음과 같은 분석/서비스 시나리오를 구현할 수 있습니다.

- 발전소 단위 기상 정보 모니터링
- 방사선량 시계열 조회 및 이상치 감지
- 재난문자 수신 이력 관리
- 울산 지역 기상 관측 데이터 적재
- 대피소 위치/수용인원 기반 재난 대응 서비스

## 확인된 특징 및 참고 사항

현재 제공된 SQL만 기준으로 보면 몇 가지 참고할 점이 있습니다.

1. `api_collection`의 `data` 컬럼은 처음에는 `JSONB`로 정의되지만, 이후 `ALTER TABLE`로 `JSON`으로 변경하는 구문이 있습니다.
2. `emergency_shelter_info`는 동일 이름 테이블이 두 번 정의되어 있어, 실제 운영 버전 선택이 필요해 보입니다.
3. `khnp_radiorate_info` 관련 구문에는 `sensor_locate`와 `sensor_code` 사용이 혼재되어 있어 실제 실행 전 점검이 필요합니다.
4. 트리거 함수 스크립트에는 `radiorate`, `weather` 처리 로직이 생략되어 있으므로 운영 시에는 전체 함수 버전 확인이 필요합니다.
5. `stream-analytics-query.sql`에는 여러 API가 포함되어 있지만, 제공된 테이블 스크립트에서는 그중 일부만 구체적으로 정규화되어 있습니다.

## 개선 아이디어

추후 저장소를 더 완성도 있게 만들려면 아래 내용을 추가하면 좋습니다.

- 트리거 생성문(`CREATE TRIGGER`) 명시
- 샘플 데이터 또는 `db-mock-data.sql` 실제 예제 추가
- 스키마 다이어그램(ERD) 추가
- API별 원본 JSON 예시 추가
- 배치 적재와 실시간 트리거 적재의 역할 구분 문서화
- 운영용/개발용 SQL 분리

## 라이선스 / 프로젝트 정보

저장소 설명 기준으로 본 프로젝트는 **마이크로소프트 데이터스쿨 3기 1차 프로젝트 5팀** 작업물입니다.
라이선스가 명시되어 있지 않다면, 사용 전 별도 확인을 권장합니다.
