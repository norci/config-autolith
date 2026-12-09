(in-package #:autolith/workflow)

(defparameter *workflow-role-directory*
  (merge-pathnames "skills/workflow-run/references/roles/" *workflow-root*)
  "Directory of role prompt files, one <role>.md per role. Rebind to relocate.")

(defun workflow--role-path (role &optional (directory *workflow-role-directory*))
  (unless (and (stringp role)
               (plusp (length role))
               (every (lambda (character)
                        (or (alphanumericp character)
                            (member character '(#\- #\_))))
                      role))
    (workflow--fail "Invalid workflow role ~S." role))
  (merge-pathnames (format nil "~A.md" role) directory))

(defun workflow-role-text (role &optional (directory *workflow-role-directory*))
  (let ((path (workflow--role-path role directory)))
    (unless (probe-file path)
      (workflow--fail "No prompt for workflow role ~A; expected ~A." role path))
    (string-trim '(#\Space #\Tab #\Newline #\Return)
                 (uiop:read-file-string path))))

(defun workflow--git (directory &rest arguments)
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
  (multiple-value-bind (output error-output code)
      (workflow--git directory "rev-parse" "--show-toplevel")
    (unless (zerop code)
      (workflow--fail "~A is not a git repository: ~A" directory error-output))
    (uiop:ensure-directory-pathname output)))

(defun workflow--rev-parse (repo revision)
  (multiple-value-bind (output error-output code)
      (workflow--git repo "rev-parse" revision)
    (unless (zerop code)
      (workflow--fail "git rev-parse ~A failed: ~A" revision error-output))
    output))

(defun workflow--ensure-exclude (repo)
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

(defun workflow--isolation (baseline)
  (let ((object (json-object)))
    (setf (gethash "baseline" object) baseline
          (gethash "artifactKind" object) "commit-range")
    object))

(defun workflow-default-platform (&key (role-directory *workflow-role-directory*))
  (make-workflow-platform
   :git #'workflow--git
   :rev-parse #'workflow--rev-parse
   :role-text (lambda (role) (workflow-role-text role role-directory))
   :spawn (lambda (context &key name task isolation)
            (let ((autolith::*tool-lisp-context* context))
              (handler-case
                  (autolith::child.spawn :name name :task task :isolation isolation)
                (error ()
                  (autolith::child.spawn :name name :task task)))))))
