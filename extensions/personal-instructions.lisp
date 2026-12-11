(in-package #:autolith)

(defparameter *always-selected-skill-names*
  '(
    "using-superpowers"
    "batch-processing"
    "ponytail"
    )
  "Skill names whose complete instructions enter every system prompt.")

(defun always-selected-skill-section (configuration)
  "Return the always-selected skill bodies for the system prompt."
  (let ((catalog (skill-catalog-for-configuration configuration)))
    (with-output-to-string (stream)
      (dolist (name *always-selected-skill-names*)
        (let ((metadata (skill-catalog-find catalog name)))
          ;; A missing or unreadable skill contributes nothing to the prompt.
          (when metadata
            (handler-case
                (format stream "~A~2%" (skill-metadata-read metadata))
              (skill-read-error () nil))))))))

(unless (fboundp 'system-prompt--base)
  (setf (symbol-function 'system-prompt--base) (symbol-function 'system-prompt)))

(defun system-prompt (configuration &key web-run-p hosted-web-search-p)
  "Render the harness system prompt, then append personal and skill instructions."
  (let ((prompt (system-prompt--base configuration
                                     :web-run-p           web-run-p
                                     :hosted-web-search-p hosted-web-search-p))
        (path   (merge-pathnames "autolith/personal-instructions.md"
                                 (uiop:xdg-config-home))))
    (unless *system-prompt-override*
      (when (probe-file path)
        (setf prompt (format nil "~A~2%~A" prompt (uiop:read-file-string path))))
      (setf prompt (format nil "~A~2%~A" prompt
                           (always-selected-skill-section configuration))))
    prompt))
