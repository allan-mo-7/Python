-------- Kalopilot灰度PSM分析：数据构造

WITH

--- 用户大池子：0301-0312之间的PC日活用户
user_poll AS (

SELECT	b.user_id
		,b.username
        ,b.country
FROM	(
	SELECT	DISTINCT username
	FROM	kalo_data_website.ads_user_action_record_di
	WHERE	partition_day between '20260301' and '20260312'
	AND		device_type = 'pc'------------------------------------增加DAU端口限制：PC
)a 
JOIN (
	SELECT	id AS user_id
  			,username
            ,country
	FROM	kalo_data_website.ads_user_info_df_view
	WHERE	partition_day = (SELECT max(partition_day) FROM kalo_data_website.ads_user_info_df_view)
    AND		is_inner_user = 0
    AND		is_test_user = 0
)b
ON	b.username = a.username
WHERE   b.user_id not in (
                    27,2398962,553989,259386,234447,45616,2711399,2315255,8113,2231856,135465,329386,329398,123930,39207,329431,329515,329517,329525,329527,1425457,1425482,1425497,1425510,1425517,2657,329540,1597069,329546,1596922,329550,1436207,329554,329587,292542,32,329962,329964,329965,1055987,1055995,1560690,1560693,1560694,1560691,1560692,329385,329417,329423,329426,25996,1055908,329531,329534,329536,329539,329541,329580,329573,329575,329422,3349,175357,180011,478059,1233201,519313,2491637,1288667,1501191,25994,2393084,1931324,56967,1842881,1926354,7820,2642498,2475218,217,144160,981924,2241739,2038167,1597341,2755572,2729397,1538971,2738764,175357,3349,2719036,2718715,1697349,2719038,2718711
			)
),



--- Pilot灰度前一周的用户行为，用于计算PSM
user_action_before_ai AS (

SELECT	b.user_id
		-- ,b.identity
		,b.country
		-- ,b.country_name
		,b.current_plan
		-- ,b.depth_tag
		,a.username
		,a.active_day_cnt
		,a.detail_page_cnt
		,a.ai_btn_click_day_cnt
FROM	(
	SELECT	username
			,COUNT(DISTINCT partition_day) as active_day_cnt   ---日活天数
			,COUNT(DISTINCT CASE WHEN event_type = 'kalo_pageview'
						AND (url LIKE 'https://www.kalodata.com/category/detail%'
								OR url LIKE 'https://www.kalodata.com/shop/detail%'
								OR url LIKE 'https://www.kalodata.com/creator/detail%'
								OR url LIKE 'https://www.kalodata.com/product/detail%'
								OR url LIKE 'https://www.kalodata.com/video/detail%'
								OR url LIKE 'https://www.kalodata.com/livestream/detail%'
								)
						THEN SPLIT_PART(url, '&', 1) END
						) as detail_page_cnt   ---详情页访问个数
			,COUNT(DISTINCT CASE WHEN event_type = 'kalo_click' AND position_set = 'ai_btn_ai' THEN partition_day END) as ai_btn_click_day_cnt
	from	kalo_data_website.ads_user_action_record_di
	where	partition_day between '20260222' and '20260228'
	and		device_type = 'pc'------------------------------------增加DAU端口限制：PC
	GROUP BY username
)a 
JOIN	(
	SELECT	id AS user_id
		,username
		-- ,identity
		,country
		-- ,country_name
		,current_plan
		-- ,depth_tag
	FROM	kalo_data_website.ads_user_info_df_view
	WHERE	partition_day = '20260228'
    AND		is_inner_user = 0
    AND		is_test_user = 0	
)b 
ON		b.username = a.username
),


--- 对话明细：从 content 取 credits_from_tokens（键名 credits_from_tokens）；从 token_usage 解析四类 token
token_raw AS (
	SELECT	partition_day
			,task_id
			,message_id
			,(CASE WHEN json_array_length(json_parse(content)) >= 1
      				THEN CAST(json_extract_scalar(json_extract(json_parse(content),
					  		CONCAT('$[', CAST(json_array_length(json_parse(content)) - 1 AS VARCHAR), ']')),'$.content.credits_from_tokens') AS INTEGER)
					ELSE NULL
			END) AS credits_from_tokens
			,COALESCE(CAST(json_extract_scalar(token_usage, '$.input_tokens') AS BIGINT), 0) AS input_tokens
			,COALESCE(CAST(json_extract_scalar(token_usage, '$.output_tokens') AS BIGINT), 0) AS output_tokens
			,COALESCE(CAST(json_extract_scalar(token_usage, '$.cache_read_input_tokens') AS BIGINT), 0) AS cache_read_input_tokens
			,COALESCE(CAST(json_extract_scalar(token_usage, '$.cache_creation_input_tokens') AS BIGINT), 0) AS cache_creation_input_tokens
	FROM	kalo_data_website.kalopilot_messages6
	WHERE	role = 'assistant'
	AND		partition_day BETWEEN '20260301' AND '20260314'
),



--- token成本计算：按同事文档：用 token 量 × API 单价 得到成本
token_calc AS (
	SELECT	partition_day
			,task_id
			,message_id
			,credits_from_tokens
			,input_tokens + output_tokens + cache_read_input_tokens + cache_creation_input_tokens AS total_tokens
			,(input_tokens * 3.00 + output_tokens * 15.00 + cache_creation_input_tokens * 3.75 + cache_read_input_tokens * 0.30) / 1e6 AS cost_usd
	FROM	token_raw
),



--- 用户pilot使用情况汇总
user_pilot_sum AS (
	SELECT	b.user_id
			,MIN(b.created_at) AS ai_first_date
			,COUNT(DISTINCT c.task_id) as task_cnt
			,COUNT(DISTINCT c.message_id) as message_cnt
			,SUM(c.credits_from_tokens) AS credits_from_tokens --"AI积分消耗量"
			,SUM(c.total_tokens) AS total_tokens --"token消耗量"
			,SUM(c.cost_usd) AS token_cost_usd --"Token消耗成本_USD"
			,SUM(c.credits_from_tokens) * 0.000999 AS credits_income_tokens --"AI积分消耗总收入_USD"
	FROM	user_poll a
	JOIN	(
			SELECT	*
			FROM	kalo_data_website.kalopilot_tasks6
			WHERE	partition_day BETWEEN '20260301' AND '20260314'
	)b 
	ON	CAST(a.user_id AS BIGINT) = CAST(b.user_id AS BIGINT)
	LEFT JOIN	token_calc c 
	ON	CAST(b.task_id AS VARCHAR) = CAST(c.task_id AS VARCHAR)
	GROUP BY b.user_id
	HAVING	SUM(c.credits_from_tokens) > 0
),

  

all_orders AS (
    -- 1. 线上订单表
	SELECT	CAST(user_id AS BIGINT) AS user_id
			,created_at
			,user_paid
			,title
			,partition_day
			,'online' AS order_source  -- 新增：标记为线上来源
    FROM	kalo_data_website.ads_order_di
	WHERE	partition_day >= '20260101'
    
    UNION ALL
    
    -- 2. 线下订单表
    SELECT	CAST(user_id AS BIGINT) AS user_id
			,created_at
			,user_paid
			,member_level AS title
			,partition_day
			,'offline' AS order_source -- 新增：标记为线下来源
    FROM	kalo_data_website.ads_offline_payment
    WHERE	(member_level LIKE '%basic%' 
				OR member_level LIKE '%standard%' 
				OR member_level LIKE '%premium%') 
    AND		partition_day >= '20260101'
),


user_history AS (
    -- 3. 基于“线上+线下”的总订单表，算出用户 1、2月的历史最高购买金额
    SELECT	user_id
			,MAX(user_paid) AS prev_max_paid
    FROM	all_orders
    WHERE	SUBSTR(created_at, 1, 7) IN ('2026-01', '2026-02')
    GROUP BY	user_id
),



-- 4. 主查询：基于“线上+线下”的总订单表进行3月份的判断----------------V1 灰度 vs. 非灰度
main_user_summary AS (
	SELECT	a.user_id
			,a.country
			,b.current_plan
            ,COALESCE(b.active_day_cnt,0) AS active_day_cnt
            ,COALESCE(b.detail_page_cnt,0) AS detail_page_cnt
            ,COALESCE(b.ai_btn_click_day_cnt,0) AS ai_btn_click_day_cnt
			,(CASE WHEN mod(a.user_id,10) in (0,1,2) THEN 1 ELSE 0 END) as is_grey
			,(CASE WHEN b.current_plan is not null THEN 0 ELSE 1 END) as is_new
			,p.ai_first_date
			,(CASE WHEN o.user_paid > 0 THEN 1 ELSE 0 END) as is_pay_202603
			,o.user_paid
			,h.prev_max_paid
		    -- 判断是否为新会员
		    ,(CASE WHEN b.current_plan IS NULL AND COALESCE(o.user_paid,0) = 0 THEN 'new_unpaid'
                    WHEN b.current_plan IS NULL AND COALESCE(o.user_paid,0) > 0 THEN 'new_paid'
		    		WHEN b.current_plan IS NOT NULL AND COALESCE(o.user_paid,0) = 0 THEN 'old_unpaid'
					WHEN b.current_plan IS NOT NULL AND COALESCE(o.user_paid,0) > 0 AND COALESCE(o.user_paid,0) > COALESCE(h.prev_max_paid,0) THEN 'old_upgrade' 
					WHEN b.current_plan IS NOT NULL AND COALESCE(o.user_paid,0) > 0 AND COALESCE(o.user_paid,0) = COALESCE(h.prev_max_paid,0) THEN  'old_repay'
					WHEN b.current_plan IS NOT NULL AND COALESCE(o.user_paid,0) > 0 AND COALESCE(o.user_paid,0) < COALESCE(h.prev_max_paid,0) THEN  'old_downgrade'
                    ELSE 'else'
            END) AS pay_type
	FROM	user_poll a 
	LEFT JOIN	user_action_before_ai b 
	ON		b.user_id  = a.user_id
	LEFT JOIN	(
			--- 关联会员支付订单，来看3月灰度用户的订单情况，并通过续费时间来判断使用pilot前后
			SELECT	user_id
                    ,max(user_paid) as user_paid
			FROM	all_orders
			WHERE	partition_day >= '20260301'
            GROUP BY user_id
	)o   
	ON		o.user_id = a.user_id
	LEFT JOIN	user_pilot_sum p	--- 关联pilot使用情况
	ON		CAST(p.user_id AS BIGINT) = a.user_id
	LEFT JOIN	user_history h	--- 关联1、2月的历史订单，判断是否升级
	ON		h.user_id = a.user_id
)


SELECT	*
FROM	main_user_summary
;



