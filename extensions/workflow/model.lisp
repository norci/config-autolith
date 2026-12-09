(in-package #:autolith/workflow)

;;;; Conditions

(define-condition workflow-error (error)
  ((message :initarg :message :reader workflow-error-message)
   (cause :initarg :cause :initform nil :reader workflow-error-cause))
  (:report (lambda (condition stream)
             (write-string (workflow-error-message condition) stream))))

(defun workflow--fail (format &rest arguments)
  (error 'workflow-error :message (apply #'format nil format arguments)))

;;;; Defaults

(defparameter *workflow-default-max-parallel* 3
  "Concurrent children per workflow. Child agents are heavyweight; three keeps a wave useful without flooding the channel.")

(defparameter *workflow-default-retries* 1
  "Additional attempts after a failed task.")

(defparameter *workflow-default-threshold* 0.5d0
  "Judge-panel majority threshold when the spec and call omit one.")

(defparameter *workflow-journal-limit* 200
  "Retained journal entries per workflow.")

(defparameter *workflow-state-version* 2
  "On-disk state version. States written by the plist implementation are rejected.")

;;;; Utilities

(defun workflow--split-list (text)
  (remove ""
          (mapcar (lambda (item) (string-trim '(#\Space #\Tab) item))
                  (uiop:split-string (or text "") :separator ","))
          :test #'string=))

(defun workflow--slug-check (slug)
  (unless (and (stringp slug)
               (plusp (length slug))
               (every (lambda (character)
                        (or (alphanumericp character)
                            (member character '(#\- #\_))))
                      slug))
    (workflow--fail "Invalid slug ~S; use letters, digits, hyphens and underscores." slug)))

(defun workflow--number (value)
  (cond
    ((numberp value) (float value 1d0))
    ((and (stringp value) (plusp (length value)))
     (handler-case
         (let ((*read-eval* nil))
           (multiple-value-bind (number position) (read-from-string value)
             (when (= position (length value)) (float number 1d0))))
       (error () nil)))
    (t nil)))

;;;; Domain

(defstruct workflow-task
  id phase role brief depends-on isolation order)

(defstruct workflow-spec
  name phases tasks max-parallel retries verify merge)

(defstruct (workflow-task-state (:constructor make-workflow-task-state))
  id
  (status :pending)
  (attempts 0)
  child
  commit
  branch
  note)

(defstruct (workflow-state (:constructor make-workflow-state))
  (version *workflow-state-version*)
  slug
  repo
  base
  branch
  tasks
  journal)

(defstruct workflow-journal-entry
  at event fields)

(defstruct workflow-platform
  git rev-parse spawn role-text)

(defstruct workflow-command
  name prepare run render)

(defstruct workflow
  context repo slug state spec platform)
