(in-package #:autolith/workflow)

(defclass workflow-run-tool (tool)
  ((platform :initarg :platform :initform nil
             :accessor workflow-run-tool-platform))
  (:documentation "Run a spec-driven task graph: phases, ready sets, child spawning, retries, judge verdicts, merges, and cleanup. PLATFORM overrides the git, prompt, spawn and shell operations."))

(defparameter *workflow-actions*
  '(("init" (:spec) workflow-run-init)
    ("extend" (:spec) workflow-run-extend)
    ("next" nil workflow-run-next)
    ("spawn" nil workflow-run-spawn)
    ("complete" (:task :result) workflow-run-complete)
    ("verify" (:votes) workflow-run-verify)
    ("resume" nil workflow-run-resume)
    ("merge" nil workflow-run-merge)
    ("status" nil workflow-run-status)
    ("finish" nil workflow-run-finish)))

(defparameter *workflow-arguments*
  '("spec" "tasks" "task" "result" "commit" "note"
    "votes" "threshold" "branches" "test"))

(defun workflow--action-entry (action)
  (or (assoc action *workflow-actions* :test #'string=)
      (workflow-fail "Unknown action ~S; use init, extend, next, spawn, complete, verify, resume, merge, status, or finish."
                     action)))

(defun workflow--arguments (table)
  (loop for name in *workflow-arguments*
        for keyword = (intern (string-upcase name) :keyword)
        for value = (tool-argument table name)
        append (list keyword value)))

(defmethod tool-execute ((tool workflow-run-tool) (context tool-context)
                         (arguments hash-table))
  (handler-case
      (let* ((action (string-downcase (tool-argument arguments "action" :required t)))
             (directory (tool-argument arguments "directory" :required t))
             (slug (workflow-check-slug
                    (tool-argument arguments "slug" :required t)))
             (platform (or (workflow-run-tool-platform tool)
                           (workflow-default-platform)))
             (repo (platform-repo-root platform directory))
             (entry (workflow--action-entry action))
             (args (workflow--arguments arguments)))
        (dolist (key (second entry))
          (unless (getf args key)
            (workflow-fail "Action ~A needs ~A."
                           action (string-downcase (symbol-name key)))))
        (let ((autolith::*tool-lisp-context* context))
          (tool-success (funcall (third entry) repo slug platform args))))
    (workflow-error (condition)
      (tool-failure (princ-to-string condition)))
    (error (condition)
      (tool-failure (princ-to-string condition)))))

(defun workflow-register-tools (registry)
  "Register the workflow.run tool in REGISTRY and return REGISTRY."
  (tool-registry-register
   registry
   (make-instance 'workflow-run-tool
                  :namespace "workflow"
                  :name "run"
                  :description "Spec-driven workflow engine. init stores a JSON spec of phases, tasks, dependencies, retries, and verify threshold. extend appends phases and tasks to an initialized workflow and rewrites spec.json; next lists ready tasks; spawn starts them as child agents with their role prompt from references/roles/<role>.md prepended (dev gets an isolated worktree); complete records pass/fail and retries; verify aggregates judge votes; merge integrates task branches; status reports progress; finish cleans up."
                  :parameters (tool-object-schema
                               (json-object
                                "action" (tool-string-property "init, extend, next, spawn, complete, verify, resume, merge, status, or finish.")
                                "directory" (tool-string-property "Repository root.")
                                "slug" (tool-string-property "Workflow slug: letters, digits, hyphens, underscores.")
                                "spec" (tool-string-property "Workflow spec as JSON or a path to a JSON file (init), or a JSON fragment with phases and tasks (extend).")
                                "tasks" (tool-string-property "Comma-separated task ids for spawn.")
                                "task" (tool-string-property "Single task id (complete).")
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
