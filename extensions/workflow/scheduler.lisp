(in-package #:autolith/workflow)

;;;; Scheduling

(defun workflow-dependencies-done-p (state task)
  (every (lambda (dep) (eq (workflow-state-status state dep) :done))
         (workflow-task-depends-on task)))

(defun workflow-current-phase (state)
  (loop for phase in (workflow-state-phases state)
        when (some (lambda (task)
                     (and (string= (workflow-phase-id phase)
                                   (workflow-task-phase task))
                          (not (eq (workflow-task-status task) :done))))
                   (workflow-state-tasks state))
          return phase))

(defun workflow-running-count (state)
  (count-if (lambda (task) (eq (workflow-task-status task) :running))
            (workflow-state-tasks state)))

(defun workflow--phase-pending-tasks (state)
  (let ((phase (workflow-current-phase state)))
    (when phase
      (remove-if-not
       (lambda (task)
         (and (string= (workflow-phase-id phase)
                       (workflow-task-phase task))
              (eq (workflow-task-status task) :pending)))
       (workflow-state-tasks state)))))

(defun workflow-ready-tasks (state)
  (let ((slots (max 0 (- (workflow-state-max-parallel state)
                         (workflow-running-count state)))))
    (when (plusp slots)
      (let ((candidates
              (remove-if-not
               (lambda (task) (workflow-dependencies-done-p state task))
               (workflow--phase-pending-tasks state))))
        (if (<= (length candidates) slots)
            candidates
            (subseq candidates 0 slots))))))

(defun workflow-failed-dependency (state task)
  "Return the failed task blocking TASK through DEPENDS-ON, or NIL."
  (labels ((visit (id seen)
             (unless (member id seen :test #'string=)
               (let ((dependency (workflow-find-task state id)))
                 (when dependency
                   (if (eq (workflow-task-status dependency) :failed)
                       dependency
                       (loop for dep in (workflow-task-depends-on dependency)
                             for failed = (visit dep (cons id seen))
                             when failed return failed)))))))
    (loop for dep in (workflow-task-depends-on task)
          for failed = (visit dep (list (workflow-task-id task)))
          when failed return failed)))

(defun workflow-failure-blocked-tasks (state)
  "Pending tasks that cannot run because a transitive dependency failed."
  (remove-if-not (lambda (task)
                   (and (eq (workflow-task-status task) :pending)
                        (workflow-failed-dependency state task)))
                 (workflow-state-tasks state)))

(defun workflow-blocked-tasks (state)
  (remove-if (lambda (task)
               (or (workflow-dependencies-done-p state task)
                   (workflow-failed-dependency state task)))
             (workflow--phase-pending-tasks state)))

(defun workflow-complete-p (state)
  (every (lambda (task) (eq (workflow-task-status task) :done))
         (workflow-state-tasks state)))

(defun workflow-branch-names (state predicate)
  (loop for task in (workflow-state-tasks state)
        when (funcall predicate task)
          collect (workflow-task-branch (workflow-task-id task))))

;;;; Transitions

(defmacro workflow--with-task ((task state id) &body body)
  `(let ((,task (or (workflow-find-task ,state ,id)
                    (workflow-fail "Unknown task ~S." ,id))))
     ,@body))

(defun workflow-start-task (state id child)
  (workflow--with-task (task state id)
    (unless (eq (workflow-task-status task) :pending)
      (workflow-fail "Task ~A is ~A, not pending." id
                     (string-downcase (symbol-name (workflow-task-status task)))))
    (setf (workflow-task-status task) :running
          (workflow-task-attempts task) (1+ (workflow-task-attempts task))
          (workflow-task-child task) child
          (workflow-task-commit task) nil
          (workflow-task-note task) nil)
    (workflow-journal! state :spawn :task id :child child
                       :attempt (workflow-task-attempts task))
    task))

(defun workflow-complete-task (state id commit note)
  (workflow--with-task (task state id)
    (setf (workflow-task-status task) :done)
    (when commit
      (setf (workflow-task-commit task) commit))
    (when note
      (setf (workflow-task-note task) note))
    (workflow-journal! state :complete :task id :status :done
                       :commit (workflow-task-commit task))
    task))

(defun workflow-fail-task (state id note retries &key (event :spawn-failed))
  (workflow--with-task (task state id)
    (when note
      (setf (workflow-task-note task) note))
    (if (<= (workflow-task-attempts task) retries)
        (progn
          (setf (workflow-task-status task) :pending)
          (workflow-journal! state :retry :task id
                             :attempt (workflow-task-attempts task) :note note)
          :pending)
        (progn
          (setf (workflow-task-status task) :failed)
          (if (eq event :complete)
              (workflow-journal! state :complete :task id :status :failed)
              (workflow-journal! state event :task id
                                 :attempt (workflow-task-attempts task) :note note))
          :failed))))

(defun workflow-resume-running (state)
  (let ((count 0))
    (dolist (task (workflow-state-tasks state))
      (when (eq (workflow-task-status task) :running)
        (setf (workflow-task-status task) :pending)
        (incf count)))
    (workflow-journal! state :resume :count count)
    count))
