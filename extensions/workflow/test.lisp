(in-package #:autolith/workflow)

;;;; Lightweight test harness

(defvar *workflow-test-count* 0)
(defvar *workflow-test-failures* nil)
(defvar *workflow-test-calls* nil)

(defmacro workflow-test--check (form &optional description)
  `(progn
     (incf *workflow-test-count*)
     (handler-case
         (unless ,form
           (push (format nil "FAIL ~A: ~S" (or ,description ',form) ',form)
                 *workflow-test-failures*))
       (error (condition)
         (push (format nil "ERROR ~A: ~A" (or ,description ',form) condition)
               *workflow-test-failures*)))))

(defun workflow-test--signals-p (type thunk)
  (handler-case (progn (funcall thunk) nil)
    (condition (condition) (typep condition type))))

(defun workflow-test--temp-directory ()
  (let ((path (merge-pathnames
               (format nil "autolith-workflow-test-~A-~A/"
                       (get-universal-time) (random 1000000))
               (uiop:temporary-directory))))
    (ensure-directories-exist path)
    path))

(defun workflow-test--git-repo ()
  (let ((repo (workflow-test--temp-directory)))
    (uiop:run-program '("git" "init" "-q") :directory (namestring repo))
    repo))

(defun workflow-test--fake-platform ()
  (make-workflow-platform
   :git (lambda (repo &rest arguments)
          (push (list* :git (namestring repo) arguments) *workflow-test-calls*)
          (if (equal (first arguments) "log")
              (values "abc log" "" 0)
              (values "" "" 0)))
   :rev-parse (lambda (repo revision)
                (declare (ignore repo))
                (push (list :rev-parse revision) *workflow-test-calls*)
                "abc123")
   :spawn (lambda (context &key name task isolation)
            (declare (ignore context))
            (push (list :spawn name task isolation) *workflow-test-calls*)
            name)
   :role-text (lambda (role)
                (format nil "ROLE ~A" role))))

;;;; Fixtures

(defparameter *workflow-test-spec-json*
  "{\"name\":\"demo\",\"maxParallel\":2,\"retries\":1,\"verify\":{\"threshold\":0.5},\"phases\":[{\"id\":\"one\"},{\"id\":\"two\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"Do A\"},{\"id\":\"b\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"Do B\",\"dependsOn\":[\"a\"]},{\"id\":\"c\",\"phase\":\"two\",\"role\":\"dev\",\"brief\":\"Do C\"}]}")

(defun workflow-test--spec ()
  (workflow-spec-validate (workflow-spec-parse *workflow-test-spec-json*)))

(defun workflow-test--state ()
  (make-workflow-state
   :slug "demo"
   :repo #P"/tmp/workflow-test/"
   :base "abc123"
   :branch "workflow/demo"
   :tasks (mapcar (lambda (task)
                    (make-workflow-task-state :id (workflow-task-id task)))
                  (workflow-spec-tasks (workflow-test--spec)))))

;;;; Spec parsing and validation

(defun workflow-test--spec-case ()
  (let ((spec (workflow-test--spec)))
    (workflow-test--check (string= (workflow-spec-name spec) "demo"))
    (workflow-test--check (= (length (workflow-spec-tasks spec)) 3))
    (workflow-test--check (= (workflow-spec-max-parallel spec) 2))
    (workflow-test--check (= (workflow-spec-retries spec) 1))
    (workflow-test--check (= (getf (workflow-spec-verify spec) :threshold) 0.5d0))
    (workflow-test--check (equal (mapcar (lambda (phase) (getf phase :id))
                                         (workflow-spec-phases spec))
                                 '("one" "two")))
    (workflow-test--check (string= (workflow-task-id (workflow-spec-task spec "b")) "b"))
    (workflow-test--check (equal (workflow-task-depends-on (workflow-spec-task spec "b"))
                                 '("a")))
    (workflow-test--check (workflow-task-isolation (workflow-spec-task spec "a")))))

(defun workflow-test--invalid-case ()
  (labels ((fails (json)
             (workflow-test--signals-p
              'workflow-error
              (lambda () (workflow-spec-validate (workflow-spec-parse json))))))
    (workflow-test--check
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\"},{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"B\"}]}")
     "duplicate task id")
    (workflow-test--check
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\",\"dependsOn\":[\"z\"]}]}")
     "unknown dependency")
    (workflow-test--check
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\",\"dependsOn\":[\"b\"]},{\"id\":\"b\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"B\",\"dependsOn\":[\"a\"]}]}")
     "dependency cycle")
    (workflow-test--check
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"verify\":{\"threshold\":2},\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\"}]}")
     "threshold out of range")
    (workflow-test--check
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"two\",\"role\":\"dev\",\"brief\":\"A\"}]}")
     "unknown phase")))

;;;; Persistence

(defun workflow-test--state-case ()
  (let* ((repo (workflow-test--temp-directory))
         (path (merge-pathnames "state.sexp" repo)))
    (unwind-protect
         (let* ((state (make-workflow-state
                        :slug "demo"
                        :repo repo
                        :base "abc"
                        :branch "workflow/demo"
                        :tasks (list (make-workflow-task-state
                                      :id "a" :status :done :attempts 2
                                      :commit "deadbeef" :branch "task/a")
                                     (make-workflow-task-state :id "b"))
                        :journal (list (make-workflow-journal-entry
                                        :at 1 :event :spawn
                                        :fields '(:task "a"))))))
           (workflow-state-write state path)
           (let ((read (workflow-state-read path)))
             (workflow-test--check (workflow-state-p read))
             (workflow-test--check (= (workflow-state-version read) *workflow-state-version*))
             (workflow-test--check (string= (workflow-state-slug read) "demo"))
             (workflow-test--check (eq (workflow-state-status read "a") :done))
             (workflow-test--check (= (workflow-task-state-attempts (workflow-state-task read "a")) 2))
             (workflow-test--check (string= (workflow-task-state-commit (workflow-state-task read "a"))
                                            "deadbeef"))
             (workflow-test--check (equal (workflow-journal-entry-fields
                                           (first (workflow-state-journal read)))
                                          '(:task "a")))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

;;;; Graph, rendering

(defun workflow-test--graph-case ()
  (let* ((spec (workflow-test--spec))
         (state (workflow-test--state)))
      (workflow-test--check (string= (getf (workflow--current-phase spec state) :id) "one"))
    (workflow-test--check (equal (mapcar #'workflow-task-id
                                         (workflow--ready-tasks spec state))
                                 '("a")))
    (workflow-test--check (equal (mapcar #'workflow-task-id
                                         (workflow--blocked-tasks spec state))
                                 '("b")))
    (workflow-test--check (not (workflow--complete-p spec state)))
    (workflow-test--check (search "a [one/dev] pending"
                                  (workflow-present-task (workflow-spec-task spec "a") state)))
    (workflow-test--check (search "one: "
                                  (workflow-present-phase-line
                                   spec state (first (workflow-spec-phases spec)))))
    (workflow-state-update state "a" :status :done :commit "c1")
    (workflow-test--check (equal (mapcar #'workflow-task-id
                                         (workflow--ready-tasks spec state))
                                 '("b")))
    (workflow-state-update state "b" :status :done :commit "c2")
      (workflow-test--check (string= (getf (workflow--current-phase spec state) :id) "two"))
    (workflow-test--check (equal (mapcar #'workflow-task-id
                                         (workflow--ready-tasks spec state))
                                 '("c")))
    (workflow-state-update state "c" :status :done)
    (workflow-test--check (workflow--complete-p spec state))
    (workflow-test--check (equal (workflow--branch-names
                                  spec state
                                  (lambda (task entry)
                                    (declare (ignore task))
                                    (workflow-task-state-commit entry)))
                                 '("task/a" "task/b"))
    (workflow-test--check (search "SPAWN"
                                  (workflow-present-journal-entry
                                   (make-workflow-journal-entry
                                    :at 1 :event :spawn :fields '(:task "a"))))))))

;;;; Runner

(defun workflow-test--runner-case ()
  (let* ((repo (workflow-test--git-repo))
         (slug "demo")
         (platform (workflow-test--fake-platform))
         (spec (workflow-test--spec))
         (workflow (make-workflow :context nil :repo repo :slug slug
                                  :state nil :spec spec :platform platform)))
    (unwind-protect
         (let ((init (workflow-run-init workflow (list :spec *workflow-test-spec-json*))))
           (workflow-test--check (string= (getf init :branch) "workflow/demo"))
           (workflow-test--check (string= (getf init :base) "abc123"))
           (workflow-test--check (= (getf init :task-count) 3))
           (let* ((state (workflow-state-read (workflow-store-state-path repo slug)))
                  (workflow (make-workflow :context nil :repo repo :slug slug
                                           :state state :spec spec :platform platform)))
             (workflow-test--check (eq (workflow-state-status state "a") :pending))
             (let ((next (workflow-run-next workflow nil)))
               (workflow-test--check (equal (mapcar (lambda (text) (subseq text 0 1))
                                                    (getf next :ready))
                                            '("a")))
               (workflow-test--check (zerop (getf next :running))))
             (workflow-test--check
              (getf (workflow-run-spawn workflow (list :tasks "a")) :spawned))
             (workflow-test--check (eq (workflow-state-status state "a") :running))
             (workflow-test--check (string= (workflow-task-state-child
                                             (workflow-state-task state "a"))
                                            "demo-a"))
             (workflow-test--check (= (workflow-task-state-attempts
                                       (workflow-state-task state "a"))
                                      1))
             (let ((call (find :spawn *workflow-test-calls* :key #'first)))
               (workflow-test--check call)
               (workflow-test--check (search "ROLE dev" (third call)))
               (workflow-test--check (search "Do A" (third call)))
               (workflow-test--check (fourth call)))
             (let ((completed (workflow-run-complete
                               workflow (list :task "a" :result "pass"
                                              :commit "deadbeef"))))
               (workflow-test--check (eq (getf completed :status) :done))
               (workflow-test--check (eq (workflow-state-status state "a") :done))
               (workflow-test--check (string= (workflow-task-state-branch
                                               (workflow-state-task state "a"))
                                              "task/a"))
               (workflow-test--check
                (find-if (lambda (call)
                           (and (eq (first call) :git)
                                (equal (cddr call)
                                       '("branch" "-f" "task/a" "deadbeef"))))
                         *workflow-test-calls*)))
             (let ((next (workflow-run-next workflow nil)))
               (workflow-test--check (equal (mapcar (lambda (text) (subseq text 0 1))
                                                    (getf next :ready))
                                            '("b"))))
             (workflow-run-spawn workflow (list :tasks "b"))
             (workflow-run-complete workflow (list :task "b" :result "pass"
                                                   :commit "cafebabe"))
             (workflow-test--check (eq (workflow-state-status state "b") :done))
             (let ((next (workflow-run-next workflow nil)))
               (workflow-test--check (equal (mapcar (lambda (text) (subseq text 0 1))
                                                    (getf next :ready))
                                            '("c"))))
             (workflow-run-spawn workflow (list :tasks "c"))
             (workflow-test--check (eq (workflow-state-status state "c") :running))
             (let ((resumed (workflow-run-resume workflow nil)))
               (workflow-test--check (= (getf resumed :count) 1))
               (workflow-test--check (eq (workflow-state-status state "c") :pending)))
             (let ((verdict (workflow-run-verify
                             workflow (list :votes "true,false,true"))))
               (workflow-test--check (getf verdict :real))
               (workflow-test--check (= (getf verdict :real-count) 2))
               (workflow-test--check (= (getf verdict :total) 3)))
             (let ((merged (workflow-run-merge
                            workflow (list :branches "task/a,task/b"))))
               (workflow-test--check (equal (getf merged :branches)
                                            '("task/a" "task/b")))
               (workflow-test--check
                (find-if (lambda (call)
                           (and (eq (first call) :git)
                                (equal (cddr call)
                                       '("merge" "--no-edit" "task/a"))))
                         *workflow-test-calls*)))
             (let ((finished (workflow-run-finish
                              workflow (list :branches "task/a,task/b"))))
               (workflow-test--check (string= (getf finished :log) "abc log"))
               (workflow-test--check (null (getf finished :warnings)))
               (workflow-test--check
                (not (probe-file (workflow-store-directory repo slug)))))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

;;;; Tool

(defun workflow-test--tool-case ()
  (let* ((repo (workflow-test--git-repo))
         (platform (workflow-test--fake-platform))
         (tool (make-instance 'workflow-run-tool :platform platform))
         (context (make-instance 'autolith::tool-context
                                 :configuration nil :worker nil :conversation nil))
         (arguments (make-hash-table :test #'equal)))
    (unwind-protect
         (progn
           (setf (gethash "action" arguments) "init"
                 (gethash "directory" arguments) (namestring repo)
                 (gethash "slug" arguments) "tool-demo"
                 (gethash "spec" arguments) *workflow-test-spec-json*)
           (let ((result (tool-execute tool context arguments)))
             (workflow-test--check (autolith::tool-result-success-p result))
             (workflow-test--check
              (search "workflow/tool-demo" (autolith::tool-result-content result)))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

(defun workflow-test-run ()
  (setf *workflow-test-count* 0
        *workflow-test-failures* nil
        *workflow-test-calls* nil)
  (workflow-test--spec-case)
  (workflow-test--invalid-case)
  (workflow-test--state-case)
  (workflow-test--graph-case)
  (workflow-test--runner-case)
  (workflow-test--tool-case)
  (if *workflow-test-failures*
      (error "~D workflow test~:P failed:~%~{  ~A~%~}"
             (length *workflow-test-failures*)
             (nreverse *workflow-test-failures*))
      (progn
        (format t "~D workflow test~:P passed.~%" *workflow-test-count*)
        t)))
