-- DROP FUNCTION public.fn_api_collection_dispatch();

CREATE OR REPLACE FUNCTION public.fn_api_collection_dispatch()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
    v_data jsonb;
    v_sn BIGINT;
BEGIN
    v_data := NEW.data::jsonb;

    -- 1. 재난문자 (disaster_msg) 처리
    IF NEW.api = 'disaster_msg' THEN
        v_sn := (v_data->>'SN')::BIGINT;
        
        -- SN이 없는 데이터는 처리하지 않음
        IF v_sn IS NOT NULL THEN
            -- 해당 SN이 이미 존재하는지 확인
            IF EXISTS (SELECT 1 FROM public.gov_disaster_msg WHERE sn = v_sn) THEN
                -- [무시하지 않고 업데이트] 이미 존재하면 기존 내용을 최신으로 갱신
                UPDATE public.gov_disaster_msg 
                SET 
                    메세지 = v_data->>'MSG_CN',
                    수신지역 = v_data->>'RCPTN_RGN_NM',
                    재해구분 = v_data->>'DST_SE_NM',
                    긴급단계 = v_data->>'EMRG_STEP_NM',
                    updated_at = CURRENT_TIMESTAMP
                WHERE sn = v_sn;
            ELSE
                -- 존재하지 않을 때만 신규 삽입 (이때만 id 시퀀스가 1 증가함)
                INSERT INTO public.gov_disaster_msg (sn, 메세지, 수신지역, 재해구분, 긴급단계, created_at)
                VALUES (
                    v_sn,
                    v_data->>'MSG_CN',
                    v_data->>'RCPTN_RGN_NM',
                    v_data->>'DST_SE_NM',
                    v_data->>'EMRG_STEP_NM',
                    (v_data->>'REG_YMD')::DATE
                );
            END IF;
        END IF;

    -- 2. 울산 기상 (ulsan_asos) 처리
    ELSIF NEW.api = 'ulsan_asos' THEN
        -- ASOS 데이터도 같은 방식으로 존재 여부 체크 후 처리 가능 (선택 사항)
        INSERT INTO public.gov_ulsan_asos (지점번호, 일시, 지점명, 풍향, 풍속, 강수량, 기압)
        VALUES (
            (v_data->>'stnId')::INT,
            (v_data->>'tm')::TIMESTAMP,
            v_data->>'stnNm',
            NULLIF(v_data->>'wd', '')::NUMERIC,
            NULLIF(v_data->>'ws', '')::NUMERIC,
            NULLIF(v_data->>'rn', '')::NUMERIC,
            NULLIF(v_data->>'pa', '')::NUMERIC
        )
        ON CONFLICT (지점번호, 일시) DO UPDATE 
        SET 
            지점명 = EXCLUDED.지점명,
            풍향 = EXCLUDED.풍향,
            풍속 = EXCLUDED.풍속,
            강수량 = EXCLUDED.강수량,
            기압 = EXCLUDED.기압,
            수정일시 = CURRENT_TIMESTAMP;

    -- 3. 방사선량 (radiorate) 및 4. 기상 정보 (weather)는 기존 로직 유지
    -- (기존 로직 생략...)
    END IF;

    RETURN NEW;
END;
$function$
;