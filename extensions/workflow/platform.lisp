(in-package #:autolith/workflow)

(defparameter *workflow-role-directory*
  (merge-pathnames "skills/workflow-run/references/roles/" *workflow-root*)
  "Directory of role prompt files, one <role>.md per role. Rebind to relocate.")

(defun workflow-role-path (role &optional (directory *workflow-role-directory*))
  (unless (workflow-valid-name-p role)
    (workflow-fail "Invalid workflow role ~S." role))
  (merge-pathnames (format nil "~A.md" role) directory))

(defun workflow-role-text (role &optional (directory *workflow-role-directory*))
  (let ((path (workflow-role-path role directory)))
    (unless (probe-file path)
      (workflow-fail "No prompt for workflow role ~A; expected ~A." role path))
    (string-trim '(#\Space #\Tab #\Newline #\Return)
                 (uiop:read-file-string path))))

(defun workflow-git (repo &rest arguments)
  (multiple-value-bind (output error-output code)
      (uiop:run-program (append (list "git") arguments)
                        :directory (namestring repo)
                        :output :string
                        :error-output :string
                        :ignore-error-status t)
    (values (string-trim '(#\Space #\Tab #\Newline #\Return) output)
            (string-trim '(#\Space #\Tab #\Newline #\Return) error-output)
            code)))

(defun workflow-spawn (&key name task isolation)
  (autolith::child.spawn :name name :task task :isolation isolation))

(defun workflow-shell (repo command)
  (multiple-value-bind (output error-output code)
      (uiop:run-program (list "sh" "-c" command)
                        :directory (namestring repo)
                        :output :string
                        :error-output :string
                        :ignore-error-status t)
    (unless (zerop code)
      (workflow-fail "Test failed (exit ~D):~%~A~%~A" code output error-output))
    output))

(defstruct workflow-platform
  (git #'workflow-git)
  (prompt #'workflow-role-text)
  (spawn #'workflow-spawn)
  (shell #'workflow-shell))

(defun workflow-default-platform ()
  (make-workflow-platform))

(defun platform-git (platform repo &rest arguments)
  (apply (workflow-platform-git platform) repo arguments))

(defun platform-repo-root (platform directory)
  (multiple-value-bind (output error-output code)
      (platform-git platform directory "rev-parse" "--show-toplevel")
    (unless (zerop code)
      (workflow-fail "~A is not a git repository: ~A" directory error-output))
    (uiop:ensure-directory-pathname output)))

(defun platform-rev-parse (platform repo revision)
  (multiple-value-bind (output error-output code)
      (platform-git platform repo "rev-parse" revision)
    (unless (zerop code)
      (workflow-fail "git rev-parse ~A failed: ~A" revision error-output))
    output))

(defun platform-ensure-exclude (platform repo)
  (multiple-value-bind (git-dir error-output code)
      (platform-git platform repo "rev-parse" "--git-dir")
    (unless (zerop code)
      (workflow-fail "git rev-parse --git-dir failed: ~A" error-output))
    (let* ((admin (merge-pathnames (uiop:ensure-directory-pathname git-dir) repo))
           (path (merge-pathnames "info/exclude" admin))
           (existing (if (probe-file path) (uiop:read-file-string path) "")))
      (unless (search ".agent-workflow/" existing)
        (ensure-directories-exist path)
        (with-open-file (stream path :direction :output
                                     :if-exists :append
                                     :if-does-not-exist :create)
          (format stream "~&.agent-workflow/~%"))))))

(defun platform-prompt (platform role)
  (funcall (workflow-platform-prompt platform) role))

(defun platform-spawn (platform &key name task isolation)
  (funcall (workflow-platform-spawn platform)
           :name name :task task :isolation isolation))

(defun platform-shell (platform repo command)
  (funcall (workflow-platform-shell platform) repo command))

(defun workflow-isolation (baseline)
  (let ((object (json-object)))
    (setf (gethash "baseline" object) baseline
          (gethash "artifactKind" object) "commit-range")
    object))
