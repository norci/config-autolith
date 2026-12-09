(in-package #:autolith)

;;;; -- Orchestrated-delivery workflow engine --
;;; A spec-driven task graph on top of child.spawn. The spec names phases,
;;; tasks, dependencies, retries, and a judge-panel threshold; this file
;;; computes ready sets, spawns batches, journals state, and merges finished
;;; task branches. The main agent stays the driver: child completion is a
;;; conversation message, not a return value.
;;;
;;; Adapted from pi-dynamic-workflows: phases, parallel fan-out, verification
;;; panels, retries, and journaled resume.

;;; -- Declarations --

(defparameter *workflow-default-max-parallel* 3
  "Concurrent children per workflow. Child agents are heavyweight; three keeps a wave useful without flooding the channel.")

(defparameter *workflow-default-retries* 1
  "Additional attempts after a failed task.")

(defparameter *workflow-default-threshold* 0.5d0
  "Judge-panel majority threshold when the spec and call omit one.")

(defparameter *workflow-journal-limit* 200
  "Retained journal entries per workflow.")

(defparameter *workflow-role-directory*
  (merge-pathnames
   "skills/workflow-run/references/roles/"
   (uiop:pathname-parent-directory-pathname
    (or *load-truename*
        (error "Load workflow-tools.lisp from its file to locate role prompts."))))
  "Directory of role prompt files, one <role>.md per role. Rebind to relocate.")

(defparameter *workflow-actions*
  '(("init" . workflow-action-init)
    ("next" . workflow-action-next)
    ("spawn" . workflow-action-spawn)
    ("complete" . workflow-action-complete)
    ("verify" . workflow-action-verify)
    ("resume" . workflow-action-resume)
    ("merge" . workflow-action-merge)
    ("status" . workflow-action-status)
    ("finish" . workflow-action-finish))
  "Action registry: string name to handler. Adding an action adds one entry and one function.")

;;; -- Small helpers --

(defun workflow--fail (format &rest arguments)
  (error 'tool-error
         :message   (apply #'format nil format arguments)
         :tool-name "workflow.run"))

(defun workflow--role-file (role)
  "Return ROLE's prompt pathname, refusing names that could escape the role directory."
  (unless (and (stringp role)
               (plusp (length role))
               (every (lambda (character)
                        (or (alphanumericp character)
                            (member character '(#\- #\_))))
                      role))
    (workflow--fail "Invalid workflow role ~S." role))
  (merge-pathnames (format nil "~A.md" role) *workflow-role-directory*))

(defun workflow--role-text (role)
  "Return ROLE's prompt text, or fail with the path it expected."
  (let ((path (workflow--role-file role)))
    (unless (probe-file path)
      (workflow--fail "No prompt for workflow role ~A; expected ~A." role path))
    (string-trim '(#\Space #\Tab #\Newline #\Return)
                 (uiop:read-file-string path))))

(defun workflow--git (directory &rest arguments)
  "Run git ARGUMENTS in DIRECTORY. Return trimmed stdout, stderr, and exit code."
  (multiple-value-bind (output error-output code)
      (uiop:run-program (append (list "git") arguments)
                        :directory (namestring directory)
                        :output :string
                        :error-output :string
                        :ignore-error-status t)
    (values (string-trim '(#\Space #\Tab #\Newline #\Return) output)
            (string-trim '(#\Space #\Tab #\Newline #\Return) error-output)
            code)))

(defun workflow--repo-root (directory)
  "Return DIRECTORY's repository root as a directory pathname."
  (multiple-value-bind (output error-output code)
      (workflow--git directory "rev-parse" "--show-toplevel")
    (unless (zerop code)
      (workflow--fail "~A is not a git repository: ~A" directory error-output))
    (uiop:ensure-directory-pathname output)))

(defun workflow--rev-parse (repo revision)
  "Return REVISION's object name in REPO."
  (multiple-value-bind (output error-output code)
      (workflow--git repo "rev-parse" revision)
    (unless (zerop code)
      (workflow--fail "git rev-parse ~A failed: ~A" revision error-output))
    output))

(defun workflow--state-dir (repo slug)
  (merge-pathnames (format nil ".agent-workflow/~A/" slug) repo))

(defun workflow--state-path (repo slug)
  (merge-pathnames "state.sexp" (workflow--state-dir repo slug)))

(defun workflow--write-state (repo slug state)
  (let ((path (workflow--state-path repo slug)))
    (ensure-directories-exist path)
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (let ((*print-pretty* t))
        (prin1 state stream))
      (terpri stream))
    path))

(defun workflow--read-state (repo slug)
  (let ((path (workflow--state-path repo slug)))
    (unless (probe-file path)
      (workflow--fail "No workflow state at ~A; run action init first." path))
    (with-open-file (stream path)
      (let ((*read-eval* nil))
        (read stream)))))

(defun workflow--ensure-exclude (repo)
  "Add .agent-workflow/ to REPO's local exclude file once."
  (multiple-value-bind (git-dir error-output code)
      (workflow--git repo "rev-parse" "--git-dir")
    (unless (zerop code)
      (workflow--fail "git rev-parse --git-dir failed: ~A" error-output))
    (let* ((admin (merge-pathnames (uiop:ensure-directory-pathname git-dir) repo))
           (path (merge-pathnames "info/exclude" admin))
           (existing (if (probe-file path) (uiop:read-file-string path) "")))
      (unless (search ".agent-workflow/" existing)
        (ensure-directories-exist path)
        (with-open-file (stream path :direction :output
                                :if-exists :append
                                :if-does-not-exist :create)
          (format stream "~&.agent-workflow/~%"))))))

(defun workflow--slug-check (slug)
  (unless (and (stringp slug)
               (plusp (length slug))
               (every (lambda (character)
                        (or (alphanumericp character)
                            (member character '(#\- #\_))))
                      slug))
    (workflow--fail "Invalid slug ~S; use letters, digits, hyphens and underscores." slug)))

(defun workflow--split-list (text)
  (remove ""
          (mapcar (lambda (item) (string-trim '(#\Space #\Tab) item))
                  (uiop:split-string (or text "") :separator ","))
          :test #'string=))

(defun workflow--child-name (slug id attempt)
  "Return a child name for ID in SLUG, unique per attempt."
  (let ((raw (format nil "~A-~A~@[-r~D~]" slug id (and (> attempt 1) attempt))))
    (string-downcase
     (map 'string (lambda (character)
                    (if (or (alphanumericp character)
                            (member character '(#\- #\_)))
                        character
                        #\-))
          raw))))

(defun workflow--journal (state event &rest fields)
  (setf (getf state :journal)
        (cons (append (list :at (get-universal-time) :event event) fields)
              (getf state :journal)))
  (when (> (length (getf state :journal)) *workflow-journal-limit*)
    (setf (getf state :journal)
          (subseq (getf state :journal) 0 *workflow-journal-limit*)))
  (getf state :journal))

(defun workflow--isolation (baseline)
  (let ((object (json-object)))
    (setf (gethash "baseline" object) baseline
          (gethash "artifactKind" object) "commit-range")
    object))

(defun workflow--number (value)
  (cond
    ((numberp value) (float value 1d0))
    ((and (stringp value) (plusp (length value)))
     (handler-case
         (let ((*read-eval* nil))
           (multiple-value-bind (number position) (read-from-string value)
             (when (= position (length value)) (float number 1d0))))
       (error () nil)))
    (t nil)))

;;; -- JSON and spec --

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

(defstruct workflow-task
  id phase role brief depends-on isolation order)

(defstruct workflow-spec
  name phases tasks max-parallel retries verify merge)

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

(defun workflow--parse-spec (text)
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

(defun workflow--find-task (spec id)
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
                  (let ((task (workflow--find-task spec id)))
                    (when task
                      (dolist (dep (workflow-task-depends-on task))
                        (visit dep))))
                  (remhash id visiting)
                  (setf (gethash id visited) t)))))
      (dolist (task (workflow-spec-tasks spec))
        (visit (workflow-task-id task))))
    cycle))

(defun workflow--validate-spec (spec)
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

(defun workflow--validate-roles (spec)
  "Fail unless every task role in SPEC has a prompt file."
  (dolist (task (workflow-spec-tasks spec))
    (let ((path (workflow--role-file (workflow-task-role task))))
      (unless (probe-file path)
        (workflow--fail "Task ~A names role ~A without a prompt at ~A."
                        (workflow-task-id task)
                        (workflow-task-role task)
                        path))))
  spec)

(defun workflow--load-spec (repo state)
  (let ((path (merge-pathnames "spec.json"
                               (workflow--state-dir repo (getf state :slug)))))
    (when (probe-file path)
      (workflow--validate-spec
       (workflow--parse-spec (uiop:read-file-string path))))))

;;; -- State and readiness --

(defun workflow--task-entry (state id)
  (find id (getf state :tasks)
        :key (lambda (entry) (getf entry :id))
        :test #'string=))

(defun workflow--task-status (state id)
  (let ((entry (workflow--task-entry state id)))
    (and entry (getf entry :status))))

(defun workflow--deps-done-p (state task)
  (every (lambda (dep) (eq (workflow--task-status state dep) :done))
         (workflow-task-depends-on task)))

(defun workflow--current-phase (spec state)
  (loop for phase in (workflow-spec-phases spec)
        for id = (getf phase :id)
        when (some (lambda (task)
                     (and (string= id (workflow-task-phase task))
                          (not (eq (workflow--task-status state
                                                          (workflow-task-id task))
                                   :done))))
                   (workflow-spec-tasks spec))
        return phase))

(defun workflow--running-count (state)
  (count-if (lambda (entry) (eq (getf entry :status) :running))
            (getf state :tasks)))

(defun workflow--ready-tasks (spec state)
  (let* ((phase (workflow--current-phase spec state))
         (slots (max 0 (- (workflow-spec-max-parallel spec)
                          (workflow--running-count state)))))
    (when (and phase (plusp slots))
      (let ((candidates
             (remove-if-not
              (lambda (task)
                (and (string= (getf phase :id) (workflow-task-phase task))
                     (eq (workflow--task-status state (workflow-task-id task)) :pending)
                     (workflow--deps-done-p state task)))
              (workflow-spec-tasks spec))))
        (subseq candidates 0 (min slots (length candidates)))))))

(defun workflow--blocked-tasks (spec state)
  (let ((phase (workflow--current-phase spec state)))
    (when phase
      (remove-if-not
       (lambda (task)
         (and (string= (getf phase :id) (workflow-task-phase task))
              (eq (workflow--task-status state (workflow-task-id task)) :pending)
              (not (workflow--deps-done-p state task))))
       (workflow-spec-tasks spec)))))

(defun workflow--complete-p (spec state)
  (every (lambda (task)
           (eq (workflow--task-status state (workflow-task-id task)) :done))
         (workflow-spec-tasks spec)))

(defun workflow--format-task (task state)
  (let ((entry (workflow--task-entry state (workflow-task-id task))))
    (format nil "~A [~A/~A] ~A~@[ child=~A~]~@[ commit=~A~]~@[ note=~A~]"
            (workflow-task-id task)
            (workflow-task-phase task)
            (workflow-task-role task)
            (string-downcase (symbol-name (or (getf entry :status) :pending)))
            (getf entry :child)
            (getf entry :commit)
            (getf entry :note))))

(defun workflow--brief-text (repo slug task)
  (let* ((brief (workflow-task-brief task))
         (state-dir (workflow--state-dir repo slug))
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

;;; -- Actions --

(defun workflow-action-init (context repo slug state spec args)
  (declare (ignore context state spec))
  (workflow--slug-check slug)
  (let* ((branch (format nil "workflow/~A" slug))
         (state-dir (workflow--state-dir repo slug))
         (raw-spec (getf args :spec))
         (spec-text (when raw-spec
                      (if (probe-file raw-spec)
                          (uiop:read-file-string raw-spec)
                          raw-spec)))
           (parsed (when spec-text
                     (workflow--validate-roles
                      (workflow--validate-spec (workflow--parse-spec spec-text))))))
    (workflow--ensure-exclude repo)
    (multiple-value-bind (dirty error-output code)
        (workflow--git repo "status" "--porcelain")
      (declare (ignore error-output code))
      (when (plusp (length dirty))
        (workflow--fail "Working tree is not clean:~%~A" dirty)))
    (multiple-value-bind (output error-output code)
        (workflow--git repo "switch" "-c" branch)
      (unless (zerop code)
        (workflow--fail "git switch -c ~A failed: ~A~%~A" branch output error-output)))
    (ensure-directories-exist (merge-pathnames "tasks/" state-dir))
    (ensure-directories-exist (merge-pathnames "reviews/" state-dir))
    (when spec-text
      (with-open-file (stream (merge-pathnames "spec.json" state-dir)
                              :direction :output :if-exists :supersede)
        (write-string spec-text stream)))
    (let* ((base (workflow--rev-parse repo "HEAD"))
           (tasks (when parsed
                    (mapcar (lambda (task)
                              (list :id (workflow-task-id task)
                                    :status :pending
                                    :attempts 0
                                    :child nil
                                    :commit nil
                                    :branch nil
                                    :note nil))
                            (workflow-spec-tasks parsed))))
           (state (list :slug slug
                        :repo (namestring repo)
                        :base base
                        :branch branch
                        :tasks tasks
                        :journal nil)))
      (workflow--write-state repo slug state)
      (format nil "branch ~A~%base ~A~%tasks ~D~%phases ~{~A~^, ~}~%state ~A"
              branch base (length tasks)
              (mapcar (lambda (phase) (getf phase :id))
                      (if parsed (workflow-spec-phases parsed) nil))
              (namestring state-dir)))))

(defun workflow-action-next (context repo slug state spec args)
  (declare (ignore context repo slug args))
  (when (null spec)
    (return-from workflow-action-next "No workflow spec; use the legacy spawn action."))
  (if (workflow--complete-p spec state)
      "All tasks are done."
      (let ((ready (workflow--ready-tasks spec state))
            (blocked (workflow--blocked-tasks spec state)))
        (format nil "ready:~%~{  ~A~%~}~@[blocked:~%~{  ~A~%~}~]running: ~D"
                (mapcar (lambda (task) (workflow--format-task task state)) ready)
                (mapcar (lambda (task) (workflow--format-task task state)) blocked)
                (workflow--running-count state)))))

(defun workflow--spawn-legacy (context repo name role task)
  (let* ((baseline (workflow--rev-parse repo "HEAD"))
         (isolation (when (and role (string-equal role "dev"))
                      (workflow--isolation baseline)))
         (text (if role
                   (format nil "~A~%~%~A" (workflow--role-text role) task)
                   task)))
    (let ((*tool-lisp-context* context))
      (if isolation
          (child.spawn :name name :task text :isolation isolation)
          (child.spawn :name name :task text)))))

(defun workflow--spawn-one (context repo state task baseline retries)
  (let* ((id (workflow-task-id task))
         (entry (workflow--task-entry state id))
         (attempt (1+ (or (and entry (getf entry :attempts)) 0)))
         (name (workflow--child-name (getf state :slug) id attempt))
         (brief (workflow--brief-text repo (getf state :slug) task))
         (isolation (when (workflow-task-isolation task)
                      (workflow--isolation baseline)))
           (text (format nil "~A~%~%~A"
                         (workflow--role-text (workflow-task-role task))
                         brief)))
    (unless entry
      (workflow--fail "Task ~A is not in state; re-init the workflow." id))
    (let ((*tool-lisp-context* context))
      (handler-case
          (progn
            (if isolation
                (child.spawn :name name :task text :isolation isolation)
                (child.spawn :name name :task text))
            (setf (getf entry :status) :running
                  (getf entry :attempts) attempt
                  (getf entry :child) name
                  (getf entry :note) nil)
            (workflow--journal state :spawn :task id :child name :attempt attempt)
            (format nil "~A -> ~A (attempt ~D)" id name attempt))
        (error (condition)
          (let ((note (princ-to-string condition)))
            (setf (getf entry :attempts) attempt
                  (getf entry :note) note)
            (if (<= attempt retries)
                (progn
                  (setf (getf entry :status) :pending)
                  (workflow--journal state :retry :task id :attempt attempt :note note)
                  (format nil "~A -> retry pending: ~A" id note))
                (progn
                  (setf (getf entry :status) :failed)
                  (workflow--journal state :spawn-failed :task id :attempt attempt :note note)
                  (format nil "~A -> FAILED: ~A" id note)))))))))

(defun workflow-action-spawn (context repo slug state spec args)
  (let ((legacy-name (getf args :name))
        (legacy-task (getf args :task)))
      (if (and legacy-name legacy-task)
        (workflow--spawn-legacy context repo legacy-name (getf args :role) legacy-task)
        (progn
          (unless spec
            (workflow--fail "spawn needs a workflow spec or name and task."))
          (let* ((explicit (workflow--split-list (getf args :tasks)))
                 (phase (workflow--current-phase spec state))
                 (slots (max 0 (- (workflow-spec-max-parallel spec)
                                  (workflow--running-count state))))
                 (requests (if explicit
                               (mapcar (lambda (id)
                                         (or (workflow--find-task spec id)
                                             (workflow--fail "Unknown task ~A." id)))
                                       explicit)
                               (workflow--ready-tasks spec state)))
                 (baseline (workflow--rev-parse repo "HEAD"))
                 (results '()))
            (when (null requests)
              (return-from workflow-action-spawn
                (format nil "No ready tasks.~@[ blocked: ~{~A~^, ~}~]"
                        (mapcar #'workflow-task-id
                                (workflow--blocked-tasks spec state)))))
            (when (> (length requests) slots)
              (workflow--fail "Only ~D spawn slot~:P available, ~D requested."
                              slots (length requests)))
            (dolist (task requests)
              (let ((status (workflow--task-status state (workflow-task-id task))))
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
              (push (workflow--spawn-one context repo state task baseline
                                         (workflow-spec-retries spec))
                    results))
            (workflow--write-state repo slug state)
            (format nil "spawned:~%~{  ~A~%~}" (nreverse results)))))))

(defun workflow-action-complete (context repo slug state spec args)
  (declare (ignore context))
  (unless spec
    (workflow--fail "complete needs a workflow spec."))
  (let* ((id (getf args :task))
         (entry (and id (workflow--task-entry state id)))
         (result (workflow--result-keyword (getf args :result)))
         (commit (getf args :commit))
         (note (getf args :note)))
    (unless entry
      (workflow--fail "Unknown task ~S." id))
    (when (and commit (plusp (length commit)) (not (string-equal commit "none")))
      (setf (getf entry :commit) commit))
    (when note
      (setf (getf entry :note) note))
    (if (eq result :done)
        (progn
          (setf (getf entry :status) :done)
          (when (getf entry :commit)
            (let ((branch (format nil "task/~A" id)))
              (multiple-value-bind (output error-output code)
                  (workflow--git repo "branch" "-f" branch (getf entry :commit))
                (declare (ignore output))
                (if (zerop code)
                    (setf (getf entry :branch) branch)
                    (setf (getf entry :note)
                          (format nil "~@[~A; ~]branch not created: ~A"
                                  (getf entry :note) error-output))))))
          (workflow--journal state :complete :task id :status :done
                             :commit (getf entry :commit)))
        (let ((attempts (or (getf entry :attempts) 0))
              (retries (workflow-spec-retries spec)))
          (if (<= attempts retries)
              (progn
                (setf (getf entry :status) :pending)
                (workflow--journal state :retry :task id :attempt attempts))
              (progn
                (setf (getf entry :status) :failed)
                (workflow--journal state :complete :task id :status :failed)))))
    (workflow--write-state repo slug state)
    (format nil "~A -> ~A~%~%ready:~%~{  ~A~%~}"
            id
            (string-downcase (symbol-name (getf entry :status)))
            (mapcar (lambda (task) (workflow--format-task task state))
                    (workflow--ready-tasks spec state)))))

(defun workflow-action-verify (context repo slug state spec args)
  (declare (ignore context repo slug state))
  (let* ((votes (workflow--vote-list (getf args :votes)))
         (threshold (or (workflow--number (getf args :threshold))
                        (and spec (getf (workflow-spec-verify spec) :threshold))
                        *workflow-default-threshold*))
         (total (length votes))
         (real-count (count-if #'identity votes))
         (real (and (plusp total) (>= (/ real-count total) threshold))))
    (format nil "real ~A~%votes ~D/~D~%threshold ~A"
            (if real "true" "false") real-count total threshold)))

(defun workflow-action-resume (context repo slug state spec args)
  (declare (ignore context spec args))
  (let ((count 0))
    (dolist (entry (getf state :tasks))
      (when (eq (getf entry :status) :running)
        (setf (getf entry :status) :pending)
        (incf count)))
    (workflow--journal state :resume :count count)
    (workflow--write-state repo slug state)
    (format nil "reset ~D running task~:P to pending" count)))

(defun workflow-action-merge (context repo slug state spec args)
  (declare (ignore context))
  (let* ((explicit (workflow--split-list (getf args :branches)))
         (branches (or explicit
                       (loop for task in (and spec (workflow-spec-tasks spec))
                             for entry = (and spec
                                              (workflow--task-entry
                                               state (workflow-task-id task)))
                             when (and entry
                                       (eq (getf entry :status) :done)
                                       (string-equal (workflow-task-role task) "dev"))
                             collect (format nil "task/~A" (workflow-task-id task)))))
         (test (or (getf args :test)
                   (and spec (getf (workflow-spec-merge spec) :test)))))
    (unless branches
      (workflow--fail "No task branches to merge."))
    (dolist (branch branches)
      (let* ((id (if (and (>= (length branch) 5)
                          (string= branch "task/" :end1 5))
                     (subseq branch 5)
                     branch))
             (entry (and spec (workflow--task-entry state id))))
        (when (and entry
                   (getf entry :commit)
                   (not (string-equal (getf entry :commit) "none")))
          (workflow--git repo "branch" "-f" branch (getf entry :commit)))
        (multiple-value-bind (output error-output code)
            (workflow--git repo "merge" "--no-edit" branch)
          (unless (zerop code)
            (workflow--fail "Merge ~A failed:~%~A~%~A" branch output error-output)))))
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
      (workflow--write-state repo slug state)
      (format nil "merged ~{~A~^, ~}~@[~%test:~%~A~]" branches test-output))))

(defun workflow--phase-count (spec state phase-id status)
  (count-if (lambda (task)
              (and (string= phase-id (workflow-task-phase task))
                   (eq status (workflow--task-status state
                                                     (workflow-task-id task)))))
            (workflow-spec-tasks spec)))

(defun workflow--phase-line (spec state phase)
  (let ((id (getf phase :id)))
    (format nil "~A: ~D done, ~D running, ~D pending, ~D failed"
            id
            (workflow--phase-count spec state id :done)
            (workflow--phase-count spec state id :running)
            (workflow--phase-count spec state id :pending)
            (workflow--phase-count spec state id :failed))))

(defun workflow--journal-line (entry)
  (format nil "~A ~A~{ ~A=~A~}"
          (getf entry :at) (getf entry :event)
          (loop for (key value) on (cddddr entry) by #'cddr
                append (list key value))))

(defun workflow-action-status (context repo slug state spec args)
  (declare (ignore context slug args))
  (if (null spec)
      (format nil "branch ~A~%base ~A~%status:~%~A~%task branches:~%~A"
              (getf state :branch)
              (getf state :base)
              (nth-value 0 (workflow--git repo "status" "--short"))
              (nth-value 0 (workflow--git repo "branch" "--list" "task/*")))
      (let ((journal (getf state :journal)))
        (format nil "branch ~A~%base ~A~%~{  ~A~%~}ready: ~{~A~^, ~}~%running: ~D~%blocked: ~{~A~^, ~}~%journal:~%~{  ~A~%~}"
                (getf state :branch)
                (getf state :base)
                (mapcar (lambda (phase) (workflow--phase-line spec state phase))
                        (workflow-spec-phases spec))
                (mapcar #'workflow-task-id (workflow--ready-tasks spec state))
                (workflow--running-count state)
                (mapcar #'workflow-task-id (workflow--blocked-tasks spec state))
                (mapcar #'workflow--journal-line
                        (subseq journal 0 (min 8 (length journal))))))))

(defun workflow-action-finish (context repo slug state spec args)
  (declare (ignore context))
  (let* ((explicit (workflow--split-list (getf args :branches)))
         (branches (or explicit
                       (loop for task in (and spec (workflow-spec-tasks spec))
                             for entry = (and spec
                                              (workflow--task-entry
                                               state (workflow-task-id task)))
                             when (and entry (getf entry :commit))
                             collect (format nil "task/~A" (workflow-task-id task)))))
         (log (nth-value 0 (workflow--git repo "log" "--oneline"
                                          (format nil "~A..HEAD" (getf state :base)))))
         (warnings '()))
    (dolist (branch branches)
      (multiple-value-bind (output error-output code)
          (workflow--git repo "branch" "-d" branch)
        (declare (ignore output))
        (unless (zerop code)
          (push (format nil "branch ~A not deleted: ~A" branch error-output)
                warnings))))
    (let ((state-dir (workflow--state-dir repo slug)))
      (when (probe-file state-dir)
        (uiop:delete-directory-tree state-dir :validate t))
      (format nil "~A~%~{~A~%~}removed ~A"
              log (nreverse warnings) (namestring state-dir)))))

;;; -- Tool --

(defclass workflow-run-tool (tool) ()
  (:documentation "Run a spec-driven task graph: phases, ready sets, child spawning, retries, judge verdicts, merges, and cleanup."))

(defmethod tool-execute ((tool workflow-run-tool) (context tool-context) (arguments hash-table))
  (declare (ignore tool))
  (handler-case
      (let* ((action (string-downcase (tool-argument arguments "action" :required t)))
             (directory (tool-argument arguments "directory" :required t))
             (slug (let ((value (tool-argument arguments "slug" :required t)))
                     (workflow--slug-check value)
                     value))
             (repo (workflow--repo-root directory))
             (args (list :spec (tool-argument arguments "spec")
                         :tasks (tool-argument arguments "tasks")
                         :name (tool-argument arguments "name")
                         :role (tool-argument arguments "role")
                         :task (tool-argument arguments "task")
                         :result (tool-argument arguments "result")
                         :commit (tool-argument arguments "commit")
                         :note (tool-argument arguments "note")
                         :votes (tool-argument arguments "votes")
                         :threshold (tool-argument arguments "threshold")
                         :branches (tool-argument arguments "branches")
                         :test (tool-argument arguments "test")))
               (state (unless (or (string= action "init")
                                  (and (string= action "spawn")
                                       (getf args :name)
                                       (getf args :task)))
                        (workflow--read-state repo slug)))
             (spec (and state (workflow--load-spec repo state)))
             (function (cdr (assoc action *workflow-actions* :test #'string=))))
        (unless function
          (workflow--fail "Unknown action ~S." action))
        (tool-success (funcall function context repo slug state spec args)))
    (error (condition)
      (tool-failure (princ-to-string condition)))))

(defun workflow-register-tools (registry)
  "Register the workflow.run tool in REGISTRY and return REGISTRY."
  (tool-registry-register
   registry
   (make-instance 'workflow-run-tool
                  :namespace "workflow"
                  :name "run"
                    :description "Spec-driven workflow engine. init stores a JSON spec of phases, tasks, dependencies, retries, and verify threshold. next lists ready tasks; spawn starts them as child agents with their role prompt from references/roles/<role>.md prepended (dev gets an isolated worktree); complete records pass/fail and retries; verify aggregates judge votes; merge integrates task branches; status reports progress; finish cleans up."
                  :parameters (tool-object-schema
                               (json-object
                                "action" (tool-string-property "init, next, spawn, complete, verify, resume, merge, status, or finish.")
                                "directory" (tool-string-property "Repository root.")
                                "slug" (tool-string-property "Workflow slug: letters, digits, hyphens, underscores.")
                                "spec" (tool-string-property "Workflow spec as JSON or a path to a JSON file (init).")
                                "tasks" (tool-string-property "Comma-separated task ids for spawn.")
                                "name" (tool-string-property "Legacy ad-hoc child name for spawn.")
                                 "role" (tool-string-property "Legacy ad-hoc child role for spawn; its prompt is prepended from references/roles/<role>.md.")
                                "task" (tool-string-property "Legacy ad-hoc child brief for spawn.")
                                "result" (tool-string-property "pass or fail (complete).")
                                "commit" (tool-string-property "Commit SHA reported by the child (complete).")
                                "note" (tool-string-property "Optional result note (complete).")
                                "votes" (tool-string-property "JSON array or comma-separated judge votes (verify).")
                                "threshold" (tool-string-property "Verdict threshold 0..1 (verify).")
                                "branches" (tool-string-property "Comma-separated branches for merge or finish.")
                                "test" (tool-string-property "Shell command run after merge; failure fails the call."))
                               '("action" "directory" "slug"))))
  registry)

(augment-default-tool-registry 'workflow-register-tools)
