(in-package #:autolith/workflow)

(defclass workflow-run-tool (tool)
  ((platform :initarg :platform :initform nil
             :accessor workflow-run-tool-platform))
  (:documentation "Run a spec-driven task graph: phases, ready sets, child spawning, retries, judge verdicts, merges, and cleanup. PLATFORM overrides the git and spawn operations."))

(defmethod tool-execute ((tool workflow-run-tool) (context tool-context)
                         (arguments hash-table))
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
             (platform (or (workflow-run-tool-platform tool)
                           (workflow-default-platform)))
             (command (workflow--command action))
             (workflow (funcall (workflow-command-prepare command)
                                context repo slug args platform))
             (result (funcall (workflow-command-run command) workflow args)))
        (tool-success (funcall (workflow-command-render command)
                               workflow result)))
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
