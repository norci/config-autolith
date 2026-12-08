(in-package #:autolith)

;;;; openrouter-routing 的定价口径测试。
;;;
;;; 端点的 pricing.prompt / completion / input_cache_read 已是折后价，
;;; discount 只说明相对挂牌价低了多少，不参与成本计算；overrides 给出时段价。
;;; 时刻由调用方给出，成本函数本身不读钟。

(defun openrouter-routing-test--endpoint (json)
  (let ((endpoint (argo:json-object)))
    (setf (gethash "pricing" endpoint) (argo:json-decode json))
    endpoint))

(defun openrouter-routing-test--utc (hour minute day month year)
  (encode-universal-time 0 minute hour day month year 0))

(defun openrouter-routing-test--cost (json hour day month year)
  (openrouter-routing--blended-cost
   (openrouter-routing-test--endpoint json)
   (openrouter-routing-test--utc hour 0 day month year)))

(defun openrouter-routing-test--assert-cost (label expected actual)
  (assert (< (abs (- expected actual)) 1d-6) ()
          "~A: expected ~A, got ~A" label expected actual))

(defparameter *openrouter-routing-test--pareto*
  "{\"prompt\":\"0.000000075\",\"completion\":\"0.0000003\",
    \"input_cache_read\":\"0.0000000015\",\"discount\":0,
    \"overrides\":[
      {\"utc_days\":[\"saturday\",\"sunday\"],\"prompt\":\"0.000000075\",
       \"completion\":\"0.0000003\",\"input_cache_read\":\"0.0000000015\"},
      {\"utc_start\":100,\"utc_end\":400,
       \"utc_days\":[\"monday\",\"tuesday\",\"wednesday\",\"thursday\",\"friday\"],
       \"prompt\":\"0.00000015\",\"completion\":\"0.0000006\",
       \"input_cache_read\":\"0.000000003\"}]}"
  "pareto-inference/fp8 的真实定价：工作日 01:00-04:00 上浮为两倍价。")

(defun openrouter-routing-test--case-time-of-day-window ()
  "窗口只在 utc_days 内、按半开区间生效。"
  ;; 2026-11-30 是周一，2026-12-05 是周六
  (openrouter-routing-test--assert-cost
   "周一 00:30 走基础价" 0.7425d0
   (openrouter-routing-test--cost *openrouter-routing-test--pareto* 0 30 11 2026))
  (openrouter-routing-test--assert-cost
   "周六 02:00 走基础价" 0.7425d0
   (openrouter-routing-test--cost *openrouter-routing-test--pareto* 2 5 12 2026))
  (openrouter-routing-test--assert-cost
   "周一 01:00 左端归 override" 1.485d0
   (openrouter-routing-test--cost *openrouter-routing-test--pareto* 1 30 11 2026))
  (openrouter-routing-test--assert-cost
   "周一 03:59 仍在窗口内" 1.485d0
   (openrouter-routing-test--cost *openrouter-routing-test--pareto* 3 30 11 2026))
  (openrouter-routing-test--assert-cost
   "周一 04:00 右端归基础价" 0.7425d0
   (openrouter-routing-test--cost *openrouter-routing-test--pareto* 4 30 11 2026)))

(defparameter *openrouter-routing-test--alibaba*
  "{\"prompt\":\"0.00000018\",\"completion\":\"0.00000072\",
    \"input_cache_read\":\"0.0000000036\",\"discount\":0,
    \"overrides\":[{\"utc_start\":1400,\"utc_end\":0,
                   \"prompt\":\"0.00000009\",\"completion\":\"0.00000036\",
                   \"input_cache_read\":\"0.0000000018\"}]}"
  "alibaba 的真实定价：utc_end 为 0 表示延到当日 2400，且不限定星期。")

(defun openrouter-routing-test--case-end-of-day ()
  "utc_end 为 0 的窗口延到当日结束，缺 utc_days 时每天生效。"
  (openrouter-routing-test--assert-cost
   "周一 23:00 走折半窗口" 0.891d0
   (openrouter-routing-test--cost *openrouter-routing-test--alibaba* 23 30 11 2026))
  (openrouter-routing-test--assert-cost
   "周二 23:00 同样走折半窗口" 0.891d0
   (openrouter-routing-test--cost *openrouter-routing-test--alibaba* 23 1 12 2026))
  (openrouter-routing-test--assert-cost
   "周一 13:00 走基础价" 1.782d0
   (openrouter-routing-test--cost *openrouter-routing-test--alibaba* 13 30 11 2026)))

(defun openrouter-routing-test--case-discount-is-explained ()
  "同价位、不同 discount 的端点同价：discount 不参与计算。"
  (let ((discounted "{\"prompt\":\"0.000000098\",\"completion\":\"0.000000294\",
                       \"input_cache_read\":\"0.00000000294\",\"discount\":0.51}")
        (plain "{\"prompt\":\"0.000000098\",\"completion\":\"0.000000294\",
                 \"input_cache_read\":\"0.00000000294\",\"discount\":0}"))
    (openrouter-routing-test--assert-cost
     "discount 0.51 与 0 同价"
     (openrouter-routing-test--cost plain 12 30 11 2026)
     (openrouter-routing-test--cost discounted 12 30 11 2026))))

(defun openrouter-routing-test--case-partial-override ()
  "override 缺的价字段沿用基础价。"
  (openrouter-routing-test--assert-cost
   "只给 completion 时其余沿用基础价" 1.0425d0
   (openrouter-routing-test--cost
    "{\"prompt\":\"0.000000075\",\"completion\":\"0.0000003\",
      \"input_cache_read\":\"0.0000000015\",
      \"overrides\":[{\"utc_start\":0,\"utc_end\":0,\"completion\":\"0.0000006\"}]}"
    12 30 11 2026)))
(defun openrouter-routing-test--decoded (json)
  "按 JSON 还原一个端点表项。"
  (argo:json-decode json))

(defun openrouter-routing-test--case-health ()
  "两个窗口都要有读数且不低于 100；null 与缺席都是不可用。"
  (labels ((health (json)
             (openrouter-routing--healthy-p (openrouter-routing-test--decoded json))))
    (assert (health "{\"uptime_last_5m\":100,\"uptime_last_30m\":100}")
            () "两窗满格应健康")
    (assert (not (health "{\"uptime_last_5m\":null,\"uptime_last_30m\":100}"))
            () "null 是不可用标记，不是未知")
    (assert (not (health "{\"uptime_last_5m\":100}"))
            () "缺席的窗口按不可用处理")
    (assert (not (health "{}"))
            () "整表没有读数时无从判断健康")
    (assert (not (health "{\"uptime_last_5m\":99.5,\"uptime_last_30m\":100}"))
            () "低于 100 即不健康")))

(defparameter *openrouter-routing-test--numeric-days*
  "{\"prompt\":\"0.000000075\",\"completion\":\"0.0000003\",
    \"input_cache_read\":\"0.0000000015\",
    \"overrides\":[{\"utc_start\":100,\"utc_end\":400,\"utc_days\":[6],
                    \"prompt\":\"0.00000015\",\"completion\":\"0.0000006\",
                    \"input_cache_read\":\"0.000000003\"}]}")

(defun openrouter-routing-test--case-numeric-weekdays ()
  "公开页面把星期写成数字，从周日数起：6 是周六，0 是周日。"
  (assert (= 5 (openrouter-routing--day-index 6)) () "数字 6 是周六，本地记 5")
  (assert (= 6 (openrouter-routing--day-index 0)) () "数字 0 是周日，本地记 6")
  (assert (= 0 (openrouter-routing--day-index 1)) () "数字 1 是周一")
  (assert (null (openrouter-routing--day-index 7)) () "越界的数字不认")
  (assert (= 5 (openrouter-routing--day-index "Saturday")) () "名字照样认")
  ;; 2026-12-05 是周六，2026-12-04 是周五
  (openrouter-routing-test--assert-cost
   "数字 6 命中周六窗口" 1.485d0
   (openrouter-routing-test--cost *openrouter-routing-test--numeric-days* 2 5 12 2026))
  (openrouter-routing-test--assert-cost
   "数字 6 放过周五" 0.7425d0
   (openrouter-routing-test--cost *openrouter-routing-test--numeric-days* 2 4 12 2026)))

(defparameter *openrouter-routing-test--mixed-table*
  "[{\"tag\":\"quiet/a\",\"max_completion_tokens\":8192,
     \"uptime_last_5m\":100,\"uptime_last_30m\":100},
    {\"tag\":\"plain/b\",\"max_completion_tokens\":4096,
     \"uptime_last_5m\":100,\"uptime_last_30m\":100},
    {\"tag\":\"wide/c\",\"uptime_last_5m\":100,\"uptime_last_30m\":100},
    {\"tag\":\"down/d\",\"max_completion_tokens\":1024,
     \"uptime_last_5m\":null,\"uptime_last_30m\":100}]")

(defun openrouter-routing-test--case-output-ceiling ()
  "天花板取可用端点里最小的上限；没报价的端点进不了 order，却照样压低它。"
  (let ((usable (openrouter-routing--usable
                 (openrouter-routing-test--decoded *openrouter-routing-test--mixed-table*))))
    (assert (= 3 (length usable)) () "宕机端点不进 usable")
    (assert (= 4096 (openrouter-routing--output-ceiling usable))
            () "最小上限来自可用端点，与有没有报价无关")
    (assert (null (openrouter-routing--rank usable
                                           (openrouter-routing-test--utc 12 0 1 1 2026)))
            () "三个价不全的端点排不出来")
    (assert (null (openrouter-routing--output-ceiling nil)) () "没有上限可读时不夹")))

(defun openrouter-routing-test--run ()
  (openrouter-routing-test--case-time-of-day-window)
  (openrouter-routing-test--case-end-of-day)
  (openrouter-routing-test--case-discount-is-explained)
  (openrouter-routing-test--case-partial-override)
  (openrouter-routing-test--case-health)
  (openrouter-routing-test--case-numeric-weekdays)
  (openrouter-routing-test--case-output-ceiling)
  (format t "~&openrouter-routing tests passed.~%")
  t)
