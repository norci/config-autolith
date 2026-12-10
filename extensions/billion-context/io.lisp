(in-package #:autolith/billion-context)

;;;; -- Proxy IO --

(defun bili--http (path &key content connect-timeout read-timeout)
  "Send one HTTP request to PATH on the configured proxy.
CONTENT makes this a POST; otherwise GET. Return payload and status."
  (let ((url (format nil "~A~A" *origin* path)))
    (if content
        (dexador:post url
                      :headers '(("content-type" . "application/json"))
                      :content content
                      :force-string t
                      :connect-timeout connect-timeout
                      :read-timeout read-timeout
                      :proxy nil)
        (dexador:get url
                     :force-string t
                     :connect-timeout connect-timeout
                     :read-timeout read-timeout
                     :proxy nil))))

(-> bili--request (string &key (:content (option string))) json-object)
(defun bili--request (path &key content)
  "Send one request to the proxy at PATH and return the decoded JSON response.

CONTENT, when supplied, makes this a POST carrying that JSON text. A transport
or HTTP failure signals an error naming PATH so a tool call can report it."
  (handler-case
      (multiple-value-bind (payload status)
          (bili--http path :content content :connect-timeout 5
                           :read-timeout (if content
                                               *tool-timeout*
                                             30))
        (unless (<= 200 status 299)
          (error "The billion-context proxy answered HTTP ~D at ~A." status path))
        (json-decode payload))
    (error (condition)
      (error "The billion-context proxy request ~A failed: ~A" path condition))))

(-> bili-proxy-reachable-p (&key (:timeout number)) boolean)
(defun bili-proxy-reachable-p (&key (timeout 2))
  "Return true when a proxy answers its plugin manifest at the configured origin."
  (handler-case
      (multiple-value-bind (payload status)
          (bili--http "/__bili/plugin/manifest" :connect-timeout timeout
                                                  :read-timeout timeout)
        (declare (ignore payload))
        (= status 200))
    (error () nil)))

(-> bili--compression-status (conversation) (values (option hash-table) (option string)))
(defun bili--compression-status (conversation)
  "Return the proxy's status for CONVERSATION and an error string, or NIL.

The second value names why no status came back, so a caller can report the
failure instead of silently showing nothing."
  (handler-case
      (multiple-value-bind (payload status)
          (bili--http (format nil "/__bili/plugin/status?fallback=latest&conversationId=~A"
                              (conversation-identifier conversation))
                      :connect-timeout 1 :read-timeout 1)
        (if (<= 200 status 299)
            (values (json-decode payload) nil)
            (values nil (format nil "the proxy answered HTTP ~D for the status request." status))))
    (error (condition)
      (values nil (princ-to-string condition)))))

(-> bili--origin-port (string) (option integer))
(defun bili--origin-port (origin)
  "Return the port ORIGIN names, or NIL when it names none."
  (let* ((scheme-end (search "://" origin))
         (host-start (if scheme-end (+ scheme-end 3) 0))
         (colon      (position #\: origin :start host-start)))
    (when colon
      (parse-integer origin :start (1+ colon) :junk-allowed t))))

(-> bili--start-proxy () t)
(defun bili--start-proxy ()
  "Start a detached proxy listening on the port of *ORIGIN*.

LAUNCH-PROGRAM returns once the child is spawned; RUN-PROGRAM waits for the
child to exit, which for a server never happens."
  (let ((port (bili--origin-port *origin*)))
    (uiop:launch-program
     (append (list "bunx" "billion-context" "start")
             (when port (list "--port" (princ-to-string port))))
     :output nil :error-output nil)))

(-> bili-ensure-proxy (&key (:timeout number)) boolean)
  (defun bili-ensure-proxy (&key (timeout *start-timeout*))
  "Return true when a proxy answers at the configured origin.

  Starts one when none answers and *START-P* is true, then polls
until TIMEOUT seconds have elapsed. Each poll uses a short timeout, so one
slow answer cannot stretch the wait past that deadline."
  (or (bili-proxy-reachable-p :timeout 1)
        (and *start-p*
           (let ((deadline (+ (get-internal-real-time)
                              (* timeout internal-time-units-per-second))))
             (ignore-errors (bili--start-proxy))
             (loop
               (when (bili-proxy-reachable-p :timeout 0.25)
                 (return t))
               (when (>= (get-internal-real-time) deadline)
                 (return nil))
               (sleep 0.25))))))
