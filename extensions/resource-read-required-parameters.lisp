(in-package #:autolith)

;;;; -- resource.read: every parameter required, unsupported ones scrubbed --
;;;;
;;;; resource.read declares one required argument, URI, and leaves the rest to
;;;; tool-side defaults. This extension rewrites the advertised schema in every
;;;; registry so a call states every property. Because the read guards reject the
;;;; presence, not the value, of parameters that do not apply to a URI scheme,
;;;; a resource-tool-read :around drops those keys before dispatch. Empty query
;;;; and non-positive counts are dropped so the read's defaults apply.

(defun resource-read--require-all-parameters (registry)
  "Require every declared resource.read property in REGISTRY."
  (let ((tool (tool-registry-find registry "resource" "read")))
    (when tool
      (let ((parameters (tool-parameters tool)))
        (setf (gethash "required" parameters)
              (coerce (sort (loop for name being the hash-keys of
                                      (gethash "properties" parameters)
                                  collect name)
                            #'string<)
                      'vector)))))
  registry)

(defun resource-read--without-keys (arguments keys)
  "Return a copy of ARGUMENTS without KEYS."
  (let ((copy (make-hash-table :test (hash-table-test arguments))))
    (maphash (lambda (key value)
               (setf (gethash key copy) value))
             arguments)
    (dolist (key keys copy)
      (remhash key copy))))

(defun resource-read--unset-count-p (value)
  (or (null value) (not (integerp value)) (<= value 0)))

(defun resource-read--base-arguments (arguments)
  "Return ARGUMENTS without unset values."
  (let ((copy (resource-read--without-keys arguments '())))
    (let ((query (gethash "query" copy)))
      (when (or (null query) (equal "" query))
        (remhash "query" copy)))
    (dolist (key '("start-line" "line-count" "start-sequence" "record-count"
                   "max-results" "byte-count"))
      (let ((value (gethash key copy)))
        (when (and (nth-value 1 (gethash key copy))
                   (resource-read--unset-count-p value))
          (remhash key copy))))
    (let ((offset (gethash "byte-offset" copy)))
      (when (and (nth-value 1 (gethash "byte-offset" copy))
                 (or (null offset) (not (integerp offset)) (< offset 0)))
        (remhash "byte-offset" copy)))
    copy))

(defgeneric resource-read--applicable-arguments (resource arguments)
  (:documentation
   "Return ARGUMENTS reduced to the keys RESOURCE's read accepts."))

(defmethod resource-read--applicable-arguments ((resource t) arguments)
  (resource-read--base-arguments arguments))

(defmethod resource-read--applicable-arguments ((resource shell-log-resource)
                                                arguments)
  (resource-read--without-keys
   (resource-read--base-arguments arguments)
   '("start-line" "line-count" "start-sequence" "record-count")))

(defmethod resource-read--applicable-arguments ((resource conversation-resource)
                                                arguments)
  (let ((copy (resource-read--without-keys
               (resource-read--base-arguments arguments)
               '("start-line" "line-count"))))
    (if (gethash "query" copy)
        (resource-read--without-keys copy '("start-sequence" "record-count"))
        (resource-read--without-keys copy '("max-results")))))

(defmethod resource-read--applicable-arguments ((resource channel-resource)
                                                arguments)
  (let ((copy (resource-read--without-keys
               (resource-read--base-arguments arguments)
               '("start-line" "line-count"))))
    (if (gethash "query" copy)
        (resource-read--without-keys copy '("start-sequence" "record-count"))
        (resource-read--without-keys copy '("max-results")))))

(defmethod resource-read--applicable-arguments ((resource papercut-resource)
                                                arguments)
  (resource-read--without-keys (resource-read--base-arguments arguments)
                               '("start-line" "line-count" "query" "max-results")))

(defmethod resource-read--applicable-arguments ((resource agenda-resource)
                                                arguments)
  (resource-read--without-keys (resource-read--base-arguments arguments)
                               '("start-line" "line-count")))

(defmethod resource-read--applicable-arguments ((resource emacs-current-resource)
                                                arguments)
  (resource-read--without-keys (resource-read--base-arguments arguments)
                               '("start-line" "line-count")))

(defmethod resource-tool-read :around
    ((resource cl-resources:resource) (tool resource-read-tool)
     (context tool-context) (arguments hash-table))
  "Keep the base capability check and drop arguments RESOURCE cannot read."
  (resource-tool--ensure-capability resource context ':read)
  (call-next-method resource tool context
                    (resource-read--applicable-arguments resource arguments)))

(augment-default-tool-registry 'resource-read--require-all-parameters)
