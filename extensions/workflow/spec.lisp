(in-package #:autolith/workflow)

;;;; JSON helpers

(defun workflow--json (text)
  (handler-case (argo:json-decode text)
    (error (condition)
      (workflow--fail "Invalid JSON: ~A" condition))))

(defun workflow--jget (object key &optional default)
  (if (hash-table-p object) (argo:json-get object key default) default))

(defun workflow--jlist (value)
  (cond ((vectorp value) (coerce value 'list))
        ((listp value) value)
        (t nil)))

;;;; Parsing

(defun workflow--parse-task (object phases index)
  (unless (hash-table-p object)
    (workflow--fail "Task at index ~D is not an object." index))
  (let* ((id (workflow--jget object "id"))
         (phase (or (workflow--jget object "phase")
                    (getf (first phases) :id)))
         (role (or (workflow--jget object "role") "dev"))
         (brief (workflow--jget object "brief"))
         (deps (workflow--jlist (workflow--jget object "dependsOn")))
         (isolation-value (workflow--jget object "isolation" :missing))
         (isolation (if (eq isolation-value :missing)
                        (string-equal role "dev")
                        (and isolation-value t))))
    (unless (stringp id)
      (workflow--fail "Task at index ~D has no id." index))
    (unless (stringp phase)
      (workflow--fail "Task ~A has no phase." id))
    (unless (stringp role)
      (workflow--fail "Task ~A has no role string." id))
    (unless (stringp brief)
      (workflow--fail "Task ~A has no brief." id))
    (dolist (dep deps)
      (unless (stringp dep)
        (workflow--fail "Task ~A has a non-string dependency." id)))
    (make-workflow-task :id id :phase phase :role role :brief brief
                        :depends-on deps :isolation isolation :order index)))

(defun workflow-spec-parse (text)
  (let* ((object (workflow--json text))
         (phase-values (workflow--jlist (workflow--jget object "phases")))
         (phases (if phase-values
                     (mapcar (lambda (phase)
                               (list :id (or (workflow--jget phase "id") "default")
                                     :title (or (workflow--jget phase "title")
                                                (workflow--jget phase "id")
                                                "Default")))
                             phase-values)
                     (list (list :id "default" :title "Default"))))
         (task-values (workflow--jlist (workflow--jget object "tasks")))
         (tasks (loop for task-value in task-values
                      for index from 0
                      collect (workflow--parse-task task-value phases index)))
         (verify-object (workflow--jget object "verify"))
         (merge-object (workflow--jget object "merge"))
         (threshold (workflow--number
                     (workflow--jget verify-object "threshold"
                                     *workflow-default-threshold*))))
    (make-workflow-spec
     :name (or (workflow--jget object "name") "workflow")
     :phases phases
     :tasks tasks
     :max-parallel (workflow--jget object "maxParallel" *workflow-default-max-parallel*)
     :retries (workflow--jget object "retries" *workflow-default-retries*)
     :verify (list :reviewers (workflow--jget verify-object "reviewers" 2)
                   :threshold threshold)
     :merge (list :test (workflow--jget merge-object "test" nil)))))

;;;; Queries

(defun workflow-spec-task (spec id)
  (find id (workflow-spec-tasks spec) :key #'workflow-task-id :test #'string=))

(defun workflow--cycle-p (spec)
  (let ((visiting (make-hash-table :test #'equal))
        (visited (make-hash-table :test #'equal))
        (cycle nil))
    (labels ((visit (id)
               (cond
                 ((gethash id visited))
                 ((gethash id visiting) (setf cycle t))
                 (t
                  (setf (gethash id visiting) t)
                  (let ((task (workflow-spec-task spec id)))
                    (when task
                      (dolist (dep (workflow-task-depends-on task))
                        (visit dep))))
                  (remhash id visiting)
                  (setf (gethash id visited) t)))))
      (dolist (task (workflow-spec-tasks spec))
        (visit (workflow-task-id task))))
    cycle))

;;;; Validation

(defun workflow-spec-validate (spec)
  (let ((ids (make-hash-table :test #'equal))
        (phase-ids '()))
    (dolist (phase (workflow-spec-phases spec))
      (let ((id (getf phase :id)))
        (when (member id phase-ids :test #'string=)
          (workflow--fail "Duplicate phase id ~A." id))
        (push id phase-ids)))
    (dolist (task (workflow-spec-tasks spec))
      (when (gethash (workflow-task-id task) ids)
        (workflow--fail "Duplicate task id ~A." (workflow-task-id task)))
      (setf (gethash (workflow-task-id task) ids) task)
      (unless (member (workflow-task-phase task) phase-ids :test #'string=)
        (workflow--fail "Task ~A names unknown phase ~A."
                        (workflow-task-id task) (workflow-task-phase task))))
    (dolist (task (workflow-spec-tasks spec))
      (dolist (dep (workflow-task-depends-on task))
        (unless (gethash dep ids)
          (workflow--fail "Task ~A depends on unknown task ~A."
                          (workflow-task-id task) dep))
        (when (string= dep (workflow-task-id task))
          (workflow--fail "Task ~A depends on itself." (workflow-task-id task)))))
    (when (workflow--cycle-p spec)
      (workflow--fail "Task graph contains a cycle."))
    (unless (and (integerp (workflow-spec-max-parallel spec))
                 (plusp (workflow-spec-max-parallel spec)))
      (workflow--fail "maxParallel must be a positive integer."))
    (unless (and (integerp (workflow-spec-retries spec))
                 (not (minusp (workflow-spec-retries spec))))
      (workflow--fail "retries must be a non-negative integer."))
    (let ((threshold (getf (workflow-spec-verify spec) :threshold)))
      (unless (and (realp threshold) (<= 0 threshold 1))
        (workflow--fail "verify.threshold must be a number between 0 and 1.")))
    spec))

(defun workflow-spec-validate-roles (spec role-text)
  "Fail unless every task role in SPEC has a prompt. ROLE-TEXT is a function of one role name that returns its prompt text or signals WORKFLOW-ERROR."
  (dolist (task (workflow-spec-tasks spec))
    (funcall role-text (workflow-task-role task)))
  spec)
