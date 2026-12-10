(in-package #:autolith/billion-context)

;;;; -- Proxy tools --

(defclass bili-tool (tool)
  ((proxy-name
    :initarg       :proxy-name
    :reader        bili-tool-proxy-name
    :type          non-empty-string
    :documentation "The tool name the billion-context proxy executes."))
  (:documentation "One ACP tool served by the billion-context proxy."))

(defmethod tool-execution-policy ((tool bili-tool))
  "Serialize proxy calls: each one mutates or reads one conversation's state."
  (declare (ignore tool))
  ':exclusive)

(defmethod tool-execute ((tool bili-tool) (context tool-context) (arguments hash-table))
  "Forward one ACP tool call to the billion-context proxy."
  (let ((name (bili-tool-proxy-name tool)))
    (handler-case
        (let* ((conversation (tool-context-conversation context))
               (response     (bili--request
                              "/__bili/plugin/tool"
                              :content
                              (json-encode
                               (json-object
                                "conversationId" (conversation-identifier conversation)
                                "tool"           name
                                "args"           arguments)))))
          (if (json-get response "ok")
              (tool-success (or (json-get response "result") ""))
              (tool-failure
               (format nil "billion-context ~A refused the call: ~A"
                       name (or (json-get response "error") "no reason given")))))
      (error (condition)
        (tool-failure (princ-to-string condition))))))

(-> bili--tool-specifications () list)
(defun bili--tool-specifications ()
  "Return (NAME PROXY-NAME DESCRIPTION PARAMETERS) for every proxy ACP tool."
  (flet ((open-schema (properties required)
           (cl-llm-provider-api:provider-open-object-schema
            properties :required required))
         (string-property (description)
           (json-object "type" "string" "description" description))
         (number-property (description)
           (json-object "type" "number" "description" description))
         (boolean-property (description)
           (json-object "type" "boolean" "description" description)))
    (list
     (list "compress" "compress"
           "Replace only the exact conversation ranges named by a compression notice or listed by bili.status with self-contained summaries you write, identified by their refs. You must not decide compression ranges yourself. Do not invent, substitute, merge, split, widen or narrow a range, and do not copy a range from the ACP tags unless the notice or bili.status listed it. Ranges the proxy did not list are not compressible. content = ONE plain string holding ALL ranges; each block starts with its 'mNNNNN-mNNNNN optional topic' header line followed by that block's summary. Write one block for every listed range and no block for any other range. Batch all listed ranges into ONE call. When a compression notice appears, include this compress call in the same multi-tool-call batch as the other tool calls you are issuing now, so it costs no separate tool-call round; never defer it to a later round. Use when content is genuinely consumed."
           (open-schema
            (json-object
             "content"
             (string-property
              "ONE plain string holding ALL ranges to compress. Each block starts with its 'mNNNNN-mNNNNN optional topic' header line followed by that block's summary markdown. The header range must be copied verbatim from the compression notice or bili.status; a range you chose yourself is forbidden. A JSON-encoded array as that string is also accepted."))
            nil))
     (list "decompress" "decompress"
           "Restores previously compressed content. Use when you need exact details lost in compression. By default restores one tier up. Use full:true for all the way to original messages. Use toFile to write to file instead of inflating context."
           (open-schema
            (json-object
             "blockId" (string-property "Block ID to decompress (e.g. b5).")
             "toFile"  (string-property "Optional: write content to file instead of context.")
             "full"    (boolean-property "Restore all the way to original messages."))
            '("blockId")))
     (list "search-context" "search_context"
           "Search through compressed block summaries by keyword. Use BEFORE decompressing to find the right block."
           (open-schema
            (json-object
             "query" (string-property "Search query.")
             "limit" (number-property "Max results (default 5)."))
            '("query")))
     (list "status" "acp_status"
           "Show context usage and compressible ranges. No args = overview; pass scope/view/tool/sort/limit/archiveDetail for targeted listings. The compressible-ranges listing gives the exact ranges to pass to compress; call it when a compression notice appears without naming ranges. Never choose ranges from the ACP tags or by your own judgment."
           (open-schema
            (json-object
             "scope"         (string-property "uncompressed: history outside active blocks; compressed: block ledger; omit = default overview.")
             "view"          (string-property "messages for a per-message listing; ranges is the default.")
             "tool"          (string-property "With view messages: only list results of this tool name.")
             "sort"          (string-property "With view messages: order by size, time, tool, or age.")
             "limit"         (number-property "Max entries to list.")
             "archiveDetail" (boolean-property "List pre-compaction archived blocks per-id instead of grouped by reason."))
            nil)))))

(-> bili-register-tools (tool-registry) tool-registry)
(defun bili-register-tools (registry)
  "Register the proxy's ACP tools in REGISTRY and return it.

Registration is skipped while no proxy answered, so an unconfigured or
proxy-less start offers no tools that could only fail."
    (when *active-p*
    (tool-registry-describe-namespace
     registry "bili"
     "billion-context context compression through the local proxy.")
    (dolist (specification (bili--tool-specifications))
      (destructuring-bind (name proxy-name description parameters) specification
        (tool-registry-register
         registry
         (make-instance 'bili-tool
                        :namespace   "bili"
                        :name        name
                        :description description
                        :parameters  parameters
                        :proxy-name  proxy-name)))))
  registry)

(-> bili-status (&optional conversation) list)
(defun bili-status (&optional conversation)
  "Return the proxy reachability, activation state, and live plugin status.

CONVERSATION defaults to the active application's conversation; the proxy
requires its identifier to answer a status request."
  (let* ((reachable    (bili-proxy-reachable-p))
         (conversation (or conversation
                           (and (boundp '*active-application*)
                                *active-application*
                                (application-conversation *active-application*)))))
      (list :origin          *origin*
          :reachable       reachable
            :active-p        *active-p*
            :suspended-until *suspended-until*
          :status          (when (and reachable conversation)
                             (multiple-value-bind (status error)
                                 (bili--compression-status conversation)
                               (or status error))))))

;;;; -- Plugin headers --

(defun bili-plugin-headers (provider)
  "Return the cooperative-plugin headers naming the request's conversation.

The model header is deliberately omitted: the proxy compares it against the
wire model and ignores the reported window on any mismatch, so leaving it out
keeps the window header trusted."
  (let ((configuration (provider-configuration provider)))
      (list (cons "x-bili-plugin" *plugin*)
          (cons "x-bili-plugin-conversation"
                  (conversation-identifier *conversation*))
          (cons "x-bili-plugin-context-window"
                (princ-to-string (config :context-window configuration))))))

(defmethod openai-compatible-provider-headers :around ((provider openai-compatible-provider))
  "Announce this conversation to the proxy that carries the request."
  (let ((headers (call-next-method)))
      (if (and *active-p* *conversation*)
        (append headers (bili-plugin-headers provider))
        headers)))

;;;; -- Provider stream --

(defun bili--install-wrapper (symbol variable builder)
  "Install the wrapper built by BUILDER on SYMBOL once, recording it in VARIABLE."
    (unless (eq (symbol-function symbol) (symbol-value variable))
      (setf (symbol-value variable) (funcall builder (symbol-function symbol))
            (symbol-function symbol) (symbol-value variable))))

(bili--install-wrapper 'cl-llm-provider-api:provider-post-event-stream
                         '*post-wrapper*
                       (lambda (original)
                         (lambda (url body &rest arguments)
                           (if (bili--routed-url-p url)
                               (let ((dexador.util:*default-proxy* nil))
                                 (apply original url body arguments))
                               (apply original url body arguments)))))

(defmethod provider-open-response-stream :around
    ((provider openai-compatible-provider) request &key credentials conversation)
  (ignore-errors (bili--restore-routing-when-due))
    (let ((*conversation* conversation))
    (cond
      ((or (not (bili--loopback-endpoint-p provider))
             *fallback-p*)
       (call-next-method))
      (t
       (handler-case
           (call-next-method)
         ((or stream-error usocket:socket-error sb-sys:deadline-timeout) (condition)
          (declare (ignore condition))
          (bili--suspend-routing)
            (let ((*fallback-p* t))
            (provider-open-response-stream provider request
                                           :credentials  credentials
                                           :conversation conversation))))))))

;;;; -- Context contribution --

(-> bili--compression-contribution (conversation) (option t))
(defun bili--compression-contribution (conversation)
  "Return the compression contribution for CONVERSATION, or NIL when nothing is due."
  (let ((prompt (bili--compression-prompt conversation)))
    (when prompt
      (make-context-contribution
       :identifier        "billion-context-compression"
       :instruction       prompt
       :priority          40
       :lifetime          ':while-relevant
       :class             ':advice
       :deduplication-key "billion-context-compression"))))

(-> bili-context-contributor (request-context) t)
(defun bili-context-contributor (context)
  "Inject the compression prompt while a range is above the threshold."
  (unless (request-context-compaction-p context)
    (let ((conversation (request-context-conversation context)))
      (when conversation
        (bili--compression-contribution conversation)))))

(register-context-contributor "billion-context-compression"
                              #'bili-context-contributor)

;;;; -- Compaction interception --

(defmethod conversation--project-record :after
    ((kind (eql :configuration)) conversation properties)
  "Reinstall the proxy reading when a replayed configuration record discards it.

Replay discards measured usage for a configuration change, which leaves the
estimator summing stored history the folded wire never carried. The proxy
still describes the same request, so install its reading again. The replay
runs before the application installs this conversation, so the provider bound
there decides whether the reading still applies; a different model or endpoint
leaves the estimate alone."
  (declare (ignore properties))
  (let ((application *active-application*))
    (when application
      (bili--adopt-context-usage-for
       conversation
       (and (slot-boundp application 'provider) (application-provider application))
       (and (slot-boundp application 'tool-registry)
            (application-tool-registry application))))))

(defmethod agent-should-compact-p :around ((agent agent) &key &allow-other-keys)
  "Defer native compaction while the proxy's folded wire has headroom."
  (let ((conversation (agent-conversation agent)))
    (bili--adopt-context-usage-for conversation (agent-provider agent) (agent-tool-registry agent))
    (if (bili-suppresses-compaction-p conversation)
        nil
        (call-next-method))))

(defmethod provider-request-input-token-estimate :around
    ((provider model-provider) (request hash-table))
  "Report the proxy's wire reading while it bounds the folded request."
  (let* ((conversation (and *provider-context-request*
                            (getf *provider-context-request* :conversation)))
         (tokens (and conversation (bili--headroom-tokens conversation))))
    (if tokens
        (values tokens nil)
        (call-next-method))))

(bili--install-wrapper 'agent-compact-conversation
                         '*compact-wrapper*
                       (lambda (original)
                         (lambda (agent observer &rest arguments)
                           (if (bili-suppresses-compaction-p (agent-conversation agent))
                               (values 0 nil)
                               (apply original agent observer arguments)))))

;;;; -- Load hooks --

(augment-default-tool-registry 'bili-register-tools)

(bili--activate-proxy)
