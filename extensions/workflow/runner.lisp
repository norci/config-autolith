(in-package #:autolith/workflow)

;;;; Helpers

(defun workflow--lines (&rest lines)
  (format nil "~{~A~%~}" (remove nil lines)))
(defun workflow--task-id-line (label tasks)
  (format nil "~A: ~{~A~^, ~}" label (mapcar #'workflow-task-id tasks)))

(defun workflow--running-line (state)
  (format nil "running: ~D" (workflow-running-count state)))
(defun workflow--failure-line (state)
  (let ((tasks (workflow-failure-blocked-tasks state)))
    (when tasks
      (format nil "failed downstream: ~{~A~^, ~}"
              (mapcar #'workflow-task-id tasks)))))

(defun workflow--progress-lines (state)
  (remove nil
          (list (workflow--task-id-line "ready" (workflow-ready-tasks state))
                (workflow--running-line state)
                (workflow--task-id-line "blocked" (workflow-blocked-tasks state))
                (workflow--failure-line state))))

(defun workflow--save-workflow (state repo)
  (workflow-state-write state repo)
  (workflow-state-write-spec state repo))

(defun workflow--spec-text (value)
  (when value
    (let ((text (if (ignore-errors (probe-file value))
                    (uiop:read-file-string value)
                    value)))
      (let ((trimmed (string-trim '(#\Space #\Tab #\Newline #\Return) text)))
        (unless (plusp (length trimmed))
          (workflow-fail "Empty workflow spec."))
        trimmed))))

(defun workflow--child-name (slug id attempt)
  (string-downcase
   (map 'string (lambda (character)
                  (if (or (alphanumericp character)
                          (member character '(#\- #\_)))
                      character
                      #\-))
        (format nil "~A-~A~@[-r~D~]" slug id (and (> attempt 1) attempt)))))

(defun workflow--brief-text (repo slug task)
  (let* ((brief (workflow-task-brief task))
         (state-dir (workflow-store-directory repo slug))
         (candidates (list (merge-pathnames brief state-dir)
                           (merge-pathnames brief repo))))
    (dolist (candidate candidates)
      (when (probe-file candidate)
        (return-from workflow--brief-text (uiop:read-file-string candidate))))
    brief))

(defun workflow--result-keyword (text)
  (cond
    ((and (stringp text)
          (member text '("pass" "passed" "done" "ok" "success")
                  :test #'string-equal))
     :done)
    ((and (stringp text)
          (member text '("fail" "failed" "error") :test #'string-equal))
     :failed)
    (t (workflow-fail "Unknown result ~S; use pass or fail." text))))

(defun workflow--vote-value (value)
  (cond
    ((hash-table-p value)
     (let ((real (argo:json-get value "real" nil)))
       (and real (not (argo:json-false-p real)) t)))
    ((argo:json-false-p value) nil)
    ((eq value t) t)
    ((stringp value)
     (and (member value '("true" "yes" "1" "pass") :test #'string-equal) t))
    (t (workflow-fail "Unknown vote ~S; use true or false." value))))

(defun workflow--vote-list (text)
  (when (and text (plusp (length text)))
    (let ((trimmed (string-trim '(#\Space #\Tab #\Newline #\Return) text)))
      (if (and (plusp (length trimmed))
               (member (char trimmed 0) '(#\[ #\{)))
          (let ((value (workflow--json trimmed)))
            (cond
              ((and (vectorp value) (not (stringp value)))
               (map 'list #'workflow--vote-value value))
              ((hash-table-p value) (list (workflow--vote-value value)))
              ((eq value t) (list t))
              ((argo:json-false-p value) (list nil))
              (t (workflow-fail
                  "Votes must be a JSON array or comma-separated judge votes."))))
          (mapcar #'workflow--vote-value (workflow-split-list trimmed))))))

(defun workflow--branch-id (branch)
  (if (and (>= (length branch) 5)
           (string= branch "task/" :end1 5))
      (subseq branch 5)
      branch))

(defun workflow--merge-message (branch)
  (format nil "chore(merge): ~A" (workflow--branch-id branch)))
(defun workflow--selected-branches (state args predicate)
  (or (workflow-split-list (getf args :branches))
      (workflow-branch-names state predicate)))
(defun workflow--mergeable-p (task)
  (and (eq (workflow-task-status task) :done)
       (string-equal (workflow-task-role task) "dev")))

(defun workflow--committed-p (task)
  (workflow-task-commit task))

;;;; Init

(defun workflow-run-init (repo slug platform args)
  (let* ((text (or (workflow--spec-text (getf args :spec))
                   (workflow-fail "init needs a spec.")))
         (state (workflow-spec-parse text))
         (branch (format nil "workflow/~A" slug))
         (state-dir (workflow-store-directory repo slug)))
    (workflow-spec-validate-roles
     state (lambda (role) (platform-prompt platform role)))
    (platform-ensure-exclude platform repo)
    (multiple-value-bind (dirty error-output code)
        (platform-git platform repo "status" "--porcelain")
      (declare (ignore error-output code))
      (when (plusp (length dirty))
        (workflow-fail "Working tree is not clean:~%~A" dirty)))
    (multiple-value-bind (output error-output code)
        (platform-git platform repo "switch" "-c" branch)
      (declare (ignore output))
      (unless (zerop code)
        (workflow-fail "git switch -c ~A failed: ~A" branch error-output)))
    (workflow-ensure-directories repo slug)
    (setf (workflow-state-slug state) slug
          (workflow-state-branch state) branch
          (workflow-state-base state) (platform-rev-parse platform repo "HEAD"))
    (workflow-journal! state :init :branch branch :base (workflow-state-base state))
      (workflow--save-workflow state repo)
    (workflow--lines
     (format nil "workflow ~A initialized" slug)
     (format nil "branch: ~A" branch)
     (format nil "base: ~A" (workflow-state-base state))
     (format nil "phases: ~{~A~^, ~}"
             (mapcar #'workflow-phase-id (workflow-state-phases state)))
     (format nil "tasks: ~D" (length (workflow-state-tasks state)))
     (format nil "state: ~A" (namestring state-dir)))))

;;;; Extend

(defun workflow-run-extend (repo slug platform args)
  (let* ((state (workflow-state-read repo slug))
         (text (or (workflow--spec-text (getf args :spec))
                   (workflow-fail "extend needs a spec fragment."))))
    (multiple-value-bind (new-state new-tasks new-phases)
        (workflow-spec-extend state text)
      (workflow-spec-validate-roles
       new-state (lambda (role) (platform-prompt platform role)))
      (workflow-journal! new-state :extend
                         :phases (mapcar #'workflow-phase-id new-phases)
                         :tasks (mapcar #'workflow-task-id new-tasks))
        (workflow--save-workflow new-state repo)
      (workflow--lines
       (format nil "added phases: ~{~A~^, ~}"
               (mapcar #'workflow-phase-id new-phases))
       (format nil "added tasks: ~{~A~^, ~}"
               (mapcar #'workflow-task-id new-tasks))
       (format nil "total phases: ~D" (length (workflow-state-phases new-state)))
       (format nil "total tasks: ~D" (length (workflow-state-tasks new-state)))))))

;;;; Next

(defun workflow-run-next (repo slug platform args)
  (declare (ignore platform args))
  (let ((state (workflow-state-read repo slug)))
    (if (workflow-complete-p state)
        "All tasks are done."
          (apply #'workflow--lines (workflow--progress-lines state)))))

;;;; Spawn

(defun workflow--spawn-one (repo slug platform state task baseline)
  (let* ((id (workflow-task-id task))
         (attempt (1+ (workflow-task-attempts task)))
         (name (workflow--child-name slug id attempt))
         (text (format nil "~A~%~%~A"
                       (platform-prompt platform (workflow-task-role task))
                       (workflow--brief-text repo slug task)))
         (isolation (and (workflow-task-isolation task)
                         (workflow-isolation baseline))))
    (workflow-start-task state id name)
    (handler-case
        (progn
          (platform-spawn platform :name name :task text :isolation isolation)
          (format nil "~A -> ~A (attempt ~D)" id name attempt))
      (error (condition)
        (let ((note (princ-to-string condition)))
          (if (eq (workflow-fail-task state id note
                                      (workflow-state-retries state))
                  :pending)
              (format nil "~A -> retry pending: ~A" id note)
              (format nil "~A -> FAILED: ~A" id note)))))))

(defun workflow-run-spawn (repo slug platform args)
  (let* ((state (workflow-state-read repo slug))
         (explicit (workflow-split-list (getf args :tasks)))
         (slots (max 0 (- (workflow-state-max-parallel state)
                          (workflow-running-count state))))
         (phase (workflow-current-phase state))
         (requests (if explicit
                       (mapcar (lambda (id)
                                 (or (workflow-find-task state id)
                                     (workflow-fail "Unknown task ~A." id)))
                               explicit)
                       (workflow-ready-tasks state))))
    (when (null requests)
      (return-from workflow-run-spawn
        (workflow--lines
         (format nil "No ready tasks. ~D running, ~D blocked."
                 (workflow-running-count state)
                 (length (workflow-blocked-tasks state))))))
    (when (> (length requests) slots)
      (workflow-fail "Only ~D spawn slot~:P available, ~D requested."
                     slots (length requests)))
    (dolist (task requests)
      (unless (eq (workflow-task-status task) :pending)
        (workflow-fail "Task ~A is ~A, not pending."
                       (workflow-task-id task)
                       (string-downcase
                        (symbol-name (workflow-task-status task)))))
        (let ((failed (workflow-failed-dependency state task)))
          (when failed
            (workflow-fail "Task ~A is blocked by failed task ~A."
                           (workflow-task-id task)
                           (workflow-task-id failed))))
      (unless (and phase
                   (string= (workflow-phase-id phase) (workflow-task-phase task)))
        (workflow-fail "Task ~A is not in the current phase."
                       (workflow-task-id task)))
      (unless (workflow-dependencies-done-p state task)
        (workflow-fail "Task ~A has unfinished dependencies."
                       (workflow-task-id task))))
    (let ((baseline (platform-rev-parse platform repo "HEAD"))
          (results '()))
      (dolist (task requests)
        (push (workflow--spawn-one repo slug platform state task baseline)
              results))
      (workflow-state-write state repo)
      (workflow--lines (nreverse results)))))

;;;; Complete

(defun workflow-run-complete (repo slug platform args)
  (let* ((state (workflow-state-read repo slug))
         (id (getf args :task))
         (task (or (workflow-find-task state id)
                   (workflow-fail "Unknown task ~S." id)))
         (result (workflow--result-keyword (getf args :result)))
         (commit (getf args :commit))
         (note (getf args :note)))
    (when (and commit (plusp (length commit))
               (not (string-equal commit "none")))
      (setf (workflow-task-commit task) commit))
    (if (eq result :done)
        (progn
          (workflow-complete-task state id commit note)
          (setf (workflow-task-note task) note)
          (when (workflow-task-commit task)
            (let ((branch (workflow-task-branch id)))
              (multiple-value-bind (output error-output code)
                  (platform-git platform repo "branch" "-f" branch
                                (workflow-task-commit task))
                (declare (ignore output))
                (unless (zerop code)
                  (setf (workflow-task-note task)
                        (format nil "~@[~A; ~]branch not created: ~A"
                                (workflow-task-note task) error-output)))))))
        (workflow-fail-task state id note (workflow-state-retries state)
                            :event :complete))
    (workflow-state-write state repo)
    (format nil "task ~A: ~A~%ready: ~{~A~^, ~}"
            id
            (string-downcase (symbol-name (workflow-task-status task)))
            (mapcar #'workflow-task-id (workflow-ready-tasks state)))))

;;;; Verify

(defun workflow-run-verify (repo slug platform args)
  (declare (ignore platform))
  (let* ((state (workflow-state-read repo slug))
         (votes (workflow--vote-list (getf args :votes)))
         (threshold (or (workflow-number (getf args :threshold))
                        (workflow-state-threshold state)))
         (total (length votes))
         (real-count (count-if #'identity votes))
         (real (and (plusp total) (>= (/ real-count total) threshold))))
      (format nil "real ~A~%votes ~D/~D~%threshold ~A"
              (if real "true" "false") real-count total threshold)))

;;;; Resume

(defun workflow-run-resume (repo slug platform args)
  (declare (ignore platform args))
  (let* ((state (workflow-state-read repo slug))
         (count (workflow-resume-running state)))
    (workflow-state-write state repo)
    (format nil "resumed ~D running task~:P." count)))

;;;; Merge

(defun workflow-run-merge (repo slug platform args)
  (let* ((state (workflow-state-read repo slug))
         (branches
           (workflow--selected-branches
            state args #'workflow--mergeable-p))
         (test (or (getf args :test) (workflow-state-merge-test state))))
    (unless branches
      (workflow-fail "No task branches to merge."))
    (dolist (branch branches)
      (let* ((id (workflow--branch-id branch))
             (task (workflow-find-task state id)))
        (when (and task (workflow-task-commit task)
                   (not (string-equal (workflow-task-commit task) "none")))
          (platform-git platform repo "branch" "-f" branch
                        (workflow-task-commit task)))
        (multiple-value-bind (output error-output code)
            (platform-git platform repo "merge" "--no-edit"
                          "-m" (workflow--merge-message branch)
                          branch)
          (unless (zerop code)
            (workflow-fail "Merge ~A failed:~%~A~%~A"
                           branch output error-output)))))
    (let ((test-output (when (and test (plusp (length test)))
                         (platform-shell platform repo test))))
      (workflow-journal! state :merge :branches branches)
      (workflow-state-write state repo)
      (workflow--lines
       (format nil "merged: ~{~A~^, ~}" branches)
       (when (and test-output (plusp (length test-output)))
         (format nil "test:~%~A" test-output))))))

;;;; Status

(defun workflow-run-status (repo slug platform args)
  (declare (ignore platform args))
  (let ((state (workflow-state-read repo slug)))
    (format nil "~{~A~%~}"
            (append
             (list (format nil "branch: ~A" (workflow-state-branch state))
                   (format nil "base: ~A" (workflow-state-base state)))
             (mapcar (lambda (phase) (workflow-present-phase-line state phase))
                     (workflow-state-phases state))
               (workflow--progress-lines state)
                     (list "journal:")
             (mapcar (lambda (line) (format nil "  ~A" line))
                     (workflow-present-journal state))))))

;;;; Finish

(defun workflow-run-finish (repo slug platform args)
  (let* ((state (workflow-state-read repo slug))
         (branches
           (workflow--selected-branches
            state args #'workflow--committed-p))
         (log (nth-value
               0 (platform-git platform repo "log" "--oneline"
                               (format nil "~A..HEAD"
                                       (workflow-state-base state)))))
         (warnings '()))
    (dolist (branch branches)
      (multiple-value-bind (output error-output code)
          (platform-git platform repo "branch" "-d" branch)
        (declare (ignore output))
        (unless (zerop code)
          (push (format nil "branch ~A not deleted: ~A" branch error-output)
                warnings))))
    (let ((state-dir (workflow-store-directory repo slug)))
      (when (probe-file state-dir)
        (uiop:delete-directory-tree state-dir :validate t)))
    (workflow--lines
     (format nil "log:~%~A" log)
     (when warnings
       (format nil "warnings:~%~{~A~%~}" (nreverse warnings)))
     (format nil "state: ~A removed"
             (namestring (workflow-store-directory repo slug))))))
