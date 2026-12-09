(in-package #:autolith)

;;;; workflow-tools regression tests

(defun workflow-tools-test--with-stubs (bindings thunk)
  (let ((saved (mapcar (lambda (binding)
                         (cons (car binding)
                               (and (fboundp (car binding))
                                    (symbol-function (car binding)))))
                       bindings)))
    (unwind-protect
         (progn
           (dolist (binding bindings)
             (setf (symbol-function (car binding)) (cdr binding)))
           (funcall thunk))
      (dolist (pair saved)
        (if (cdr pair)
            (setf (symbol-function (car pair)) (cdr pair))
            (fmakunbound (car pair)))))))

(defun workflow-tools-test--expect-tool-error (thunk)
  (handler-case (progn (funcall thunk) nil) (tool-error () t)))

(defun workflow-tools-test--with-role-directory (thunk)
  (let* ((directory (merge-pathnames
                     (format nil "workflow-tools-test-~D/"
                             (random 1000000))
                     (uiop:temporary-directory)))
         (*workflow-role-directory* directory))
    (ensure-directories-exist directory)
    (unwind-protect
         (progn
           (dolist (role '("dev" "gate"))
             (with-open-file (stream (merge-pathnames
                                      (format nil "~A.md" role)
                                      directory)
                                     :direction :output
                                     :if-exists :supersede
                                     :if-does-not-exist :create)
               (write-string (format nil "~A ROLE TEXT" (string-upcase role))
                             stream)))
           (funcall thunk))
      (uiop:delete-directory-tree directory :validate t :if-does-not-exist :ignore))))

(defun workflow-tools-test--case-slug ()
  (let* ((arguments (argo:json-object))
         (result (tool-execute (make-instance 'workflow-run-tool)
                               (make-instance 'tool-context :configuration nil
                                              :worker nil
                                              :conversation nil)
                               (progn
                                 (setf (gethash "action" arguments) "status"
                                       (gethash "directory" arguments)
                                       (namestring (uiop:getcwd))
                                       (gethash "slug" arguments) "../../escape")
                                 arguments))))
    (assert (not (tool-result-success-p result)))
    (assert (search "Invalid slug"
                    (princ-to-string (tool-result-content result))))))

(defun workflow-tools-test--case-votes ()
  (assert (equal '(nil t) (workflow--vote-list "[false,true]")))
  (assert (equal '(t nil) (workflow--vote-list "true,false")))
  (dolist (text '("\"false\"" "0"))
    (assert (workflow-tools-test--expect-tool-error
             (lambda () (workflow--vote-list text))))))

(defun workflow-tools-test--case-threshold ()
  (let ((spec (workflow--parse-spec
               "{\"verify\":{\"threshold\":\"0.7\"},\"tasks\":[]}")))
    (assert (< (abs (- 0.7d0 (getf (workflow-spec-verify spec) :threshold))) 1d-6))
    (assert (search "real true"
                    (workflow-action-verify nil nil nil nil spec
                                            (list :votes "[true,true]")))))
  (assert (workflow-tools-test--expect-tool-error
           (lambda ()
             (workflow--validate-spec
              (workflow--parse-spec
               "{\"verify\":{\"threshold\":1.5},\"tasks\":[]}"))))))

(defun workflow-tools-test--task (id phase &key depends-on)
  (make-workflow-task :id id :phase phase :role "dev" :brief "brief"
                      :depends-on depends-on :isolation nil :order 0))

(defun workflow-tools-test--entry (id &optional (status :pending))
  (list :id id :status status :attempts 0 :child nil
        :commit nil :branch nil :note nil))

(defun workflow-tools-test--case-explicit-spawn ()
  (let ((spawned 0)
        (a (workflow-tools-test--task "a" "p1" :depends-on '("b")))
        (b (workflow-tools-test--task "b" "p1"))
        (c (workflow-tools-test--task "c" "p2")))
    (labels ((check (spec state id)
               (workflow-tools-test--with-stubs
                (list (cons 'child.spawn
                            (lambda (&rest arguments)
                              (declare (ignore arguments))
                              (incf spawned) "child"))
                      (cons 'workflow--rev-parse
                            (lambda (&rest arguments)
                              (declare (ignore arguments)) "BASE"))
                      (cons 'workflow--write-state
                            (lambda (&rest arguments)
                              (declare (ignore arguments)) nil)))
                (lambda ()
                  (assert (workflow-tools-test--expect-tool-error
                           (lambda ()
                             (workflow-action-spawn nil (uiop:getcwd) "s" state
                                                    spec (list :tasks id)))))))))
      (check (make-workflow-spec :name "t" :phases '((:id "p1") (:id "p2"))
                                 :tasks (list a b) :max-parallel 2 :retries 1
                                 :verify nil :merge nil)
             (list :slug "s" :tasks (list (workflow-tools-test--entry "a")
                                          (workflow-tools-test--entry "b")))
             "a")
      (check (make-workflow-spec :name "t" :phases '((:id "p1") (:id "p2"))
                                 :tasks (list a c) :max-parallel 2 :retries 1
                                 :verify nil :merge nil)
             (list :slug "s" :tasks (list (workflow-tools-test--entry "a")
                                          (workflow-tools-test--entry "c")))
             "c")
      (check (make-workflow-spec :name "t" :phases '((:id "p1"))
                                 :tasks (list b c) :max-parallel 1 :retries 1
                                 :verify nil :merge nil)
             (list :slug "s" :tasks (list (workflow-tools-test--entry "b" :running)
                                          (workflow-tools-test--entry "c")))
             "c")
      (assert (zerop spawned)))))

(defun workflow-tools-test--case-spawn-retry ()
  (let* ((task (workflow-tools-test--task "a" "p1"))
         (spec (make-workflow-spec :name "t" :phases '((:id "p1"))
                                   :tasks (list task) :max-parallel 1
                                   :retries 1 :verify nil :merge nil))
         (state (list :slug "s" :tasks (list (workflow-tools-test--entry "a")) :journal nil)))
    (workflow-tools-test--with-stubs
       (list (cons 'child.spawn
                   (lambda (&rest arguments)
                     (declare (ignore arguments))
                     (error "spawn refused")))
             (cons 'workflow--rev-parse
                   (lambda (&rest arguments)
                     (declare (ignore arguments)) "BASE"))
             (cons 'workflow--role-text
                   (lambda (&rest arguments)
                     (declare (ignore arguments)) "ROLE"))
             (cons 'workflow--write-state
                   (lambda (&rest arguments)
                     (declare (ignore arguments)) nil)))
     (lambda () (workflow-action-spawn nil (uiop:getcwd) "s" state spec nil)))
    (assert (eq :pending (getf (first (getf state :tasks)) :status)))
    (assert (find :retry (getf state :journal)
                  :key (lambda (entry) (getf entry :event))))))

(defun workflow-tools-test--case-journal-line ()
  (assert (string= "1 SPAWN TASK=a"
                   (workflow--journal-line (list :at 1 :event :spawn :task "a")))))

(defun workflow-tools-test--case-role-text ()
  (workflow-tools-test--with-role-directory
   (lambda ()
     (assert (string= "DEV ROLE TEXT" (workflow--role-text "dev")))
     (assert (workflow-tools-test--expect-tool-error
              (lambda () (workflow--role-text "missing"))))
     (assert (workflow-tools-test--expect-tool-error
              (lambda () (workflow--role-text "../dev")))))))

(defun workflow-tools-test--case-role-composition ()
  (workflow-tools-test--with-role-directory
   (lambda ()
     (let* ((task (workflow-tools-test--task "a" "p1"))
            (state (list :slug "s"
                         :tasks (list (workflow-tools-test--entry "a"))
                         :journal nil))
            (texts '()))
       (workflow-tools-test--with-stubs
        (list (cons 'child.spawn
                    (lambda (&rest arguments)
                      (setf texts
                            (append texts (list (getf arguments :task))))
                      "child"))
              (cons 'workflow--rev-parse
                    (lambda (&rest arguments)
                      (declare (ignore arguments)) "BASE")))
        (lambda ()
          (workflow--spawn-one nil (uiop:getcwd) state task "BASE" 1)
          (workflow--spawn-legacy nil (uiop:getcwd) "architect" "dev"
                                  "ARCH TASK")))
       (assert (= 2 (length texts)))
       (assert (search "DEV ROLE TEXT" (first texts)))
       (assert (search "brief" (first texts)))
       (assert (search "DEV ROLE TEXT" (second texts)))
       (assert (search "ARCH TASK" (second texts)))))))

(defun workflow-tools-test--case-role-validation ()
  (workflow-tools-test--with-role-directory
   (lambda ()
     (flet ((spec (role)
              (workflow--parse-spec
               (format nil
                       "{\"phases\":[{\"id\":\"p\"}],\"tasks\":[{\"id\":\"a\",\"phase\":\"p\",\"role\":\"~A\",\"brief\":\"b\"}]}"
                       role))))
       (let ((good (spec "dev")))
         (assert (eq good (workflow--validate-roles good)))
         (assert (workflow-tools-test--expect-tool-error
                  (lambda () (workflow--validate-roles (spec "missing"))))))))))

(defun workflow-tools-test--case-legacy-spawn-without-state ()
  (let ((captured nil))
    (workflow-tools-test--with-stubs
     (list (cons 'workflow--spawn-legacy
                 (lambda (context repo name role task)
                   (declare (ignore context repo))
                   (setf captured (list :name name :role role :task task))
                   "spawned")))
     (lambda ()
       (let* ((arguments (argo:json-object))
              (result (tool-execute
                       (make-instance 'workflow-run-tool)
                       (make-instance 'tool-context :configuration nil
                                      :worker nil :conversation nil)
                       (progn
                         (setf (gethash "action" arguments) "spawn"
                               (gethash "directory" arguments)
                               (namestring (uiop:getcwd))
                               (gethash "slug" arguments) "s"
                               (gethash "name" arguments) "architect"
                               (gethash "role" arguments) "architect"
                               (gethash "task" arguments) "TASK")
                         arguments))))
         (assert (tool-result-success-p result))
         (assert (equal (getf captured :name) "architect"))
         (assert (equal (getf captured :role) "architect"))
         (assert (equal (getf captured :task) "TASK")))))))

(defun workflow-tools-test--run ()
  (workflow-tools-test--case-slug)
  (workflow-tools-test--case-votes)
  (workflow-tools-test--case-threshold)
  (workflow-tools-test--case-explicit-spawn)
  (workflow-tools-test--case-spawn-retry)
  (workflow-tools-test--case-journal-line)
  (workflow-tools-test--case-role-text)
  (workflow-tools-test--case-role-composition)
  (workflow-tools-test--case-role-validation)
  (workflow-tools-test--case-legacy-spawn-without-state)
  (format t "~&workflow-tools tests passed.~%")
  t)
