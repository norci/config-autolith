(in-package #:autolith)

;;;; -- resource.read: every parameter required --
;;; resource.read declares one required argument, URI, and leaves the rest to
;;; tool-side defaults. This extension rewrites the advertised schema in every
;;; registry so the model has to state each property explicitly.

(defun resource-read--require-all-parameters (registry)
  "Make every declared resource.read property required in REGISTRY."
  (let ((tool (tool-registry-find registry "resource" "read")))
    (when tool
      (let* ((parameters (tool-parameters tool))
             (properties (json-get parameters "properties")))
        (when (hash-table-p properties)
          (setf (gethash "required" parameters)
                (coerce (sort (loop for name being the hash-keys of properties
                                    collect name)
                              #'string<)
                        'vector))))))
  registry)

(augment-default-tool-registry 'resource-read--require-all-parameters)
