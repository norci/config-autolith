(in-package #:autolith/workflow)

;;;; Shared formatting

(defun workflow-present-task (task state)
  (let ((entry (workflow-state-task state (workflow-task-id task))))
    (format nil "~A [~A/~A] ~A~@[ child=~A~]~@[ commit=~A~]~@[ note=~A~]"
            (workflow-task-id task)
            (workflow-task-phase task)
            (workflow-task-role task)
            (string-downcase
             (symbol-name (or (and entry (workflow-task-state-status entry)) :pending)))
            (and entry (workflow-task-state-child entry))
            (and entry (workflow-task-state-commit entry))
            (and entry (workflow-task-state-note entry)))))

(defun workflow--phase-count (spec state phase-id status)
  (count-if (lambda (task)
              (and (string= phase-id (workflow-task-phase task))
                   (eq status (workflow-state-status state (workflow-task-id task)))))
            (workflow-spec-tasks spec)))

(defun workflow-present-phase-line (spec state phase)
  (let ((id (getf phase :id)))
    (format nil "~A: ~D done, ~D running, ~D pending, ~D failed"
            id
            (workflow--phase-count spec state id :done)
            (workflow--phase-count spec state id :running)
            (workflow--phase-count spec state id :pending)
            (workflow--phase-count spec state id :failed))))

(defun workflow-present-journal-entry (entry)
  (format nil "~A ~A~{ ~A=~A~}"
          (workflow-journal-entry-at entry)
          (workflow-journal-entry-event entry)
          (loop for (key value) on (workflow-journal-entry-fields entry) by #'cddr
                append (list key value))))

(defun workflow-present-journal (state &key (limit 8))
  (mapcar #'workflow-present-journal-entry
          (subseq (workflow-state-journal state) 0
                  (min limit (length (workflow-state-journal state))))))

;;;; Action renderers

(defun workflow-render-init (workflow result)
  (declare (ignore workflow))
  (format nil "branch ~A~%base ~A~%tasks ~D~%phases ~{~A~^, ~}~%state ~A"
          (getf result :branch)
          (getf result :base)
          (getf result :task-count)
          (getf result :phases)
          (getf result :state-dir)))

(defun workflow-render-next (workflow result)
  (declare (ignore workflow))
  (cond
    ((getf result :legacy)
     "No workflow spec; use the legacy spawn action.")
    ((getf result :complete)
     "All tasks are done.")
    (t
     (format nil "ready:~%~{  ~A~%~}~@[blocked:~%~{  ~A~%~}~]running: ~D"
             (getf result :ready)
             (getf result :blocked)
             (getf result :running)))))

(defun workflow-render-spawn (workflow result)
  (declare (ignore workflow))
  (cond
    ((getf result :no-ready)
     (format nil "No ready tasks.~@[ blocked: ~{~A~^, ~}~]"
             (getf result :blocked)))
    ((getf result :legacy)
     (format nil "~A spawned~@[ (isolated)~]"
             (getf result :name) (getf result :isolated)))
    (t
     (format nil "spawned:~%~{  ~A~%~}" (getf result :spawned)))))

(defun workflow-render-complete (workflow result)
  (declare (ignore workflow))
  (format nil "~A -> ~A~%~%ready:~%~{  ~A~%~}"
          (getf result :id)
          (string-downcase (symbol-name (getf result :status)))
          (getf result :ready)))

(defun workflow-render-verify (workflow result)
  (declare (ignore workflow))
  (format nil "real ~A~%votes ~D/~D~%threshold ~A"
          (if (getf result :real) "true" "false")
          (getf result :real-count)
          (getf result :total)
          (getf result :threshold)))

(defun workflow-render-resume (workflow result)
  (declare (ignore workflow))
  (format nil "reset ~D running task~:P to pending" (getf result :count)))

(defun workflow-render-merge (workflow result)
  (declare (ignore workflow))
  (format nil "merged ~{~A~^, ~}~@[~%test:~%~A~]"
          (getf result :branches)
          (getf result :test-output)))

(defun workflow-render-status (workflow result)
  (declare (ignore workflow))
  (if (getf result :spec-p)
      (format nil "branch ~A~%base ~A~%~{  ~A~%~}ready: ~{~A~^, ~}~%running: ~D~%blocked: ~{~A~^, ~}~%journal:~%~{  ~A~%~}"
              (getf result :branch)
              (getf result :base)
              (getf result :phases)
              (getf result :ready)
              (getf result :running)
              (getf result :blocked)
              (getf result :journal))
      (format nil "branch ~A~%base ~A~%status:~%~A~%task branches:~%~A"
              (getf result :branch)
              (getf result :base)
              (getf result :git-status)
              (getf result :task-branches))))

(defun workflow-render-finish (workflow result)
  (declare (ignore workflow))
  (format nil "~A~%~{~A~%~}removed ~A"
          (getf result :log)
          (getf result :warnings)
          (getf result :state-dir)))
