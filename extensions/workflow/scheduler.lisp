(in-package #:autolith/workflow)

(defun workflow--deps-done-p (state task)
  (every (lambda (dep) (eq (workflow-state-status state dep) :done))
         (workflow-task-depends-on task)))

(defun workflow--current-phase (spec state)
  (loop for phase in (workflow-spec-phases spec)
        for id = (getf phase :id)
        when (some (lambda (task)
                     (and (string= id (workflow-task-phase task))
                          (not (eq (workflow-state-status state
                                                          (workflow-task-id task))
                                   :done))))
                   (workflow-spec-tasks spec))
        return phase))

(defun workflow--running-count (state)
  (count-if (lambda (task) (eq (workflow-task-state-status task) :running))
            (workflow-state-tasks state)))

(defun workflow--ready-tasks (spec state)
  (let* ((phase (workflow--current-phase spec state))
         (slots (max 0 (- (workflow-spec-max-parallel spec)
                          (workflow--running-count state)))))
    (when (and phase (plusp slots))
      (let ((candidates
              (remove-if-not
               (lambda (task)
                 (and (string= (getf phase :id) (workflow-task-phase task))
                      (eq (workflow-state-status state (workflow-task-id task)) :pending)
                      (workflow--deps-done-p state task)))
               (workflow-spec-tasks spec))))
        (subseq candidates 0 (min slots (length candidates)))))))

(defun workflow--blocked-tasks (spec state)
  (let ((phase (workflow--current-phase spec state)))
    (when phase
      (remove-if-not
       (lambda (task)
         (and (string= (getf phase :id) (workflow-task-phase task))
              (eq (workflow-state-status state (workflow-task-id task)) :pending)
              (not (workflow--deps-done-p state task))))
       (workflow-spec-tasks spec)))))

(defun workflow--complete-p (spec state)
  (every (lambda (task)
           (eq (workflow-state-status state (workflow-task-id task)) :done))
         (workflow-spec-tasks spec)))

(defun workflow--branch-names (spec state predicate)
  (loop for task in (workflow-spec-tasks spec)
        for entry = (workflow-state-task state (workflow-task-id task))
        when (and entry (funcall predicate task entry))
          collect (format nil "task/~A" (workflow-task-id task))))
