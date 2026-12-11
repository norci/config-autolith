(in-package #:autolith)

(unless (fboundp 'system-prompt--base)
  (setf (symbol-function 'system-prompt--base) (symbol-function 'system-prompt)))

(defun system-prompt (configuration &key web-run-p hosted-web-search-p)
  "Render the harness system prompt, then append the personal instructions."
  (let ((prompt (system-prompt--base configuration
                                     :web-run-p           web-run-p
                                     :hosted-web-search-p hosted-web-search-p))
        (path   (merge-pathnames "autolith/personal-instructions.md"
                                 (uiop:xdg-config-home))))
    (if (and (probe-file path) (null *system-prompt-override*))
        (format nil "~A~2%~A" prompt (uiop:read-file-string path))
        prompt)))
