(in-package #:autolith/billion-context)

;;;; -- Routing --

(-> bili--routed-prefix (string) string)
(defun bili--routed-prefix (origin)
  "Return the path prefix ORIGIN prepends to a routed upstream URL."
  (format nil "~A/bili/" (string-right-trim "/" origin)))

(-> bili--routed-url-p (t) boolean)
(defun bili--routed-url-p (url)
  "Return true when URL addresses the compression proxy's /bili/ route."
  (and (stringp url)
        (uiop:string-prefix-p (bili--routed-prefix *origin*) url)))

(-> bili--loopback-endpoint-p (model-provider) boolean)
(defun bili--loopback-endpoint-p (provider)
  "Return true when PROVIDER's configured endpoint targets the compression proxy."
  (bili--routed-url-p (config :provider-endpoint (provider-configuration provider))))

(-> bili-route-provider-endpoint
    (&key (:configuration (option configuration)) (:origin string))
    (option string))
(defun bili-route-provider-endpoint (&key (configuration *configuration*)
                                           (origin *origin*))
  "Point CONFIGURATION's provider endpoint at ORIGIN and return the variable set.

Returns NIL when no configuration is available or the configured provider
family has no endpoint override."
  (unless configuration
    (return-from bili-route-provider-endpoint nil))
  (let* ((model      (config :model configuration))
         (provider   (config :model-provider configuration))
         (family     (provider-model-family model :provider provider))
           (variable   (cdr (assoc family *endpoints*)))
         (upstream   (configuration--provider-endpoint-for model provider))
         (prefix     (bili--routed-prefix origin)))
    (unless variable
      (return-from bili-route-provider-endpoint nil))
    (platform-setenv variable
                     (if (uiop:string-prefix-p prefix upstream)
                         upstream
                         (format nil "~A~A" prefix upstream)))
    variable))

(-> bili--strip-routing (&key (:origin string)) list)
(defun bili--strip-routing (&key (origin *origin*))
  "Restore every routed endpoint variable to its direct upstream and return them."
  (let ((prefix   (bili--routed-prefix origin))
        (restored nil))
    (dolist (entry *endpoints*)
      (let* ((variable (cdr entry))
             (value    (uiop:getenv variable)))
        (when (and value (uiop:string-prefix-p prefix value))
          (platform-setenv variable (subseq value (length prefix)))
          (push variable restored))))
    restored))

(-> bili--suspend-routing () list)
(defun bili--suspend-routing ()
  "Send traffic direct for the cooldown window and return the restored variables."
    (setf *suspended-until*
          (+ (get-universal-time) *retry*))
  (bili--strip-routing))

(-> bili--restore-routing-when-due () boolean)
(defun bili--restore-routing-when-due ()
  "Re-route once the cooldown elapsed and the proxy answers again.

The provider request path calls this, so a configuration or transport problem
must not escape: a failed restore leaves traffic direct for the next turn."
    (when (and *suspended-until*
               (<= *suspended-until* (get-universal-time)))
      (setf *suspended-until* nil)
    (ignore-errors
        (when (and *route-p*
                 (bili-proxy-reachable-p :timeout 1)
                 (boundp '*configuration*)
                 *configuration*)
          (setf *active-p* t)
        (bili-route-provider-endpoint)
        t))))

(-> bili--activate-proxy () boolean)
(defun bili--activate-proxy ()
  "Route provider traffic to a reachable proxy and record that it is active.

Activation also runs at load time, when a cold machine or a missing PATH entry
may leave nothing answering yet; asking again on the first real request keeps a
late proxy from being unused for the rest of the session."
  (when (bili-ensure-proxy)
      (setf *active-p* t)
      (when (and *route-p* (boundp '*configuration*))
      (bili-route-provider-endpoint))
    t))

;;;; -- Wire reading --

(-> bili--live-status (conversation) (option hash-table))
(defun bili--live-status (conversation)
  "Return CONVERSATION's proxy status, re-reading it once the cache expires.

The proxy answers with its latest session when it does not hold this one, so a
status naming another conversation, or one the proxy reached by falling back, is
no status for this conversation."
  (let* ((identifier (conversation-identifier conversation))
           (cached     (gethash identifier *status-cache*))
         (now        (get-universal-time)))
     (if (and cached (< (- now (cdr cached))
                          *cache-seconds*))
         (car cached)
         (let ((status (bili--compression-status conversation)))
           (let ((own (and status
                           (equal identifier (gethash "conversationId" status))
                           (not (gethash "fallback" status))
                           status)))
              (setf (gethash identifier *status-cache*)
                   (cons own now))
             own)))))

(defun bili--status-window (status)
  "Return integer tokens and a positive limit from STATUS, or NIL."
  (when status
    (let ((tokens (gethash "contextTokens" status))
          (limit  (gethash "contextLimit" status)))
      (when (and (integerp tokens) (integerp limit) (plusp limit))
        (values tokens limit)))))

(-> bili--wire-usage (conversation) (values (option integer) (option integer)))
(defun bili--wire-usage (conversation)
  "Return the proxy's measured wire token reading and window for CONVERSATION.

Both values are NIL when no proxy answers, the proxy holds no session for this
conversation, or its reading recomputes host occupancy instead of reporting
provider usage, so callers fall back to Autolith's own accounting."
    (when (or *active-p* (bili--activate-proxy))
    (let ((status (bili--live-status conversation)))
      (when (and status (equal "usage" (gethash "contextTokensSource" status)))
        (bili--status-window status)))))

(-> bili--headroom-tokens (conversation) (option integer))
(defun bili--headroom-tokens (conversation)
  "Return the proxy's wire token reading for CONVERSATION while it has headroom.

Read the live status directly. The source label separates provider usage from
host recomputation, but both bound the folded wire. Below the reserve the
proxy keeps the request inside the window, so one reading serves admission
and native-compaction suppression alike."
    (when (or *active-p* (bili--activate-proxy))
    (let ((status (bili--live-status conversation)))
      (multiple-value-bind (tokens limit) (bili--status-window status)
        (when (and tokens
                     (< tokens (* *reserve-share* limit)))
          tokens)))))

(defun bili-suppresses-compaction-p (conversation)
  "Return true while the proxy's folded wire has headroom for CONVERSATION."
  (and (bili--headroom-tokens conversation) t))

;;;; -- Context usage --

(-> bili--request-fingerprints (conversation t t) (option list))
(defun bili--request-fingerprints (conversation provider registry)
  "Return the request fingerprints describing the request CONVERSATION will send.

PROVIDER and REGISTRY describe the serving model and its tools. Values are the
per-item cache-prefix entries, their combined digest, the header components,
and the soft header. The estimator compares a stored sample against exactly
these, so the builder, the match test and the replay hook describe one request."
  (let* ((tools   (if registry (tool-registry-provider-schemas registry) #()))
         (items   (conversation-input-items-for-family
                   conversation (provider-family provider)))
         (entries (mapcar #'provider-cache-prefix--entry items)))
    (values entries
            (provider-cache-prefix--entry (coerce entries 'vector))
            (provider-context--header-components provider tools)
            (provider-context--soft-header provider tools))))

(-> bili--context-usage-sample (conversation t t integer) (option list))
(defun bili--context-usage-sample (conversation provider registry tokens)
  "Return format-two context evidence reporting TOKENS for one request.

The proxy measured the request that crossed the wire; these fingerprints
describe the same conversation and tools, so the estimate follows the proxy
reading until the next request replaces the sample."
  (multiple-value-bind (entries digest components header)
      (bili--request-fingerprints conversation provider registry)
    (when (and header components)
      (list :format               2
            :soft-header          header
            :policy               (getf components :policy)
            :prompt               (getf components :prompt)
            :tool-header          (getf components :tool-header)
            :history-count        (length entries)
            :history-digest       digest
            :wire-fields          nil
            :encoder-fields       nil
            :wire-count           0
            :wire-digest          digest
            :tokens               tokens
            :temporary-characters 0))))

(-> bili--adopt-context-usage-for (conversation t t) (option list))
(defun bili--adopt-context-usage-for (conversation provider registry)
  "Install the proxy's measured size when CONVERSATION's stored sample no longer applies.

A resumed conversation replays its durable records, and any published
configuration, compaction or ownership change discards the measured sample.
The estimator then sums stored history the folded wire never carried. The
proxy still describes the same request, so its reading replaces that sum
until the next request measures the conversation again."
  (when (and conversation provider)
    (multiple-value-bind (entries digest components header)
        (bili--request-fingerprints conversation provider registry)
      (declare (ignore digest))
      (unless (provider-context--sample-matches-p
               (conversation-context-usage-sample conversation)
               header entries
               :components components)
          (let ((tokens (bili--wire-usage conversation)))
            (when (and tokens (plusp tokens))
              (let ((sample (bili--context-usage-sample conversation provider registry tokens)))
                (when sample
                  (setf (conversation-context-usage-sample conversation) sample)))))))))

;;;; -- Compression prompt --

(-> bili--compression-prompt (conversation) (option string))
(defun bili--compression-prompt (conversation)
  "Return the compression prompt for CONVERSATION while its wire reading is due.

The proxy reports how much of the window the folded request occupies, so the
  prompt appears once that reading passes *trigger-share* of the
window, and then names every compressible range so the agent folds them at once."
  (multiple-value-bind (tokens limit) (bili--wire-usage conversation)
    (when (and tokens limit
                 (> tokens (* *trigger-share* limit)))
      (let* ((status   (bili--live-status conversation))
             (reported (and status (gethash "compressibleRanges" status)))
             (entries  (and reported (coerce reported 'list))))
        (when entries
          (with-output-to-string (stream)
            (format stream "Context compression is due: the request carries ~D of ~D window tokens.~%"
                    tokens limit)
            (dolist (range entries)
              (format stream "- ~A-~A (~D tokens)~%"
                      (gethash "startRef" range)
                      (gethash "endRef" range)
                      (gethash "tokens" range)))
            (format stream "~%Write one summary per listed range and call the compress tool once, with content = one string holding every block: each block starts with its 'm00150-m00220 optional topic' header line followed by that block's summary. You must not choose compression ranges yourself. Never substitute a range from the ACP tags, never merge, split, widen or narrow a listed range, and never write a block for a range the proxy did not list. Keep exact file paths, symbol names, error strings, numbers, decisions and their reasons. Ranges the proxy did not list are not compressible.")))))))
