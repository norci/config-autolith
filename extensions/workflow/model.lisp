(in-package #:autolith/workflow)

;;;; Conditions

(define-condition workflow-error (error)
  ((message :initarg :message :reader workflow-error-message))
  (:report (lambda (condition stream)
             (write-string (workflow-error-message condition) stream))))

(defun workflow-fail (format &rest arguments)
  (error 'workflow-error :message (apply #'format nil format arguments)))

;;;; Defaults

(defparameter *workflow-default-max-parallel* 3
  "Concurrent children per workflow.")
(defparameter *workflow-default-retries* 1
  "Additional attempts after a failed task.")
(defparameter *workflow-default-threshold* 0.5d0
  "Judge-panel majority threshold when the spec and call omit one.")
(defparameter *workflow-journal-limit* 200
  "Retained journal entries per workflow.")
(defparameter *workflow-state-version* 3
  "On-disk state version. Older states are rejected.")

;;;; Utilities

(defun workflow-split-list (text)
  (remove ""
          (mapcar (lambda (item) (string-trim '(#\Space #\Tab) item))
                  (uiop:split-string (or text "") :separator ","))
          :test #'string=))

(defun workflow-valid-name-p (name)
  (and (stringp name)
       (plusp (length name))
       (every (lambda (character)
                (or (alphanumericp character)
                    (member character '(#\- #\_))))
              name)))

(defun workflow-check-slug (slug)
  (unless (workflow-valid-name-p slug)
    (workflow-fail "Invalid slug ~S; use letters, digits, hyphens and underscores." slug))
  slug)

(defun workflow-number (value)
  (cond
    ((numberp value) (float value 1d0))
    ((and (stringp value) (plusp (length value)))
     (handler-case
         (let ((*read-eval* nil))
           (multiple-value-bind (number position) (read-from-string value)
             (when (and (= position (length value)) (realp number))
               (float number 1d0))))
       (error () nil)))
    (t nil)))

;;;; Domain

(defstruct workflow-phase
  id title)

(defstruct workflow-task
  id phase role brief depends-on isolation
  (status :pending)
  (attempts 0)
  child
  commit
  note)

(defstruct (workflow-state (:constructor make-workflow-state))
  (version *workflow-state-version*)
  slug
  base
  branch
  name
  phases
  tasks
  (max-parallel *workflow-default-max-parallel*)
  (retries *workflow-default-retries*)
  (reviewers 2)
  (threshold *workflow-default-threshold*)
  merge-test
  journal)

(defstruct workflow-journal-entry
  at event fields)

(defun workflow-find-task (state id)
  (find id (workflow-state-tasks state) :key #'workflow-task-id :test #'string=))

(defun workflow-state-status (state id)
  (let ((task (workflow-find-task state id)))
    (and task (workflow-task-status task))))

(defun workflow-task-branch (id)
  (format nil "task/~A" id))

(defun workflow-journal! (state event &rest fields)
  (push (make-workflow-journal-entry :at (get-universal-time)
                                     :event event
                                     :fields fields)
        (workflow-state-journal state))
  (setf (workflow-state-journal state)
        (if (> (length (workflow-state-journal state)) *workflow-journal-limit*)
            (subseq (workflow-state-journal state) 0 *workflow-journal-limit*)
            (workflow-state-journal state)))
  (workflow-state-journal state))
