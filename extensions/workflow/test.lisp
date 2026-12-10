(in-package #:autolith/workflow)

(asdf:load-system "fiveam")

(fiveam:def-suite workflow-suite)
(fiveam:in-suite workflow-suite)

(defvar *workflow-test-calls* nil)

(defparameter *workflow-test-spec-json*
  "{\"name\":\"demo\",\"maxParallel\":2,\"retries\":1,\"verify\":{\"threshold\":0.5},\"phases\":[{\"id\":\"one\"},{\"id\":\"two\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"Do A\"},{\"id\":\"b\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"Do B\",\"dependsOn\":[\"a\"]},{\"id\":\"c\",\"phase\":\"two\",\"role\":\"dev\",\"brief\":\"Do C\"}]}")

(defun workflow-test--spec ()
  (workflow-spec-parse *workflow-test-spec-json*))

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
           (values (cond ((equal arguments '("rev-parse" "--show-toplevel"))
                          (namestring repo))
                         ((equal arguments '("rev-parse" "--git-dir")) ".git")
                         ((equal arguments '("rev-parse" "HEAD")) "abc123")
                         ((equal (first arguments) "log") "abc log")
                         (t ""))
                   "" 0))
   :prompt (lambda (role) (format nil "ROLE ~A" role))
   :spawn (lambda (&key name task isolation)
            (push (list :spawn name task isolation) *workflow-test-calls*)
            name)
   :shell (lambda (repo command)
            (declare (ignore repo))
            (push (list :shell command) *workflow-test-calls*)
            "test output")))

(defun workflow-test--status (repo slug id)
  (workflow-state-status (workflow-state-read repo slug) id))

(defun workflow-test--task (repo slug id)
  (workflow-find-task (workflow-state-read repo slug) id))

;;;; Spec parsing and validation

(fiveam:def-test spec-parse ()
  (let ((state (workflow-test--spec)))
    (fiveam:is (string= (workflow-state-name state) "demo"))
    (fiveam:is (= (length (workflow-state-tasks state)) 3))
    (fiveam:is (= (workflow-state-max-parallel state) 2))
    (fiveam:is (= (workflow-state-retries state) 1))
    (fiveam:is (= (workflow-state-threshold state) 0.5d0))
    (fiveam:is (equal (mapcar #'workflow-phase-id (workflow-state-phases state))
                      '("one" "two")))
    (fiveam:is (string= (workflow-task-id (workflow-spec-task state "b")) "b"))
    (fiveam:is (equal (workflow-task-depends-on (workflow-spec-task state "b"))
                      '("a")))
    (fiveam:is (workflow-task-isolation (workflow-spec-task state "a")))))

(fiveam:def-test invalid-specs ()
  (flet ((fails (json)
           (fiveam:signals workflow-error (workflow-spec-parse json))))
    (fiveam:is
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\"},{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"B\"}]}"))
    (fiveam:is
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\",\"dependsOn\":[\"z\"]}]}"))
    (fiveam:is
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\",\"dependsOn\":[\"b\"]},{\"id\":\"b\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"B\",\"dependsOn\":[\"a\"]}]}"))
    (fiveam:is
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"verify\":{\"threshold\":2},\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\"}]}"))
    (fiveam:is
     (fails "{\"name\":\"x\",\"phases\":[{\"id\":\"one\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"two\",\"role\":\"dev\",\"brief\":\"A\"}]}"))))

;;;; Persistence

(fiveam:def-test state-roundtrip ()
  (let* ((repo (workflow-test--temp-directory))
         (state (make-workflow-state
                 :slug "demo" :name "Demo" :base "abc"
                 :branch "workflow/demo"
                 :phases (list (make-workflow-phase :id "one" :title "One"))
                 :tasks (list (make-workflow-task
                               :id "a" :phase "one" :role "dev" :brief "A"
                               :isolation t :status :done :attempts 2
                               :child "demo-a" :commit "deadbeef" :note "note")
                              (make-workflow-task
                               :id "b" :phase "one" :role "dev" :brief "B"))
                 :journal (list (make-workflow-journal-entry
                                 :at 1 :event :spawn :fields '(:task "a"))))))
    (unwind-protect
         (progn
           (workflow-state-write state repo)
           (workflow-state-write-spec state repo)
           (let ((read (workflow-state-read repo "demo")))
             (fiveam:is (= (workflow-state-version read) *workflow-state-version*))
             (fiveam:is (string= (workflow-state-slug read) "demo"))
             (fiveam:is (string= (workflow-state-name read) "Demo"))
             (fiveam:is (eq (workflow-state-status read "a") :done))
             (fiveam:is (= (workflow-task-attempts (workflow-find-task read "a")) 2))
             (fiveam:is (string= (workflow-task-commit (workflow-find-task read "a"))
                                 "deadbeef"))
             (fiveam:is (string= (workflow-task-note (workflow-find-task read "a"))
                                 "note"))
             (fiveam:is (equal (workflow-journal-entry-fields
                                (first (workflow-state-journal read)))
                               '(:task "a"))))
           (let ((spec (workflow-spec-parse
                        (uiop:read-file-string
                         (workflow-store-spec-path repo "demo")))))
             (fiveam:is (string= (workflow-state-name spec) "Demo"))
             (fiveam:is (= (length (workflow-state-tasks spec)) 2))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

;;;; Scheduling

(fiveam:def-test scheduling ()
  (let ((state (workflow-test--spec)))
    (fiveam:is (string= (workflow-phase-id (workflow-current-phase state)) "one"))
    (fiveam:is (equal (mapcar #'workflow-task-id (workflow-ready-tasks state))
                      '("a")))
    (fiveam:is (equal (mapcar #'workflow-task-id (workflow-blocked-tasks state))
                      '("b")))
    (fiveam:is (not (workflow-complete-p state)))
    (fiveam:is (search "a [one/dev] pending"
                       (workflow-present-task (workflow-find-task state "a"))))
    (fiveam:is (search "one: "
                       (workflow-present-phase-line
                        state (first (workflow-state-phases state)))))
    (workflow-start-task state "a" "child-a")
    (fiveam:is (eq (workflow-task-status (workflow-find-task state "a")) :running))
    (workflow-complete-task state "a" "c1" nil)
    (fiveam:is (equal (mapcar #'workflow-task-id (workflow-ready-tasks state))
                      '("b")))
    (workflow-complete-task state "b" "c2" nil)
    (fiveam:is (string= (workflow-phase-id (workflow-current-phase state)) "two"))
    (fiveam:is (equal (mapcar #'workflow-task-id (workflow-ready-tasks state))
                      '("c")))
    (workflow-complete-task state "c" nil nil)
    (fiveam:is (workflow-complete-p state))
    (fiveam:is (equal (workflow-branch-names
                       state (lambda (task) (workflow-task-commit task)))
                      '("task/a" "task/b")))
    (fiveam:is (search "SPAWN"
                       (workflow-present-journal-entry
                        (make-workflow-journal-entry
                         :at 1 :event :spawn :fields '(:task "a")))))))

(fiveam:def-test retry-clears-note ()
  (let* ((state (workflow-test--spec))
         (task (workflow-find-task state "a")))
    (setf (workflow-task-note task) "old")
    (workflow-start-task state "a" "child-a")
    (fiveam:is (null (workflow-task-note task)))
    (workflow-fail-task state "a" "boom" 1)
    (fiveam:is (eq (workflow-task-status task) :pending))
    (fiveam:is (string= (workflow-task-note task) "boom"))
    (workflow-start-task state "a" "child-b")
    (fiveam:is (null (workflow-task-note task)))
    (fiveam:is (= (workflow-task-attempts task) 2))
    (workflow-fail-task state "a" "boom" 1)
    (fiveam:is (eq (workflow-task-status task) :failed))))

(fiveam:def-test failure-propagates-to-dependents ()
  (setf *workflow-test-calls* nil)
  (let* ((repo (workflow-test--git-repo))
         (slug "failflow")
         (platform (workflow-test--fake-platform))
         (spec (concatenate
                'string
                "{\"name\":\"fail\",\"maxParallel\":2,\"retries\":0,"
                "\"phases\":[{\"id\":\"one\"},{\"id\":\"two\"}],"
                "\"tasks\":["
                "{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"A\"},"
                "{\"id\":\"b\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"B\",\"dependsOn\":[\"a\"]},"
                "{\"id\":\"c\",\"phase\":\"two\",\"role\":\"dev\",\"brief\":\"C\",\"dependsOn\":[\"b\"]}]}")))
    (unwind-protect
         (progn
           (workflow-run-init repo slug platform (list :spec spec))
           (workflow-run-spawn repo slug platform (list :tasks "a"))
           (workflow-run-complete
            repo slug platform (list :task "a" :result "fail" :note "boom"))
           (fiveam:is (search "failed downstream: b, c"
                              (workflow-run-next repo slug platform nil)))
           (handler-case
               (progn
                 (workflow-run-spawn repo slug platform (list :tasks "b"))
                 (fiveam:is nil "spawn of a failure-blocked task must signal"))
             (workflow-error (condition)
               (fiveam:is (search "failed task a" (princ-to-string condition))))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

;;;; Runner

(fiveam:def-test runner-flow ()
  (setf *workflow-test-calls* nil)
  (let* ((repo (workflow-test--git-repo))
         (slug "demo")
         (platform (workflow-test--fake-platform)))
    (unwind-protect
         (progn
           (let ((text (workflow-run-init
                        repo slug platform
                        (list :spec *workflow-test-spec-json*))))
             (fiveam:is (search "workflow/demo" text))
             (fiveam:is (search "branch: workflow/demo" text))
             (fiveam:is (search "tasks: 3" text)))
             (fiveam:is (search "branch: workflow/demo"
                                (workflow-run-status repo slug platform nil)))
           (fiveam:is (eq (workflow-test--status repo slug "a") :pending))
           (fiveam:is (search "ready: a" (workflow-run-next repo slug platform nil)))
           (fiveam:is (search "a -> demo-a"
                              (workflow-run-spawn repo slug platform (list :tasks "a"))))
           (fiveam:is (eq (workflow-test--status repo slug "a") :running))
           (fiveam:is (= (workflow-task-attempts (workflow-test--task repo slug "a")) 1))
           (let ((call (find :spawn *workflow-test-calls* :key #'first)))
               (fiveam:is (not (null call)))
               (fiveam:is (search "ROLE dev" (third call)))
               (fiveam:is (search "Do A" (third call)))
             (fiveam:is (hash-table-p (fourth call))))
           (fiveam:is (search "task a: done"
                              (workflow-run-complete
                               repo slug platform
                               (list :task "a" :result "pass" :commit "deadbeef"))))
           (fiveam:is (eq (workflow-test--status repo slug "a") :done))
           (fiveam:is (string= (workflow-task-commit (workflow-test--task repo slug "a"))
                               "deadbeef"))
           (fiveam:is (find-if (lambda (call)
                                 (and (eq (first call) :git)
                                      (equal (cddr call)
                                             '("branch" "-f" "task/a" "deadbeef"))))
                               *workflow-test-calls*))
           (fiveam:is (search "ready: b" (workflow-run-next repo slug platform nil)))
           (workflow-run-spawn repo slug platform (list :tasks "b"))
           (workflow-run-complete
            repo slug platform (list :task "b" :result "pass" :commit "cafebabe"))
           (fiveam:is (search "ready: c" (workflow-run-next repo slug platform nil)))
           (workflow-run-spawn repo slug platform (list :tasks "c"))
           (fiveam:is (search "resumed 1"
                              (workflow-run-resume repo slug platform nil)))
           (fiveam:is (eq (workflow-test--status repo slug "c") :pending))
           (let ((verdict (workflow-run-verify
                           repo slug platform (list :votes "true,false,true"))))
               (fiveam:is (search "real true" verdict))
               (fiveam:is (search "votes 2/3" verdict)))
             (fiveam:is (search "merged: task/a, task/b"
                                (workflow-run-merge repo slug platform nil)))
           (fiveam:is (find-if (lambda (call)
                                 (and (eq (first call) :git)
                                      (equal (cddr call)
                                             '("merge" "--no-edit" "-m"
                                               "chore(merge): a" "task/a"))))
                               *workflow-test-calls*))
           (fiveam:is (string= (workflow--merge-message "task/t3-config-fee")
                               "chore(merge): t3-config-fee"))
           (fiveam:is (string= (workflow--merge-message "other")
                               "chore(merge): other"))
             (let ((finished (workflow-run-finish repo slug platform nil)))
             (fiveam:is (search "log:" finished))
             (fiveam:is (search "abc log" finished))
             (fiveam:is (not (probe-file (workflow-store-directory repo slug))))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

;;;; Extend

(fiveam:def-test extend-flow ()
  (let* ((repo (workflow-test--git-repo))
         (slug "extend-demo")
         (platform (workflow-test--fake-platform))
         (fragment (concatenate
                    'string
                    "{\"phases\":[{\"id\":\"three\"}],\"tasks\":["
                    "{\"id\":\"d\",\"phase\":\"three\",\"role\":\"dev\","
                    "\"brief\":\"Do D\",\"dependsOn\":[\"b\"]},"
                    "{\"id\":\"g2\",\"phase\":\"three\",\"role\":\"gate\","
                    "\"brief\":\"Gate again\",\"dependsOn\":[\"d\"]}]}")))
    (unwind-protect
         (progn
           (workflow-run-init repo slug platform
                              (list :spec *workflow-test-spec-json*))
           (workflow-run-complete
            repo slug platform (list :task "a" :result "pass" :commit "deadbeef"))
           (let ((extended (workflow-run-extend
                            repo slug platform (list :spec fragment))))
             (fiveam:is (search "added phases: three" extended))
             (fiveam:is (search "added tasks: d, g2" extended))
             (fiveam:is (search "total phases: 3" extended))
             (fiveam:is (search "total tasks: 5" extended)))
           (fiveam:is (eq (workflow-test--status repo slug "a") :done))
           (fiveam:is (string= (workflow-task-commit (workflow-test--task repo slug "a"))
                               "deadbeef"))
           (fiveam:is (eq (workflow-test--status repo slug "d") :pending))
           (let ((reloaded (workflow-state-read repo slug)))
             (fiveam:is (string= (workflow-state-name reloaded) "demo"))
             (fiveam:is (= (workflow-state-max-parallel reloaded) 2))
             (fiveam:is (= (length (workflow-state-phases reloaded)) 3))
             (fiveam:is (= (length (workflow-state-tasks reloaded)) 5))
             (fiveam:is (equal (workflow-task-depends-on
                                (workflow-find-task reloaded "d"))
                               '("b")))
             (fiveam:is (workflow-task-isolation (workflow-find-task reloaded "d")))
             (fiveam:is (not (workflow-task-isolation
                              (workflow-find-task reloaded "g2"))))
             (fiveam:is (find :complete (workflow-state-journal reloaded)
                              :key #'workflow-journal-entry-event))
             (fiveam:is (find :extend (workflow-state-journal reloaded)
                              :key #'workflow-journal-entry-event)))
           (flet ((fails (text)
                    (fiveam:signals workflow-error
                      (workflow-run-extend repo slug platform (list :spec text)))))
             (fiveam:is
              (fails "{\"tasks\":[{\"id\":\"a\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"Again\"}]}"))
             (fiveam:is
              (fails "{\"tasks\":[{\"id\":\"e\",\"phase\":\"one\",\"role\":\"dev\",\"brief\":\"E\",\"dependsOn\":[\"zzz\"]}]}"))
             (fiveam:is (fails "{\"phases\":[{\"id\":\"one\"}]}"))
             (fiveam:is (fails "{\"maxParallel\":4}"))
             (fiveam:is (fails "{}")))
           (let ((reloaded (workflow-state-read repo slug)))
             (fiveam:is (= (length (workflow-state-phases reloaded)) 3))
             (fiveam:is (= (length (workflow-state-tasks reloaded)) 5))
             (fiveam:is (eq (workflow-state-status reloaded "d") :pending))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

;;;; Tool

(fiveam:def-test tool-interface ()
  (setf *workflow-test-calls* nil)
  (let* ((repo (workflow-test--git-repo))
         (platform (workflow-test--fake-platform))
         (tool (make-instance 'workflow-run-tool :platform platform))
         (context (make-instance 'autolith::tool-context
                                 :configuration nil :worker nil
                                 :conversation nil))
         (arguments (make-hash-table :test #'equal)))
    (unwind-protect
         (progn
           (setf (gethash "action" arguments) "init"
                 (gethash "directory" arguments) (namestring repo)
                 (gethash "slug" arguments) "tool-demo"
                 (gethash "spec" arguments) *workflow-test-spec-json*)
           (let ((result (tool-execute tool context arguments)))
             (fiveam:is (autolith::tool-result-success-p result))
             (fiveam:is (search "workflow/tool-demo"
                                (autolith::tool-result-content result))))
           (setf (gethash "action" arguments) "extend"
                 (gethash "spec" arguments)
                 "{\"phases\":[{\"id\":\"impl\"}],\"tasks\":[{\"id\":\"t1\",\"phase\":\"impl\",\"role\":\"dev\",\"brief\":\"T1\"}]}")
           (let ((result (tool-execute tool context arguments)))
             (fiveam:is (autolith::tool-result-success-p result))
             (fiveam:is (search "added tasks: t1"
                                (autolith::tool-result-content result)))))
      (uiop:delete-directory-tree repo :validate t :if-does-not-exist :ignore))))

(fiveam:def-test tool-schema-declares-complete-task ()
  (let ((registry (make-instance 'autolith::tool-registry)))
    (workflow-register-tools registry)
    (let* ((tool (first (autolith::tool-registry-tools registry)))
           (arguments (json-object "action" "complete"
                                   "directory" "/tmp/repo"
                                   "slug" "demo"
                                   "task" "t1"
                                   "result" "pass")))
      (fiveam:is (null (cl-llm-provider-api:provider-schema-argument-diagnostic
                        (autolith::tool-parameters tool)
                        arguments))))))

(defun workflow-test-run ()
  (setf *workflow-test-calls* nil)
  (let ((results (fiveam:run 'workflow-suite)))
    (unless (fiveam:results-status results)
      (fiveam:explain! results)
      (error "Workflow tests failed."))
    (format t "Workflow tests passed.~%")
    t))
