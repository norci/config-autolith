(in-package #:autolith/workflow)

(defun workflow--load-spec (repo slug)
  (let ((path (workflow-store-spec-path repo slug)))
    (when (probe-file path)
      (workflow-spec-validate
       (workflow-spec-parse (uiop:read-file-string path))))))

(defun workflow-prepare-default (context repo slug args platform)
  (declare (ignore args))
  (make-workflow
   :context context
   :repo repo
   :slug slug
   :state (workflow-state-read (workflow-store-state-path repo slug))
   :spec (workflow--load-spec repo slug)
   :platform platform))

(defun workflow-prepare-init (context repo slug args platform)
  (declare (ignore args))
  (make-workflow :context context :repo repo :slug slug
                 :state nil :spec nil :platform platform))

(defun workflow-prepare-spawn (context repo slug args platform)
  (if (and (getf args :name) (getf args :task))
      (workflow-prepare-init context repo slug args platform)
      (workflow-prepare-default context repo slug args platform)))

(defparameter *workflow-commands*
  (list
   (make-workflow-command :name "init" :prepare #'workflow-prepare-init
                          :run #'workflow-run-init :render #'workflow-render-init)
   (make-workflow-command :name "next" :prepare #'workflow-prepare-default
                          :run #'workflow-run-next :render #'workflow-render-next)
   (make-workflow-command :name "spawn" :prepare #'workflow-prepare-spawn
                          :run #'workflow-run-spawn :render #'workflow-render-spawn)
   (make-workflow-command :name "complete" :prepare #'workflow-prepare-default
                          :run #'workflow-run-complete :render #'workflow-render-complete)
   (make-workflow-command :name "verify" :prepare #'workflow-prepare-default
                          :run #'workflow-run-verify :render #'workflow-render-verify)
   (make-workflow-command :name "resume" :prepare #'workflow-prepare-default
                          :run #'workflow-run-resume :render #'workflow-render-resume)
   (make-workflow-command :name "merge" :prepare #'workflow-prepare-default
                          :run #'workflow-run-merge :render #'workflow-render-merge)
   (make-workflow-command :name "status" :prepare #'workflow-prepare-default
                          :run #'workflow-run-status :render #'workflow-render-status)
   (make-workflow-command :name "finish" :prepare #'workflow-prepare-default
                          :run #'workflow-run-finish :render #'workflow-render-finish))
  "Action registry: string name to prepare/run/render command.")

(defun workflow--command (name)
  (or (find name *workflow-commands*
            :key #'workflow-command-name :test #'string=)
      (workflow--fail "Unknown action ~S." name)))
