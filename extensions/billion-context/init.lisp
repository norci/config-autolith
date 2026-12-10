(in-package #:autolith)

;;;; billion-context integration.
;;;;
;;;; The "bili" MCP server (bunx --bun billion-context mcp) serves the
;;;; compression tools: compress, decompress, search_context and acp_status.
;;;; Those tools bind to the conversation the bili proxy carries, so Autolith's
;;;; provider requests are routed through the proxy's /bili/ prefix and stamped
;;;; with the conversation identity. The proxy folds the request and injects
;;;; its compression notices; the MCP server exposes the tools.
;;;;
;;;; Both hooks are protocol-level: they cover every provider family.

(defparameter *bili-origin*
  (let ((origin (uiop:getenv "BILI_PROXY_ORIGIN")))
    (string-right-trim
     '(#\/)
     (if (and origin (plusp (length origin)))
         origin
         "http://127.0.0.1:8787")))
  "The billion-context proxy whose /bili/ prefix carries provider requests.")

(defvar *bili-conversation* nil
  "The conversation identifier of the provider request in flight.")

(defvar *bili-context-window* nil
  "The context window of the provider request in flight, when known.")

(defun bili--route-url (url)
  "Return URL routed through the billion-context proxy unless it already is."
  (let ((prefix (concatenate 'string *bili-origin* "/bili/")))
    (if (uiop:string-prefix-p prefix url)
        url
        (concatenate 'string prefix url))))

(defun bili--plugin-headers ()
  "Return the cooperative-plugin headers for the request in flight, if any."
  (when *bili-conversation*
    (append (list (cons "x-bili-plugin" "autolith")
                  (cons "x-bili-plugin-conversation" *bili-conversation*))
            (when *bili-context-window*
              (list (cons "x-bili-plugin-context-window"
                          (princ-to-string *bili-context-window*)))))))

(defmethod provider-open-response-stream :around
    ((provider model-provider) request &key credentials conversation)
  "Bind the conversation identity the transport wrapper stamps on the request."
  (declare (ignore request credentials))
  (let ((*bili-conversation* (and conversation
                                  (conversation-identifier conversation)))
        (*bili-context-window* (config :context-window
                                       (provider-configuration provider))))
    (call-next-method)))

(defvar *bili-original-post-event-stream* nil
  "The PROVIDER-POST-EVENT-STREAM function the wrapper replaced.")

(defvar *bili-post-wrapper* nil
  "The closure this extension installed on PROVIDER-POST-EVENT-STREAM.")

;; A reload of an edited extension must replace the wrapper it installed last
;; time, not keep it. Restore the saved original first, then wrap the function
;; currently in place (a library reload may have replaced it).
(when (and *bili-post-wrapper*
           *bili-original-post-event-stream*
           (eq (symbol-function 'cl-llm-provider-api:provider-post-event-stream)
               *bili-post-wrapper*))
  (setf (symbol-function 'cl-llm-provider-api:provider-post-event-stream)
        *bili-original-post-event-stream*))

(let ((original (symbol-function 'cl-llm-provider-api:provider-post-event-stream)))
  (setf *bili-original-post-event-stream* original
        *bili-post-wrapper*
        (lambda (url body &rest arguments)
          ;; The proxy is loopback: a host-level HTTP proxy setting must not
          ;; intercept the hop that carries the request to it.
          (let ((dexador.util:*default-proxy* nil)
                (plugin-headers (bili--plugin-headers)))
            (when plugin-headers
              (setf arguments (copy-list arguments))
              (setf (getf arguments :headers)
                    (append (getf arguments :headers) plugin-headers)))
            (apply original (bili--route-url url) body arguments)))
        (symbol-function 'cl-llm-provider-api:provider-post-event-stream)
        *bili-post-wrapper*))

;;;; -- MCP wrappers --

(defclass bili-tool (tool)
  ((delegate :initarg :delegate :reader bili-tool-delegate))
  (:documentation "One bili MCP tool bound to the executing conversation."))

(defmethod tool-execution-policy ((tool bili-tool))
  (declare (ignore tool))
  ':exclusive)

(defmethod tool-execute ((tool bili-tool) (context tool-context) (arguments hash-table))
  (let ((arguments (alexandria:copy-hash-table arguments)))
    (when-let ((conversation (tool-context-conversation context)))
      (setf (gethash "conversation_id" arguments)
            (conversation-identifier conversation)))
    (tool-execute (bili-tool-delegate tool) context arguments)))

(defun bili--discovered-tools (registry)
  "Return the discovered bili MCP tools of REGISTRY.

Read the registry's MCP binding directly: MCP-TOOL-REGISTRY-DISCOVERED-TOOLS
may refresh deferred discovery, and this function runs inside the very
reconciliation that refresh would re-enter."
  (let ((binding (mcp-tool-registry-binding registry)))
    (remove-if-not
     (lambda (tool)
       (and (typep tool 'mcp-provider-tool)
            (string= "bili"
                     (mcp-server-runtime-name (mcp-provider-tool-runtime tool)))))
     (and binding (mcp-registry-binding-discovered-tools binding)))))

(defun bili-register-wrappers (registry)
  "Synchronize REGISTRY's bili wrappers with the discovered bili MCP tools."
  (let ((discovered (bili--discovered-tools registry)))
    (tool-registry-describe-namespace
     registry "bili" "billion-context tools bound to this conversation.")
    (let ((names (mapcar (lambda (tool)
                           (mcp-tool-name (mcp-provider-tool-raw-tool tool)))
                         discovered)))
      (tool-registry-delete-if
       registry
       (lambda (tool)
         (and (typep tool 'bili-tool)
              (not (member (tool-name tool) names :test #'string=))))))
    (dolist (tool discovered registry)
      (let ((raw (mcp-provider-tool-raw-tool tool)))
        (tool-registry-register
         registry
         (make-instance 'bili-tool
                        :namespace   "bili"
                        :name        (mcp-tool-name raw)
                        :description (or (mcp-tool-description raw)
                                         (mcp-tool-name raw))
                        :parameters  (mcp-tool-input-schema raw)
                        :delegate    tool))))))

(augment-mcp-tool-registry 'bili-register-wrappers)
