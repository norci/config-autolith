(in-package #:autolith/workflow)

;;;; JSON helpers

(defun workflow--json (text)
  (handler-case (argo:json-decode text)
    (error (condition)
      (workflow-fail "Invalid JSON: ~A" condition))))

(defun workflow--jget (object key &optional default)
  (if (hash-table-p object) (argo:json-get object key default) default))

(defun workflow--jlist (value)
  (cond ((vectorp value) (coerce value 'list))
        ((listp value) value)
        (t nil)))

;;;; Parsing

(defun workflow-parse-phase (object)
  (make-workflow-phase
   :id (or (workflow--jget object "id") "default")
   :title (or (workflow--jget object "title")
              (workflow--jget object "id")
              "Default")))

(defun workflow-parse-phases (values)
  (if values
      (mapcar #'workflow-parse-phase values)
      (list (make-workflow-phase :id "default" :title "Default"))))

(defun workflow-parse-task (object phases index)
  (unless (hash-table-p object)
    (workflow-fail "Task at index ~D is not an object." index))
  (let* ((id (workflow--jget object "id"))
         (phase (or (workflow--jget object "phase")
                    (workflow-phase-id (first phases))))
         (role (or (workflow--jget object "role") "dev"))
         (brief (workflow--jget object "brief"))
         (deps (workflow--jlist (workflow--jget object "dependsOn")))
         (isolation-value (workflow--jget object "isolation" :missing))
         (isolation (if (eq isolation-value :missing)
                        (string-equal role "dev")
                        (and isolation-value
                             (not (argo:json-false-p isolation-value))
                             t))))
    (unless (stringp id)
      (workflow-fail "Task at index ~D has no id." index))
    (unless (stringp phase)
      (workflow-fail "Task ~A has no phase." id))
    (unless (stringp role)
      (workflow-fail "Task ~A has no role string." id))
    (unless (stringp brief)
      (workflow-fail "Task ~A has no brief." id))
    (dolist (dep deps)
      (unless (stringp dep)
        (workflow-fail "Task ~A has a non-string dependency." id)))
    (make-workflow-task :id id :phase phase :role role :brief brief
                        :depends-on deps :isolation isolation)))

(defun workflow-spec-parse (text)
  (let* ((object (workflow--json text))
         (phases (workflow-parse-phases
                  (workflow--jlist (workflow--jget object "phases"))))
         (tasks (loop for value in (workflow--jlist (workflow--jget object "tasks"))
                      for index from 0
                      collect (workflow-parse-task value phases index)))
         (verify (workflow--jget object "verify"))
         (merge (workflow--jget object "merge"))
         (threshold (workflow-number
                     (workflow--jget verify "threshold" *workflow-default-threshold*))))
    (workflow-spec-validate
     (make-workflow-state
      :name (or (workflow--jget object "name") "workflow")
      :phases phases
      :tasks tasks
      :max-parallel (workflow--jget object "maxParallel" *workflow-default-max-parallel*)
      :retries (workflow--jget object "retries" *workflow-default-retries*)
      :reviewers (workflow--jget verify "reviewers" 2)
      :threshold threshold
      :merge-test (workflow--jget merge "test" nil)))))

(defun workflow-spec-extend (state text)
  (let* ((object (workflow--json text))
         (phase-values (workflow--jlist (workflow--jget object "phases")))
         (task-values (workflow--jlist (workflow--jget object "tasks"))))
    (dolist (key '("name" "maxParallel" "retries" "verify" "merge"))
      (unless (eq (workflow--jget object key :missing) :missing)
        (workflow-fail "extend accepts only phases and tasks; ~A is fixed at init." key)))
    (unless (or phase-values task-values)
      (workflow-fail "extend needs at least one new phase or task."))
    (let* ((new-phases (when phase-values (workflow-parse-phases phase-values)))
           (phases (append (workflow-state-phases state) new-phases))
           (offset (length (workflow-state-tasks state)))
           (new-tasks (loop for value in task-values
                            for index from offset
                            collect (workflow-parse-task value phases index))))
      (setf (workflow-state-phases state) phases
            (workflow-state-tasks state)
            (append (workflow-state-tasks state) new-tasks))
      (workflow-spec-validate state)
      (values state new-tasks new-phases))))

;;;; Queries

(defun workflow-spec-task (state id)
  (workflow-find-task state id))

(defun workflow--cycle-p (state)
  (let ((visiting (make-hash-table :test #'equal))
        (visited (make-hash-table :test #'equal))
        (cycle nil))
    (labels ((visit (id)
               (cond
                 ((gethash id visited))
                 ((gethash id visiting) (setf cycle t))
                 (t
                  (setf (gethash id visiting) t)
                  (let ((task (workflow-find-task state id)))
                    (when task
                      (dolist (dep (workflow-task-depends-on task))
                        (visit dep))))
                  (remhash id visiting)
                  (setf (gethash id visited) t)))))
      (dolist (task (workflow-state-tasks state))
        (visit (workflow-task-id task))))
    cycle))

;;;; Validation

(defun workflow-spec-validate (state)
  (let ((ids (make-hash-table :test #'equal))
        (phase-ids '()))
    (dolist (phase (workflow-state-phases state))
      (let ((id (workflow-phase-id phase)))
        (when (member id phase-ids :test #'string=)
          (workflow-fail "Duplicate phase id ~A." id))
        (push id phase-ids)))
    (dolist (task (workflow-state-tasks state))
      (when (gethash (workflow-task-id task) ids)
        (workflow-fail "Duplicate task id ~A." (workflow-task-id task)))
      (setf (gethash (workflow-task-id task) ids) task)
      (unless (member (workflow-task-phase task) phase-ids :test #'string=)
        (workflow-fail "Task ~A names unknown phase ~A."
                       (workflow-task-id task) (workflow-task-phase task))))
    (dolist (task (workflow-state-tasks state))
      (dolist (dep (workflow-task-depends-on task))
        (unless (gethash dep ids)
          (workflow-fail "Task ~A depends on unknown task ~A."
                         (workflow-task-id task) dep))
        (when (string= dep (workflow-task-id task))
          (workflow-fail "Task ~A depends on itself." (workflow-task-id task)))))
    (when (workflow--cycle-p state)
      (workflow-fail "Task graph contains a cycle."))
    (unless (and (integerp (workflow-state-max-parallel state))
                 (plusp (workflow-state-max-parallel state)))
      (workflow-fail "maxParallel must be a positive integer."))
    (unless (and (integerp (workflow-state-retries state))
                 (not (minusp (workflow-state-retries state))))
      (workflow-fail "retries must be a non-negative integer."))
    (let ((threshold (workflow-state-threshold state)))
      (unless (and (realp threshold) (<= 0 threshold 1))
        (workflow-fail "verify.threshold must be a number between 0 and 1.")))
    state))

(defun workflow-spec-validate-roles (state role-text)
  (dolist (task (workflow-state-tasks state))
    (funcall role-text (workflow-task-role task)))
  state)

;;;; Serialization

(defun workflow--json-object (&rest keys-and-values)
  (let ((object (make-hash-table :test #'equal)))
    (loop for (key value) on keys-and-values by #'cddr
          do (setf (gethash key object) value))
    object))

(defun workflow--spec-task-json (task)
  (workflow--json-object
   "id" (workflow-task-id task)
   "phase" (workflow-task-phase task)
   "role" (workflow-task-role task)
   "brief" (workflow-task-brief task)
   "dependsOn" (coerce (workflow-task-depends-on task) 'vector)
   "isolation" (if (workflow-task-isolation task) t :json-false)))

(defun workflow--spec-phase-json (phase)
  (workflow--json-object
   "id" (workflow-phase-id phase)
   "title" (workflow-phase-title phase)))

(defun workflow-spec-to-json (state)
  (let ((verify (workflow--json-object
                 "reviewers" (workflow-state-reviewers state)
                 "threshold" (workflow-state-threshold state)))
        (merge (workflow--json-object
                "test" (workflow-state-merge-test state))))
    (argo:json-encode
     (workflow--json-object
      "name" (workflow-state-name state)
      "maxParallel" (workflow-state-max-parallel state)
      "retries" (workflow-state-retries state)
      "phases" (coerce (mapcar #'workflow--spec-phase-json
                               (workflow-state-phases state))
                       'vector)
      "tasks" (coerce (mapcar #'workflow--spec-task-json
                              (workflow-state-tasks state))
                      'vector)
      "verify" verify
      "merge" merge))))
