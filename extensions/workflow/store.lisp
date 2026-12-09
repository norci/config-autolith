(in-package #:autolith/workflow)

;;;; Paths

(defun workflow-store-directory (repo slug)
  (merge-pathnames (format nil ".agent-workflow/~A/" slug) repo))

(defun workflow-store-state-path (repo slug)
  (merge-pathnames "state.sexp" (workflow-store-directory repo slug)))

(defun workflow-store-spec-path (repo slug)
  (merge-pathnames "spec.json" (workflow-store-directory repo slug)))

;;;; Persistence

(defun workflow-state-read (path)
  (unless (probe-file path)
    (workflow--fail "No workflow state at ~A; run action init first." path))
  (let ((state
          (with-open-file (stream path)
            (let ((*read-eval* nil))
              (read stream)))))
    (unless (and (workflow-state-p state)
                 (= (workflow-state-version state) *workflow-state-version*))
      (workflow--fail "Incompatible workflow state at ~A; run init again." path))
    state))

(defun workflow-state-write (state path)
  (ensure-directories-exist path)
  (with-open-file (stream path :direction :output :if-exists :supersede)
    (let ((*print-pretty* t)
          (*print-readably* t))
      (prin1 state stream))
    (terpri stream))
  path)

(defun workflow-state-save (state)
  (workflow-state-write
   state
   (workflow-store-state-path (workflow-state-repo state)
                              (workflow-state-slug state))))

;;;; Task access

(defun workflow-state-task (state id)
  (find id (workflow-state-tasks state)
        :key #'workflow-task-state-id
        :test #'string=))

(defun workflow-state-status (state id)
  (let ((task (workflow-state-task state id)))
    (and task (workflow-task-state-status task))))

(defun workflow-state-ensure-task (state id)
  (or (workflow-state-task state id)
      (let ((task (make-workflow-task-state :id id)))
        (push task (workflow-state-tasks state))
        task)))

(defun workflow-state-update (state id &key status attempts child commit branch note)
  (let ((task (workflow-state-ensure-task state id)))
    (when status
      (unless (member status '(:pending :running :done :failed) :test #'eq)
        (workflow--fail "Invalid task status ~S for ~A." status id))
      (setf (workflow-task-state-status task) status))
    (when attempts
      (unless (and (integerp attempts) (not (minusp attempts)))
        (workflow--fail "Invalid attempt count ~S for ~A." attempts id))
      (setf (workflow-task-state-attempts task) attempts))
    (when child (setf (workflow-task-state-child task) child))
    (when commit (setf (workflow-task-state-commit task) commit))
    (when branch (setf (workflow-task-state-branch task) branch))
    (when note (setf (workflow-task-state-note task) note))
    task))

(defun workflow-state-start-task (state id child)
  (let ((task (workflow-state-ensure-task state id)))
    (unless (eq (workflow-task-state-status task) :pending)
      (workflow--fail "Task ~A is ~A, not pending." id
                      (string-downcase (symbol-name (workflow-task-state-status task)))))
    (workflow-state-update state id
                           :status :running
                           :attempts (1+ (or (workflow-task-state-attempts task) 0))
                           :child child
                           :note nil)
    (workflow--journal state :spawn :task id :child child
                       :attempt (workflow-task-state-attempts task))
    task))

(defun workflow-state-fail-task (state id note retries &key (event :spawn-failed))
  (let* ((task (workflow-state-ensure-task state id))
         (attempts (or (workflow-task-state-attempts task) 0)))
    (workflow-state-update state id :note note)
    (if (<= attempts retries)
        (progn
          (workflow-state-update state id :status :pending)
          (workflow--journal state :retry :task id :attempt attempts :note note)
          :pending)
        (progn
          (workflow-state-update state id :status :failed)
          (if (eq event :complete)
              (workflow--journal state :complete :task id :status :failed)
              (workflow--journal state event :task id :attempt attempts :note note))
          :failed))))

(defun workflow-state-complete-task (state id commit note)
  (workflow-state-update state id :status :done :commit commit :note note)
  (workflow--journal state :complete :task id :status :done
                     :commit commit)
  (workflow-state-task state id))

(defun workflow-state-resume (state)
  (let ((count 0))
    (dolist (task (workflow-state-tasks state))
      (when (eq (workflow-task-state-status task) :running)
        (setf (workflow-task-state-status task) :pending)
        (incf count)))
    (workflow--journal state :resume :count count)
    count))

(defun workflow--journal (state event &rest fields)
  (let ((entry (make-workflow-journal-entry
                :at (get-universal-time)
                :event event
                :fields fields)))
    (push entry (workflow-state-journal state))
    (when (> (length (workflow-state-journal state)) *workflow-journal-limit*)
      (setf (workflow-state-journal state)
            (subseq (workflow-state-journal state) 0 *workflow-journal-limit*)))
    (workflow-state-journal state)))
