(in-package #:autolith)

;;;; -- OpenRouter Endpoint Routing Plugin --

;;; Rank a model's serving endpoints by usage-weighted cost, drop unhealthy,
;;; banned, and low-precision ones, then pin the surviving order in the
;;; request's provider object. Ported from the pi openrouter extension.
;;;
;;; Loading this file installs the advice on PROVIDER-PREPARE-STREAM-REQUEST;
;;; there is no separate activation step because the method specializes on
;;; OPENROUTER-CHAT-COMPLETIONS-PROVIDER. Endpoint discovery reaches
;;; openrouter.ai through the egress proxy and must not bypass it.

(ql:quickload :cmu-infix :silent t)
(named-readtables:in-readtable cmu-infix:syntax)

;;;; -- Policy --

(defparameter *openrouter-routing-banned-vendors*
  '("ultrafast" "Ambient" "baidu" "ionstream" "particle-ai" "primeintellect")
  "Vendor names, quantization and tag markers that routing never selects.")
(defvar *openrouter-routing-cache* (make-hash-table :test #'equal)
  "Endpoint tables per model, as (expiry . endpoints).")

;;;; -- Endpoint table --

(defun openrouter-routing--number (value)
  "Return VALUE as a double float, or NIL when it does not carry a number."
  (cond ((numberp value) (coerce value 'double-float))
        ((stringp value) (ignore-errors
                           (let ((*read-eval* nil))
                             (coerce (read-from-string value) 'double-float))))
        (t nil)))

(defun openrouter-routing--vendor-key (name)
  "Return the comparison key for vendor NAME, ignoring case and punctuation."
  (string-downcase (remove-if-not #'alphanumericp name)))

(defun openrouter-routing--vendor (tag)
  "Return TAG's vendor segment."
  (subseq tag 0 (or (position #\/ tag) (length tag))))

(defun openrouter-routing--blocked-keys ()
  "Return the set of blocked comparison keys."
  (let ((keys (make-hash-table :test #'equal)))
    (dolist (name *openrouter-routing-banned-vendors* keys)
      (setf (gethash (openrouter-routing--vendor-key name) keys) t))))

(defun openrouter-routing--fetch-endpoints (model api-key)
  "Return MODEL's endpoint vector from OpenRouter."
  (let* ((headers (when api-key
                    (list (cons "Authorization" (concatenate 'string "Bearer " api-key)))))
         (url (format nil "https://openrouter.ai/api/v1/models/~A/endpoints" model))
         (body (dexador:get url :headers headers :force-string t :keep-alive nil
                            :connect-timeout 3 :read-timeout 6))
         (endpoints (argo:json-get (argo:json-get (argo:json-decode body) "data") "endpoints")))
    (if (vectorp endpoints) endpoints (make-array 0))))

(defun openrouter-routing--endpoints (model api-key)
  "Return MODEL's endpoint vector, refreshing it when the cached table expired.

A failed refresh keeps the previous table, so one timeout never drops routing."
  (let* ((now (get-universal-time))
         (entry (gethash model *openrouter-routing-cache*))
	 (interval 60))
    (if (and entry (< now (car entry)))
        (cdr entry)
        (handler-case
            (let ((endpoints (openrouter-routing--fetch-endpoints model api-key)))
              (setf (gethash model *openrouter-routing-cache*)
                    (cons (+ now interval) endpoints))
              endpoints)
          (error ()
            (if entry
                (progn (setf (car entry) (+ now interval))
                       (cdr entry))
                (progn (remhash model *openrouter-routing-cache*) nil)))))))

;;;; -- Endpoint selection --

(defun openrouter-routing--blocked-p (endpoint blocked-keys)
  "Return true when ENDPOINT's vendor, quantization, or a tag segment is blocked.

BLOCKED-KEYS holds the banned list's comparison keys: vendor names and tag
markers alike."
  (labels ((blocked (name)
             (and (stringp name)
                  (gethash (openrouter-routing--vendor-key name) blocked-keys))))
    (let ((tag (argo:json-get endpoint "tag")))
      (and (stringp tag)
           (or (blocked (openrouter-routing--vendor tag))
               (blocked (argo:json-get endpoint "quantization"))
               (loop for segment in (uiop:split-string tag :separator "/")
                     thereis (blocked segment)))))))

(defun openrouter-routing--healthy-p (endpoint)
  "Return true when both recent uptime windows of ENDPOINT are reported and clean.

OpenRouter writes null for a window it cannot measure, which marks an outage
or a retired endpoint instead of missing data, so an unreadable window fails."
  (loop for key in '("uptime_last_5m" "uptime_last_30m")
        always (let ((value (openrouter-routing--number (argo:json-get endpoint key))))
                 (and value (>= value 100)))))

(defparameter *openrouter-routing-weekdays*
  '(("monday" . 0) ("tuesday" . 1) ("wednesday" . 2) ("thursday" . 3)
    ("friday" . 4) ("saturday" . 5) ("sunday" . 6))
  "UTC weekday names as OpenRouter spells them, numbered as DECODE-UNIVERSAL-TIME does.")

(defun openrouter-routing--json-list (value)
  "Return VALUE as a list; JSON arrays decode to vectors."
  (cond ((vectorp value) (coerce value 'list))
        ((listp value) value)
        (t nil)))

(defun openrouter-routing--day-index (entry)
  "Return ENTRY's weekday numbered as DECODE-UNIVERSAL-TIME counts, or NIL.

The endpoints API spells a day as a name; public pages spell it as a number
counted from Sunday, the way Date#getUTCDay does, which puts Sunday at six in
the Monday-zero numbering used here."
  (cond ((integerp entry)
         (and (<= 0 entry 6) (mod (+ entry 6) 7)))
        ((stringp entry)
         (cdr (assoc (string-downcase entry)
                     *openrouter-routing-weekdays*
                     :test #'string=)))
        (t nil)))

(defun openrouter-routing--day-p (override weekday)
  "Return true when OVERRIDE is in force on WEEKDAY, or names no days."
  (let ((days (openrouter-routing--json-list (argo:json-get override "utc_days"))))
    (or (null days)
        (loop for entry in days
              thereis (eql (openrouter-routing--day-index entry) weekday)))))

(defun openrouter-routing--clock-p (override now-minutes)
  "Return true when OVERRIDE's UTC window contains NOW-MINUTES.

utc_start and utc_end count hundredths of an hour. An utc_end of zero runs to
the end of the day, and a missing bound names the edge of the day."
  (let* ((start (* 3/5 (or (openrouter-routing--number (argo:json-get override "utc_start")) 0)))
         (raw-end (or (openrouter-routing--number (argo:json-get override "utc_end")) 0))
         (end (if (zerop raw-end) 1440 (* 3/5 raw-end))))
    (and (<= start now-minutes) (< now-minutes end))))

(defun openrouter-routing--active-override (pricing now)
  "Return PRICING's override in force at universal time NOW, or NIL."
  (multiple-value-bind (second minute hour date month year weekday)
      (decode-universal-time now 0)
    (declare (ignore second date month year))
    (let ((now-minutes (+ (* hour 60) minute)))
      (loop for override in (openrouter-routing--json-list (argo:json-get pricing "overrides"))
            when (and (openrouter-routing--day-p override weekday)
                      (openrouter-routing--clock-p override now-minutes))
            return override))))

(defun openrouter-routing--blended-cost (endpoint now)
  "Return ENDPOINT's usage-weighted cost per million output tokens at NOW.

The published prompt, completion and input_cache_read prices already carry the
discount, so pricing.discount only explains the gap to the list price and must
not be applied a second time. An override in force replaces those prices; the
fields it leaves out keep the base price."
  (let* ((pricing (argo:json-get endpoint "pricing"))
         (override (and (hash-table-p pricing)
                        (openrouter-routing--active-override pricing now)))
         (num (lambda (key)
                (or (and override (openrouter-routing--number (argo:json-get override key)))
                    (openrouter-routing--number (and pricing (argo:json-get pricing key))))))
         (prompt (funcall num "prompt"))
         (cache (funcall num "input_cache_read"))
         (completion (funcall num "completion")))
    (when (and prompt cache completion)
      #I(1d6 * (completion + 50d0 * (0.9d0 * cache + (1d0 - 0.9d0) * prompt))))))

(defun openrouter-routing--cheaper (left right)
  "Order two ranked endpoints by cost, then by tag."
  (or (< (getf left :cost) (getf right :cost))
      (and (= (getf left :cost) (getf right :cost))
           (string< (getf left :tag) (getf right :tag)))))

(defun openrouter-routing--usable (endpoints)
  "Return the endpoints of ENDPOINTS that routing may select.

Health and the block list decide here; prices decide later, when a ranked
entry asks for all three."
  (let ((blocked-keys (openrouter-routing--blocked-keys)))
    (loop for endpoint across (or endpoints (make-array 0))
          when (and (openrouter-routing--healthy-p endpoint)
                    (not (openrouter-routing--blocked-p endpoint blocked-keys)))
          collect endpoint)))

(defun openrouter-routing--output-ceiling (usable)
  "Return the smallest output limit USABLE reports, or NIL when none reports one.

An endpoint that reports no limit takes any size, so it never pulls the
ceiling down."
  (let ((limits (loop for endpoint in usable
                      for limit = (openrouter-routing--number
                                   (argo:json-get endpoint "max_completion_tokens"))
                      when limit collect limit)))
    (when limits (apply #'min limits))))

(defun openrouter-routing--rank (usable now)
  "Return USABLE grouped by vendor, cheapest first in each group.

Vendors are ordered by their cheapest member so a fallback stays inside one
vendor and keeps its prompt cache. NOW fixes which time-of-day price applies."
  (let ((groups (make-hash-table :test #'equal)))
    (loop for endpoint in usable
          for tag = (argo:json-get endpoint "tag")
          for cost = (and (stringp tag) (openrouter-routing--blended-cost endpoint now))
          when cost
          do (push (list :tag tag :cost cost)
                   (gethash (openrouter-routing--vendor tag) groups)))
    (loop for group in (sort (loop for entries being the hash-values of groups
                                   collect (sort entries #'openrouter-routing--cheaper))
                             (lambda (left right)
                               (openrouter-routing--cheaper (first left) (first right))))
          append group)))

;;;; -- Request preparation --

(defun openrouter-routing--preset-order-p (request)
  "Return true when REQUEST already carries a non-empty provider order."
  (let* ((provider (argo:json-get request "provider"))
         (order (and (hash-table-p provider) (argo:json-get provider "order"))))
    (and (vectorp order) (plusp (length order)))))

(defun openrouter-routing--apply (request credentials)
  "Return REQUEST with an ordered provider object when routing applies."
  (let ((model (argo:json-get request "model")))
    (if (or (not (stringp model)) (openrouter-routing--preset-order-p request))
        request
        (let* ((api-key (or (and credentials
                                 (ignore-errors
                                   (cl-rfc8628:oauth-credentials-access-token credentials)))
                            (uiop:getenv "OPENROUTER_API_KEY")))
               (usable (openrouter-routing--usable
                        (openrouter-routing--endpoints model api-key)))
               (ranked (openrouter-routing--rank usable (get-universal-time))))
          (if (null ranked)
              request
              (let* ((copy (argo:json-object-copy request))
                     (prepared (argo:json-get copy "provider"))
                     (provider (if (hash-table-p prepared)
                                   (argo:json-object-copy prepared)
                                   (argo:json-object)))
                     (order (make-array (length ranked))))
                (loop for entry in ranked
                      for index from 0
                      do (setf (aref order index) (getf entry :tag)))
                (setf (gethash "order" provider) order)
                (setf (gethash "provider" copy) provider)
                (let ((ceiling (openrouter-routing--output-ceiling usable))
                      (requested (openrouter-routing--number
                                  (argo:json-get copy "max_tokens"))))
                  (when (and ceiling requested (> requested ceiling))
                    (setf (gethash "max_tokens" copy) (round ceiling))))
                copy))))))

;;;; -- Installation --

(defmethod provider-prepare-stream-request :around
    ((provider openrouter-chat-completions-provider) (request hash-table) credentials)
  "Pin OpenRouter's endpoint order before admission and transport."
  (let ((prepared (call-next-method)))
    (or (ignore-errors (openrouter-routing--apply prepared credentials))
        prepared)))
