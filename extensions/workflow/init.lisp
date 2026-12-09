(in-package #:autolith)

(defpackage #:autolith/workflow
  (:use #:cl)
  (:import-from #:autolith
                #:tool
                #:tool-context
                #:tool-execute
                #:tool-argument
                #:tool-success
                #:tool-failure
                #:tool-registry-register
                #:tool-object-schema
                #:tool-string-property
                #:json-object
                #:augment-default-tool-registry
)
  (:export #:workflow-register-tools))

(in-package #:autolith/workflow)

(defparameter *workflow-directory*
  (uiop:pathname-directory-pathname *load-truename*)
  "Directory holding the workflow extension modules.")

(defparameter *workflow-root*
  (uiop:pathname-parent-directory-pathname
   (uiop:pathname-parent-directory-pathname *workflow-directory*))
  "Autolith configuration root, the parent of extensions/.")

(dolist (name '("model" "spec" "store" "scheduler" "platform"
                "present" "runner" "commands" "tool"))
  (load (merge-pathnames (format nil "~A.lisp" name) *workflow-directory*)))
