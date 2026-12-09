(in-package #:autolith/workflow)

;;;; Helpers

(defun workflow--child-name (slug id attempt)
  (let ((raw (format nil "~A-~A~@[-r~D~]" slug id (and (> attempt 1) attempt))))
    (string-downcase
     (map 'string (lambda (character)
                    (if (or (alphanumericp character)
                            (member character '(#\- #\_)))
                        character
                        #\-))
          raw))))

(defun workflow--brief-text (workflow task)
  (let* ((brief (workflow-task-brief task))
         (repo (workflow-repo workflow))
         (slug (workflow-slug workflow))
         (state-dir (workflow-store-directory repo slug))
         (candidates (list (merge-pathnames brief state-dir)
                           (merge-pathnames brief repo))))
    (dolist (candidate candidates)
      (when (probe-file candidate)
        (return-from workflow--brief-text (uiop:read-file-string candidate))))
    brief))

(defun workflow--result-keyword (text)
  (cond
    ((member text '("pass" "passed" "done" "ok" "success") :test #'string-equal) :done)
    ((member text '("fail" "failed" "error") :test #'string-equal) :failed)
    (t (workflow--fail "Unknown result ~S; use pass or fail." text))))

(defun workflow--vote-value (value)
  (cond ((hash-table-p value)
         (not (null (argo:json-get value "real"))))
        ((argo:json-false-p value) nil)
        ((eq value t) t)
        ((stringp value)
         (and (member value '("true" "yes" "1" "pass") :test #'string-equal) t))
        (t (workflow--fail "Unknown vote ~S; use true or false." value))))

(defun workflow--vote-list (text)
  (when (and text (plusp (length text)))
    (let ((decoded (handler-case (list (argo:json-decode text))
                     (error () nil))))
      (if decoded
          (let ((value (first decoded)))
            (cond ((and (vectorp value) (not (stringp value)))
                   (map 'list #'workflow--vote-value value))
                  ((or (hash-table-p value) (eq value t)
                       (argo:json-false-p value))
                   (list (workflow--vote-value value)))
                  (t (workflow--fail
                      "Votes must be a JSON array or comma-separated judge votes."))))
          (mapcar #'workflow--vote-value (workflow--split-list text))))))

(defun workflow--selected-branches (spec state args predicate)
  "Return the branches named by ARGS, or the branches of tasks matching PREDICATE."
  (or (workflow--split-list (getf args :branches))
      (workflow--branch-names spec state predicate)))

;;;; Init

(defun workflow-run-init (workflow args)
  (let* ((repo (workflow-repo workflow))
         (slug (workflow-slug workflow))
         (platform (workflow-platform workflow))
         (branch (format nil "workflow/~A" slug))
         (state-dir (workflow-store-directory repo slug))
         (raw-spec (getf args :spec))
         (spec-text (when raw-spec
                        (if (ignore-errors (probe-file raw-spec))
                          (uiop:read-file-string raw-spec)
                          raw-spec)))
         (parsed (when spec-text
                   (workflow-spec-validate
                    (workflow-spec-parse spec-text))))
         (roles (workflow-platform-role-text platform)))
    (when parsed
      (workflow-spec-validate-roles parsed roles))
    (workflow--ensure-exclude repo)
    (multiple-value-bind (dirty error-output code)
        (funcall (workflow-platform-git platform) repo "status" "--porcelain")
      (declare (ignore error-output code))
      (when (plusp (length dirty))
        (workflow--fail "Working tree is not clean:~%~A" dirty)))
    (multiple-value-bind (output error-output code)
        (funcall (workflow-platform-git platform) repo "switch" "-c" branch)
      (unless (zerop code)
        (workflow--fail "git switch -c ~A failed: ~A~%~A" branch output error-output)))
    (ensure-directories-exist (merge-pathnames "tasks/" state-dir))
    (ensure-directories-exist (merge-pathnames "reviews/" state-dir))
    (when spec-text
      (with-open-file (stream (merge-pathnames "spec.json" state-dir)
                              :direction :output :if-exists :supersede)
        (write-string spec-text stream)))
    (let* ((base (funcall (workflow-platform-rev-parse platform) repo "HEAD"))
           (tasks (when parsed
                    (mapcar (lambda (task)
                              (make-workflow-task-state
                               :id (workflow-task-id task)
                               :status :pending
                               :attempts 0))
                            (workflow-spec-tasks parsed))))
           (state (make-workflow-state
                   :slug slug
                   :repo repo
                   :base base
                   :branch branch
                   :tasks tasks
                   :journal nil)))
      (workflow-state-save state)
      (list :branch branch
            :base base
            :task-count (length tasks)
            :phases (mapcar (lambda (phase) (getf phase :id))
                            (if parsed (workflow-spec-phases parsed) nil))
            :state-dir (namestring state-dir)))))

;;;; Next

(defun workflow-run-next (workflow args)
  (declare (ignore args))
  (let ((spec (workflow-spec workflow))
        (state (workflow-state workflow)))
    (cond
      ((null spec) (list :legacy t))
      ((workflow--complete-p spec state) (list :complete t))
      (t (list :ready (mapcar (lambda (task) (workflow-present-task task state))
                              (workflow--ready-tasks spec state))
               :blocked (mapcar (lambda (task) (workflow-present-task task state))
                                (workflow--blocked-tasks spec state))
               :running (workflow--running-count state))))))

;;;; Spawn

(defun workflow--spawn-legacy (workflow name role task)
  (let* ((repo (workflow-repo workflow))
         (platform (workflow-platform workflow))
         (baseline (funcall (workflow-platform-rev-parse platform) repo "HEAD"))
         (isolation (when (and role (string-equal role "dev"))
                      (workflow--isolation baseline)))
         (text (if role
                   (format nil "~A~%~%~A"
                           (funcall (workflow-platform-role-text platform) role)
                           task)
                   task)))
    (funcall (workflow-platform-spawn platform)
             (workflow-context workflow)
             :name name :task text :isolation isolation)
    (list :legacy t :name name :isolated (and isolation t))))

(defun workflow--spawn-one (workflow task baseline)
  (let* ((slug (workflow-slug workflow))
         (state (workflow-state workflow))
         (platform (workflow-platform workflow))
         (id (workflow-task-id task))
         (attempt (1+ (or (workflow-task-state-attempts
                           (workflow-state-ensure-task state id))
                          0)))
         (name (workflow--child-name slug id attempt))
         (brief (workflow--brief-text workflow task))
         (isolation (when (workflow-task-isolation task)
                      (workflow--isolation baseline)))
         (text (format nil "~A~%~%~A"
                       (funcall (workflow-platform-role-text platform)
                                (workflow-task-role task))
                       brief)))
    (workflow-state-start-task state id name)
    (handler-case
        (progn
          (funcall (workflow-platform-spawn platform)
                   (workflow-context workflow)
                   :name name :task text :isolation isolation)
          (format nil "~A -> ~A (attempt ~D)" id name attempt))
      (error (condition)
        (let* ((note (princ-to-string condition))
               (status (workflow-state-fail-task
                        state id note
                        (workflow-spec-retries (workflow-spec workflow)))))
          (if (eq status :pending)
              (format nil "~A -> retry pending: ~A" id note)
              (format nil "~A -> FAILED: ~A" id note)))))))

(defun workflow-run-spawn (workflow args)
  (let ((legacy-name (getf args :name))
        (legacy-task (getf args :task)))
    (if (and legacy-name legacy-task)
        (workflow--spawn-legacy workflow legacy-name (getf args :role) legacy-task)
        (let* ((spec (workflow-spec workflow))
               (state (workflow-state workflow))
               (repo (workflow-repo workflow))
               (platform (workflow-platform workflow)))
          (unless spec
            (workflow--fail "spawn needs a workflow spec or name and task."))
          (let* ((explicit (workflow--split-list (getf args :tasks)))
                 (phase (workflow--current-phase spec state))
                 (slots (max 0 (- (workflow-spec-max-parallel spec)
                                  (workflow--running-count state))))
                 (requests (if explicit
                               (mapcar (lambda (id)
                                         (or (workflow-spec-task spec id)
                                             (workflow--fail "Unknown task ~A." id)))
                                       explicit)
                               (workflow--ready-tasks spec state)))
                 (baseline (funcall (workflow-platform-rev-parse platform) repo "HEAD"))
                 (results '()))
            (when (null requests)
              (return-from workflow-run-spawn
                (list :no-ready t
                      :blocked (mapcar #'workflow-task-id
                                       (workflow--blocked-tasks spec state)))))
            (when (> (length requests) slots)
              (workflow--fail "Only ~D spawn slot~:P available, ~D requested."
                              slots (length requests)))
            (dolist (task requests)
              (let ((status (workflow-state-status state (workflow-task-id task))))
                (unless (eq status :pending)
                  (workflow--fail "Task ~A is ~A, not pending."
                                  (workflow-task-id task)
                                  (string-downcase (symbol-name (or status :missing)))))
                (unless (and phase
                             (string= (getf phase :id) (workflow-task-phase task)))
                  (workflow--fail "Task ~A is not in the current phase."
                                  (workflow-task-id task)))
                (unless (workflow--deps-done-p state task)
                  (workflow--fail "Task ~A has unfinished dependencies."
                                  (workflow-task-id task))))
              (push (workflow--spawn-one workflow task baseline) results))
            (workflow-state-save state)
            (list :spawned (nreverse results)))))))

;;;; Complete

(defun workflow-run-complete (workflow args)
  (let* ((spec (workflow-spec workflow))
         (state (workflow-state workflow))
         (repo (workflow-repo workflow))
         (platform (workflow-platform workflow))
         (id (getf args :task))
         (entry (and id (workflow-state-task state id)))
         (result (workflow--result-keyword (getf args :result)))
         (commit (getf args :commit))
         (note (getf args :note)))
    (unless spec
      (workflow--fail "complete needs a workflow spec."))
    (unless entry
      (workflow--fail "Unknown task ~S." id))
    (when (and commit (plusp (length commit)) (not (string-equal commit "none")))
      (workflow-state-update state id :commit commit))
    (when note
      (workflow-state-update state id :note note))
    (if (eq result :done)
        (progn
          (workflow-state-update state id :status :done)
          (when (workflow-task-state-commit entry)
            (let ((branch (format nil "task/~A" id)))
              (multiple-value-bind (output error-output code)
                  (funcall (workflow-platform-git platform)
                           repo "branch" "-f" branch
                           (workflow-task-state-commit entry))
                (declare (ignore output))
                (if (zerop code)
                    (workflow-state-update state id :branch branch)
                    (workflow-state-update
                     state id :note
                     (format nil "~@[~A; ~]branch not created: ~A"
                             (workflow-task-state-note entry) error-output))))))
          (workflow--journal state :complete :task id :status :done
                             :commit (workflow-task-state-commit entry)))
        (workflow-state-fail-task
         state id (workflow-task-state-note entry)
         (workflow-spec-retries spec) :event :complete))
    (workflow-state-save state)
    (list :id id
          :status (workflow-task-state-status entry)
          :ready (mapcar (lambda (task) (workflow-present-task task state))
                         (workflow--ready-tasks spec state)))))

;;;; Verify

(defun workflow-run-verify (workflow args)
  (let* ((spec (workflow-spec workflow))
         (votes (workflow--vote-list (getf args :votes)))
         (threshold (or (workflow--number (getf args :threshold))
                        (and spec (getf (workflow-spec-verify spec) :threshold))
                        *workflow-default-threshold*))
         (total (length votes))
         (real-count (count-if #'identity votes))
         (real (and (plusp total) (>= (/ real-count total) threshold))))
    (list :real real :real-count real-count :total total :threshold threshold)))

;;;; Resume

(defun workflow-run-resume (workflow args)
  (declare (ignore args))
  (let* ((state (workflow-state workflow))
         (count (workflow-state-resume state)))
    (workflow-state-save state)
    (list :count count)))

;;;; Merge

(defun workflow-run-merge (workflow args)
  (let* ((spec (workflow-spec workflow))
         (state (workflow-state workflow))
         (repo (workflow-repo workflow))
         (platform (workflow-platform workflow))
          (branches (workflow--selected-branches
                     spec state args
                     (lambda (task entry)
                       (and (eq (workflow-task-state-status entry) :done)
                            (string-equal (workflow-task-role task) "dev")))))
         (test (or (getf args :test)
                   (and spec (getf (workflow-spec-merge spec) :test)))))
    (unless branches
      (workflow--fail "No task branches to merge."))
    (dolist (branch branches)
      (let* ((id (if (and (>= (length branch) 5)
                          (string= branch "task/" :end1 5))
                     (subseq branch 5)
                     branch))
             (entry (and spec (workflow-state-task state id))))
        (when (and entry
                   (workflow-task-state-commit entry)
                   (not (string-equal (workflow-task-state-commit entry) "none")))
          (funcall (workflow-platform-git platform)
                   repo "branch" "-f" branch
                   (workflow-task-state-commit entry)))
        (multiple-value-bind (output error-output code)
            (funcall (workflow-platform-git platform)
                     repo "merge" "--no-edit" branch)
          (unless (zerop code)
            (workflow--fail "Merge ~A failed:~%~A~%~A"
                            branch output error-output)))))
    (let ((test-output
            (when (and test (plusp (length test)))
              (multiple-value-bind (output error-output code)
                  (uiop:run-program (list "sh" "-c" test)
                                    :directory (namestring repo)
                                    :output :string
                                    :error-output :string
                                    :ignore-error-status t)
                (unless (zerop code)
                  (workflow--fail "Test failed (exit ~D):~%~A~%~A"
                                  code output error-output))
                output))))
      (workflow--journal state :merge :branches branches)
      (workflow-state-save state)
      (list :branches branches :test-output test-output))))

;;;; Status

(defun workflow-run-status (workflow args)
  (declare (ignore args))
  (let* ((spec (workflow-spec workflow))
         (state (workflow-state workflow))
         (repo (workflow-repo workflow))
         (platform (workflow-platform workflow)))
    (if (null spec)
        (list :spec-p nil
              :branch (workflow-state-branch state)
              :base (workflow-state-base state)
              :git-status (nth-value 0 (funcall (workflow-platform-git platform)
                                                repo "status" "--short"))
              :task-branches (nth-value 0 (funcall (workflow-platform-git platform)
                                                   repo "branch" "--list" "task/*")))
        (list :spec-p t
              :branch (workflow-state-branch state)
              :base (workflow-state-base state)
              :phases (mapcar (lambda (phase)
                                (workflow-present-phase-line spec state phase))
                              (workflow-spec-phases spec))
              :ready (mapcar #'workflow-task-id (workflow--ready-tasks spec state))
              :running (workflow--running-count state)
              :blocked (mapcar #'workflow-task-id (workflow--blocked-tasks spec state))
              :journal (workflow-present-journal state)))))

;;;; Finish

(defun workflow-run-finish (workflow args)
  (let* ((spec (workflow-spec workflow))
         (state (workflow-state workflow))
         (repo (workflow-repo workflow))
         (slug (workflow-slug workflow))
         (platform (workflow-platform workflow))
          (branches (workflow--selected-branches
                     spec state args
                     (lambda (task entry)
                       (workflow-task-state-commit entry))))
         (log (nth-value 0 (funcall (workflow-platform-git platform)
                                    repo "log" "--oneline"
                                    (format nil "~A..HEAD" (workflow-state-base state)))))
         (warnings '()))
    (dolist (branch branches)
      (multiple-value-bind (output error-output code)
          (funcall (workflow-platform-git platform) repo "branch" "-d" branch)
        (declare (ignore output))
        (unless (zerop code)
          (push (format nil "branch ~A not deleted: ~A" branch error-output)
                warnings))))
    (let ((state-dir (workflow-store-directory repo slug)))
      (when (probe-file state-dir)
        (uiop:delete-directory-tree state-dir :validate t))
      (list :log log :warnings (nreverse warnings)
            :state-dir (namestring state-dir)))))
