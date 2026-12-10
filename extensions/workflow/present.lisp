(in-package #:autolith/workflow)

(defun workflow-present-task (task)
  (format nil "~A [~A/~A] ~A~@[ child=~A~]~@[ commit=~A~]~@[ note=~A~]"
          (workflow-task-id task)
          (workflow-task-phase task)
          (workflow-task-role task)
          (string-downcase (symbol-name (workflow-task-status task)))
          (workflow-task-child task)
          (workflow-task-commit task)
          (workflow-task-note task)))

(defun workflow--phase-count (state phase-id status)
  (count-if (lambda (task)
              (and (string= phase-id (workflow-task-phase task))
                   (eq status (workflow-task-status task))))
            (workflow-state-tasks state)))

(defun workflow--phase-counts (state phase-id)
  (loop for status in '(:done :running :pending :failed)
        collect (workflow--phase-count state phase-id status)))

(defun workflow-present-phase-line (state phase)
  (let ((id (workflow-phase-id phase)))
    (destructuring-bind (done running pending failed)
        (workflow--phase-counts state id)
      (format nil "~A: ~D done, ~D running, ~D pending, ~D failed"
              id done running pending failed))))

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
